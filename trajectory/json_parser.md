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
