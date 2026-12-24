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

### Iteration 16 — `PG_Data.CRUD_SQL` & `PG_Data.Repository` / `PG_Data.Query`
- **Gate:** `build`
- **Check / Message:**
  - `pg_data-crud_sql.ads:15,16`: `(style) this line is too long: 80 [-gnatyM]`
  - `pg_data-crud_sql.ads:21`: `error: "OID_Unspecified" is not visible`
  - `pg_data-repository.adb:14,17,19,20`: `error: non-static object name in preelaborated unit` (`Default_Entity`, `Max_Page_Size`, `Max_Rows` passed to generic subpackages/subtypes inside `Pure` units `PG_Data.Query` and `PG_Data.Repository`)
- **Counterexample (if any):** N/A
- **Diagnosis:**
  1. `pg_data-crud_sql.ads` referenced `OID_Unspecified` without `with PG_Wire.Types; use PG_Wire.Types;`, and two field lines reached 80 chars.
  2. In Ada, `with Pure` makes a unit preelaborated (RM 10.2.1), forbidding non-static generic formal objects (`Max_Rows`, `Default_Row`, `Max_Page_Size`, `Default_Entity`) in subtype ranges and nested generic instantiations. `PG_Data.Schema` only depended on `PG_Data.Query` for `Encode_Query`, which is a thin wrapper around `PG_Data.Protocol.Encode_Extended_Query`.
- **Fix / Diff Summary:**
  1. Added `with PG_Wire.Types; use PG_Wire.Types;` and wrapped lines 15-16 in `pg_data-crud_sql.ads`.
  2. Removed `Pure` from `PG_Data.Query` and `PG_Data.Repository` (retaining `SPARK_Mode => On` and zero global state), and switched `PG_Data.Schema` (`pg_data-schema.adb`) to call `PG_Data.Protocol.Encode_Extended_Query` directly so `PG_Data.Schema` remains `Pure`.
- **Outcome:** Pending re-run of `build` and `test`.

### Iteration 17 — `PG_Data.CRUD_SQL`
- **Gate:** `build`
- **Check / Message:** `pg_data-crud_sql.adb:3:06`: `warning: redundant with clause in body [-gnatwr]`
- **Counterexample (if any):** N/A
- **Diagnosis:** `PG_Wire.Types` was already `with`ed and `use`d in `pg_data-crud_sql.ads`.
- **Fix / Diff Summary:** Removed redundant `with PG_Wire.Types; use PG_Wire.Types;` from `pg_data-crud_sql.adb`.
- **Outcome:** Pending re-run of `build` and `test`.

### Iteration 18 — `Test_PG_Data.Test_Crud_Repository` (`tests/src/test_pg_data.adb`)
- **Gate:** `test`
- **Check / Message:** `test_pg_data.adb:1029,1040:43`: `error: operator for type "Interfaces.Unsigned_64" is not directly visible`
- **Counterexample (if any):** N/A
- **Diagnosis:** `Deleted_Count` is `UInt64` (`Interfaces.Unsigned_64`), whose `=` operator requires `use type Interfaces.Unsigned_64;`.
- **Fix / Diff Summary:** Added `use type Interfaces.Unsigned_64;` to `tests/src/test_pg_data.adb`.
- **Outcome:** Pending re-run of `alr -n test`.

