# Trajectory Log — `http2` (RFC 9113 SPARK Gold)

Append-only engineering and formal verification log following `AGENTS.md`.
Every non-trivial compiler, prover, or test failure -> diagnosis -> fix cycle
is recorded here before modifying code.

---

## Environment Setup
- **Containerfile:** `Containerfile` (Ubuntu 24.04 LTS, Alire 2.1.0, FSF GNAT 16.1.0, GPRbuild 26.0.1, GNATprove 16.2.0 with Alt-Ergo 2.6.5, CVC5 1.4.2, Z3 5.4.1).
- **Note:** Initial Ubuntu 22.04 build hit `GLIBC_2.38 not found` for GNATprove 16.2.0's bundled Z3 binary; upgraded base image to `ubuntu:24.04` (`GLIBC 2.39`) and registered Alire global alias `gnatprove = "exec -P1 gnatprove"`.
- **Gates Verified:**
  - `alr build -- -gnatwae -gnatyg -gnat2022`
  - `alr gnatprove -- --level=2 --mode=all --warnings=error`
  - `alr test`

---

## Hill-Climbing Iterations

### Iteration 1 — `http2/alire.toml`
- **Gate:** `build`
- **Check / Message:** `ERROR: Loading release from manifest: alire.toml: tags: Tag string is too long (must be no more than 15)`
- **Counterexample (if any):** N/A
- **Diagnosis:** Alire enforces a 15-character maximum length per tag; `"formal-verification"` is 19 characters.
- **Fix / Diff Summary:** Shortened tag `"formal-verification"` to `"verification"` in `http2/alire.toml`.
- **Outcome:** Re-running gates.

### Iteration 2 — `HTTP2.Types`
- **Gate:** `build`
- **Check / Message:**
  - `http2-types.ads:9:04: warning: use clause for type "Interfaces.Unsigned_16" has no effect [-gnatwu]`
  - `http2-types.ads:55:47: warning: array aggregate using () is an obsolescent syntax, use [] instead [-gnatwj]`
  - `http2-types.ads:61:06: warning: array aggregate using () is an obsolescent syntax, use [] instead [-gnatwj]`
- **Counterexample (if any):** N/A
- **Diagnosis:** GNAT 16 under `-gnat2022 -gnatwae` treats unused `use type` clauses and pre-Ada-2022 `(...)` array aggregates as errors.
- **Fix / Diff Summary:** Removed unused `use type Interfaces.Unsigned_16;` and `Interfaces.Unsigned_32;` in `http2-types.ads` (keeping `Interfaces.Unsigned_8` used by bitwise flag operators), and converted array aggregates to Ada 2022 `[...]` syntax in `http2-types.ads` and `tests/src/test_http2.adb`.
- **Outcome:** Re-running gates.

### Iteration 3 — `http2/alire.toml` (`alr test` action)
- **Gate:** `test`
- **Check / Message:** `ERROR: Cannot run action: Command not found [gprbuild]: Action description [Test run: gprbuild -P tests/http2_tests.gpr -p (from ${CRATE_ROOT}/.)]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Alire `[[actions]]` commands execute without injecting the Alire-managed toolchain (`gprbuild`, `gnat`) into `PATH` unless wrapped with `alr exec --`. (Gate 1 build and Gate 2 `gnatprove` already passed with 31/31 checks proved.)
- **Fix / Diff Summary:** Changed the test build action in `http2/alire.toml` to `["alr", "-n", "exec", "--", "gprbuild", "-P", "tests/http2_tests.gpr", "-p"]`.
- **Outcome:** Re-running gates.

### Iteration 4 — `Test_HTTP2` (`tests/src/test_http2.adb`)
- **Gate:** `test`
- **Check / Message:**
  - `test_http2.adb:7:04: (style) subprogram body has no previous spec [-gnatys]`
  - `test_http2.adb:43:51: error: operator for type "Interfaces.Unsigned_8" is not directly visible`
- **Counterexample (if any):** N/A
- **Diagnosis:** `-gnatyg` enforces `-gnatys` (separate specs for nested subprograms), and comparing `Frame_Flags` (`Interfaces.Unsigned_8`) requires `use type Interfaces.Unsigned_8;`.
- **Fix / Diff Summary:** Added `with Interfaces; use type Interfaces.Unsigned_8;` and forward specs for `Assert` and `Test_Types` in `tests/src/test_http2.adb`.
- **Outcome:** Re-running gates.

### Milestone 1 — Dev Environment & `HTTP2.Types` (PASS)
- **Build (`alr build -- -gnatwae -gnatyg -gnat2022`):** PASS
- **GNATprove (`alr gnatprove -- --level=2 --mode=all --warnings=error`):** PASS (31/31 checks proved, 0 unproved)
- **Test (`alr test`):** PASS (`Test_Types`: stream parity/ownership, 24-octet client connection preface, flag masks, status constructors)

---

### Iteration 5 — `HTTP2.Frames`
- **Gate:** `build`
- **Check / Message:**
  - `http2-frames.ads:100:37: error: this expression must be parenthesized`
  - `http2-frames.ads:106:36: error: this expression must be parenthesized`
  - `http2-frames.ads:302:80: (style) this line is too long: 80 [-gnatyM]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Mixing `and then` and `or else` at the same level inside `Contract_Cases` requires explicit parentheses in Ada, and line 302 was 80 characters (limit is 79 under `-gnatyg`).
- **Fix / Diff Summary:** Parenthesized the `and then`/`or else` clauses in `Validate_Frame_Header` and wrapped line 302 in `http2-frames.ads`.
- **Outcome:** Re-running gates.

