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

### Iteration 15 — `PG_Wire.Crypto` & `PG_Wire.Auth`
- **Gate:** `build`
- **Check / Message:**
  - `pg_wire-auth.adb:10,11,13` & `pg_wire-crypto.adb:52,56`: `error: non-preelaborable call not allowed in preelaborated unit`
  - `pg_wire-auth.ads:168:48`: `error: there is no applicable operator "+" for type "Interfaces.Unsigned_64"`
  - `pg_wire-crypto.adb:624:19`: `warning: condition is always True [-gnatwc]` (`Rem_B >= 3` inside `while Rem_B >= 3`)
  - `pg_wire-crypto.ads:60:80`: `(style) this line is too long: 80 [-gnatyM]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Both `PG_Wire.Crypto` and `PG_Wire.Auth` are `Pure` (preelaborated), so package-level constants cannot call the non-static `From_String` function; `PG_Wire.Auth` spec lacked `use type Interfaces.Unsigned_64`; `Base64_Encode` repeated `Rem_B >= 3` inside the `while Rem_B >= 3` loop invariant; and line 60 of `pg_wire-crypto.ads` reached 80 columns.
- **Fix / Diff Summary:** Replaced `From_String` package-level constants in `pg_wire-crypto.adb` and `pg_wire-auth.adb` with static `Octet_Array` byte-literal aggregates; added `use type Interfaces.Unsigned_64;` to `pg_wire-auth.ads`; wrapped line 60 in `pg_wire-crypto.ads`; and removed redundant `Rem_B >= 3` from `Base64_Encode`'s `Loop_Invariant`.
- **Outcome:** Re-running gates.

### Iteration 16 — `PG_Wire.Auth`
- **Gate:** `build`
- **Check / Message:** `pg_wire-auth.adb:8:04: warning: "Unsigned_64" is already use-visible through previous use_type_clause at pg_wire-auth.ads:13 [-gnatwr]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Adding `use type Interfaces.Unsigned_64` to `pg_wire-auth.ads` made the duplicate `use type Interfaces.Unsigned_64` inside `pg_wire-auth.adb` redundant under `-gnatwae`.
- **Fix / Diff Summary:** Removed redundant `use type Interfaces.Unsigned_64;` from `pg_wire-auth.adb`.
- **Outcome:** Re-running gates.

### Iteration 17 — `PG_Wire.Crypto` & `PG_Wire.Auth`
- **Gate:** `gnatprove`
- **Check / Message:**
  - `pg_wire-crypto.ads:50,111: medium: "Digest" might not be initialized in "SHA256_Final" / "MD5_Final"`
  - `pg_wire-crypto.adb:347,372,377,404,409,442,447,551: warning: "Ctx" is set by "SHA256_Final" / "MD5_Final" but not used after the call`
  - `pg_wire-crypto.adb:801,811,813: medium: array index check might fail` (`Output (Out_Pos + 1)` / `Output (Out_Pos + 2)` in `Base64_Decode`)
  - `pg_wire-auth.adb:47:16: medium: postcondition might fail, cannot prove Pos >= Pos'Old` (`Append_Escaped_Username`)
  - `pg_wire-auth.adb:181:07: medium: implicit aspect Always_Terminates on "Select_SASL_Mechanism" could be incorrect, loop might be nonterminating`
  - `pg_wire-auth.adb:341,345,348,352,361: warning: initialization of "Salt_Len" / "GS2_CB_Len" / "C_B64_Len" / "Final_Len" / "Prf_Len" has no effect`
  - `pg_wire-auth.adb:776,777,782,783: warning: "Ctx" / "Len" / "St" is set ... but not used after the call`
- **Counterexample (if any):** Provers reached time limit on `Base64_Decode` final-quantum output bounds and `Append_Escaped_Username` monotonicity.
- **Diagnosis:**
  1. `SHA256_Final` and `MD5_Final` wrote `Digest` inside a loop without zero-initializing it first, and took `Ctx` as `in out` even though callers do not reuse `Ctx` after finalization.
  2. In `Base64_Decode`, `Loop_Invariant` related `Output'Last - Out_Pos + 1` to `3 - Pad` on the final quantum (`Q = Quanta`), but `Pad` (computed before the loop) was not explicitly linked to `P2`/`P3` on `Q = Quanta`.
  3. `Append_Escaped_Username` lacked `Pos >= Pos'Loop_Entry` in its `Loop_Invariant`; `Select_SASL_Mechanism` lacked `pragma Loop_Variant (Increases => Cur)`; `SCRAM_Process_Server_First` had redundant `:= 0` initializations on out-bound length variables; and `Compute_MD5_Password` did not inspect `Len` (or `St` on the first `To_Hex_Lower`).
