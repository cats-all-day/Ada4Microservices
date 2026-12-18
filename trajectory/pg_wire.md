# Trajectory Log — `pg_wire` (PostgreSQL Wire Protocol v3.2 SPARK Gold)

Append-only engineering and formal verification log following `AGENTS.md`.
Every non-trivial compiler, prover, or test failure -> diagnosis -> fix cycle
is recorded here before modifying code.

---

## Environment Setup
- **Container:** `localhost/spark-ada-env:latest` inside WSL
  `podman-machine-default` (Ubuntu 24.04 LTS, Alire 2.1.0, FSF GNAT 16.1.0,
  GPRbuild 26.0.1, GNATprove 16.2.0 with Alt-Ergo, CVC5, Z3).
- **Gates:**
  - `alr -n build -- -gnatwae -gnatyg -gnat2022`
  - `alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on`
  - `alr -n test`

---

## Hill-Climbing Iterations

### Iteration 1 — `PG_Wire.Types` & `PG_Wire.Codec`
- **Gate:** `build`
- **Check / Message:**
  - `pg_wire-types.ads:251:32`: `error: operator for type "Interfaces.Integer_16" is not directly visible`
  - `pg_wire-types.ads:333:80`: `(style) this line is too long: 80 [-gnatyM]`
  - `pg_wire-codec.ads` & `pg_wire-codec.adb`: `error: operator for type "Interfaces.Integer_16" / "Integer_32" / "Integer_64" is not directly visible`
- **Counterexample (if any):** N/A
- **Diagnosis:** Subtypes `Int16`, `Int32`, and `Int64` alias `Interfaces.Integer_16`/`32`/`64` whose operators (`=`, `<`, `>=`, `+`, `-`) require `use type` visibility in Ada, and line 333 of `pg_wire-types.ads` reached 80 columns (exceeding the 79-column `-gnatyg` limit).
- **Fix / Diff Summary:** Added `use type Interfaces.Integer_16` to `pg_wire-types.ads`, wrapped line 333 in `pg_wire-types.ads`, and added `use type Interfaces.Integer_16/32/64` to `pg_wire-codec.ads`.
- **Outcome:** Re-running gates.

### Iteration 2 — `PG_Wire.Codec` (`Encode_Int64`, `Write_Typed_Header`)
- **Gate:** `gnatprove`
- **Check / Message:**
  - `pg_wire-codec.ads:165:19: medium: postcondition might fail` (`Decode_Int64 (Buf, Offset) = Value` on `Encode_Int64`, provers timed out)
  - `pg_wire-codec.ads:263:19: medium: postcondition might fail, cannot prove Output (Offset) = Tag` (on `Write_Typed_Header`, provers timed out)
- **Counterexample (if any):** Provers reached time limit before completing the proof.
- **Diagnosis:**
  1. `UInt64_To_Int64` proved `Int64_To_UInt64 (UInt64_To_Int64'Result) = U`, but `Int64_To_UInt64` lacked the dual round-trip postcondition `UInt64_To_Int64 (Int64_To_UInt64'Result) = V`, forcing the solver to unfold 64-bit signed/unsigned arithmetic inside `Encode_Int64`.
  2. `Encode_UInt16/32/64` and `Encode_Int16/32/64` take `Buf : in out Octet_Array` without a frame condition stating that indices outside `Offset .. Offset + W - 1` are unchanged; consequently `Write_Typed_Header` could not prove `Output (Offset)` remained `Tag` after `Encode_Int32 (Output, Offset + 1, ...)`.
- **Fix / Diff Summary:** Added `UInt16/32/64_To_Int16/32/64` round-trip postconditions to `Int16/32/64_To_UInt16/32/64` and added array frame postconditions (`(for all K in Buf'Range => (if K < Offset or else K > Offset + N then Buf (K) = Buf'Old (K)))`) to `Encode_UInt16/32/64` and `Encode_Int16/32/64` in `pg_wire-codec.ads`.
- **Outcome:** Re-running gates.