### Iteration 6 — `HTTP2.Frames`
- **Gate:** `build`
- **Check / Message:**
  - `http2-frames.ads:100:38: error: this expression must be parenthesized`
  - `http2-frames.ads:106:37: error: this expression must be parenthesized`
  - `http2-frames.ads:302:80: (style) this line is too long: 80 [-gnatyM]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Ada requires explicit parentheses around membership tests (`in ... | ...` / `not in ... | ...`) when combined with `or else` / `and then`, and the comment on line 302 was 80 columns wide.
- **Fix / Diff Summary:** Parenthesized the `in`/`not in` expressions in `Validate_Frame_Header` and shortened the line 302 comment.
- **Outcome:** Re-running gates.

### Iteration 7 — `HTTP2.Types` & `HTTP2.Frames`
- **Gate:** `gnatprove`
- **Check / Message:**
  - 19 `medium: discriminant check might fail` on `Status : out Protocol_Status` across `Decode_Data_Payload`, `Decode_Headers_Payload`, `Decode_Push_Promise_Payload`, `Decode_GoAway_Payload`, `Decode_Window_Update` (lines 245, 251, 258, 261, 308, 313, 321, 333, 338, 396, 401, 408, 416, 423, 471, 481, 506, 508, 512 in `http2-frames.adb`).
  - 1 `medium: postcondition might fail` on `Encode_UInt31` (`http2-frames.adb:23`).
  - 1 `medium: postcondition might fail` on `Encode_Header` (`http2-frames.ads:87`).
- **Counterexample (if any):** Provers reached 5s timeout.
- **Diagnosis:**
  1. `Protocol_Status` was defined as a mutable variant record with a default discriminant (`Scope : Error_Scope := No_Error`), so Ada permits constrained actuals for `out` parameters unless `not Status'Constrained` is proved or `Protocol_Status` has no discriminant.
  2. In `Encode_UInt31`, relating `Octet ((Value / 16_777_216) mod 128) and 16#7F#` to `Value / 16_777_216` needed an intermediate assertion separating modular bitmasking from integer arithmetic; in `Encode_Header`, `Length` bytes written before calling `Encode_UInt31` needed an assertion before the call (or after via the frame condition) to avoid re-proving 24-bit division/mod alongside 31-bit stream round-trip.
- **Fix / Diff Summary:**
  1. Converted `Protocol_Status` in `http2-types.ads` to a flat non-discriminated record preserving identical fields (`Scope`, `Stream_Err_ID`, `Stream_Err_Code`, `Conn_Err_Code`) and constructors (`Status_OK`, `Make_Stream_Error`, `Make_Connection_Error`, `Is_OK`).
  2. Added intermediate assertions in `Encode_UInt31` and `Encode_Header` in `http2-frames.adb`.
- **Outcome:** Re-running gates (434/455 checks proved prior to edit, 21 remaining).

### Iteration 8 — `HTTP2.Frames` (`Encode_UInt31`, `Encode_Header`)
- **Gate:** `gnatprove`
- **Check / Message:**
  - `http2-frames.adb:91:10: medium: assertion might fail` (provers reached 5s timeout on `UInt31 (Output (Base) and 16#7F#) * 16_777_216 + ... = Value`)
  - `http2-frames.adb:153:10: medium: assertion might fail` (provers reached 5s timeout on `UInt24 (Output (Base)) * 65_536 + ... = Header.Length`)
- **Counterexample (if any):** Provers reached 5s timeout.
- **Diagnosis:** Flattening `Protocol_Status` eliminated all 19 discriminant checks, leaving 447/449 checks proved. The remaining 2 checks both stall because non-linear division/modulo with large constants (`16_777_216`, `65_536`) in a single multi-byte sum exceeds the 5s SMT solver timeout, whereas sequential `/ 256` and `mod 256` steps (or pure `UInt32` bitvector shifts) decompose the proof into trivial single-step identities.
- **Fix / Diff Summary:** Pausing to consult plan mode before applying a third proof strategy (sequential base-256 decomposition or `UInt32` bit-shift helpers).
- **Outcome:** 447/449 checks proved, 2 remaining.

### Milestone 2 — `HTTP2.Frames` (PASS)
- **Fix Applied:** Sequential base-256 integer decomposition (`R3 := Value / 256`, `D3 := Value mod 256`, etc.) with intermediate assertions in `Encode_UInt31` and `Encode_Header`.
- **Build (`alr build -- -gnatwae -gnatyg -gnat2022`):** PASS
- **GNATprove (`alr gnatprove -- --level=2 --mode=all --warnings=error`):** PASS (483/483 checks proved, 0 unproved)
- **Test (`alr test`):** PASS (`Test_Types`, `Test_Frames` covering header round-trips, reserved bit, unused flag sanitization, `Validate_Frame_Header` error scoping for all 10 frame types + unknown extension type, padding, PRIORITY, RST_STREAM, SETTINGS, PUSH_PROMISE, PING, GOAWAY, WINDOW_UPDATE)

---

### Iteration 9 — `HTTP2.Settings`
- **Gate:** `build`
- **Check / Message:**
  - `http2-settings.ads:44..87` & `http2-settings.adb:98`: `error: operator for type "Interfaces.Unsigned_16" is not directly visible`
  - `http2-settings.ads:50:80: (style) this line is too long: 80 [-gnatyM]`
- **Counterexample (if any):** N/A
- **Diagnosis:** `Setting_ID` (`Interfaces.Unsigned_16`) equality requires `use type Interfaces.Unsigned_16;`, and line 50 reached 80 characters.
- **Fix / Diff Summary:** Added `use type Interfaces.Unsigned_16;` and wrapped line 50 in `http2-settings.ads`.
- **Outcome:** Re-running gates.

