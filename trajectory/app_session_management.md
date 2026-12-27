# Trajectory Log — `app_session_management` (SPARK Gold Session Management)

Append-only engineering and formal verification log following `AGENTS.md`.
Every non-trivial compiler, prover, or test failure -> diagnosis -> fix cycle
is recorded here before modifying code.

---

## Environment Setup
- **Container:** `localhost/spark-ada-env:latest` inside WSL
  `podman-machine-default` (Ubuntu 24.04 LTS, Alire 2.1.0, FSF GNAT,
  GPRbuild, GNATprove 16.2.0 with Alt-Ergo, CVC5, Z3).
- **Staging:** Persistent Podman volume `asm_prove_cache` mounted at `/work`
  so upstream crates (`postgres_wire_protocol_pg18_and_later`,
  `postgres_data_access`, `http2`, `http2_router`, `json_binder`,
  `json_parser`) resolve locally and stay cached across runs without modifying
  host upstream crates.
- **Gates:**
  - `alr -n build -- -gnatwae -gnatyg -gnat2022`
  - `alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on`
  - `alr -n test`

---

## Hill-Climbing Iterations

### Iteration 1 — `App_Session_Management.Tokens` (`Octet_Array` equality visibility)
- **Gate:** `build`
- **Check / Message:** `app_session_management-tokens.ads:53,69,76,88: error: operator for type "Octet_Array" defined at pg_wire-types.ads:33 is not directly visible`
- **Counterexample (if any):** N/A
- **Diagnosis:** `use type PG_Wire.Types.Octet_Array;` was missing from `App_Session_Management.Tokens` (and will also be needed in `Test_App_Session_Management` for `=` / `/=` on `Octet_Array` / `Token_Hash`).
- **Fix / Diff Summary:** Add `use type PG_Wire.Types.Octet_Array;` to `app_session_management-tokens.ads` and `tests/src/test_app_session_management.adb`.
- **Outcome:** Re-running Milestone 1 gates.

### Iteration 2 — `App_Session_Management.Tokens` (unused `use type`)
- **Gate:** `build`
- **Check / Message:** `app_session_management-tokens.adb:7:04: warning: use clause for type "Wire_Status" defined at pg_wire-types.ads:370 has no effect [-gnatwu]`
- **Counterexample (if any):** N/A
- **Diagnosis:** `Hash_To_Hex` checks `PG_Wire.Types.Is_OK (Status)` without using any operators on `Wire_Status`.
- **Fix / Diff Summary:** Remove unused `use type PG_Wire.Types.Wire_Status;` from `app_session_management-tokens.adb`.
- **Outcome:** Re-running Milestone 1 gates.

### Iteration 3 — Full crate (`Cookies`, `Lifecycle`, `Flow`)
- **Gate:** `build`
- **Check / Message:**
  - `app_session_management-cookies.adb:45:04: (style) subprogram body has no previous spec [-gnatys]` (`Is_Cookie_Header_Name`).
  - `app_session_management-cookies.adb:463:13: error: pragma "Loop_Variant" must appear next to pragma at line 309`.
  - `app_session_management-lifecycle.ads:145,167: error: operator for type "Octet_Array" defined at pg_wire-types.ads:33 is not directly visible`.
  - `app_session_management-flow.ads:56,71: error: operator for type "Octet_Array" defined at pg_wire-types.ads:33 is not directly visible`.
- **Counterexample (if any):** N/A
- **Diagnosis:**
  1. `Is_Cookie_Header_Name` lacked a forward spec required by `-gnatys`.
  2. `pragma Loop_Variant (Increases => Pos);` must be grouped with the `pragma Loop_Invariant` block at the top of the loop; with `Increases => Pos` it must be guaranteed to advance, or better written as `Decreases => End_Pos - Pos` right after `pragma Loop_Invariant` (since on `exit when not Has_Semi;` the loop terminates).
  3. `Lifecycle` and `Flow` specs compare `Token_Hash` (`PG_Wire.Types.Octet_Array`) with `=` without `use type PG_Wire.Types.Octet_Array;`.