### Iteration 19 — `PG_Data.Query` & `PG_Data.Repository` (GNAT 16.1.0 Generic-Formal-Contract ICE)
- **Gate:** `test`
- **Check / Message:** `GNAT BUG DETECTED: 16.1.0 (x86_64-pc-linux-gnu) GCC error: in gnat_to_gnu_entity, at ada/gcc-interface/decl.cc:489` at `pg_data-query.ads:76:42 [spark_repo_verify.ads:65:4]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Compiling generic instantiations with `-gnata` when the generic formal subprogram declarations carry `with Pre => ...` / `with Post => ...` aspects triggers an internal compiler error in FSF GNAT 16.1.0 (`gnat_to_gnu_entity`).
- **Fix / Diff Summary:**
  1. Removed `with Pre`/`with Post` aspects from the generic formal subprogram declarations in `pg_data-query.ads` (`Map_Row`) and `pg_data-repository.ads` (`Bind_Id`, `Bind_Insert_Params`, `Bind_Update_Params`, `Map_Entity`), while keeping the concrete contracts on `Spark_Repo_Verify`'s actuals.
  2. Added defensive `if not Is_Valid_Params (Params)` checks after formal binder calls in `pg_data-repository.adb`.
- **Outcome:** Pending build, GNATprove (library + `spark_repo_verify.adb`), and `alr -n test`.

### Iteration 20 — `Spark_Repo_Verify` (`tests/src/spark_repo_verify.ads/.adb`)
- **Gate:** `test`
- **Check / Message:**
  - `spark_repo_verify.ads:8:13`: `warning: no entities of "PG_Data.Schema" are referenced in spec [-gnatwu]`
  - `spark_repo_verify.ads:77,78:53`: `warning: cannot call "Make_User_Metadata" before body seen`
- **Counterexample (if any):** N/A
- **Diagnosis:** `PG_Data.Schema` is only referenced in `spark_repo_verify.adb`, and calling a spec-declared function `Make_User_Metadata` at spec elaboration time triggers an Ada access-before-elaboration warning.
- **Fix / Diff Summary:** Moved `with PG_Data.Schema; use PG_Data.Schema;` to `spark_repo_verify.adb` and initialized `Explicit_User_Meta` and `Auto_User_Meta` directly as record aggregates using `PG_Data.Types.Make_Ident` (which is already elaborated).
- **Outcome:** Pending re-run of `alr -n test`.

### Iteration 21 — `PG_Data.Repository.Decode_Find_All_Response`
- **Gate:** `test`
- **Check / Message:** `FAIL: find_all page 2 with Has_Next and Has_Previous`
- **Counterexample (if any):** `Max_Page_Size = 4`, `Req.Page_Size = 2`, 3 rows returned (`LIMIT 3`); `P_Res.Item_Count` was `3` and `P_Res.Has_Next` was `False`.
- **Diagnosis:** `Page_Query` is statically bounded by `Max_Page_Size` (`4`), whereas `Encode_Find_All` requests `LIMIT Req.Page_Size + 1` (`3`). When `Req.Page_Size < Max_Page_Size` and the lookahead row arrives (`Raw.Count = Req.Page_Size + 1 <= Max_Page_Size`), `Page_Query` stored all `Req.Page_Size + 1` rows without setting `Raw.Has_More_Rows`, so `Decode_Find_All_Response` returned `Req.Page_Size + 1` items with `Has_Next = False`.
- **Fix / Diff Summary:** In `Decode_Find_All_Response` (`pg_data-repository.adb`), when `Raw.Count > Req.Page_Size`, capped `Result.Item_Count` to `Req.Page_Size` and set `Result.Has_Next := True`, copying only `1 .. Result.Item_Count` into `Result.Items` (and clearing remaining slots to `Default_Entity`).
- **Outcome:** Pending re-run of `build` and `test`.

### Iteration 22 — `PG_Data.CRUD_SQL`
- **Gate:** `gnatprove`
- **Check / Message:**
  - `pg_data-crud_sql.ads:63,71,80,89,98`: `medium: postcondition might fail, cannot prove SQL.Length >= 1`
  - `pg_data-crud_sql.adb:332:13`: `medium: precondition might fail` (`Append_Placeholder (Buf, Param_Ord, Status)` in `Build_Update_SQL`)
- **Counterexample (if any):** Provers timed out on both `SQL.Length >= 1` and `Param_Ord <= Max_Params`.
- **Diagnosis:**
  1. Contracted local helpers (`Append_Octets`, `Append_String`, `Append_Quoted_Ident`, `Append_Placeholder`, `Append_Table_Ref`, `Append_All_Columns`) in `pg_data-crud_sql.adb` only specified `Status` on failure in their `Post` and omitted `SQL.Length >= SQL.Length'Old` (and `SQL.Length > SQL.Length'Old` on success), so callers could not prove `Buf.Length >= 1`.
  2. In `Build_Update_SQL`, `pragma Loop_Invariant (Param_Ord <= I);` did not track that `Meta.Id_Index` had already been skipped when `I > Meta.Id_Index`, so at `I = Max_Params` the prover could not rule out `Param_Ord` reaching `Max_Params + 1`.
- **Fix / Diff Summary:**
  1. Added `SQL.Length >= SQL.Length'Old` (and `SQL.Length > SQL.Length'Old` when `Status = Data_OK` and input is non-empty) to the `Post` contracts of `Append_Octets`, `Append_String`, `Append_Quoted_Ident`, `Append_Placeholder`, `Append_Table_Ref`, and `Append_All_Columns` in `pg_data-crud_sql.adb`.
  2. Replaced `Param_Ord <= I` in `Build_Update_SQL` with `pragma Loop_Invariant (if I <= Meta.Id_Index then Param_Ord = I else Param_Ord = I - 1);`.
- **Outcome:** Pending re-run of `build` and `gnatprove` (library + `spark_repo_verify.adb`).

### Iteration 23 — `PG_Data.CRUD_SQL.Append_All_Columns`
- **Gate:** `gnatprove`
- **Check / Message:** `pg_data-crud_sql.adb:67:16`: `medium: postcondition might fail, cannot prove SQL.Length >= SQL.Length'Old + 3` (`possible fix: loop at line 179 should mention SQL in a loop invariant`)
- **Counterexample (if any):** Provers reached time limit before completing the proof.
- **Diagnosis:** The `for I in 1 .. Meta.Column_Count loop` in `Append_All_Columns` lacked a `Loop_Invariant` recording that after iteration 1 (`I > 1`), `SQL.Length >= SQL'Loop_Entry.Length + 3`.
- **Fix / Diff Summary:** Added `pragma Loop_Invariant (if I > 1 then SQL.Length >= SQL'Loop_Entry.Length + 3);` inside `Append_All_Columns` in `pg_data-crud_sql.adb`.
- **Outcome:** Pending re-run of all 4 Milestone 4 gates.