### Milestone 3 — `HTTP2.Settings` (PASS)
- **Build (`alr build -- -gnatwae -gnatyg -gnat2022`):** PASS
- **GNATprove (`alr gnatprove -- --level=2 --mode=all --warnings=error`):** PASS (566/566 checks proved, 0 unproved)
- **Test (`alr test`):** PASS (`Test_Types`, `Test_Frames`, `Test_Settings` covering all 6 setting rules, server `ENABLE_PUSH=1` rejection, unknown settings ignored, ordered application & min table size tracking, FIFO ACK queue & unexpected ACK rejection)

---

### Iteration 10 — `HTTP2.Flow_Control`
- **Gate:** `build`
- **Check / Message:**
  - `http2-flow_control.ads:114:11: error: this expression must be parenthesized`
  - `http2-flow_control.ads:124:11: error: this expression must be parenthesized`
- **Counterexample (if any):** N/A
- **Diagnosis:** In Ada, `A in Lo .. Hi` / `A not in Lo .. Hi` as a `Contract_Cases` condition must be parenthesized when `A` itself is a parenthesized arithmetic expression (`(X + Y) in Lo .. Hi` -> `((X + Y) in Lo .. Hi)`).
- **Fix / Diff Summary:** Wrapped both membership conditions in outer parentheses in `Adjust_Stream_Window_On_Settings` in `http2-flow_control.ads`.
- **Outcome:** Re-running gates.

### Milestone 4 — `HTTP2.Flow_Control` (PASS)
- **Build (`alr build -- -gnatwae -gnatyg -gnat2022`):** PASS
- **GNATprove (`alr gnatprove -- --level=2 --mode=all --warnings=error`):** PASS (616/616 checks proved, 0 unproved)
- **Test (`alr test`):** PASS (`Test_Types`, `Test_Frames`, `Test_Settings`, `Test_Flow_Control` covering window consumption, zero-length DATA bypass, Sec 6.9.2 negative window `-45056` and recovery, overflow connection vs stream `FLOW_CONTROL_ERROR`)

---

### Iteration 11 — `HTTP2.Streams`
- **Gate:** `build`
- **Check / Message:**
  - `http2-streams.ads:132:40: error: ghost entity cannot appear in this context`
  - `http2-streams.ads:133:39: error: ghost entity cannot appear in this context`
- **Counterexample (if any):** N/A
- **Diagnosis:** `Table_Valid` called ghost function `Count_Active_For`, so `Table_Valid` itself must carry `with Ghost` (it is only used inside specification contracts).
- **Fix / Diff Summary:** Added `with Ghost` to `Table_Valid` in `http2-streams.ads`.
- **Outcome:** Re-running gates.

### Iteration 12 — `HTTP2.Streams`
- **Gate:** `gnatprove`
- **Check / Message:**
  - `http2-streams.adb:54`, `103`, `105`: `postcondition might fail` / `loop invariant might fail` on `Count_Active_For` and `Count_Active_Up_To` (provers timed out).
  - `http2-streams.adb:436`: `loop invariant might not be preserved, cannot prove T.Entries (J).State /= Closed`.
  - `http2-streams.adb:470`: `warning: "Dup_Idx" is set by "Find_Slot" but not used after the call` (treated as error by `--warnings=error`).
  - `http2-streams.adb:500, 502, 533, 535, 539, 541`: `range check might fail` on `Active_Local_Count +/- 1` and `Active_Peer_Count +/- 1`.
  - `http2-streams.adb:573`: `precondition might fail` in `Adjust_All_Send_Windows` calling `Lemma_Single_Slot_Count_Delta`.
  - `http2-streams.ads:145, 179, 204`: `postcondition might fail` on `Table_Valid`.
- **Counterexample (if any):** Provers reached 5s timeout.
- **Diagnosis:**
  1. `Count_Active_Up_To` was an opaque loop function without an inductive step postcondition, preventing SMT provers from relating `Count_Active_Up_To (T, L, I)` to `I - 1` or proving bounds `0 .. 127` / `1 .. 128` when flipping a single slot.
  2. The first free-slot search loop checked `not In_Use` while its loop invariant mistakenly asserted `State /= Closed`.
  3. `Dup_Idx` was unused after calling `Find_Slot`.
  4. `Adjust_All_Send_Windows` modified `Send_Window` across multiple slots, violating `Lemma_Single_Slot_Count_Delta`'s single-slot equality precondition.
- **Fix / Diff Summary:**
  1. Converted `Count_Active_Up_To` to a recursive ghost expression function (`Subprogram_Variant => (Decreases => Limit)`) and added `Lemma_Active_Count_Bounds` (proving `<= 127` when an inactive slot exists, `>= 1` when an active slot exists) plus `Lemma_Same_Shape_Same_Count` for `Adjust_All_Send_Windows`.
  2. Fixed loop 1 invariant to `T.Entries (J).In_Use`.
  3. Added `Has_Stream_ID` helper so no unused `out` index exists in `Open_New_Stream`.
- **Outcome:** Re-running gates.

### Iteration 13 — `HTTP2.Streams` & `Test_Streams`
- **Gate:** `gnatprove` & `test`
- **Check / Message:**
  - `http2-streams.ads:141`: `medium: range check might fail, cannot prove upper bound for Count_Active_Up_To (T, Is_Local, Limit - 1) + Is_Slot_Active_For (T, Limit, Is_Local)`
  - `http2-streams.ads:203`: `medium: postcondition might fail, cannot prove T.Active_Local_Count = Count_Active_For (T, True)` in `Open_New_Stream`
  - `test_http2.adb:435:80`: `(style) this line is too long: 81 [-gnatyM]`