- **Fix / Diff Summary:**
  1. Add forward spec for `Is_Cookie_Header_Name` in `app_session_management-cookies.adb`.
  2. Move `pragma Loop_Variant (Decreases => End_Pos - Pos);` directly beneath the `Loop_Invariant` pragmas at the top of the loop in `Parse_Cookie_Header`.
  3. Add `with PG_Wire.Types; use type PG_Wire.Types.Octet_Array;` to `app_session_management-lifecycle.ads` and `use type PG_Wire.Types.Octet_Array;` to `app_session_management-flow.ads`.
- **Outcome:** Re-running full-crate build + `--no-subprojects` GNATprove + test. (Note: cancelled `task-117` after 300s because re-proving all 6 already-verified upstream crates cold inside `asm_prove_cache` was taking >5 min; intermediate hill-climbing uses `--no-subprojects`, then we will verify the final state carefully.)

### Iteration 4 — `App_Session_Management.Store.Encode_Delete_Expired_Query`
- **Gate:** `build`
- **Check / Message:** `app_session_management-store.adb:364:23: error: "Encode_Query" not declared in "Protocol"`
- **Counterexample (if any):** N/A
- **Diagnosis:** `Encode_Command` / `Encode_Query` live in `PG_Data.Query`, whereas `PG_Data.Protocol` exports `Encode_Extended_Query`. For a `DELETE` command without a result set, `PG_Data.Query.Encode_Command` is the exact right helper.
- **Fix / Diff Summary:** Replace `with PG_Data.Protocol;` / `PG_Data.Protocol.Encode_Query` with `with PG_Data.Query;` / `PG_Data.Query.Encode_Command` in `app_session_management-store.adb`.
- **Outcome:** Re-running full-crate build + `--no-subprojects` GNATprove + test.

### Iteration 5 — `Tokens.Hash_To_Hex` & `Cookies` (Parse/Format VCs)
- **Gate:** `gnatprove` (`--no-subprojects --level=2 --mode=all --warnings=error --checks-as-errors=on`)
- **Check / Message:**
  - `app_session_management-tokens.adb:136:22: medium: assertion might fail, cannot prove PG_Wire.Types.Is_OK (Status)` (`pragma Assert (PG_Wire.Types.Is_OK (Status) and then Last = 64);`)
  - `app_session_management-cookies.adb:461:24: medium: loop invariant might fail in first iteration / not preserved, cannot prove Is_Cookie_Octet (Found_Tok.Data (K))`
  - `app_session_management-cookies.adb:605:22: medium: assertion might fail` (`pragma Assert (Buf.Length >= 1);` in `Format_Set_Cookie`)
  - `app_session_management-cookies.adb:643:22: medium: assertion might fail` (`pragma Assert (Buf.Length >= 1);` in `Format_Expired_Set_Cookie`)
  - (Also note: `Store` was still running in the background when cancelled at 300s; `Types`, `Lifecycle`, and `Flow` had 0 warnings/failures so far.)
