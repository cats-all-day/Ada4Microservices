# Trajectory Log — `pg_data` (SPARK Gold Sans-I/O PostgreSQL Data Access Crate)

Append-only engineering and formal verification log following `AGENTS.md`.
Every non-trivial compiler, prover, or test failure -> diagnosis -> fix cycle
is recorded here before modifying code.

---

## Environment Setup
- **Container:** `localhost/spark-ada-env:latest` inside WSL
  `podman-machine-default` (Ubuntu 24.04 LTS, Alire 2.1.0, FSF GNAT,
  GPRbuild, GNATprove 16.2.0 with Alt-Ergo, CVC5, Z3).
- **Gates:**
  - `alr -n build -- -gnatwae -gnatyg -gnat2022`
  - `alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on --no-subprojects`
  - `alr -n test`

---

## Hill-Climbing Iterations

### Iteration 1 — `PG_Data.Types` and `PG_Data.Values`
- **Gate:** `build`
- **Check / Message:**
  - `pg_data-types.ads:161..166,235,254..255`: `error: non-static constant in preelaborated unit` (composite constants `Empty_Backend_Error`, `Empty_Column_Meta`, `Empty_Row_View` referencing other deferred/composite constants in a `Pure` package)
  - `pg_data-values.adb:266,270`: `error: reserved word "digits" cannot be used as identifier`
  - `pg_data-values.adb:1,58,199`: `(style) this line is too long: 80 [-gnatyM]`
- **Counterexample (if any):** N/A
- **Diagnosis:**
  1. In a `Pure` (preelaborated) Ada package, constant declarations with composite expressions that reference other non-static constants (`Empty_Error_Text`, `Empty_Ident`, `Empty_Column_Meta`, `Empty_Span`) fail RM 10.2.1 preelaboration rules unless initialized using direct static aggregates or replaced with pure nullary helper functions.
  2. `Digits` is a reserved keyword in Ada (`digits` for decimal/fixed-point types).
  3. Three lines in `pg_data-values.adb` exceeded the 79-character `-gnatyM` limit.
- **Fix / Diff Summary:**
  1. Replaced composite nested constants `Empty_Backend_Error`, `Empty_Column_Meta`, and `Empty_Row_View` in `pg_data-types.ads` with inline pure expression functions `Empty_Backend_Error`, `Empty_Column_Meta`, and `Empty_Row_View` (and used default record values cleanly).
  2. Renamed parameter `Digits` in `Bind_Numeric_Text` (`pg_data-values.ads` & `.adb`) to `Text_Value`.
  3. Wrapped lines > 79 chars in `pg_data-values.adb`.
- **Outcome:** Pending rebuild.

### Iteration 2 — `PG_Data.Values`
- **Gate:** `build`
- **Check / Message:**
  - `pg_data-values.ads:28:46`: `error: "Empty_Span" is not visible` (`Empty_Span` is declared in `PG_Wire.Backend`, not `PG_Wire.Types`)
  - `pg_data-values.ads:257,270,283,296,364`: `error: operator for type "Interfaces.*" is not directly visible`
  - `pg_data-values.adb:14,282,330,394`: `(style) subprogram body has no previous spec [-gnatys]`
- **Counterexample (if any):** N/A
- **Diagnosis:**
  1. `pg_data-values.ads` used `Empty_Span` (which lives in `PG_Wire.Backend`) instead of `(First => 1, Length => 0)` or `PG_Wire.Backend.Empty_Span`.
  2. `pg_data-values.ads` compared `Value = 0` / `Micros = 0` in postconditions without `use type Interfaces.Integer_16/32/64` and `use type Interfaces.Unsigned_32`.
  3. `-gnatyg` enables `-gnatys` (separate specs required for body-local subprograms with contracts).
- **Fix / Diff Summary:**
  1. Replaced `Empty_Span` with `(First => 1, Length => 0)` in `pg_data-values.ads` and `pg_data-values.adb`.
  2. Added `use type Interfaces.Unsigned_32;`, `use type Interfaces.Integer_16;`, `use type Interfaces.Integer_32;`, `use type Interfaces.Integer_64;` in `pg_data-values.ads` (and removed redundant ones from `pg_data-values.adb` if shadowed, or kept clean).
  3. Added forward specs for `Append_Param_Bytes`, `Check_Column_Access`, `Parse_Int64_Text`, and `Parse_UInt32_Text` in `pg_data-values.adb`.
- **Outcome:** Pending rebuild.