- **Counterexample (if any):** `gnatprove` reached 5s timeout on the two checks (708/710 checks proved).
- **Diagnosis:**
  1. `Count_Active_Up_To` lacked `Post => Count_Active_Up_To'Result <= Limit`, so its recursive call could not prove `<= 127` before `+ 1`.
  2. `Open_New_Stream` modified `T.Last_Local_Stream_ID` / `T.Last_Peer_Stream_ID` before returning early on `Max_Concurrent`, `not Free_Found`, or `Dup_Found` without calling `Lemma_Same_Shape_Same_Count (T_Before, T, True)` / `False` on those early-return paths.
  3. Line 435 of `test_http2.adb` was 81 characters.
- **Fix / Diff Summary:** Handing back to plan mode (second `gnatprove` failure on `HTTP2.Streams`) to confirm adding `Post => Count_Active_Up_To'Result <= Limit`, calling `Lemma_Same_Shape_Same_Count` before early returns in `Open_New_Stream`, and wrapping line 435 of `test_http2.adb`.
- **Outcome:** 708/710 checks proved, 2 remaining.

### Milestone 5 — `HTTP2.Streams` (PASS)
- **Fix Applied:** Added `Post => Count_Active_Up_To'Result <= Limit` and called `Lemma_Same_Shape_Same_Count` before early returns in `Open_New_Stream`.
- **Build (`alr build -- -gnatwae -gnatyg -gnat2022`):** PASS
- **GNATprove (`alr gnatprove -- --level=2 --mode=all --warnings=error`):** PASS (717/717 checks proved, 0 unproved)
- **Test (`alr test`):** PASS (`Test_Types`, `Test_Frames`, `Test_Settings`, `Test_Flow_Control`, `Test_Streams` covering Figure 2 state transitions, implicit idle closes, concurrency limit enforcement, reserved stream exclusion, and active send-window adjustments)

---

### Iteration 14 — `HTTP2.HPACK_Huffman` & `HTTP2.HPACK`
- **Gate:** `build`
- **Check / Message:**
  - `http2-hpack.adb:218..278`: `error: non-preelaborable call not allowed in preelaborated unit`
  - `http2-hpack_huffman.ads` (generated table lines): `(style) space not allowed [-gnatyt]`
- **Counterexample (if any):** N/A
- **Diagnosis:**
  1. `HTTP2.HPACK` is `Pure`, which forbids elaboration-time function calls (`Make_SP`) in `Static_Table` constant aggregates.
  2. The generated `Decode_Trie` lines in `http2-hpack_huffman.ads` padded integers and `True ` with leading/trailing spaces inside `(...)`, violating `-gnatyt`.
- **Fix / Diff Summary:**
  1. Regenerated `http2-hpack_huffman.ads` without padding spaces inside `(...)` or after `=>` (`{idx} => ({c0}, {c1}, {leaf}, {sym})`).
  2. Replaced `Static_Table` constant array in `http2-hpack.adb` with a `case Index is` dispatch calling `Make_Field_From_String` inside `Get_Static_Entry`, preserving `Pure` purity.
- **Outcome:** Re-running gates.

### Iteration 15 — `HTTP2.HPACK`
- **Gate:** `build`
- **Check / Message:**
  - `http2-hpack.ads:46:27: error: non-static constant in preelaborated unit`
  - `http2-hpack.adb:420:24: error: attribute "OLD" can only appear in postcondition`
  - `http2-hpack.adb:498:80: (style) this line is too long: 80 [-gnatyM]`
- **Counterexample (if any):** N/A
- **Diagnosis:**
  1. `Empty_Field_List` in a `Pure` spec cannot reference non-static record constant `Empty_Field`.
  2. `'Old` cannot be used inside a subprogram body; a local constant `Was_Pending` is needed.
  3. Line 498 of `http2-hpack.adb` was 80 characters.
- **Fix / Diff Summary:**
  1. Inlined the aggregate inside `Empty_Field_List` in `http2-hpack.ads`.
  2. Captured `Was_Pending : constant Boolean := Ctx.Pending_Size_Update_Req;` in `Notify_Settings_Table_Size_Change` and wrapped line 498 in `http2-hpack.adb`.
- **Outcome:** Re-running gates.

### Iteration 16 — `HTTP2.HPACK`
- **Gate:** `gnatprove`
- **Check / Message:**
  - `http2-hpack.adb:84, 91`: `range check might fail` on `Octet (Value)` and `Octet (Max_Prefix)` in `Encode_Integer`.
  - `http2-hpack.adb:155`: `loop invariant might not be preserved` on `Shift_Bits <= 28` in `Decode_Integer`.
  - `http2-hpack.ads:92`: `postcondition might fail, cannot prove Pos > Pos'Old` in `Decode_Integer`.
  - `http2-hpack.adb:481`: `precondition might fail, cannot prove Input'Length <= Natural (Max_Max_Frame_Size)` in `Decode_String`.
  - `http2-hpack.adb:533`: `loop variant might fail` in `Decode_Field_Block`.
  - `http2-hpack.adb:603`: `warning: unused assignment` (`Item := Empty_Field`).
  - `http2-hpack.adb:726`: `warning: initialization of "Huff_Buf" has no effect`.
  - `http2-hpack.ads:142, 148, 168`: `postcondition might fail` on `Resize_Dynamic_Table`, `Insert_Dynamic`, `Notify_Settings_Table_Size_Change`.
- **Counterexample (if any):** Provers reached 5s timeout (1105/1114 checks proved).
- **Diagnosis:**
  1. `2**Prefix - 1` uses symbolic exponentiation, obscuring concrete bounds `1 .. 255` in `Encode_Integer` and `Decode_Integer`.
  2. `Decode_Integer` loop needed `Cur_Pos > Pos` in its `Loop_Invariant` and `Shift_Bits <= 28` placement before the exit/increment guard.
  3. `Decode_String` lacked `Input'Length <= Natural (Max_Max_Frame_Size)` in `Pre` and `Pos > Pos'Old` in `Post`.
  4. `Resize_Dynamic_Table` and `Insert_Dynamic` `while` loops lacked `Loop_Invariant (Ctx.Max_Size = ...)` and `Loop_Invariant (Ctx.Protocol_Max_Size = ...)`.
  5. Redundant initializations on `Item` and `Huff_Buf` triggered `--warnings=error`.