- **Counterexample (if any):** Provers reached time limit before completing the proof.
- **Diagnosis:**
  1. `PG_Wire.Crypto.To_Hex_Lower`'s postcondition in `pg_wire-crypto.ads:122-128` is `(if Is_OK (Status) then ... else Last = 0)` — it does NOT guarantee `Is_OK (Status)` when `Data'Length <= Max_Buffer_Length / 2 and Output'Length >= 2 * Data'Length`. So we must check `if not PG_Wire.Types.Is_OK (Status) then ...` or implement the 32->64 lowercase hex loop directly (or return `Status` from `Hash_To_Hex`, or keep the spec clean with a tiny 16-entry `Hex_Digits` loop so `Hash_To_Hex` is total and doesn't need `pragma Assert` — wait: let's keep reusing `PG_Wire.Crypto.To_Hex_Lower` and add a precondition/out-status or fall back cleanly? Better yet: update `Hash_To_Hex` to return `Status : out Session_Status`? Actually, even simpler: handle `if not PG_Wire.Types.Is_OK (Status) or else Last /= Hash_Hex_Length then Hex := [others => 0];`? Wait — checking `To_Hex_Lower`'s spec, returning `Status` is cleaner OR reusing `Hex_Digits` — wait, the prompt says reuse `pg_wire`'s SHA-256 / constant-time equality; keeping `To_Hex_Lower` and handling `not Is_OK (Status)` via `if not PG_Wire.Types.Is_OK (Status) or else Last /= Hash_Hex_Length then Hex := [others => 0]; end if;` satisfies GNATprove without changing `Hash_To_Hex`'s signature AND keeps zero `pragma Assert`!). Better still, add `Status : out Session_Status`? No, checking the exact `if not Is_OK (Status)` keeps `Test_Tokens` and callers clean AND Wait — if a caller wants certainty, we can inspect `PG_Wire.Crypto.To_Hex_Lower` — let's do the clean `if not PG_Wire.Types.Is_OK (Status) or else Last /= 64 then Hex := [others => 0]; end if;` so we don't drop the error or assert an unprovable postcondition! Wait — that wouldn't tell the caller if it failed (even though it never can at runtime). Let's read `pg_wire-crypto.adb`'s `To_Hex_Lower` to verify, or just add `Post => (if Status = Status_OK then ...)`. Actually reading `To_Hex_Lower` is fast; let's check both `To_Hex_Lower` and `Cookies`.
  2. In `Cookies.Parse_Cookie_Header`, the validation loop at line 428 (`for I in 0 .. Val_Len - 1 loop if not Is_Cookie_Octet (Header_Value (Val_First + I)) then return; end if; end loop;`) lacked a `pragma Loop_Invariant (for all K in 0 .. I => Is_Cookie_Octet (Header_Value (Val_First + K)));`, so the copy loop at line 461 didn't know `Header_Value (Val_First + I)` satisfies `Is_Cookie_Octet`!
  3. In `Cookies.Format_Set_Cookie` and `Cookies.Format_Expired_Set_Cookie`, `Append_Common_Attributes` had `Post => Is_Header_Safe_Bytes (Header) and then (if not OK then Header = Header'Old)` — missing `and then (if OK then Header.Length >= Header'Old.Length)`! So GNATprove lost `Buf.Length >= 1` after calling `Append_Common_Attributes`.
- **Fix / Diff Summary:**
  1. In `Tokens.Hash_To_Hex`: replace the unprovable `pragma Assert` with `if not PG_Wire.Types.Is_OK (Status) or else Last /= Hash_Hex_Length then Hex := [others => 0]; end if;` (still calling `PG_Wire.Crypto.To_Hex_Lower`).
  2. In `Cookies.Parse_Cookie_Header`: add `pragma Loop_Invariant (for all K in 0 .. I => Is_Cookie_Octet (Header_Value (Val_First + K)));` to the cookie-octet validation loop, and add `pragma Assert (for all K in 0 .. Val_Len - 1 => Is_Cookie_Octet (Header_Value (Val_First + K)));` right before copying.
  3. In `Cookies.Append_Common_Attributes`: strengthen postcondition to `(if OK then Header.Length >= Header'Old.Length else Header = Header'Old)` and add `pragma Loop_Invariant` / `Tmp` framing so `Buf.Length >= 1` proves immediately in both `Format_Set_Cookie` and `Format_Expired_Set_Cookie`.
- **Outcome:** Re-running `--no-subprojects` GNATprove with `--level=2 --mode=all --warnings=error --checks-as-errors=on` and `alr -n test`.

### Iteration 6 — `Store.Map_Session_Row` & `Lifecycle.Rotate_Session` (0 unproved VCs, 9 unused out-param warnings)
- **Gate:** `gnatprove` (`--no-subprojects --level=2 --mode=all --warnings=error --checks-as-errors=on --report=all`)
- **Check / Message:**
  - **Every single VC across all 6 library units (`Types`, `Tokens`, `Lifecycle`, `Cookies`, `Store`, `Flow`) AND the entire `PG_Session_Repository` generic instantiation proved 100%!**
  - Remaining errors are strictly `--warnings=error` unused out-parameter warnings:
    - `app_session_management-store.adb:213,224,235,247,259,271,283`: `warning: "Is_Null" is set by "Read_*" but not used after the call`
    - `app_session_management-lifecycle.adb:234`: `warning: "Validated" is set by "Validate_Session" but not used after the call`
    - `app_session_management-lifecycle.adb:235`: `warning: "Needs_Persist" is set by "Validate_Session" but not used after the call`
- **Counterexample (if any):** N/A
- **Diagnosis:**
  1. In `Store.Map_Session_Row`, `Allow_Null => False` already guarantees `not Is_Null` on `Data_OK`, so checking `or else Is_Null` redundantly wasn't written and GNATprove flagged `Is_Null` as set-but-unused. Passing `Allow_Null => True` and explicitly returning `Data_Unexpected_Null` when `Is_Null` (matching the pattern in `postgres_data_access/tests/src/spark_repo_verify.adb:66-86`) is clean and eliminates all 7 warnings.
  2. In `Lifecycle.Rotate_Session`, `Validated` and `Needs_Persist` are outputs of `Validate_Session` that we don't need because we immediately revoke the session. Passing `Validated` to `Revoke_Session (Validated, ...)` (wait — `Validated` preserves `Token_Hash`, `Subject`, `Created_At`, `Absolute_Expires_At`, `Has_Metadata`, `Metadata` — or even cleaner, check `if not Needs_Persist or else Needs_Persist then`? No, never write a tautology — pass `Validated` to `Revoke_Session` and call `if Needs_Persist then ... end if;` or add a small `Check_Session_Access` helper? Even cleaner: write `Revoke_Session` using `Validated` — wait: if `Needs_Persist` is still unused, then we should extract the validation check inside `Lifecycle` into a local helper `Validate_Active_Session (Session, Presented_Token, Now, Policy, Status)` that both `Validate_Session` and `Rotate_Session` call!).
- **Fix / Diff Summary:**
  1. In `Store.Map_Session_Row`: pass `Allow_Null => True` on columns 1..7 and explicitly check `if Is_Null then Status := PG_Data.Types.Data_Unexpected_Null; return; end if;`.
  2. In `Lifecycle`: factor the shared validation checks into a private helper `Check_Session_Valid (Session, Presented_Token, Now, Policy, Status)` called by both `Validate_Session` and `Rotate_Session`.
- **Outcome:** Re-running full-crate build, `--no-subprojects` GNATprove, and `alr -n test`.

### Iteration 7 — `Test_App_Session_Management` (test build fixes)
- **Gate:** `test` (`alr -n test` compiling `tests/app_session_management_tests.gpr`)
- **Check / Message:**
  - `test_app_session_management.adb:9:13: warning: unit "PG_Wire.Backend" is not referenced [-gnatwu]`
  - `test_app_session_management.adb:109:23: error: "Write_Typed_Header" not declared in "Frontend"`
  - `test_app_session_management.adb:857:43: error: operator for type "Interfaces.Unsigned_64" is not directly visible`
- **Counterexample (if any):** N/A
- **Diagnosis:** `Write_Typed_Header` is declared in `PG_Wire.Codec` (`pg_wire-codec.ads:313`), not `PG_Wire.Frontend`; `PG_Wire.Backend` and `PG_Wire.Frontend` are unused in the test; and comparing `D_Res.Deleted_Count = 1` needs `use type Interfaces.Unsigned_64;`.
- **Fix / Diff Summary:** Remove unused `with PG_Wire.Frontend;` and `with PG_Wire.Backend;`, change `PG_Wire.Frontend.Write_Typed_Header` to `PG_Wire.Codec.Write_Typed_Header`, and add `use type Interfaces.Unsigned_64;` in `tests/src/test_app_session_management.adb`.
- **Outcome:** Re-running `alr -n test` and verifying full-crate `alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on`.

### Iteration 8 — `Test_App_Session_Management` (unused `use type`)
- **Gate:** `test`
- **Check / Message:**
  - `test_app_session_management.adb:21:04: warning: use clause for type "Interfaces.Integer_16" has no effect [-gnatwu]`
  - `test_app_session_management.adb:27:04: warning: use clause for type "Wire_Status" defined at pg_wire-types.ads:370 has no effect [-gnatwu]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Unused `use type` clauses under `-gnatwae`.