### Iteration 3 — `PG_Data.Types` & `PG_Data.Values`
- **Gate:** `gnatprove`
- **Check / Message:**
  - `pg_data-types.adb:132:07`: `warning: initialization of "T" has no effect`
  - `pg_data-values.adb:401:21`: `medium: overflow check might fail, cannot prove upper bound for Acc * 10` (`possible fix: loop at line 388 should mention Acc in a loop invariant`)
  - `pg_data-values.adb:713,749,793`: `warning: "Format" is set by "Check_Column_Access" but not used after the call`
- **Counterexample (if any):** Provers reached time limit before proving `Acc <= 0` on `Acc * 10` in `Parse_Int64_Text`.
- **Diagnosis:**
  1. In `Parse_Int64_Text`, the loop lacked `pragma Loop_Invariant (Acc <= 0);`, so the prover did not know `Acc` stayed non-positive across iterations when proving the upper bound of `Acc * 10`.
  2. `T` in `Populate_Backend_Error` had a redundant `:= False` initializer before being passed as an `out` parameter.
  3. `Read_Bytes`, `Read_Text`, and `Read_Ident` received `Format` from `Check_Column_Access` without needing it.
- **Fix / Diff Summary:**
  1. Added `pragma Loop_Invariant (Acc <= 0);` inside the digit loop of `Parse_Int64_Text` in `pg_data-values.adb`, and added `pragma Unreferenced (Format);` or a `Check_Column_Access` overload/parameter removal (kept `Check_Column_Access` clean without unused `Format` or added `pragma Unreferenced` only where appropriate — better: remove `Format` from `Check_Column_Access` and compute `Format := Column_Format (Row, Col)` only in the callers that inspect it!).
  2. Removed unused `:= False` initializer on `T` in `pg_data-types.adb`.
- **Outcome:** Pending re-run of `gnatprove` and `test`.