- **Fix / Diff Summary:**
  1. Replaced `2**Prefix - 1` with explicit `Prefix_Mask (Prefix)` `case` expression returning concrete `1 .. 255`.
  2. Added `Loop_Invariant (Cur_Pos > Pos)` and `Shift_Bits <= 28` in `Decode_Integer`.
  3. Added `Input'Length <= Natural (Max_Max_Frame_Size)` and `Pos > Pos'Old` to `Decode_String`.
  4. Added `Ctx.Max_Size` and `Ctx.Protocol_Max_Size` loop invariants in `Resize_Dynamic_Table` and `Insert_Dynamic`.
  5. Removed redundant `Item := Empty_Field` and `Huff_Buf` initialization.
- **Outcome:** Re-running gates (1105/1114 checks proved prior to edit, 9 remaining).

### Iteration 17 — `HTTP2.HPACK` & `Test_HPACK`
- **Gate:** `gnatprove` & `test`
- **Check / Message:**
  - `http2-hpack.adb:165:33`: `medium: loop invariant might not be preserved by an arbitrary iteration` (`Shift_Bits <= 28` in `Decode_Integer`).
  - `http2-hpack.ads:168:28`: `medium: postcondition might fail, cannot prove Ctx.Protocol_Max_Size = New_Protocol_Max` in `Notify_Settings_Table_Size_Change`.
  - `test_http2.adb:560:12`: `warning: expected 20 elements; found 17 elements` (`C41` declared `0 .. 19` instead of `0 .. 16`).
- **Counterexample (if any):** Provers reached 5s timeout (2 checks remaining).
- **Diagnosis:**
  1. In `Decode_Integer`, `Shift_Bits <= 28` does not constrain `Shift_Bits` to multiples of 7 (`0 | 7 | 14 | 21 | 28`), so an arbitrary value like `22 < 28` allows `22 + 7 = 29 > 28`; adding `Shift_Bits mod 7 = 0` (or `Shift_Bits in 0 | 7 | 14 | 21 | 28`) makes `Shift_Bits < 28` imply `Shift_Bits <= 21`.
  2. `Resize_Dynamic_Table`'s postcondition omitted `Ctx.Protocol_Max_Size = Ctx'Old.Protocol_Max_Size`, so `Notify_Settings_Table_Size_Change` could not prove `Ctx.Protocol_Max_Size = New_Protocol_Max` after calling it.
  3. `C41` in `Test_HPACK` had 17 octets, so its range must be `0 .. 16`.
- **Fix / Diff Summary:** Handing back to plan mode (second `gnatprove` failure on `HTTP2.HPACK`) to approve these three 1-line fixes.
- **Outcome:** 2 `gnatprove` checks remaining (all other `HTTP2.HPACK` and `HTTP2.HPACK_Huffman` subprograms proved).

### Milestone 6 — `HTTP2.HPACK_Huffman` & `HTTP2.HPACK` (PASS)
- **Fix Applied:** Replaced `Shift_Bits <= 28` with `Shift_Bits in 0 | 7 | 14 | 21 | 28` in `Decode_Integer`, added `Ctx.Protocol_Max_Size = Ctx'Old.Protocol_Max_Size` to `Resize_Dynamic_Table`'s postcondition, and fixed `C41` slice length in `Test_HPACK`.
- **Build (`alr build -- -gnatwae -gnatyg -gnat2022`):** PASS
- **GNATprove (`alr gnatprove -- --level=2 --mode=all --warnings=error`):** PASS (1124/1124 checks proved, 0 unproved)
- **Test (`alr test`):** PASS (`Test_Types`, `Test_Frames`, `Test_Settings`, `Test_Flow_Control`, `Test_Streams`, `Test_HPACK` covering RFC 7541 Appendix C.1/C.4 vectors, invalid Huffman padding/EOS, dynamic table insertion/round-trip, and RFC 9113 Sec 4.3.1 Dynamic Table Size Update enforcement)

---