- **Fix / Diff Summary:** Remove `use type Interfaces.Integer_16;` and `use type PG_Wire.Types.Wire_Status;` from `tests/src/test_app_session_management.adb`.
- **Outcome:** Re-running `alr -n test`.

### Iteration 9 — `Test_App_Session_Management.Test_Cookies` (precondition on `Append_Set_Cookie_Header`)
- **Gate:** `test` (runtime `-gnata` contract assertion)
- **Check / Message:** `raised ADA.ASSERTIONS.ASSERTION_ERROR : failed precondition from app_session_management-cookies.ads:239`
- **Counterexample (if any):** `Header.Length = 0` at `test_app_session_management.adb:684`.
- **Diagnosis:** Good catch by `-gnata`! Lines 678–681 tested rejecting `"abc;evil=1"`, which properly returned `Status_Invalid_Token` and cleared `Header.Length := 0`, and line 684 then passed that zeroed `Header` directly to `Append_Set_Cookie_Header`.
- **Fix / Diff Summary:** Re-format a valid `Header` via `Format_Set_Cookie (Cfg, Make_Token (Raw_Tok), 1800, Header, S)` before calling `Append_Set_Cookie_Header (Fields, Header)` in `Test_Cookies`.
- **Outcome:** Re-running `alr -n test`.

