# Trajectory Log — `json_parser` (RFC 8259 SPARK Gold)

Append-only engineering and formal verification log following `AGENTS.md`.
Every non-trivial compiler, prover, or test failure -> diagnosis -> fix cycle
is recorded here before modifying code.

---

## Environment Setup
- **Container:** `localhost/spark-ada-env:latest` inside WSL `podman-machine-default`
  (Ubuntu 24.04 LTS, Alire 2.1.0, FSF GNAT 16.1.0, GPRbuild 26.0.1,
  GNATprove 16.2.0 with Alt-Ergo, CVC5, Z3).
- **Gates:**
  - `alr -n build -- -gnatwae -gnatyg -gnat2022`
  - `alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on`
  - `alr -n test`

---

## Hill-Climbing Iterations

### Iteration 1 — `JSON_Parser.UTF8`
- **Gate:** `build`
- **Check / Message:**
  - `json_parser-utf8.ads:57:80: (style) this line is too long: 83 [-gnatyM]`
  - `json_parser-utf8.adb:42:80: (style) this line is too long: 81 [-gnatyM]`
  - `json_parser-utf8.adb:73:80: (style) this line is too long: 81 [-gnatyM]`
- **Counterexample (if any):** N/A
- **Diagnosis:** `-gnatyg` enforces `-gnatyM` (maximum 79 columns per line); the comment on line 57 of `json_parser-utf8.ads` and two expressions in `json_parser-utf8.adb` exceeded 79 characters.
- **Fix / Diff Summary:** Wrapped line 57 in `json_parser-utf8.ads` and lines 42 and 73 in `json_parser-utf8.adb` to stay within 79 columns.
- **Outcome:** Re-running gates.

### Iteration 2 — `JSON_Parser.UTF8.Is_Valid_UTF8` & Container 9p Build
- **Gate:** `build` / `gnatprove`
- **Check / Message:**
  - `build` directly on `/workspace/json_parser` (9p drvfs): `gprlib: could not copy ALI files to library directory`
  - `gnatprove`: `warning: "CP" is set by "Decode_Code_Point" but not used after the call` at `json_parser-utf8.adb:167:40` (treated as error under `--warnings=error`)
- **Counterexample (if any):** N/A
- **Diagnosis:**
  1. The container runs as `uid=1000(spark)` while the Windows bind mount `/workspace` (`9p` drvfs) reports `root:root` ownership, causing `gprlib` to fail when copying/setting attributes on `.ali` files into `lib/` on the bind mount; staging a clean copy in `/tmp/jp` inside the container's native overlayfs lets `gprbuild`, `gnatprove`, and `alr test` run cleanly.
  2. In `Is_Valid_UTF8`, `CP` returned by `Decode_Code_Point` was not inspected after the call, triggering GNATprove's unused-variable warning under `--warnings=error`.
- **Fix / Diff Summary:** Staged verification commands in `/tmp/jp` inside the container and updated `Is_Valid_UTF8` in `json_parser-utf8.adb` to assert/check `not Is_Scalar_Value (CP)` alongside `not Valid`.
- **Outcome:** Re-running gates.