### Iteration 18 — `HTTP2.Fields`
- **Gate:** `build`
- **Check / Message:**
  - `http2-fields.adb:154:04: (style) subprogram body has no previous spec [-gnatys]`
  - `http2-fields.adb:164:04: (style) subprogram body has no previous spec [-gnatys]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Private body helper subprograms `Contains_At_Sign` and `Parse_Status_Code` lacked forward declarations required by `-gnatys`.
- **Fix / Diff Summary:** Added forward specs for `Contains_At_Sign` and `Parse_Status_Code` in `http2-fields.adb`.
- **Outcome:** Re-running gates.

### Iteration 19 — `HTTP2.Fields`
- **Gate:** `gnatprove`
- **Check / Message:**
  - `http2-fields.adb:366:32`: `error: renamed index cannot depend on variable input "Path_Idx" [E0007]`
  - `http2-fields.adb:367:23`: `error: renamed slice cannot depend on variable input "Path_Idx" [E0007]`
- **Counterexample (if any):** N/A (SPARK legality rule E0007)
- **Diagnosis:** In SPARK, `renames` cannot reference a non-constant index/bound (`Path_Idx` and `Value_Len`).
- **Fix / Diff Summary:** Changed `Path_Val : Octet_Array renames ...` to `Path_Val : constant Octet_Array := ...` in `Validate_Request_Headers` (`http2-fields.adb`).
- **Outcome:** Re-running gates.

### Iteration 20 — `HTTP2.Fields` (`Validate_Request_Headers`, `Validate_Response_Headers`)
- **Gate:** `gnatprove`
- **Check / Message:**
  - `http2-fields.adb:253:22`: `medium: array index check might fail` on `Name (1)` in `Validate_Request_Headers`
  - `http2-fields.adb:446:22`: `medium: array index check might fail` on `Name (1)` in `Validate_Response_Headers`
- **Counterexample (if any):** Provers reached 5s timeout (1298/1300 checks proved).
- **Diagnosis:** `Is_Valid_Field_Name` lacked a postcondition stating that a valid field name has `Name'Length >= 1`, so callers could not deduce `1 in Name'Range` after `Is_Valid_Field_Name (Name, ...)` returned `True`.
- **Fix / Diff Summary:** Added `with Post => (if Is_Valid_Field_Name'Result then Name'Length >= 1);` to `Is_Valid_Field_Name` in `http2-fields.ads`.
- **Outcome:** Re-running gates (1298/1300 checks proved prior to edit, 2 remaining).

### Milestone 7 — `HTTP2.Fields` (PASS)
- **Fix Applied:** Added `Post => (if Is_Valid_Field_Name'Result then Name'Length >= 1)` in `http2-fields.ads`.
- **Build (`alr build -- -gnatwae -gnatyg -gnat2022`):** PASS
- **GNATprove (`alr gnatprove -- --level=2 --mode=all --warnings=error`):** PASS (1301/1301 checks proved, 0 unproved)
- **Test (`alr test`):** PASS (`Test_Types`, `Test_Frames`, `Test_Settings`, `Test_Flow_Control`, `Test_Streams`, `Test_HPACK`, `Test_Fields` covering Sec 8.2.1 name/value validation, Sec 8.2.2 forbidden connection-specific headers & `te: trailers`, Sec 8.3 pseudo-header ordering/uniqueness, Sec 8.5 CONNECT, Sec 8.6 101 rejection, Sec 8.1 trailers/1xx END_STREAM, Sec 8.2.3 Cookie recombination)

---

### Iteration 21 — `HTTP2.TLS` & `HTTP2.Connection`
- **Gate:** `build`
- **Check / Message:**
  - `http2-tls.ads:10:04`: `warning: use clause for type "Interfaces.Unsigned_16" has no effect [-gnatwu]`
  - `http2-tls.adb:81:80`: `(style) this line is too long: 80 [-gnatyM]`
  - `http2-connection.ads:110:80`: `(style) this line is too long: 80 [-gnatyM]`
  - `http2-connection.adb:125:80`: `(style) this line is too long: 84 [-gnatyM]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Unused `use type Interfaces.Unsigned_16;` in `http2-tls.ads` and three lines >= 80 characters.
- **Fix / Diff Summary:** Removed unused `with Interfaces; use type Interfaces.Unsigned_16;` in `http2-tls.ads` and wrapped the three lines to <= 79 characters.
- **Outcome:** Re-running gates.

### Iteration 22 — `HTTP2.Streams` & `HTTP2.Connection`
- **Gate:** `gnatprove`
- **Check / Message:**
  - 51 `medium: precondition/postcondition might fail` across `HTTP2.Connection` (`Conn.Streams.Role = Conn.Role`, `Table_Valid (Conn.Streams)`, `T.Entries (Slot).In_Use`, `Conn.Role = Role`).
  - 12 `warning: "..." is set by ... but not used after the call` in `http2-connection.adb` (`Initialize`, `Handle_Data_Frame`, `Complete_Field_Block`, `Handle_Headers_Frame`, `Handle_Push_Promise_Frame`, `Queue_Push_Promise`), treated as errors by `--warnings=error`.
- **Counterexample (if any):** Provers reached 5s timeout (1641/1692 checks proved).
- **Diagnosis:**
  1. `HTTP2.Streams.Open_New_Stream`, `Set_Stream_State`, and `Adjust_All_Send_Windows` omitted `T.Role = T'Old.Role` in their postconditions, causing callers in `HTTP2.Connection` to lose `Conn.Streams.Role = Conn.Role`.
  2. `Append_Outbound_Bytes`, `Append_Outbound_Frame`, `Append_Field_Fragment`, and `Emit_Header_Block_Frames` accepted the full `Conn : in out Connection` record instead of only the `Out_Buf`/`Out_Len` or `Field_Block_Buf`/`Field_Block_Len` fields they mutate, erasing frame knowledge of `Conn.Role`, `Conn.Streams`, and `Slot` in callers (`Initialize`, `Emit_Stream_Error`, `Queue_Data`, etc.).
  3. Several `out` parameters (`OK` in `Initialize`, `Next_State`/`Next_Target`, `Req_Info`, `Slot`, `Pad`, `Has_Prio`, `Prio`) were either unused or could be directly wired (`Next_Target`, `Next_State`, `Req_Info.Is_Head`, `OK` assertions).
- **Fix / Diff Summary:**
  1. Added `and then T.Role = T'Old.Role` to `Open_New_Stream`, `Set_Stream_State`, and `Adjust_All_Send_Windows` in `http2-streams.ads`.
  2. Narrowed `Append_Outbound_Bytes`, `Append_Outbound_Frame`, `Append_Field_Fragment`, and `Emit_Header_Block_Frames` parameters in `http2-connection.adb` to only the buffers/lengths they mutate, added exact `OK` postconditions, and added `Conn.Role = Conn'Old.Role` to `Emit_Connection_Error` and `Emit_Stream_Error`.
  3. Wired `Next_State` / `Next_Target` / `Slot` / `Req_Info.Is_Head` / `pragma Assert (OK)` and marked unused decoded fields (`Pad`, `Has_Prio`, `Prio`) with `pragma Unreferenced`.
- **Outcome:** Re-running gates (1641/1692 checks proved prior to edit, 51 remaining).