### Iteration 24 — `PG_Data.CRUD_SQL.Append_All_Columns`
- **Gate:** `gnatprove`
- **Check / Message:**
  - `pg_data-crud_sql.adb:67:16`: `medium: postcondition might fail, cannot prove SQL.Length >= SQL.Length'Old + 3`
  - `pg_data-crud_sql.adb:181:27`: `medium: loop invariant might not be preserved by an arbitrary iteration, cannot prove SQL.Length >= SQL'Loop_Entry.Length + 3`
- **Counterexample (if any):** Provers reached time limit before completing the proof.
- **Diagnosis:** Referencing `SQL'Loop_Entry` on the `in out Bounded_SQL` parameter (which contains a 4096-byte array) alongside the conditional `if I > 1` branch inside `Append_All_Columns` caused prover timeouts.
- **Fix / Diff Summary:** Captured `Init_Len : constant SQL_Length := SQL.Length with Ghost;`, peeled column `1` (`Append_Quoted_Ident (SQL, Meta.Columns (1).Name, Status)`) before the loop, and simplified the loop to `for I in 2 .. Meta.Column_Count loop` with `pragma Loop_Invariant (SQL.Length >= Init_Len + 3);`.
- **Outcome:** Pending re-run of all 4 Milestone 4 gates.

### Iteration 25 — `PG_Data.Types.Make_Ident`, `PG_Data.Query.Bounded_Query`, & `Spark_Repo_Verify`
- **Gate:** `gnatprove` (`pg_data.gpr` PASS `3334/3334`; `spark_repo_verify.adb` 8 unproved + 29 warnings)
- **Check / Message:**
  - `spark_repo_verify.adb:102..118`: `high/medium: precondition might fail, cannot prove Is_Valid_Expected_Table (To_Expected_Table (Meta))` (`8` checks in `Exercise_Verified_Repo`)
  - `pg_data-query.adb:126:22`: `warning: statement has no effect` on `if Overflow_Policy = Track_Has_More then` across instantiations
  - `spark_repo_verify.adb:66,71,75,102..122`: `warning: "Is_Null" / "Last" / "Status" / "Consumed" is set ... but not used after the call`