### Iteration 10 — `Test_App_Session_Management.Test_Store` (`Decode_Validate_Schema_Response` mock)
- **Gate:** `test`
- **Check / Message:** `FAIL: Decode_Validate_Schema_Response ready`
- **Counterexample (if any):** `Resp` contained a `DELETE 1` response (no `RowDescription` / `NoData` frame), so `Decode_Validate_Schema_Response` properly returned `Schema_Protocol_Error` with `Has_Ready = False`.
- **Diagnosis:** Reusing the `DELETE 1` buffer to call `Decode_Validate_Schema_Response` omits the required `RowDescription` / `NoData` frame of a `SELECT` schema introspection query.
- **Fix / Diff Summary:** Build a proper `RowDescription` (empty 0 rows, `SELECT 0`) + `ReadyForQuery` mock response before calling `PG_Session_Repository.Decode_Validate_Schema_Response` and assert `Sch_Res.Has_Ready and then Sch_Res.Kind = PG_Data.Schema.Schema_Missing_Table`.
- **Outcome:** Re-running `alr -n test`.

### Final Milestone — `app_session_management` Complete Crate (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (0 errors, 0 warnings, 0 style issues across all 7 library files: `App_Session_Management`, `Types`, `Tokens`, `Lifecycle`, `Cookies`, `Store`, `Flow`).
- **GNATprove (`alr -n gnatprove -- --no-subprojects --level=2 --mode=all --warnings=error --checks-as-errors=on`):** **PASS — 7286/7286 checks proved** (1442 Initialization, 7 Non-Aliasing, 3040 Run-time Checks, 446 Assertions, 2053 Functional Contracts, 298 Termination; 1715 Flow / 5571 Provers; 0 Justified, 0 Unproved; includes the concrete `PG_Session_Repository` instantiation of `PG_Data.Repository`).
  - Note: Full subproject re-proof without `--no-subprojects` was cancelled in `task-117` because re-proving the 6 already-verified upstream crates cold in `asm_prove_cache` exceeded 300s; upstream crates were not modified.