### Iteration 23 — `HTTP2.Connection`
- **Gate:** `build`
- **Check / Message:**
  - `http2-connection.adb:596, 1060, 1120`: `warning: aspect Unreferenced specified for "Pad" / "Has_Prio" / "Prio"` (under `-gnatwae`).
- **Counterexample (if any):** N/A
- **Diagnosis:** GNAT `-gnatwae` warns when `pragma Unreferenced` is applied to `out` parameters that are assigned by a callee (`Decode_Data_Payload`, `Decode_Headers_Payload`, `Decode_Push_Promise_Payload`).
- **Fix / Diff Summary:** Removed `pragma Unreferenced` and exposed `Pad_Length`, `Has_Priority`, and `Priority` on `Inbound_Event` in `http2-connection.ads` and `http2-connection.adb`.
- **Outcome:** Re-running gates.

### Iteration 24 — `HTTP2.Connection` & `Test_HTTP2`
- **Gate:** `gnatprove` & `test`
- **Check / Message:**
  - 28 `medium: precondition/postcondition might fail` in `HTTP2.Connection` (all warnings resolved; 1694/1722 checks proved):
    - `Table_Valid (Conn.Streams)` after direct mutations to `Conn.Streams.Entries (Slot).Send_Window` / `Recv_Window` / `Recv_Phase` / `Send_Phase` / `Received_Data_Bytes` / `Expected_Content_Len` / `Expects_No_Body` / `Is_Connect_Tunnel`.
    - `Payload'Length = Ping_Payload_Size`, `Payload'Length = Window_Update_Payload_Size`, and `Header.Stream /= Connection_Stream_ID` in `Process_Frame` after `Validate_Frame_Header`.
    - `Initial_State in Open | Half_Closed_Local | Half_Closed_Remote | Reserved_Local | Reserved_Remote` after `Transition_On_Send` in `Queue_Request_Headers`.
  - `test_http2.adb:736`: `error: "ALPN_H2" is not visible (multiple use clauses cause hiding between http2-tls.ads:21 and http2-types.ads:53)`
  - `test_http2.adb:847:80`: `(style) this line is too long: 80 [-gnatyM]`
- **Counterexample (if any):** Provers reached 5s timeout (1694/1722 checks proved, 28 remaining).
- **Diagnosis:**
  1. Mutating fields of `Conn.Streams.Entries (Slot)` directly in `HTTP2.Connection` invalidates the prover's knowledge of `Table_Valid (Conn.Streams)` because `Count_Active_For` inspects all 128 array slots. Encapsulating slot metadata/window mutations inside `HTTP2.Streams` procedures (which run `Lemma_Same_Shape_Same_Count`) preserves `Table_Valid` automatically.
  2. `Validate_Frame_Header` lacked a `Post` tying `Is_OK` to per-type length and stream-ID guarantees (`Ping_Payload_Size`, `Window_Update_Payload_Size`, non-zero stream for `CONTINUATION`).
  3. `Transition_On_Send` and `Transition_On_Recv` lacked a `Post` guaranteeing `Next in Open | Half_Closed_Local | Half_Closed_Remote` when opening from `Idle` via `HEADERS`.
  4. `ALPN_H2` existed in both `HTTP2.Types` and `HTTP2.TLS`.
- **Fix / Diff Summary:** Handing back to plan mode (second `gnatprove` attempt on Milestone 8) to approve encapsulating `Stream_Table` slot mutators in `HTTP2.Streams`, adding `Validate_Frame_Header` / `Transition_On_*` postconditions, and fixing `test_http2.adb`.
- **Outcome:** 1694/1722 checks proved, 28 remaining.

### Iteration 25 — `HTTP2.Connection.Queue_Request_Headers`
- **Gate:** `gnatprove`
- **Check / Message:**
  - `http2-connection.adb:1429:07`: `medium: precondition might fail, cannot prove Initial_State in Open | Half_Closed_Local | Half_Closed_Remote | Reserved_Local | Reserved_Remote` when calling `Open_New_Stream` in `Queue_Request_Headers`.
- **Counterexample (if any):** Provers reached 5s timeout (1773/1774 checks proved, 1 remaining).
- **Diagnosis:** `Queue_Request_Headers` called `Transition_On_Send (Cur_State, ...)` and then `Open_New_Stream` without guarding `Cur_State = Idle`, so `Transition_On_Send`'s `Current = Idle` postcondition did not apply when `Cur_State` was not `Idle`.
- **Fix / Diff Summary:** Added `if Cur_State /= Idle then Status := Make_Connection_Error (Err_Protocol_Error); return; end if;` before `Transition_On_Send` in `Queue_Request_Headers` (`http2-connection.adb`).
- **Outcome:** Re-running gates (1773/1774 checks proved prior to edit, 1 remaining).

### Milestone 8 — `HTTP2.TLS` & `HTTP2.Connection` (PASS)
- **Fix Applied:**
  1. Added full `Is_OK` postconditions to `Validate_Frame_Header` (`http2-frames.ads`).
  2. Added `Current = Idle` opening-state postconditions to `Transition_On_Recv`/`Transition_On_Send` and encapsulated `Stream_Table` slot mutators with `Lemma_Same_Shape_Same_Count` in `HTTP2.Streams`.
  3. Added `Cur_State = Idle` guard to `Queue_Request_Headers` and `Natural (Header.Length) = Payload'Length` precondition to `Handle_Continuation_Frame` (`http2-connection.adb`).
  4. Qualified `HTTP2.TLS.ALPN_H2` in `tests/src/test_http2.adb`.