### Iteration 3 — `PG_Wire.Codec` (`Int16/32/64_To_UInt16/32/64`)
- **Gate:** `gnatprove`
- **Check / Message:**
  - `pg_wire-codec.ads:24,28,33,38,43,49`: `medium: implicit aspect Always_Terminates ... are mutually recursive`
  - `pg_wire-codec.ads:24,33,43,49`: `medium: postcondition might fail` (provers timed out due to circular `Post` contracts between `IntN_To_UIntN` and `UIntN_To_IntN`)
- **Counterexample (if any):** Provers reached time limit before completing the proof.
- **Diagnosis:** Calling `UIntN_To_IntN` inside `IntN_To_UIntN`'s `Post` while `UIntN_To_IntN`'s `Post` calls `IntN_To_UIntN` created mutual recursion in the contract call graph, breaking `Always_Terminates` and inductive contract proofs. (`Encode_Int64` and `Write_Typed_Header` both proved once the frame conditions were added.)
- **Fix / Diff Summary:** Replaced the mutual call in `Int16/32/64_To_UInt16/32/64`'s `Post` aspects with direct, non-recursive range and inverse arithmetic postconditions so the dependency graph `UIntN_To_IntN -> IntN_To_UIntN` is strictly acyclic.
- **Outcome:** Re-running gates.

### Iteration 4 — `PG_Wire.Codec.UInt64_To_Int64`
- **Gate:** `gnatprove`
- **Check / Message:** `pg_wire-codec.ads:70:19: medium: postcondition might fail` (`Int64_To_UInt64 (UInt64_To_Int64'Result) = U`, provers reached time limit; all other checks proved)
- **Counterexample (if any):** Provers reached time limit before completing the proof.
- **Diagnosis:** In `UInt64_To_Int64`, combining 64-bit modular bitvector subtraction (`UInt64'Last - U`) with signed `Int64` negation and conversion back to `UInt64` in a single expression function exceeded the SMT solver timeout on the negative branch (`U > 2**63`).
- **Fix / Diff Summary:** Moved `UInt64_To_Int64` to a body in `pg_wire-codec.adb` with explicit step-by-step `pragma Assert` hints breaking down `D := UInt64'Last - U` and `V := -Int64 (D) - 1`, and added explicit branch postconditions on `UInt64_To_Int64` in `pg_wire-codec.ads` so `Encode_Int64` retains full visibility of the mapping.
- **Outcome:** Re-running gates.

### Iteration 5 — `PG_Wire.Codec.UInt64_To_Int64`
- **Gate:** `gnatprove`
- **Check / Message:** `pg_wire-codec.ads:68:08: medium: postcondition might fail, cannot prove Int64_To_UInt64 (UInt64_To_Int64'Result) = U` (provers reached time limit)
- **Counterexample (if any):** Provers reached time limit before completing the proof.
- **Diagnosis:** Because `Int64_To_UInt64` carries an explicit `Post` aspect, GNATprove abstracts calls to `Int64_To_UInt64` using its `Post` rather than unfolding its body; `Int64_To_UInt64`'s `Post` stated `-Int64 (UInt64'Last - Result) - 1 = V` without the direct equality `Result = UInt64'Last - UInt64 (-(V + 1))`, forcing solvers to invert `Int64(...)` back to `UInt64`.
- **Fix / Diff Summary:** Added direct equality postconditions (`Int64_To_UInt64'Result = UInt64 (V)` and `Int64_To_UInt64'Result = UInt64'Last - UInt64 (-(V + 1))`) to `Int64_To_UInt64` in `pg_wire-codec.ads`, and added branch assertions (`V < 0 and then V /= Int64'First`, `Int64_To_UInt64 (V) = UInt64'Last - UInt64 (-(V + 1))`, `Int64_To_UInt64 (V) = U`) in `UInt64_To_Int64` in `pg_wire-codec.adb`.
- **Outcome:** Re-running gates.