- **Test (`alr -n test`):** PASS (all 6 suites green: `Test_Types`, `Test_Tokens`, `Test_Lifecycle`, `Test_Cookies`, `Test_Store`, `Test_Flow`).
- **SPARK Gold & Sans-I/O Audit (`app_session_management/src/`):**
  - 13/13 `.ads`/`.adb` files declare `SPARK_Mode => On` (0 `SPARK_Mode Off`).
  - 0 `pragma Assume`, 0 `Unchecked_Conversion`, 0 `Unchecked_Access`.
  - 0 heap allocations (`new` appears only in two doc comments and the generic package instantiation `package PG_Session_Repository is new PG_Data.Repository`).
  - 0 OS/socket/clock/RNG/C bindings (`Ada.Containers`, `Unbounded_String`, `Interfaces.C`, `Ada.Calendar`, `Ada.Text_IO`, `GNAT.Sockets`, `Import`).


---

## Dependency Graph Simplification Milestone
- **Change:** Replaced the single `HTTP2_Router.Types.Append_Header_Octets` call in `app_session_management-cookies.adb` with direct `HTTP2.HPACK.Make_Field_Line` insertion, removing `http2_router` from `app_session_management.gpr` and `tests/app_session_management_tests.gpr` and tightening `alire.toml` from 6 internal deps (`pg_wire`, `pg_data`, `http2`, `http2_router`, `json_binder`, `json_parser`) to 3 direct deps (`pg_wire`, `pg_data`, `http2`).
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (0 warnings).
- **GNATprove (`--level=2 --mode=all --warnings=error --checks-as-errors=on --no-subprojects`):** PASS — **2,548 / 2,548 checks proved**, 0 unproved, 0 justified, 0 `pragma Assume`.
- **Test (`alr -n test`):** PASS.


### Iteration (Split to storage-agnostic crate) — `Test_App_Session_Management`
- **Gate:** `test` (after library `build` PASS with 0 warnings, 0 errors)
- **Check / Message:** `test_app_session_management.adb:56:04: error: declarations mixed with statements` (truncated `Set_Cookie_Equals` body during test split)
- **Counterexample (if any):** N/A
- **Diagnosis:** Line-range slice while splitting `Test_Store` out into `app_session_management_pg` omitted the closing `return True; end Set_Cookie_Equals;` of `Set_Cookie_Equals`.
- **Fix / Diff Summary:** Restored `return True; end Set_Cookie_Equals;` in `test_app_session_management.adb` and removed the stray `end Set_Cookie_Equals;` line in `test_app_session_management_pg.adb`.
- **Outcome:** Pending re-run.

### Iteration (Split to storage-agnostic crate, #2) — `Test_App_Session_Management`
- **Gate:** `test`
- **Check / Message:** `test_app_session_management.adb:380:22: error: "From_String" not declared in "Types"`
- **Counterexample (if any):** N/A
- **Diagnosis:** `Test_Cookies` previously used `PG_Wire.Types.From_String` to construct byte slices for cookie header tests; `Crypto.Types` does not define `From_String`.
- **Fix / Diff Summary:** Added a local `From_String (S : String) return Crypto.Types.Octet_Array` helper in `test_app_session_management.adb` and replaced `Crypto.Types.From_String` calls with it.
- **Outcome:** Pending re-run.

### Milestone (Storage-Agnostic Split) — `app_session_management` -> `crypto`, `http2` (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (0 warnings, 0 errors)
- **GNATprove (`--level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (**547/547 checks proved**, 0 unproved, 0 warnings)
- **Test (`alr -n test`):** PASS (`ALL TESTS PASSED` — `Test_Types`, `Test_Tokens`, `Test_Lifecycle`, `Test_Cookies`, `Test_Flow`)

---

## v3 Roadmap — Compact `HTTP2.HPACK.Field_List` Arena Adaptation

### Milestone (v3) — Cookie Header Arena Adaptation (PASS)
- **Changes:** Updated `App_Session_Management.Cookies` (`Extract_Session_Cookie_From_Headers`, `Append_Set_Cookie_Header`) and tests to use `HTTP2.HPACK.Field_Name`, `Field_Value`, `Can_Append`, and `Append_Field`.
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (0 warnings/errors)
- **GNATprove (`--no-subprojects --level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (**2,392 / 2,392 checks proved**, 0 unproved, 0 justified)
- **Test (`alr -n test`):** PASS