- **Counterexample (if any):** Provers timed out on `Is_Valid_Expected_Table (To_Expected_Table (Meta))` because `Make_Ident`'s `Post` only stated `Length = S'Length`, hiding the byte contents of `Explicit_User_Meta` and `Auto_User_Meta`.
- **Diagnosis:**
  1. `Make_Ident` proved the byte-level equality in its loop invariant, but omitted it from its `Post` contract, so callers could not prove `Is_Valid_Ident` or pairwise distinctness of `Make_Ident` constants.
  2. Making `Overflow_Policy` a generic formal constant caused one branch of `if Overflow_Policy = Track_Has_More then` to become statically unreachable in each instantiation, triggering GNATprove's `statement has no effect` warning.
  3. Test helper `Exercise_Verified_Repo` and `Map_User` did not inspect `Is_Null`, `Last`, `Status`, or `Consumed` after each call.
- **Fix / Diff Summary:**
  1. Added byte-equality quantifier `(for all K in 0 .. S'Length - 1 => Make_Ident'Result.Data (1 + K) = Octet (Character'Pos (S (S'First + K))))` to `Make_Ident`'s `Post` in `pg_data-types.ads`.
  2. Moved `Overflow_Policy : Row_Overflow_Policy := Reject_Overflow` from a generic formal of `Bounded_Query` (`pg_data-query.ads`/`.adb`) to a parameter of `Start` and `Decode_Response` (stored in `Runner.Policy`), updating `pg_data-repository.adb`, `spark_repo_verify.ads/.adb`, and `tests/src/test_pg_data.adb`.
  3. Checked `Is_Null`, `Last`, `Status`, and `Consumed` meaningfully in `tests/src/spark_repo_verify.adb`.
- **Outcome:** Pending re-run of all 4 Milestone 4 gates.

### Iteration 26 — `Spark_Repo_Verify` (`tests/src/spark_repo_verify.adb`)
- **Gate:** `gnatprove` (`pg_data.gpr` PASS `3339/3339`; `spark_repo_verify.adb` error)
- **Check / Message:** `spark_repo_verify.adb:153:56`: `error: "Reject_Overflow" is not visible`
- **Counterexample (if any):** N/A
- **Diagnosis:** `spark_repo_verify.ads` has `with PG_Data.Query;` without `use PG_Data.Query;`, so `Reject_Overflow` needed qualification.
- **Fix / Diff Summary:** Qualified `PG_Data.Query.Reject_Overflow` in `tests/src/spark_repo_verify.adb`.
- **Outcome:** Pending `spark_repo_verify.adb` `gnatprove` and `alr -n test`.

### Iteration 27 — `Spark_Repo_Verify.Exercise_Verified_Repo` (`tests/src/spark_repo_verify.adb`)
- **Gate:** `gnatprove` (`-P tests/pg_data_tests.gpr -u spark_repo_verify.adb`)
- **Check / Message:**
  - `spark_repo_verify.adb:114..147`: `high/medium: precondition might fail, cannot prove Is_Valid_Expected_Table (To_Expected_Table (Meta))` (`8` checks)
  - `spark_repo_verify.adb:122,128`: `warning: "E_Res" is set by ... but not used after the call`
- **Counterexample (if any):** Provers timed out unfolding `Is_Valid_Expected_Table` on package-level constants `Explicit_User_Meta` and `Auto_User_Meta` across 8 repository calls (also `pg_data_tests.gpr` lacked `-j0` parallel proof switches).
- **Diagnosis:**
  1. `tests/pg_data_tests.gpr` omitted `package Prove is for Proof_Switches ("Ada") use ("-j0"); end Prove;`, forcing single-threaded proof runs.
  2. Proving `Is_Valid_Entity_Metadata (Explicit_User_Meta)` and `Auto_User_Meta` from scratch at each of the 8 call sites timed out without explicit intermediate `pragma Assert` hints on the individual `Is_Valid_Ident` and pairwise `not Ident_Equals` conditions.
  3. `E_Res` was overwritten across consecutive `Decode_*_Response` calls without being inspected in between.
- **Fix / Diff Summary:**
  1. Added `package Prove is for Proof_Switches ("Ada") use ("-j0"); end Prove;` to `tests/pg_data_tests.gpr`.
  2. Added `pragma Assert` hints for each identifier and distinctness pair in `Explicit_User_Meta` and `Auto_User_Meta` at the top of `Exercise_Verified_Repo` in `tests/src/spark_repo_verify.adb`, and checked `(E_Res.Outcome /= Outcome_Protocol_Error) = E_Res.Has_Ready` after each `E_Res` call.
- **Outcome:** Pending `spark_repo_verify.adb` `gnatprove` and `alr -n test`.

### Iteration 28 — `Spark_Repo_Verify` (`tests/src/spark_repo_verify.ads/.adb`)
- **Gate:** `gnatprove` (`-P tests/pg_data_tests.gpr -u spark_repo_verify.adb`)
- **Check / Message:** `spark_repo_verify.adb:114..134`: `high/medium: assertion might fail` (`Is_Valid_Ident (Explicit_User_Meta.Schema_Name)` / `Auto_User_Meta.*`)
- **Counterexample (if any):** `Explicit_User_Meta = (Schema_Name => (Length => 0, Data => (others => 0)), ...)`
- **Diagnosis:** In SPARK, a package-level `constant` initialized by a function call (`Make_Ident (...)`) is not a static constant, so its field values are hidden from procedures such as `Exercise_Verified_Repo` (which therefore saw a counterexample with `Length => 0`).
- **Fix / Diff Summary:** Replaced `Make_Ident (...)` calls in `Explicit_User_Meta` and `Auto_User_Meta` in `tests/src/spark_repo_verify.ads` with static `Bounded_Ident` byte aggregates (`Character'Pos (...)`), and trimmed the redundant intermediate assertions in `tests/src/spark_repo_verify.adb`.
- **Outcome:** Pending `spark_repo_verify.adb` `gnatprove` and `alr -n test`.