### Iteration 4 — `Test_PG_Data` (`tests/src/test_pg_data.adb`)
- **Gate:** `test`
- **Check / Message:**
  - `test_pg_data.adb:18,26:04`: `(style) subprogram body has no previous spec [-gnatys]`
  - `test_pg_data.adb:183,199,206:80`: `(style) this line is too long: 80/84 [-gnatyM]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Test helper procedures lacked forward specs under `-gnatys` and three lines exceeded 79 chars under `-gnatyM`.
- **Fix / Diff Summary:** Added forward declarations for `Check` and `Test_Types_And_Values` and wrapped the three long lines in `tests/src/test_pg_data.adb`.
- **Outcome:** Pending re-run of `build`, `gnatprove`, and `test`.

### Iteration 5 — `PG_Data.Protocol` & `PG_Data.Query`
- **Gate:** `build`
- **Check / Message:**
  - `pg_data-protocol.adb:4`: `warning: redundant with clause in body` and redundant `use` of `PG_Wire.Codec`
  - `pg_data-protocol.adb:54,74,85`: `expected type "OID_Array" / "Format_Code_Array"`, `found type "Param_OID_Array" / "Param_Format_Array"` (distinct array type declarations in `PG_Data.Values` instead of subtypes)
  - `pg_data-query.ads:18,32..34,49..51,116,206`: missing `use type Interfaces.Unsigned_8/Integer_32`, redundant parentheses `[-gnatyz]`, and 80-char line `[-gnatyM]`
- **Counterexample (if any):** N/A
- **Diagnosis:**
  1. `Param_OID_Array`, `Param_Format_Array`, and `Param_Span_Array` in `pg_data-values.ads` were declared as new `type`s rather than `subtype`s of `OID_Array`, `Format_Code_Array`, and `Nullable_Span_Array` from `PG_Wire.Types`. Making them subtypes eliminates conversion overhead and directly matches `PG_Wire.Frontend.Encode_Parse` and `Encode_Bind`.
  2. `pg_data-protocol.adb` kept a redundant `with PG_Wire.Codec; use PG_Wire.Codec;` after adding it to `pg_data-protocol.ads`.
  3. `pg_data-query.ads` needed `use type Interfaces.Unsigned_8;` and `use type Interfaces.Integer_32;` for its postcondition operators, plus wrapping line 18 and removing redundant parentheses around `(if R.Failed ...)`.
- **Fix / Diff Summary:**
  1. Changed `Param_OID_Array`, `Param_Format_Array`, and `Param_Span_Array` in `pg_data-values.ads` to `subtype`s of `OID_Array (Param_Index)`, `Format_Code_Array (Param_Index)`, and `Nullable_Span_Array (Param_Index)`.
  2. Removed the redundant `with`/`use PG_Wire.Codec;` in `pg_data-protocol.adb`.
  3. Added `use type Interfaces.Unsigned_8;` and `use type Interfaces.Integer_32;` in `pg_data-query.ads`, wrapped line 18, and removed redundant parentheses in `Runner_Valid`.
- **Outcome:** Pending rebuild.

### Iteration 6 — `PG_Data.Query`
- **Gate:** `build`
- **Check / Message:**
  - `pg_data-query.ads:17:04`: `warning: use clause for type "Interfaces.Unsigned_64" has no effect [-gnatwu]`
  - `pg_data-query.ads:118,208:19`: `(style) redundant parentheses [-gnatyz]`
- **Counterexample (if any):** N/A
- **Diagnosis:** `Unsigned_64` operators are not used in `pg_data-query.ads`, and `(R.Finished = not Is_Exchange_Active (R.Exchange))` inside `and then (...)` has redundant parentheses in `-gnatyz` mode (whereas `R.Finished = (not Is_Exchange_Active (R.Exchange))` or `R.Finished = not Is_Exchange_Active (R.Exchange)` without outer parens satisfies `-gnatyz`).
- **Fix / Diff Summary:** Removed `use type Interfaces.Unsigned_64;` and removed redundant outer parentheses around `R.Finished = (not Is_Exchange_Active (R.Exchange))` in `pg_data-query.ads`.
- **Outcome:** Pending rebuild.

### Iteration 7 — `PG_Data.Protocol`
- **Gate:** `gnatprove`
- **Check / Message:**
  - `pg_data-protocol.adb:792`: `medium: precondition might fail, cannot prove not Ex.Has_Row_Desc`
  - `pg_data-protocol.adb:961`: `medium: loop invariant might not be preserved by an arbitrary iteration` (`Is_Exchange_Active (Ex)`)
  - `pg_data-protocol.ads:172`: `medium: postcondition might fail, cannot prove Exchange_Invariant (Ex)`
  - `pg_data-protocol.adb:36`: `warning: initialization of "Pos" has no effect`
  - `pg_data-protocol.adb:236,263,281,297,434,443,449,964`: `warning: "..." is set by ... but not used after the call` (`Next_Pos`, `Fields`, `P_Info`, `N_Info`, `Row`)
- **Counterexample (if any):** Provers timed out on `Exchange_Invariant (Ex)` in `Step_Backend` and `not Ex.Has_Row_Desc` at the `Decode_Row_Description_Frame` call site; `Step_Backend`'s `Event_Data_Row` postcondition branch omitted `Is_Exchange_Active (Ex)`.
- **Diagnosis:**
  1. `Step_Backend`'s `Post` omitted `and then not Ex.Has_Ready and then Is_Exchange_Active (Ex)` in the `Event_Data_Row` branch, causing `Decode_Command_Response`'s loop invariant to fail.
  2. Passing `Ex : in out Query_Exchange` to `Decode_Row_Description_Frame` forced the prover to track `Ex.Has_Row_Desc` and `Exchange_Invariant (Ex)` across the `RowDescription` field decoding loop and early-return error paths. Returning `Columns` and `Column_Count` out of `Decode_Row_Description_Frame` keeps `Ex` untouched until success.
  3. Several `out` parameters from `PG_Wire` decoders and `Step_Backend` (`Next_Pos`, `Fields`, `P_Info`, `N_Info`, `Row`) and an initial `Pos := 0` were unused, triggering flow warnings under `--warnings=error`.
- **Fix / Diff Summary:**
  1. Added `and then not Ex.Has_Ready and then Is_Exchange_Active (Ex)` to the `Event_Data_Row` branch of `Step_Backend`'s postcondition in `pg_data-protocol.ads`.
  2. Refactored `Decode_Row_Description_Frame` in `pg_data-protocol.adb` to output `Columns : out Column_Meta_Array` and `Column_Count : out Column_Count_Type` directly without mutating `Ex`.
  3. Removed redundant `:= 0` on `Pos`, validated `Next_Pos` bounds after `Decode_CString` in `Verify_Pooler_Safe_Batch`, checked `Fields.Field_Count` / `P_Info.Name.Length` / `N_Info.Channel.Length` in `Handle_Async_Frame`, and inspected `Row.Column_Count` in `Decode_Command_Response`.
- **Outcome:** Pending re-run of `build` and `gnatprove`.

### Iteration 8 — `PG_Data.Protocol` (`Encode_Extended_Query`, `Decode_Command_Response`)
- **Gate:** `gnatprove`
- **Check / Message:**
  - `pg_data-protocol.ads:37:42`: `medium: postcondition might fail, cannot prove Last >= 41` (`(if Include_Describe then Last >= 41 else Last >= 34)`)
  - `pg_data-protocol.adb:992:71`: `warning: "Row" is set by "Step_Backend" but not used after the call`
  - `pg_data-protocol.adb:993:10`: `warning: statement has no effect`
- **Counterexample (if any):** Provers timed out on `Last >= 41` across the 5 sequential slice-passing `PG_Wire.Frontend.Encode_*` calls.
- **Diagnosis:**
  1. Five sequential `Output (Output'First + Pos .. Output'Last)` slice mutations in `Encode_Extended_Query` accumulate slice-aliasing axioms in the SMT context, causing the provers to time out on the arithmetic lower bound `Last >= 41` unless intermediate `Pos` bounds are asserted.
  2. An `if ... then null; end if;` branch in `Decode_Command_Response` has no effect, so flow analysis still treats `Row` as unused.
- **Fix / Diff Summary:**
  1. Added `pragma Assert` intermediate lower-bound assertions (`Pos >= 9`, `Pos >= 22`, `Pos >= 29`, `Pos >= 39`) in `Encode_Extended_Query` in `pg_data-protocol.adb` so the prover tracks `Pos` incrementally.
  2. In `Decode_Command_Response`, tracked `Observed_Rows : UInt64 := 0` (incremented on `Event_Data_Row` when `Row.Column_Count >= 0`) and used it if `not Ex.Has_Row_Count`.
- **Outcome:** Pending re-run of `build`, `gnatprove`, and `test`.

### Iteration 9 — `PG_Data.Protocol.Encode_Extended_Query` & `Map_Wire_Error`
- **Gate:** `gnatprove`
- **Check / Message:** `pg_data-protocol.ads:37:42`: `medium: postcondition might fail, cannot prove Last >= 41` (`49/50` checks proved in `Encode_Extended_Query`)
- **Counterexample (if any):** Provers reached time limit before completing the proof.
- **Diagnosis:** `Map_Wire_Error`'s postcondition only constrained the result set (`Data_OK | Data_Buffer_Overflow | ...`) without stating `(Map_Wire_Error'Result = Data_OK) = (W.Error = No_Error)`. Once `Map_Wire_Error` had a contract, GNATprove stopped inlining it and therefore could not rule out `Status = Data_OK` on the early-return error paths where `Last = 0`.
- **Fix / Diff Summary:** Strengthened `Map_Wire_Error`'s postcondition in `pg_data-protocol.adb` to include `and then (Map_Wire_Error'Result = Data_OK) = (W.Error = No_Error)`.
- **Outcome:** Pending re-run of `build`, `gnatprove`, and `test`.

### Iteration 10 — `Test_PG_Data` (`tests/src/test_pg_data.adb`)
- **Gate:** `test`
- **Check / Message:**
  - `test_pg_data.adb:20:04`: `warning: use clause for type "Interfaces.Unsigned_64" has no effect [-gnatwu]`
  - `test_pg_data.adb:147,350,468:80`: `(style) this line is too long: 80 [-gnatyM]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Unused `use type Interfaces.Unsigned_64;` and three 80-character lines in `test_pg_data.adb`.