### Iteration 6 — `Test_PG_Wire` (`tests/src/test_pg_wire.adb`)
- **Gate:** `test` (after `build` PASS and `gnatprove` PASS with 317/317 checks proved)
- **Check / Message:**
  - `test_pg_wire.adb:73,74,75: warning: condition is always True [-gnatwc]`
  - `test_pg_wire.adb:130,133: warning: "Frame" / "Startup" is not modified, could be declared constant [-gnatwk]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Because `Is_Valid_Cancel_Key` is an expression function, passing compile-time-known `K.Key_Length` and `Protocol_Version_3_2`/`3_0` allowed GNAT's constant folder to statically evaluate the `Assert` condition under `-gnatwae`, and `Frame` and `Startup` were mutable variables never modified.
- **Fix / Diff Summary:** Declared `Frame` and `Startup` as `constant`, and added a local `Check_Cancel_Key` helper procedure (with forward spec) so `Is_Valid_Cancel_Key` is tested dynamically without `-gnatwc` constant-folding warnings.
- **Outcome:** Re-running `test` gate.

### Iteration 7 — `Test_PG_Wire.Test_Types` (`tests/src/test_pg_wire.adb`)
- **Gate:** `test` (after `build` PASS and `gnatprove` PASS with 317/317 checks proved)
- **Check / Message:** `test_pg_wire.adb:89,90,91: warning: condition is always True [-gnatwc]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Comparing constant `Cancel_Request_Code` / `SSL_Request_Code` / `GSSENC_Request_Code` directly to numeric literals triggers GNAT's static constant-condition warning under `-gnatwae`.
- **Fix / Diff Summary:** Added a `Check_UInt32 (Actual, Expected : UInt32; Msg : String)` test helper in `tests/src/test_pg_wire.adb` and routed those three assertions through it.
- **Outcome:** Re-running `test` gate.