- **Fix / Diff Summary:**
  1. Changed `Ctx` to `in` mode in `SHA256_Final` and `MD5_Final` (copying state/buffer to local variables), zero-initialized `Digest`, and added contracts on `SHA256_Compress`, `MD5_Compress`, `HMAC_Prepare_Key`.
  2. Linked `Pad` to `P2`/`P3` at `Q = Quanta` via `pragma Assert` in `Base64_Decode`.
  3. Added `Pos >= Pos'Loop_Entry` in `Append_Escaped_Username`, `pragma Loop_Variant (Increases => Cur)` in `Select_SASL_Mechanism`, a contract on `Is_Valid_SCRAM_Nonce`, removed redundant `:= 0` initializations in `SCRAM_Process_Server_First`, and checked `Is_OK (St) and then Len = 32` in `Compute_MD5_Password`.
- **Outcome:** Re-running gates.

### Iteration 18 — `PG_Wire.Crypto.Base64_Decode` (`Decode_B64_Char`)
- **Gate:** `gnatprove`
- **Check / Message:**
  - `pg_wire-crypto.adb:786:28: medium: assertion might fail` (`P3 = (Input (Input'Last) = Character'Pos ('='))`)
  - `pg_wire-crypto.adb:788:16: medium: assertion might fail` (`P2 = (Input (Input'Last - 1) = Character'Pos ('='))`)
- **Counterexample (if any):** Provers reached time limit before completing the proof.
- **Diagnosis:** `Decode_B64_Char` carried a `Post` contract constraining `Val` without stating `Is_Pad = (Ch = Character'Pos ('='))`, so `Base64_Decode` could not relate `P2`/`P3` back to `Input (Input'Last - 1)` / `Input (Input'Last)`. (`PG_Wire.Auth` and all remaining `PG_Wire.Crypto` checks proved with 0 warnings.)
- **Fix / Diff Summary:** Added `Is_Pad = (Ch = Character'Pos ('='))` to `Decode_B64_Char`'s `Post` in `pg_wire-crypto.adb`.
- **Outcome:** Re-running gates.