- **Fix / Diff Summary:** Removed `use type Interfaces.Unsigned_64;` and wrapped lines 147, 350, 468 in `tests/src/test_pg_data.adb`.
- **Outcome:** Pending re-run of `alr -n test`.

### Milestones 1 & 2 — Scaffold, `PG_Data.Types`, `PG_Data.Values`, `PG_Data.Protocol`, & `PG_Data.Query` (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (0 warnings, 0 errors)
- **GNATprove (`alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on --no-subprojects`):** PASS (3135/3135 checks proved, 0 unproved, 0 warnings)
- **Test (`alr -n test`):** PASS (`Test_Types_And_Values`, `Test_Protocol_And_Framing`, `Test_Custom_Query`)

### Iteration 11 — `PG_Data.Schema`
- **Gate:** `build`
- **Check / Message:** `pg_data-schema.ads:9:13`: `warning: no entities of "PG_Wire.Frontend" are referenced [-gnatwu]`
- **Counterexample (if any):** N/A
- **Diagnosis:** `Frontend_Tag_Parse` and `Frontend_Tag_Sync` come from `PG_Wire.Types`, so `with PG_Wire.Frontend;` in `pg_data-schema.ads` was unused.
- **Fix / Diff Summary:** Removed `with PG_Wire.Frontend; use PG_Wire.Frontend;` from `pg_data-schema.ads`.
- **Outcome:** Pending re-run of `build`, `gnatprove`, and `test`.