### Milestone 1 — Crate Scaffold, `PG_Wire.Types`, & `PG_Wire.Codec` (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (0 warnings, 0 errors)
- **GNATprove (`alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (317/317 checks proved, 0 unproved)
- **Test (`alr -n test`):** PASS (`Test_Types`, `Test_Codec` covering v3.2/v3.0/v3.9999 version negotiation, v3.2 variable-length cancel key rules, signed/unsigned 16/32/64-bit big-endian round-trips at boundary extremes, C-string encoding/decoding, typed & startup frame inspection)

### Iteration 8 — `PG_Wire.Frontend`
- **Gate:** `build`
- **Check / Message:**
  - `pg_wire-frontend.ads:12:04: warning: use clause for type "Interfaces.Unsigned_16" has no effect [-gnatwu]`
  - `pg_wire-frontend.ads:16:04: warning: use clause for type "Interfaces.Integer_64" has no effect [-gnatwu]`
- **Counterexample (if any):** N/A
- **Diagnosis:** `PG_Wire.Frontend` does not directly invoke operators of `Interfaces.Unsigned_16` or `Interfaces.Integer_64`, triggering unused `use type` warnings under `-gnatwae`.
- **Fix / Diff Summary:** Removed `use type Interfaces.Unsigned_16` and `use type Interfaces.Integer_64` from `pg_wire-frontend.ads`.
- **Outcome:** Re-running gates.

### Iteration 9 — `PG_Wire.Codec.Encode_CString` & `PG_Wire.Frontend`
- **Gate:** `gnatprove`
- **Check / Message:**
  - `pg_wire-codec.ads:250:24: medium: postcondition might fail, cannot prove Output (K) = Output'Old (K)`
  - `pg_wire-frontend.adb:128,137,145,158: warning: unused assignment, in call inlined at pg_wire-frontend.adb:319`
- **Counterexample (if any):** Provers reached time limit on `Encode_CString` frame postcondition.
- **Diagnosis:**
  1. Adding the frame postcondition to `Encode_CString` in `pg_wire-codec.ads` required a matching frame `Loop_Invariant` inside `Encode_CString`'s byte-copy loop in `pg_wire-codec.adb`.
  2. `Copy_Bytes`, `Write_Int16_Checked`, `Write_Int32_Checked`, and `Write_UInt32_Checked` in `pg_wire-frontend.adb` had no explicit `Pre`/`Post` contracts, causing GNATprove to inline `Copy_Bytes` into `Encode_Bytes_Typed` where `Next_Pos` was not read afterward (`--warnings=error`).
- **Fix / Diff Summary:**
  1. Added the frame `Loop_Invariant` to `Encode_CString` in `pg_wire-codec.adb`.
  2. Added explicit `Pre`/`Post` contracts (including frame conditions) to `Copy_Bytes`, `Write_Int16_Checked`, `Write_Int32_Checked`, and `Write_UInt32_Checked` in `pg_wire-frontend.adb`, and used `Next_Pos` in `Encode_Bytes_Typed` to compute `Pay_Len`.
- **Outcome:** Re-running gates.

### Iteration 10 — `PG_Wire.Frontend.Encode_Bytes_Typed`
- **Gate:** `gnatprove`
- **Check / Message:**
  - `pg_wire-frontend.adb:361:47: high: overflow check might fail, cannot prove upper bound for Output'First + 5`
  - `pg_wire-frontend.adb:361:47: high: range check might fail, cannot prove lower bound for Output'First + 5`
- **Counterexample (if any):** `Output'First = Integer'Last - 4, Output'Last = 0` (when `Output` is empty)
- **Diagnosis:** `Next_Pos : Cursor_Index := Output'First + 5` in `Encode_Bytes_Typed` evaluated `Output'First + 5` at declarative elaboration before checking `Output'Length < 5 + Data'Length`, so when `Output` is empty (`Output'First` up to `Byte_Index'Last` or unconstrained empty array), `Output'First + 5` could exceed `Cursor_Index` (and `Output'First` could be unconstrained if empty). Initializing `Next_Pos : Cursor_Index := 1` avoids computing `Output'First + 5` until after `Output'Length >= 5 + Data'Length` is verified.
- **Fix / Diff Summary:** Changed `Next_Pos : Cursor_Index := Output'First + 5;` to `Next_Pos : Cursor_Index := 1;` in `Encode_Bytes_Typed` (`pg_wire-frontend.adb`).
- **Outcome:** Re-running gates.

### Iteration 11 — `PG_Wire.Frontend.Encode_Bytes_Typed`
- **Gate:** `gnatprove`
- **Check / Message:** `pg_wire-frontend.adb:361:07: warning: initialization of "Next_Pos" has no effect` (`--warnings=error`)
- **Counterexample (if any):** N/A
- **Diagnosis:** Assigning `Next_Pos := Output'First + 5;` after the buffer-size check made the default initialization `:= 1` on declaration unused on all control-flow paths, triggering GNATprove's unused-initialization warning under `--warnings=error`. (All proof checks passed.)
- **Fix / Diff Summary:** Removed `:= 1` from `Next_Pos : Cursor_Index;` in `Encode_Bytes_Typed` (`pg_wire-frontend.adb`).
- **Outcome:** Re-running gates.

### Iteration 12 — `Test_PG_Wire.Test_Frontend` (`tests/src/test_pg_wire.adb`)
- **Gate:** `test` (after `build` PASS and `gnatprove` PASS with 968/968 checks proved)
- **Check / Message:** `FAIL: Encode_SASL_Initial_Response with initial data` (`raised PROGRAM_ERROR`)
- **Counterexample (if any):** N/A
- **Diagnosis:** In `tests/src/test_pg_wire.adb`, the assertion checked `Decode_Int32 (Buf, 1 + 4 + 14) = 11` for the initial-response length field; because `Buf` is 1-based (`'p'` at 1, length at 2..5, `"SCRAM-SHA-256\0"` at 6..19), the 4-byte `Int32` length starts at offset `20` (`6 + 14`), not `19`.
- **Fix / Diff Summary:** Corrected the test offset from `1 + 4 + 14` to `1 + 4 + 14 + 1` (`20`) in `tests/src/test_pg_wire.adb`.
- **Outcome:** Re-running `build` and `test` gates.

### Milestone 2 — `PG_Wire.Frontend` (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (0 warnings, 0 errors)
- **GNATprove (`alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (968/968 checks proved, 0 unproved)
- **Test (`alr -n test`):** PASS (`Test_Types`, `Test_Codec`, `Test_Frontend` covering SSLRequest, GSSENCRequest, v3.2 32B/256B and v3.0 4B CancelRequest, StartupMessage with `_pq_.*` options, Simple Startup, Password/SASL/GSS responses, Query, Parse, Bind, Describe, Execute, Close, Flush, Sync, CopyData/Done/Fail, FunctionCall, and startup packet classification)

### Iteration 13 — `PG_Wire.Backend`
- **Gate:** `build`
- **Check / Message:**
  - `pg_wire-backend.ads:6:13: warning: no entities of "PG_Wire.Codec" are referenced in spec [-gnatwu]`
  - `pg_wire-backend.ads:55,66` & `pg_wire-backend.adb:17: (style) redundant parentheses [-gnatyz]`
  - `pg_wire-backend.adb:103:54: warning: aspect Unreferenced specified for "Payload" [enabled by default]`
- **Counterexample (if any):** N/A
- **Diagnosis:** `PG_Wire.Codec` is only needed in `pg_wire-backend.adb`; the `Accepted = (...)` equality expression had redundant outer parentheses under `-gnatyz`; and `Payload` in `Store_Error_Field` is referenced by its `Pre`/`Post` contracts so `pragma Unreferenced (Payload)` is invalid under `-gnatwae`.
- **Fix / Diff Summary:** Moved `with PG_Wire.Codec; use PG_Wire.Codec;` from `pg_wire-backend.ads` to `pg_wire-backend.adb`, removed redundant outer parentheses around `Accepted = ...`, and removed `pragma Unreferenced (Payload);` from `Store_Error_Field`.
- **Outcome:** Re-running gates.

### Iteration 14 — `PG_Wire.Backend` (`Decode_Negotiate_Protocol_Version`, `Decode_Row_Description`)
- **Gate:** `gnatprove`
- **Check / Message:**
  - `pg_wire-backend.adb:606:43: warning: "Opt" is set by "Decode_CString" but not used after the call`
  - `pg_wire-backend.adb:1005:43: warning: "Name_Span" is set by "Decode_CString" but not used after the call`
  - `pg_wire-backend.adb:1020:33: warning: "Fmt" is set by "From_Wire" but not used after the call`
- **Counterexample (if any):** N/A
- **Diagnosis:** Validation-only passes in `Decode_Negotiate_Protocol_Version` and `Decode_Row_Description` discarded the `Span` output of `Decode_CString` and the `Fmt` output of `From_Wire`, triggering GNATprove's unused-variable warnings under `--warnings=error`. (All proof checks passed.)
- **Fix / Diff Summary:** Added a `Skip_CString` helper in `pg_wire-backend.adb` for validation-only C-string scanning, validated `Raw_Fmt /= 0 and then Raw_Fmt /= 1` directly in `Decode_Row_Description`, and added a `Pre`/`Post` contract to `Parse_Single_Count`.
- **Outcome:** Re-running gates.

### Milestone 3 — `PG_Wire.Backend` (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (0 warnings, 0 errors)
- **GNATprove (`alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (1541/1541 checks proved, 0 unproved)
- **Test (`alr -n test`):** PASS (`Test_Types`, `Test_Codec`, `Test_Frontend`, `Test_Backend` covering SSL/GSS pre-auth responses with CVE-2021-23222 & CVE-2024-10977 checks, all Authentication* types & SASL mechanism iterator, v3.2 32B/256B and v3.0 4B BackendKeyData, NegotiateProtocolVersion, ParameterStatus, ReadyForQuery, CommandComplete tag parsing, all 18 ErrorResponse/NoticeResponse fields + unknown field tolerance, RowDescription, DataRow, ParameterDescription, CopyResponse text/binary validation, CopyData, NotificationResponse, and FunctionCallResponse)