- **Build (`alr build -- -gnatwae -gnatyg -gnat2022`):** PASS
- **GNATprove (`alr gnatprove -- --level=2 --mode=all --warnings=error`):** PASS (1774/1774 checks proved, 0 unproved, 0 warnings, 0 `pragma Assume`)
- **Test (`alr test`):** PASS (`Test_Types`, `Test_Frames`, `Test_Settings`, `Test_Flow_Control`, `Test_Streams`, `Test_HPACK`, `Test_Fields`, `Test_TLS`, `Test_Connection_End_To_End` covering full Client/Server loopback, handshake, 100 Continue + 200 OK + Content-Length DATA, PING/ACK, Server Push, unknown extension frames, and mid-CONTINUATION attack rejection)

---

### Milestone 9 — `HTTP2.Connection.Initialize_With_Settings` & `Conn.Role` Preservation
- **Change:** Added `Initialize_With_Settings` (sharing `Init_Base` with `Initialize`) so servers can advertise initial settings (e.g., `SETTINGS_MAX_CONCURRENT_STREAMS`) in a single startup `SETTINGS` frame, plus `Conn.Role = Conn'Old.Role` postconditions on `HTTP2.Connection` mutators.
- **Build (`alr build -- -gnatwae -gnatyg -gnat2022`):** PASS
- **GNATprove (`alr gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (1788/1788 checks proved, 0 unproved, 0 warnings, 0 `pragma Assume`)
- **Test (`alr test`):** PASS (`Test_Connection_End_To_End` case 7 verified single 9+6 byte `SETTINGS` frame)
- **Follow-up (stack optimization under `-gnata`):** Replaced `Conn'Old.Role` with `Conn.Role'Old` in `http2-connection.ads` and `.adb` so runtime assertion checks snapshot only the 1-byte `Endpoint_Role` instead of the full `Connection` record.
- **Follow-up (`Queue_Settings` stack frame):** Guarded `Entries'Length > (Max_Outbound_Buffer_Size - Frame_Header_Size) / Setting_Entry_Size` before declaring a 32 KB `Payload` buffer in `Queue_Settings` (`http2-connection.adb`), eliminating the 16.7 MB `Max_Max_Frame_Size` stack allocation that triggered `STORAGE_ERROR` on 8 MB stacks.
- **Follow-up (`Max_Field_Value_Len` for `h2spec 6.10/1` & stack optimization):** Increased `HTTP2.HPACK.Max_Field_Value_Len` from `2_048` to `4_096` in `http2-hpack.ads` to accept 4,000-byte Huffman-encoded header values sent across `CONTINUATION` frames by `h2spec --strict` (`http2/6.10/1`). Eliminated full-record `-gnata` stack snapshots (`Ctx'Old.<field>` -> `Ctx.<field>'Old` in `http2-hpack.ads`/`.adb`), eliminated `Init_Base`'s full `Connection` aggregate temporary (`http2-connection.adb`), and extracted `Test_Initialize_With_Settings` in `tests/src/test_http2.adb`.

---

## v3 Roadmap — Compact Header Arena (`HTTP2.HPACK.Field_List`)

### Milestone (v3) — Compact 16 KB Single-Buffer Header Arena (PASS)
- **Changes:** Replaced `Field_Array` (`64 × (256 + 4096)` = ~278 KB per `Field_List`) with a compact single-buffer `Arena_Buffer (1 .. 16_384)` + 64-entry `Field_Span_Array` (~17 KB per `Field_List`, ~16x RAM reduction). Added `Span_Valid`, `Field_List_Valid`, `Can_Append`, `Field_Name`, `Field_Value`, `Get_Field_Line`, `Append_Field*`, and `Try_Append_Field*`, plus unit tests verifying `Field_List'Size / 8 <= 20_480` and 16 KB arena overflow rejection.
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (0 warnings/errors)
- **GNATprove (`--level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (**1,841 / 1,841 checks proved**, 0 unproved, 0 justified)
- **Test (`alr -n test`):** PASS

---

## Compact `HPACK_Context` Dynamic Table Ring Arena

### Milestone — Compact 8 KB Circular Ring Arena for `HPACK_Context` (PASS)
- **Changes:**
  - Replaced `Dynamic_Entry_Array` (`128 × Field_Line` ≈ 558 KB per `HPACK_Context`, ~1.17 MB per `HTTP2.Connection`) in `http2/src/http2-hpack.ads` with a 128-slot `Dynamic_Span_Array` (`Name_Offset`, `Name_Len`, `Value_Offset`, `Value_Len`) backed by a circular byte ring `Dynamic_Arena_Buffer (0 .. 8_191)` (`Max_Dynamic_Arena_Bytes = 8_192`, `Arena_Head`, `Arena_Used`).
  - Shrinks `HPACK_Context` from ~558 KB to ~10.3 KB (~54x reduction) and `HTTP2.Connection` from ~1.17 MB to ~75 KB (~15.6x reduction) with zero public API changes.
  - Updated `Evict_Oldest`, `Resize_Dynamic_Table`, `Insert_Dynamic`, `Lookup_Indexed`, and `Find_Best_Match` in `http2/src/http2-hpack.adb` to use modular wrap-around indexing `(Offset + I) mod Max_Dynamic_Arena_Bytes` via `Span_Entry_Size` and `Read_Dynamic_Entry`.
  - Added footprint assertions (`HPACK_Context'Size / 8 <= 12_288`, `Connection'Size / 8 <= 96_000`) and a 30-entry (~15.3 KB, ~2x wrap-around) ring buffer eviction & wrap-around test in `http2/tests/src/test_http2.adb`.
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (2.28 s, 0 warnings/errors)
- **GNATprove (`--level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (**1,868 / 1,868 checks proved**, 0 unproved, 0 justified, 0 `pragma Assume`)
- **Test (`alr -n test`):** PASS (plus downstream `http_client` and `http2_router` `alr -n test` PASS)