### Iteration 12 — `PG_Data.Schema.Feed_Validation_Frame` & `PG_Data.Protocol.Step_Backend`
- **Gate:** `gnatprove`
- **Check / Message:** `pg_data-schema.ads:240:48`: `medium: postcondition might fail, cannot prove Consumed <= Data'Length`
- **Counterexample (if any):** Provers reached time limit before completing the proof.
- **Diagnosis:** `Step_Backend`'s postcondition in `pg_data-protocol.ads` constrained `Event.Consumed <= Data'Length` on `Event_Data_Row`, `Event_Completed`, `Event_Need_More_Data`, and `else`, but omitted `and then Event.Consumed = 0` on the `Event_Protocol_Error` branch (even though `Fail_Exchange` always sets `Consumed => 0`). Callers like `Feed_Validation_Frame` that assign `Consumed := Event.Consumed` therefore lacked an upper bound on `Consumed` in the `Event_Protocol_Error` case.
- **Fix / Diff Summary:** Added `and then Event.Consumed = 0` to the `Event_Protocol_Error` branch of `Step_Backend`'s postcondition in `pg_data-protocol.ads`.
- **Outcome:** Pending re-run of `build`, `gnatprove`, and `test`.

### Iteration 13 — `PG_Data.Protocol.Step_Backend` & `Fail_Exchange`
- **Gate:** `gnatprove`
- **Check / Message:** `pg_data-protocol.ads:188:18`: `medium: postcondition might fail, cannot prove Event.Consumed = 0`
- **Counterexample (if any):** Provers reached time limit before completing the proof.
- **Diagnosis:** `Fail_Exchange` is a contracted local procedure (`pg_data-protocol.adb:381`), so GNATprove verifies callers using only its `Post` contract rather than inlining its body. `Fail_Exchange`'s `Post` omitted `and then Event.Consumed = 0`, preventing `Step_Backend` from proving `Event.Consumed = 0` on `Event_Protocol_Error` paths.
- **Fix / Diff Summary:** Added `and then Event.Consumed = 0` to `Fail_Exchange`'s `Post` in `pg_data-protocol.adb`.
- **Outcome:** Pending re-run of `build`, `gnatprove`, and `test`.

### Iteration 14 — `PG_Data.Protocol.Step_Backend` & `Handle_Async_Frame`
- **Gate:** `gnatprove`
- **Check / Message:** `pg_data-protocol.ads:188:18`: `medium: postcondition might fail, cannot prove Event.Consumed = 0`
- **Counterexample (if any):** Provers reached time limit before completing the proof.
- **Diagnosis:** `Handle_Async_Frame` is also a contracted local procedure (`pg_data-protocol.adb:420`), and its `Post` branch for `Event.Kind = Event_Protocol_Error` omitted `and then Event.Consumed = 0`, leaving `Step_Backend`'s async-frame path unable to prove `Event.Consumed = 0`.
- **Fix / Diff Summary:** Added `and then Event.Consumed = 0` to the `Event_Protocol_Error` branch of `Handle_Async_Frame`'s `Post` in `pg_data-protocol.adb`.
- **Outcome:** Pending re-run of `build`, `gnatprove`, and `test`.

### Iteration 15 — `Test_PG_Data.Test_Schema_Validation` (`tests/src/test_pg_data.adb`)
- **Gate:** `test`
- **Check / Message:**
  - `test_pg_data.adb:687:07`: `(style) subprogram body has no previous spec [-gnatys]`
  - `test_pg_data.adb:697:80`: `(style) this line is too long: 80 [-gnatyM]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Nested helper `Append_Cat_Row` lacked a forward spec and line 697 was 80 characters long.
- **Fix / Diff Summary:** Added a forward spec for `Append_Cat_Row` and wrapped line 697 in `tests/src/test_pg_data.adb`.
- **Outcome:** Pending re-run of `alr -n test`.

### Milestone 3 — `PG_Data.Schema` (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (0 warnings, 0 errors)
- **GNATprove (`alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on --no-subprojects`):** PASS (3235/3235 checks proved, 0 unproved, 0 warnings)
- **Test (`alr -n test`):** PASS (`Test_Types_And_Values`, `Test_Protocol_And_Framing`, `Test_Custom_Query`, `Test_Schema_Validation`)