### Milestone 4 — `PG_Data.CRUD_SQL`, `PG_Data.Repository`, Generic Proof, & `PG_Pooler` Integration (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (0 warnings, 0 errors)
- **GNATprove (library `pg_data.gpr`, `--level=2 --mode=all --warnings=error --checks-as-errors=on --no-subprojects`):** PASS (3339/3339 checks proved: 775 Flow, 2564 Provers, 0 Justified, 0 Unproved, 0 `pragma Assume`)
- **GNATprove (generic instantiations `spark_repo_verify.adb`, `--level=2 --mode=all --warnings=error --checks-as-errors=on --no-subprojects`):** PASS (4414/4414 checks proved: 1086 Flow, 3328 Provers, 0 Justified, 0 Unproved, 0 `pragma Assume`)
- **Test (`alr -n test`):** PASS (`Test_Types_And_Values`, `Test_Protocol_And_Framing`, `Test_Custom_Query`, `Test_Schema_Validation`, `Test_Crud_Repository`, `Test_Pooler_Integration`)


---

## Milestone 5 — Limited ORM (Typed Joins) & Postgres-Native Helpers

### Iteration 29 — `PG_Data.JSONB`
- **Gate:** `build`
- **Check / Message:**
  - `pg_data-jsonb.adb:52:28`: `warning: can never be greater than, could replace by "=" [-gnatwc]`
  - `pg_data-jsonb.adb:329:50`: `error: "Bind_Buffer_Too_Small" not declared in "Types"`
  - `pg_data-jsonb.adb:378:34`: `error: no selector "Parse" for type "Bind_Options" defined at json_binder-types.ads:97`
- **Counterexample (if any):** N/A
- **Diagnosis:**
  1. `JSON_Bytes'Length` has max value `Max_Buffer_Length`, so `>= Max_Buffer_Length` triggers `-gnatwc` (`=` is exact).
  2. `JSON_Binder.Types` names the buffer overflow error `Error_Buffer_Exhausted` and converts `Bind_Options` via `To_Parse_Options (Options)`.
- **Fix / Diff Summary:** Changed `>=` to `=`, replaced `Bind_Buffer_Too_Small` with `Error_Buffer_Exhausted` (with `use type JSON_Binder.Types.Bind_Error_Kind;`), and replaced `Options.Parse` with `JSON_Binder.Types.To_Parse_Options (Options)` in `pg_data-jsonb.adb`.
- **Outcome:** Pending rebuild and `gnatprove`.

### Iteration 30 — `PG_Data.Join`
- **Gate:** `build`
- **Check / Message:** `pg_data-join.adb:446..447,500..501`: `error: invalid operand types for operator "+" / there is no applicable operator "*" for type "Interfaces.Integer_64"`
- **Counterexample (if any):** N/A
- **Diagnosis:** `PG_Data.Join` body used `Int64` arithmetic for `Limit_Val` and `Offset_Val` without `use type Interfaces.Integer_64;`.
- **Fix / Diff Summary:** Added `use type Interfaces.Integer_64;` in `pg_data-join.adb`.
- **Outcome:** Pending rebuild and `gnatprove`.

### Iteration 31 — `PG_Data.JSONB.Typed_JSONB` & `Spark_ORM_Verify`
- **Gate:** `gnatprove` (`-P tests/pg_data_tests.gpr -u spark_orm_verify.adb`)
- **Check / Message:**
  - `pg_data-jsonb.adb:345:40`: `error: subtype constraint cannot depend on variable input "Written", in instantiation at spark_orm_verify.ads:54 [E0007]`
  - `pg_data-jsonb.adb:392:57`: `error: subtype constraint cannot depend on variable input "Raw_Len", in instantiation at spark_orm_verify.ads:54 [E0007]`
  - `spark_orm_verify.adb:125..126,171,175`: `warning: "Is_Null" / "Params" / "M_Out" is set ... but not used after the call` and `statement has no effect`