### Milestone 1 — `json_parser` Scaffold, `JSON_Parser.Types`, `JSON_Parser.UTF8` (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS
- **GNATprove (`alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (120/120 checks proved, 0 unproved)
- **Test (`alr -n test`):** PASS (`Test_Types`, `Test_UTF8` covering all UTF-8 byte lengths, boundaries, overlongs, surrogates, `> U+10FFFF`, truncated sequences, and `Compute_Line_Column`)

---

### Iteration 3 — `JSON_Parser.Strings.Scan_String`
- **Gate:** `build`
- **Check / Message:** `json_parser-strings.adb:340:48: warning: condition can only be True if invalid values present [-gnatwc]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Testing `Unit_Len = 0` on `UTF8_Byte_Len` (`1 .. 4`) in a flow-reference guard is statically false under `-gnatwae`. Returning a decoded `CP : Code_Point` from `Decode_Next_JSON_Char` instead of `Unit_Buf` lets `Scan_String` check `not Is_Scalar_Value (CP)` cleanly (and lets `Unescape_String` / equality helpers encode `CP` via `UTF8.Encode_Code_Point`).
- **Fix / Diff Summary:** Changed `Decode_Next_JSON_Char` in `json_parser-strings.adb` to output `CP : Code_Point` (`Unit_Len := UTF8_Encoded_Length (CP)`), checked `not Is_Scalar_Value (CP)` in `Scan_String`, and encoded `CP` via `Encode_Code_Point` in `Unescape_String`, `String_Equals_UTF8`, and `Strings_Equal`.
- **Outcome:** Re-running gates.

### Iteration 4 — `JSON_Parser.Strings` (`Parse_Hex4`, `Decode_Next_JSON_Char`)
- **Gate:** `gnatprove`
- **Check / Message:**
  - `json_parser-strings.adb:59:33`: `medium: loop invariant might not be preserved by an arbitrary iteration` (`pragma Loop_Invariant (Acc <= 16#0FFF#);`, provers timed out)
  - `json_parser-strings.adb:96:34`: `medium: postcondition might fail, cannot prove Consumed - 1 <= Last - Pos` (provers timed out)
  - `json_parser-strings.adb:405, 486, 571, 582`: `warning: "Was_Esc" / "Esc_A" / "Esc_B" is set by "Decode_Next_JSON_Char" but not used after the call`
- **Counterexample (if any):** Provers reached time limit before completing the proof.
- **Diagnosis:**
  1. In `Parse_Hex4`, `Acc <= 16#0FFF#` fails on the 4th iteration (`I = 3`) when `Acc` reaches `16#FFFF#`, and `Parse_Hex4` lacked a postcondition giving `Last - Hex_Pos >= 3` when `Valid_Hex` is True.
  2. In `Decode_Next_JSON_Char`, the surrogate-pair branch checked `Rem_After < 8` instead of `Rem_After < 11` before `Parse_Hex4 (Data, Pos + 8, ...)` and `Consumed := 12`, leaving `Consumed - 1 <= Last - Pos` unprovable when `Last - Pos` was 8..10.
  3. `Was_Escape` was unused in `Unescape_String`, `String_Equals_UTF8`, and `Strings_Equal`.
- **Fix / Diff Summary:** Replaced the 4-iteration loop in `Parse_Hex4` with 4 straight-line hex digit checks and added `Post => (if Valid_Hex then Last - Hex_Pos >= 3 and then Value <= 16#FFFF#)`; checked `Rem_After < 11` (or relied on `Parse_Hex4`'s `Last - (Pos + 8) >= 3`) in `Decode_Next_JSON_Char`; removed the `Was_Escape` `out` parameter from `Decode_Next_JSON_Char` and tracked escapes directly via `Data (Pos) = 16#5C#` in `Scan_String`.
- **Outcome:** Re-running gates.

### Iteration 5 — `Test_JSON_Parser.Test_Strings`
- **Gate:** `test` (after `build` PASS and `gnatprove` PASS with 365/365 checks)
- **Check / Message:** `test_json_parser.adb:201:80: (style) this line is too long: 80 [-gnatyM]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Line 201 in `test_json_parser.adb` reached 80 columns (exceeding the 79-column `-gnatyg` limit by 1 character).
- **Fix / Diff Summary:** Wrapped `Raw_C` declaration onto two lines in `tests/src/test_json_parser.adb`.
- **Outcome:** Re-running `test` gate.

### Milestone 2 — `JSON_Parser.Strings` (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS
- **GNATprove (`alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (365/365 checks proved, 0 unproved)
- **Test (`alr -n test`):** PASS (`Test_Strings` covering empty/plain strings, DEL `0x7F`, all 8 short escapes, BMP `\uXXXX`, UTF-16 surrogate pairs, RFC 8259 Section 8.3 equality, buffer-too-small, all 32 control characters `0x00..0x1F` rejected, invalid escapes/unicode/surrogates/UTF-8, and EOF errors)

---

### Iteration 6 — `JSON_Parser.Numbers`
- **Gate:** `build`
- **Check / Message:**
  - `json_parser-numbers.adb:461..530`: `error: operator for type "Interfaces.IEEE_Float_64" is not directly visible` / `there is no applicable operator "*"` / `"/"`
  - `json_parser-numbers.ads:56:80`: `(style) this line is too long: 80 [-gnatyM]`
- **Counterexample (if any):** N/A
- **Diagnosis:** `use type Interfaces.IEEE_Float_64;` was omitted in `json_parser-numbers.adb`, and line 56 in `json_parser-numbers.ads` reached 80 columns.
- **Fix / Diff Summary:** Added `use type Interfaces.IEEE_Float_64;` to `json_parser-numbers.adb` and wrapped line 56 in `json_parser-numbers.ads`.
- **Outcome:** Re-running gates.

### Iteration 7 — `JSON_Parser.Numbers.Parse_Float64`
- **Gate:** `gnatprove`
- **Check / Message:**
  - `json_parser-numbers.adb:386:33`: `medium: loop invariant might not be preserved by an arbitrary iteration` (`Mant <= 999_999_999_999_999_999`, provers timed out)
  - `json_parser-numbers.adb:410:36`: `medium: loop invariant might fail in first iteration` & `might not be preserved` (`Mant <= 999_999_999_999_999_999`, provers timed out)
  - `json_parser-numbers.adb:513:41`: `medium: float overflow check might fail` on `(F * Pow10_Unit (R)) * Pow10_Step16 (Q)` (provers timed out)
- **Counterexample (if any):** Provers reached time limit before completing the proof (7m17s total run).
- **Diagnosis:**
  1. The digit-extraction loops only asserted `Mant <= 10**18 - 1` without tying `Mant` to `Digit_Count` (`Mant < Pow10_U64 (Digit_Count)`), so the prover could not see that `Mant * 10 + 9 < 10**18` when `Digit_Count < 18`.
  2. For `E_Pos <= 303`, `Q := E_Pos / 16` is at most `18` (`Pow10_Step16 (18) = 1.0E288`), but `Pow10_Step16` was typed with range `1.0 .. 1.0E304` (including index `19`), making the worst-case product `10.0 * 1.0E15 * 1.0E304 = 1.0E320` look unbounded. Also keeping all 3 extraction loops and float scaling in a single procedure created large combined VCs.
- **Fix / Diff Summary:**
  1. Added `Pow10_U64 (0 .. 18)` and strengthened loop invariants to `Mant < Pow10_U64 (Digit_Count)` (and `if Digit_Count = 0 then Mant = 0`).
  2. Split `Parse_Float64` into small helper subprograms (`Extract_Float_Parts` and `Scale_Float64`), and separated `Pow10_Step16_Pos (0 .. 18)` (`range 1.0 .. 1.0E288`) for `E_Pos <= 303` so `10.0 * 1.0E15 * 1.0E288 = 1.0E304 < IEEE_Float_64'Last` is immediate.
- **Outcome:** Re-running gates.

### Iteration 8 — `JSON_Parser.Numbers.Scale_Float64`
- **Gate:** `build`
- **Check / Message:**
  - `json_parser-numbers.adb:485:04: (style) subprogram body has no previous spec [-gnatys]`
  - `json_parser-numbers.adb:610:80: (style) this line is too long: 81 [-gnatyM]`
- **Counterexample (if any):** N/A
- **Diagnosis:** `Scale_Float64` lacked a forward specification required by `-gnatys`, and the call on line 610 was 81 columns wide.
- **Fix / Diff Summary:** Added a forward specification for `Scale_Float64` and wrapped line 610 in `json_parser-numbers.adb`.
- **Outcome:** Re-running gates.

### Iteration 9 — `JSON_Parser.Numbers.Extract_Float_Parts`
- **Gate:** `gnatprove`
- **Check / Message:**
  - `json_parser-numbers.adb:371:25`: `medium: postcondition might fail, cannot prove Mant >= 1` (`else Mant >= 1 and then Mant < Pow10_U64 (Digit_Count)`)
- **Counterexample (if any):** Provers reached time limit before completing the proof.
- **Diagnosis:** All float overflow checks proved, leaving only `Mant >= 1` when `Digit_Count > 0` in `Extract_Float_Parts`: both digit loops stated `if Digit_Count = 0 then Mant = 0` without the converse `if Digit_Count > 0 then Mant >= 1` invariant.
- **Fix / Diff Summary:** Added `pragma Loop_Invariant (if Digit_Count > 0 then Mant >= 1);` to both the integer and fractional digit loops in `Extract_Float_Parts`, and added a `Post` contract to `Scale_Float64`.
- **Outcome:** Re-running gates.

### Iteration 10 — `JSON_Parser.Numbers.Extract_Float_Parts`
- **Gate:** `gnatprove`
- **Check / Message:** `json_parser-numbers.adb:372:28`: `medium: postcondition might fail, cannot prove Exp10 in -120_000_000 .. 120_000_000`
- **Counterexample (if any):** Provers reached time limit before completing the proof.
- **Diagnosis:** Because `Parsed_Exp` is bounded by `100_000_000` and each of `Extra_Int`, `Frac_Zeros`, and `Dec_Frac` is bounded only individually by `Max_Input_Length` (`16_777_216`) in the loop invariants, the worst-case sum `-100_000_000 - 16_777_216 - 16_777_216 = -133_554_432` exceeds `-120_000_000`.
- **Fix / Diff Summary:** Widened `Extract_Float_Parts`'s postcondition bound to `Exp10 in -150_000_000 .. 150_000_000` (which strictly contains `±(100_000_000 + 2 * Max_Input_Length)` and remains far inside `Integer_64`).
- **Outcome:** Re-running gates.

### Iteration 11 — `Test_JSON_Parser.Test_Numbers`
- **Gate:** `test` (after `build` PASS and `gnatprove` PASS with 630/630 checks)
- **Check / Message:**
  - `test_json_parser.adb:458:33`: `(style) redundant parentheses [-gnatyz]`
  - `test_json_parser.adb:534:33`: `warning: gradual underflow causes loss of precision [enabled by default]` (`-gnatwae`)
- **Counterexample (if any):** N/A
- **Diagnosis:** `abs (Expected)` had redundant parentheses under `-gnatyz`, and writing the subnormal Ada literal `5.0E-324` triggered GNAT's gradual underflow warning under `-gnatwae`.
- **Fix / Diff Summary:** Changed `abs (Expected)` to `abs Expected`, and verified `"5e-324"` via `Parse_Float64` checking `F_Val > 0.0 and then F_Val < 1.0E-307` (and `abs (F_Val - 5.0E-308 * 1.0E-16) ...` without a subnormal literal).
- **Outcome:** Re-running `test` gate.

### Milestone 3 — `JSON_Parser.Numbers` (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS
- **GNATprove (`alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (630/630 checks proved, 0 unproved)
- **Test (`alr -n test`):** PASS (`Test_Numbers` covering valid/invalid RFC 8259 number grammar, `Int64`/`UInt64` exact limits/overflows/type mismatches, and `Float64` normal, `-0.0` sign preservation, extreme finite `1.797693134862315e308`, subnormal `5e-324`, underflow `1e-400`, and overflow rejections)

---

### Iteration 12 — `JSON_Parser.Reader`
- **Gate:** `build`
- **Check / Message:**
  - `json_parser-reader.adb:125, 189, 259`: `error: reserved word "rem" cannot be used as identifier`
  - `json_parser-reader.adb:307:80`: `(style) this line is too long: 81 [-gnatyM]`
- **Counterexample (if any):** N/A
- **Diagnosis:** `Rem` is an Ada reserved word (`rem` remainder operator), and line 307 in `Parse_Value_Token`'s postcondition was 81 columns wide.
- **Fix / Diff Summary:** Renamed `Rem` to `Rem_Bytes` in `Parse_Literal_True`, `Parse_Literal_False`, and `Parse_Literal_Null`, and wrapped line 307 in `json_parser-reader.adb`.
- **Outcome:** Re-running gates.

### Iteration 13 — `JSON_Parser.Reader.Skip_Value` & `Next_Event`
- **Gate:** `gnatprove`
- **Check / Message:**
  - `json_parser-reader.adb:684:62`: `medium: overflow check might fail, cannot prove upper bound for State.Pos - Input'First` & `range check might fail, cannot prove lower bound for State.Pos - Input'First`
  - `json_parser-reader.adb:694:33`: `medium: loop invariant might fail in first iteration` (`State.Pos > State'Loop_Entry.Pos`)
  - `json_parser-reader.ads:135:24`: `medium: postcondition might fail, cannot prove State.Depth = State'Old.Depth`
- **Counterexample (if any):** Provers reached time limit before completing the proof.
- **Diagnosis:**
  1. `Next_Event`'s postcondition did not expose `Input'Length > 0` or the exact per-event `State.Depth` delta (`+1` on container start, `-1` on container end, `0` otherwise), so `Skip_Value` could not prove `State.Depth = Start_Depth` upon exiting `while State.Depth > Start_Depth` nor that `State.Pos - Input'First` is non-negative.
  2. `Skip_Value` wrote `State.Pos > State'Loop_Entry.Pos`, which is trivially false on the first iteration (`State = State'Loop_Entry`); it needed `Entry_Pos` captured before the initial `Next_Event`.
- **Fix / Diff Summary:** Strengthened `Next_Event`'s postcondition in `json_parser-reader.ads` with `Input'Length > 0` and exact `State.Depth` transitions per `Event.Kind`, and updated `Skip_Value` in `json_parser-reader.adb` to track `Entry_Pos` and use `Current_Offset (State, Input)`.
- **Outcome:** Re-running `gnatprove -u json_parser-reader.adb`.

### Iteration 14 — `JSON_Parser.Reader.Skip_Value`
- **Gate:** `gnatprove` (`-u json_parser-reader.adb`)
- **Check / Message:** `json_parser-reader.ads:150:33`: `medium: postcondition might fail, cannot prove State.Phase in State_Document_End | State_Array_Next | State_Object_Next`
- **Counterexample (if any):** Provers reached time limit before completing the proof.
- **Diagnosis:** On the early-return branch of `Skip_Value` for scalar events (`Event_Null | Event_Bool | Event_Number | Event_String`), `Next_Event`'s postcondition only stated `State.Phase not in State_Finished | State_Failed` without specifying the resulting `State.Phase` for scalar/container-end events.
- **Fix / Diff Summary:** Added the exact per-event `State.Phase` postcondition to `Next_Event` in `json_parser-reader.ads` (so scalar and container-end events guarantee `State.Phase in State_Document_End | State_Array_Next | State_Object_Next`).
- **Outcome:** Re-running full Milestone 4 gates.

### Iteration 15 — `JSON_Parser.Reader.Parse_Value_Token`
- **Gate:** `gnatprove`
- **Check / Message:** `json_parser-reader.ads:136:32`: `medium: postcondition might fail, cannot prove State.Phase = State_Object_First`
- **Counterexample (if any):** Provers reached time limit before completing the proof.
- **Diagnosis:** `Next_Event` delegates value parsing to `Parse_Value_Token`, whose postcondition stated `State.Depth = State'Old.Depth + 1` for `Event_Start_Object | Event_Start_Array` without specifying `State.Phase = State_Object_First` / `State_Array_First`.
- **Fix / Diff Summary:** Added `(if Event.Kind = Event_Start_Object then State.Phase = State_Object_First elsif Event.Kind = Event_Start_Array then State.Phase = State_Array_First)` to `Parse_Value_Token`'s postcondition in `json_parser-reader.adb`.
- **Outcome:** Re-running `gnatprove -u json_parser-reader.adb` and `alr test`.

### Iteration 16 — `Test_JSON_Parser.Test_Reader`
- **Gate:** `test` (after `json_parser-reader.adb` proved 320/320 checks)
- **Check / Message:** `test_json_parser.adb:691:47: error: "TAB" not declared in "Ascii"`
- **Counterexample (if any):** N/A
- **Diagnosis:** Standard Ada `ASCII` defines horizontal tab as `ASCII.HT`, not `ASCII.TAB`.
- **Fix / Diff Summary:** Replaced `ASCII.TAB` with `ASCII.HT` in `tests/src/test_json_parser.adb`.
- **Outcome:** Running full-crate Milestone 4 gates (`build`, full `gnatprove`, `test`).

### Milestone 4 — `JSON_Parser.Reader` (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS
- **GNATprove (`alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (950/950 checks proved, 0 unproved)
- **Test (`alr -n test`):** PASS (`Test_Reader` covering both RFC 8259 Section 13 examples, top-level primitives, strict whitespace, BOM strict vs lenient, structural/literal rejections, exact vs exceeded `Max_Depth`, and `Skip_Value` in a zero-allocation streaming struct deserialization loop)

---

### Iteration 17 — `JSON_Parser.Document` (`Append_Pool_Raw`, `Append_Pool_String`, `Append_Node`)
- **Gate:** `build`
- **Check / Message:** `GNAT BUG DETECTED: 16.1.0 in gimplify_expr, at gimplify.cc:21334 Error detected around json_parser-document.adb:126:38` (`and then Doc.Nodes = Doc'Old.Nodes`)
- **Counterexample (if any):** N/A
- **Diagnosis:** Writing `Doc.Nodes = Doc'Old.Nodes` under `-gnata` forces GNAT 16.1.0 to snapshot the entire discriminated record `Doc'Old` containing discriminant-dependent arrays, triggering a GCC gimplifier ICE (and unnecessary stack copy). `Parse` only needs `Doc.Count = Doc.Count'Old` and `Doc.Pool_Used >= Doc.Pool_Used'Old` (both already scalar attributes).
- **Fix / Diff Summary:** Removed `Doc.Nodes = Doc'Old.Nodes` from `Append_Pool_Raw` and `Append_Pool_String`, and changed `Doc'Old.Count` / `Doc'Old.Pool_Used` to scalar `Doc.Count'Old` / `Doc.Pool_Used'Old` across `json_parser-document.adb`.
- **Outcome:** Re-running `build`, `gnatprove -u json_parser-document.adb`, and `alr test`.

### Iteration 18 — `JSON_Parser.Document.Parse`
- **Gate:** `gnatprove` (`-u json_parser-document.adb`, after `build` PASS)
- **Check / Message:** `json_parser-document.adb:457:22`: `error: cannot untangle node N_IF_EXPRESSION` (`(if Pending_Has_Key then Pending_Key_Span else (First => 1, Length => 0))` inside `New_Node` record aggregate)
- **Counterexample (if any):** N/A
- **Diagnosis:** GNATprove's frontend untangling pass rejects conditional expressions nested directly inside a record aggregate component association in `Parse`.
- **Fix / Diff Summary:** Extracted `Node_Kind` and `Node_Key_Span` into local variables before constructing the `New_Node` aggregate in `json_parser-document.adb`.
- **Outcome:** Re-running `build`, `gnatprove -u json_parser-document.adb`, and `alr test`.

### Iteration 19 — `Test_JSON_Parser.Test_Document`
- **Gate:** `test` (after `json_parser-document.adb` proved 286/286 checks)
- **Check / Message:** `test_json_parser.adb:855:80: (style) this line is too long: 80 [-gnatyM]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Comment line 855 in `tests/src/test_json_parser.adb` was 80 columns wide (exceeding the 79-column `-gnatyg` limit by 1 character).
- **Fix / Diff Summary:** Shortened comment on line 855 in `tests/src/test_json_parser.adb`.
- **Outcome:** Running full-crate Milestone 5 gates (`build`, full `gnatprove`, `test`).

### Milestone 5 — `JSON_Parser.Document` & Full-Crate SPARK Gold Verification (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS
- **GNATprove (`alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (1236/1236 checks proved, 0 unproved, 0 warnings)
- **Test (`alr -n test`):** PASS (`Test_Types`, `Test_UTF8`, `Test_Strings`, `Test_Numbers`, `Test_Reader`, `Test_Document` covering both RFC 8259 Section 13 examples, self-containment after zeroing `Input`, escaped/duplicate keys, node/pool capacity errors, and out-of-order Ada record deserialization)

---

### Iteration 20 — `JSONTestSuite_Runner`
- **Gate:** `test` (building `tests/json_parser_tests.gpr` under `-gnatwae -gnatyg -gnat2022`)
- **Check / Message:**
  - `jsontestsuite_runner.adb:21:04`: `warning: use clause for type "Interfaces.Unsigned_8" has no effect [-gnatwu]`
  - `jsontestsuite_runner.adb:180:19, 180:37`: `warning: condition can only be False if invalid values present [-gnatwc]` (`Line >= 1 and then Col >= 1`)
  - `jsontestsuite_runner.adb:232:23, 237:23, 305:23, 317:23`: `warning: condition is always True [-gnatwc]` (`I_Val >= Interfaces.Integer_64'First`, `U_Val <= Interfaces.Unsigned_64'Last`)
  - `jsontestsuite_runner.adb:558:10`: `warning: possibly useless assignment to "Copy", value might not be referenced [-gnatwm]`
- **Counterexample (if any):** N/A
- **Diagnosis:**
  1. `Interfaces.Unsigned_8` operators are already visible via `use JSON_Parser.Types;`.
  2. Comparing `Positive`, `Integer_64`, and `Unsigned_64` values against their own subtype bounds (`>= 1`, `>= 'First`, `<= 'Last`) is statically True under `-gnatwc`.
  3. Zeroing `Copy := [others => 0];` without subsequently referencing `Copy` triggers `-gnatwm` dead-store warning.
- **Fix / Diff Summary:** Removed redundant `use type Interfaces.Unsigned_8;`, replaced tautological range checks with meaningful semantic invariants (`Line <= Data'Length + 1 and then Col <= Data'Length + 1`, sign/leading-zero invariants on parsed `Int64`/`UInt64` values), and asserted `(for all B of Copy => B = 0)` after zeroing `Copy` before `Exercise_DOM_Tree`.
- **Outcome:** Re-running `build` and `test` gates.

### Iteration 21 — `JSONTestSuite_Runner` (`Interfaces.Unsigned_8` visibility)
- **Gate:** `test` (building `tests/json_parser_tests.gpr`)
- **Check / Message:**
  - `jsontestsuite_runner.adb:232, 238, 320, 564`: `error: operator for type "Interfaces.Unsigned_8" is not directly visible`
- **Counterexample (if any):** N/A
- **Diagnosis:** The new `Octet` comparisons introduced in Iteration 20 (`= 16#2D#`, `/= 16#30#`, `= 0`) require `use type Interfaces.Unsigned_8;` (and `JSON_Parser.Types` only exports `use type Interfaces.Unsigned_8` internally, not to clients via `use JSON_Parser.Types`).
- **Fix / Diff Summary:** Restored `use type Interfaces.Unsigned_8;` in `jsontestsuite_runner.adb`.
- **Outcome:** Re-running `build` and `test` gates.

### Milestone 6 — JSONTestSuite Conformance & Robustness Verification (PASS)
- **Submodule:** Added `https://github.com/nst/JSONTestSuite` at `json_parser/tests/JSONTestSuite` (`1ef36fa01286573e846ac449e8683f8833c5b26a`).
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS
- **GNATprove (`alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (1236/1236 checks proved, 0 unproved, 0 warnings)
- **Test (`alr -n test`):** PASS
  - Existing unit tests (`Test_Types`, `Test_UTF8`, `Test_Strings`, `Test_Numbers`, `Test_Reader`, `Test_Document`): PASS
  - `JSONTestSuite/test_parsing/` (318 files): `95/95` `y_*` accepted, `188/188` `n_*` rejected, `35/35` `i_*` handled per safety policy (`10` `i_number_*` accepted at syntax/DOM layer with bounded typed-conversion rejections, `25` rejected: invalid UTF-8/UTF-16, surrogates, depth 500, leading BOM).
  - `JSONTestSuite/test_transform/` (22 files): `16` accepted (numbers, NFC/NFD keys, duplicate keys, escaped NUL), `6` rejected (escaped/raw lone surrogates).
  - Verified 100% status/offset agreement across `Validate_JSON`, `Initialize`+`Next_Event`, `Initialize`+`Skip_Value`, and `Document.Parse` plus all accessors across all 6 `JSON_Parser` packages.
- **Decisions Log:** Documented in `json_parser/JSONTESTSUITE_DECISIONS.md`.