### Milestone 4 — `PG_Wire.Crypto` & `PG_Wire.Auth` (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (0 warnings, 0 errors)
- **GNATprove (`alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (2162/2162 checks proved, 0 unproved)
- **Test (`alr -n test`):** PASS (`Test_Types`, `Test_Codec`, `Test_Frontend`, `Test_Backend`, `Test_Crypto`, `Test_Auth` covering NIST FIPS 180-4 SHA-256, RFC 4231 HMAC-SHA-256, RFC 1321 MD5, RFC 4648 strict Base64, constant-time equality, official RFC 7677 Section 3 SCRAM-SHA-256 byte-for-byte vector, SCRAM-SHA-256-PLUS `tls-server-end-point`, OAUTHBEARER token & discovery, and legacy PostgreSQL MD5 password computation)

### Iteration 19 — `PG_Wire.Session`
- **Gate:** `gnatprove`
- **Check / Message:**
  - `pg_wire-session.ads:266:07: warning: "State" is not modified, could be IN` (`Send_SASL_Response`)
  - `pg_wire-session.adb:911:49: warning: "Fields" is set by "Decode_Error_Or_Notice" but not used after the call`
  - `pg_wire-session.adb:1059,1076,1091: warning: "Info" is set by "Decode_Copy_Response" but not used after the call`
- **Counterexample (if any):** N/A
- **Diagnosis:** All proof checks in `PG_Wire.Replication` and `PG_Wire.Session` succeeded, leaving only 5 flow-analysis warnings under `--warnings=error`: `Send_SASL_Response` left `State` unchanged, and `On_Backend_Message` did not inspect `Fields` (in `Msg_Error_Response`) or `Info` (in `Msg_Copy_In_Response` / `Msg_Copy_Out_Response` / `Msg_Copy_Both_Response`).
- **Fix / Diff Summary:**
  1. Changed `State` mode in `Send_SASL_Response` from `in out` to `in` (`pg_wire-session.ads`/`.adb`).
  2. Added `Copy_Format : Format_Code` and `Copy_Column_Count : Natural` to `Session_State` and populated them from `Info` in `Msg_Copy_In_Response`, `Msg_Copy_Out_Response`, and `Msg_Copy_Both_Response`; inspected `Fields.Field_Count` in `Msg_Error_Response`.
- **Outcome:** Re-running full-crate gates.

### Iteration 20 — `Test_PG_Wire.Test_Session` (`tests/src/test_pg_wire.adb`)
- **Gate:** `test` (after `build` PASS and full-crate `gnatprove` PASS with 2501/2501 checks proved)
- **Check / Message:** `test_pg_wire.adb:1150:28, 1154:54: error: illegal character`
- **Counterexample (if any):** N/A
- **Diagnosis:** Used C-style backslash escaping (`\"$user\"`) inside Ada string literals in `Test_Session`, whereas Ada string literals double the quote character (`""$user""`).
- **Fix / Diff Summary:** Changed `"\"$user\", public"` to `"""$user"", public"` on lines 1150 and 1154 of `tests/src/test_pg_wire.adb`.
- **Outcome:** Re-running `build` and `test` gates.

### Iteration 21 — `Test_PG_Wire.Test_Session` (`tests/src/test_pg_wire.adb`)
- **Gate:** `test` (after `build` PASS and full-crate `gnatprove` PASS with 2501/2501 checks proved)
- **Check / Message:** `test_pg_wire.adb:1256:10: warning: writable actual for "Arg_Buf" overlaps with actual for "Output" [-gnatw.i]`
- **Counterexample (if any):** N/A
- **Diagnosis:** `Send_Function_Call` passed `Buf` as both `Arg_Buf` (`in`) and `Output` (`in out`), triggering Ada aliasing detection under `-gnatwae`.
- **Fix / Diff Summary:** Passed `Empty_Pay` for `Arg_Buf` in `Send_Function_Call` on line 1256 of `tests/src/test_pg_wire.adb`.
- **Outcome:** Re-running `build` and `test` gates.

### Milestone 5 — `PG_Wire.Replication` & `PG_Wire.Session` (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (0 warnings, 0 errors)
- **GNATprove (`alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (2501/2501 checks proved across all library units, 0 unproved, 0 warnings)
- **Test (`alr -n test`):** PASS (`ALL TESTS PASSED` — `Test_Types`, `Test_Codec`, `Test_Frontend`, `Test_Backend`, `Test_Crypto`, `Test_Auth`, `Test_Replication`, and `Test_Session` covering full TLS + SCRAM + PG 18 ParameterStatus + v3.2 32B BackendKeyData + Simple Query + out-of-band v3.2 CancelRequest + Extended Query pipelining with `Pending_Syncs` and mid-pipeline error recovery + COPY IN / COPY OUT / COPY BOTH half-close in both orders + FunctionCall + NegotiateProtocolVersion downgrade to 3.0 + CVE-2021-23222 / CVE-2024-10977 protections + Terminate)


### Iteration 22 — `PG_Wire.Crypto` (Delegation to standalone `crypto` crate)
- **Gate:** `build`
- **Check / Message:** `pg_wire-crypto.ads:14:35: error: "TYPES" not declared in "PG_Wire.Crypto"` / `use fully qualified name starting with Standard to make "Crypto" visible`
- **Counterexample (if any):** N/A
- **Diagnosis:** Inside `package PG_Wire.Crypto`, the simple name `Crypto` resolves to `PG_Wire.Crypto` itself rather than the root `Crypto` library package.
- **Fix / Diff Summary:** Qualified references to the standalone `Crypto` crate as `Standard.Crypto.*` in `pg_wire-crypto.ads` and `pg_wire-crypto.adb`.
- **Outcome:** Pending re-run.

### Iteration 23 — `PG_Wire.Auth` / `PG_Wire.Crypto` (`--no-subprojects`)
- **Gate:** `gnatprove`
- **Check / Message:** `warning: no Always_Terminates aspect available for "MD5_Init" / "MD5_Update" / "MD5_Final" [assumed-always-terminates]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Cross-project procedure calls under `--no-subprojects` require explicit `Always_Terminates` on the called `Crypto` procedures.
- **Fix / Diff Summary:** Added `Always_Terminates` to all public procedures in `Crypto.SHA256`, `Crypto.MD5`, `Crypto.Encoding`, and `PG_Wire.Crypto`.
- **Outcome:** Pending re-run.

### Iteration 24 — `PG_Wire.Types` (`Octet_Array` operator visibility)
- **Gate:** `test` (after `build` PASS and `gnatprove` PASS with 2,891/2,891 checks proved)
- **Check / Message:** `test_pg_wire.adb:491:09: error: operator for type "Octet_Array" defined at crypto-types.ads:23 is not directly visible`
- **Counterexample (if any):** N/A
- **Diagnosis:** Changing `PG_Wire.Types.Octet_Array` from a `type` to a `subtype` of `Crypto.Types.Octet_Array` meant `use PG_Wire.Types;` no longer brought predefined `"="` and `"&"` operators into direct visibility for callers (`test_pg_wire`, `pg_pooler`, `pg_data`).
- **Fix / Diff Summary:** Added predefined operator renames (`"="` and `"&"` overloads) for `Octet_Array` in `PG_Wire.Types` (`pg_wire-types.ads`).
- **Outcome:** Pending re-run.

### Milestone 6 — Delegate `PG_Wire.Crypto` & `PG_Wire.Types` byte types to `crypto` (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (0 warnings, 0 errors)
- **GNATprove (`alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on --no-subprojects`):** PASS (2,891/2,891 checks proved, 0 unproved, 0 warnings)
- **Test (`alr -n test`):** PASS (`ALL TESTS PASSED`; downstream `pg_pooler` and `pg_data` also build cleanly without modification)