- **Counterexample (if any):** N/A (SPARK legality check E0007 caught when instantiating `Typed_JSONB`)
- **Diagnosis:**
  1. SPARK RM 4.4 forbids array subtype constraints (`1 .. Written` / `1 .. Raw_Len`) that depend on mutable local variables rather than constants. Using a statically sized `1 .. Max_JSON_Bytes` buffer and passing a slice `(1 .. Written)` / `(1 .. Raw_Len)` satisfies SPARK legality and eliminates variable-length stack frames.
  2. In `spark_orm_verify.adb`, `Map_Order`'s final `if ... then return;` had no effect, `Params` wasn't inspected after `Bind_Param`, and `M_Out.Priority >= Int64'First` was statically true.
- **Fix / Diff Summary:**
  1. Replaced dynamic-bound `PG_Buf` and `J_Buf` in `PG_Data.JSONB.Typed_JSONB` (`pg_data-jsonb.adb`) with statically bounded `1 .. Max_JSON_Bytes` buffers sliced to `1 .. Written` / `1 .. Raw_Len`.
  2. Cleaned up `Map_Order` (resetting `Entity := Default_Order` on error) and inspected `Params.Count` and `M_Out.Priority = 0` in `tests/src/spark_orm_verify.adb`.
- **Outcome:** Pending re-run of `gnatprove` on `pg_data-jsonb.adb` and `spark_orm_verify.adb`.

### Iteration 32 — `Test_PG_Data` (`tests/src/test_pg_data.adb`)
- **Gate:** `test`
- **Check / Message:** `test_pg_data.adb:1453,1609,1905:80`: `(style) this line is too long: 80/81 [-gnatyM]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Three lines in the new test procedures exceeded the 79-character `-gnatyM` style limit.
- **Fix / Diff Summary:** Wrapped lines 1453, 1609, and 1905 in `tests/src/test_pg_data.adb`.
- **Outcome:** Pending re-run of `alr -n test`.

### Iteration 33 — `Spark_ORM_Verify` (`tests/src/spark_orm_verify.ads/.adb`)
- **Gate:** `test` (`gprbuild -P tests/pg_data_tests.gpr`)
- **Check / Message:**
  - `spark_orm_verify.adb:32:80`: `(style) this line is too long: 82 [-gnatyM]`
  - `spark_orm_verify.adb:172,177,229`: `(style) redundant parentheses [-gnatyz]`
  - `spark_orm_verify.ads:9:13`: `warning: no entities of "PG_Data.Values" are referenced in spec [-gnatwu]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Style/warning flags under `-gnatwae -gnatyg` in `pg_data_tests.gpr` flagged one 82-char line, four redundant parentheses around boolean comparisons, and an unused `with PG_Data.Values;` in `spark_orm_verify.ads` that belongs in the body.
- **Fix / Diff Summary:** Moved `with PG_Data.Values; use PG_Data.Values;` to `spark_orm_verify.adb`, wrapped line 32, and removed redundant parentheses in `spark_orm_verify.adb`.
- **Outcome:** Pending re-run of `alr -n test` and full `gnatprove` gates.

### Milestone 5 — Limited ORM (Typed Joins) & Postgres-Native Helpers (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (0 warnings, 0 errors)
- **GNATprove (library `pg_data.gpr`, `--level=2 --mode=all --warnings=error --checks-as-errors=on --no-subprojects`):** PASS (4921/4921 checks proved, 0 Justified, 0 Unproved, 0 `pragma Assume`, 0 `SPARK_Mode => Off`)
- **GNATprove (generic instantiations `spark_repo_verify.adb` + `spark_orm_verify.adb`, `--level=2 --mode=all --warnings=error --checks-as-errors=on --no-subprojects`):** PASS (6843/6843 checks proved, 0 Justified, 0 Unproved, 0 `pragma Assume`, 0 `SPARK_Mode => Off`)
- **Test (`alr -n test`):** PASS (11/11 suites: `Test_Types_And_Values`, `Test_Protocol_And_Framing`, `Test_Custom_Query`, `Test_Schema_Validation`, `Test_Crud_Repository`, `Test_Pooler_Integration`, `Test_JSONB_Codec`, `Test_Typed_Join`, `Test_Postgres_Upsert`, `Test_Postgres_Skip_Locked`, `Test_Postgres_TTL_Cleanup`)
