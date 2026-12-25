# Trajectory Log — `one_time_code` (SPARK Gold OTP Authentication)

Append-only engineering and formal verification log following `AGENTS.md`.
Every non-trivial compiler, prover, or test failure -> diagnosis -> fix cycle
is recorded here before modifying code.

---

## Environment Setup
- **Container:** `localhost/spark-ada-env:latest` inside WSL
  `podman-machine-default` (Ubuntu 24.04 LTS, Alire 2.1.0, FSF GNAT,
  GPRbuild, GNATprove 16.2.0 with Alt-Ergo, CVC5, Z3).
- **Staging:** Persistent Podman volume `otc_prove_cache` mounted at `/work`,
  with the host repository mounted read-only at `/repo` so upstream crates
  (`postgres_wire_protocol_pg18_and_later`, `postgres_data_access`, `http2`,
  `http2_router`, `json_binder`, `json_parser`, `app_session_management`)
  resolve locally without modifying host upstream crates.
- **Gates:**
  - `alr -n build -- -gnatwae -gnatyg -gnat2022`
  - `alr -n gnatprove -- --no-subprojects --level=2 --mode=all --warnings=error --checks-as-errors=on`
  - `alr -n test`

---

## Hill-Climbing Iterations

### Iteration 1 — `One_Time_Code.Codes` (`Unsigned_8` visibility & line length)
- **Gate:** `build`
- **Check / Message:**
  - `one_time_code-codes.ads:23:37: error: operator for type "Interfaces.Unsigned_8" is not directly visible`
  - `one_time_code-codes.ads:27:38: error: operator for type "Interfaces.Unsigned_8" is not directly visible`
  - `one_time_code-codes.ads:141:80: (style) this line is too long: 80 [-gnatyM]`
  - `one_time_code-codes.ads:164:62: error: operator for type "Interfaces.Unsigned_8" is not directly visible`
  - `one_time_code-codes.ads:167:62: error: operator for type "Interfaces.Unsigned_8" is not directly visible`
- **Counterexample (if any):** N/A
- **Diagnosis:** `use type Interfaces.Unsigned_8;` was placed in `one_time_code-codes.adb` instead of `one_time_code-codes.ads`, and line 141 in `one_time_code-codes.ads` was 80 chars (limit 79 under `-gnatyg`).
- **Fix / Diff Summary:** Move `use type Interfaces.Unsigned_8;` to `one_time_code-codes.ads`, remove the duplicate from `one_time_code-codes.adb`, and wrap line 141 of `one_time_code-codes.ads`.
- **Outcome:** Re-running Milestone 1 gates (`build` + `gnatprove`).

### Iteration 2 — `One_Time_Code.Codes` (comment line length)
- **Gate:** `build`
- **Check / Message:** `one_time_code-codes.ads:142:80: (style) this line is too long: 80 [-gnatyM]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Line 142 comment was 80 chars (limit 79).
- **Fix / Diff Summary:** Wrap the comment above `Verify_Secret_Hash` in `one_time_code-codes.ads`.
- **Outcome:** Re-running Milestone 1 gates.

### Iteration 3 — `One_Time_Code.Types` & `One_Time_Code.Codes` (`assumed-always-terminates` with `--no-subprojects`)
- **Gate:** `gnatprove` (`--no-subprojects --level=2 --mode=all --warnings=error --checks-as-errors=on`)
- **Check / Message:**
  - `one_time_code-types.adb:50:35: warning: no Always_Terminates aspect available for "Checked_Add_Seconds" [assumed-always-terminates]`
  - `one_time_code-codes.adb:124:36: warning: no Always_Terminates aspect available for "Derive_Token" [assumed-always-terminates]`
  - `one_time_code-codes.adb:147:36: warning: no Always_Terminates aspect available for "Zeroize_Token" [assumed-always-terminates]`
  - `one_time_code-codes.adb:212:21: warning: no Always_Terminates aspect available for "To_Hex_Lower" [assumed-always-terminates]`
- **Counterexample (if any):** N/A (0 unproved VCs; all proof obligations proved on first run).
- **Diagnosis:** Because `otc_prove_cache` is fresh, `--no-subprojects` ran without pre-generated Phase 2 `Always_Terminates` summaries for upstream crates (`pg_wire`, `pg_data`, `app_session_management`). Running `--mode=flow` once across the dependency graph in `otc_prove_cache` generates authentic Phase 2 termination summaries without suppressing any warnings or modifying upstream crates.
- **Fix / Diff Summary:** Populate upstream Phase 2 summaries in `otc_prove_cache` via `gnatprove --mode=flow` (no `--no-subprojects`), then re-run `gnatprove --no-subprojects --level=2 --mode=all --warnings=error --checks-as-errors=on`.
- **Outcome:** Running flow pass + Milestone 1 proof gate.

### Iteration 4 — `One_Time_Code.Codes.Derive_Magic_Token` (dead local zeroization flow warning)
- **Gate:** `gnatprove` (`--mode=flow --warnings=error --checks-as-errors=on`)
- **Check / Message:** `one_time_code-codes.adb:147:36: warning: statement has no effect` (`App_Session_Management.Tokens.Zeroize_Token (Tmp_Tok);`)
- **Counterexample (if any):** N/A
- **Diagnosis:** Running `--mode=flow` across the dependency graph succeeded in generating all upstream Phase 2 `Always_Terminates` summaries and flagged line 147 because `Tmp_Tok` is a local variable that is never read after `Zeroize_Token (Tmp_Tok)`. Under `--warnings=error`, SPARK Gold flow analysis rejects dead writes to local variables. Zeroization of caller-owned buffers belongs on `in out` subprograms (`Zeroize_Secret`, `Zeroize_Id_Entropy`, `Zeroize_Secret_Entropy`, and `Verify_Challenge_And_Zeroize`), where the cleared state is observable and verified by postconditions.
- **Fix / Diff Summary:** Remove the dead local `Zeroize_Token (Tmp_Tok)` call in `Derive_Magic_Token` (and add a brief comment explaining callers should use `Zeroize_Secret` on the returned `Token`).
- **Outcome:** Re-running Milestone 1 gates (`build` + `--no-subprojects` `gnatprove`).

### Iteration 5 — `One_Time_Code.Codes.Derive_Secret` (missing exact error status in `Derive_Magic_Token` postcondition)
- **Gate:** `gnatprove` (`--no-subprojects --level=2 --mode=all --warnings=error --checks-as-errors=on`)
- **Check / Message:** `one_time_code-codes.ads:105:11: medium: postcondition might fail, cannot prove Status = Status_Invalid_Argument`
- **Counterexample (if any):** Provers reached time limit before completing the proof.
- **Diagnosis:** `Derive_Magic_Token`'s postcondition stated `(Status = Status_OK) = (not Is_All_Zero_Secret_Entropy (Entropy))` and `else Token = Empty_Secret and then Hash = Zero_Hash`, omitting that `Status = Status_Invalid_Argument` in the error branch. Therefore `Derive_Secret` could not deduce `Status = Status_Invalid_Argument` when dispatching to `Derive_Magic_Token`.
- **Fix / Diff Summary:** Strengthen `Derive_Magic_Token`'s postcondition error branch to `Status = Status_Invalid_Argument and then Token = Empty_Secret and then Hash = Zero_Hash`.
- **Outcome:** Running Milestone 2 gates (`build` + `--no-subprojects` `gnatprove`) across all 6 library units (`One_Time_Code`, `Types`, `Codes`, `Challenges`, `Store`, `Handoff`).

### Iteration 6 — `One_Time_Code.Challenges` & `One_Time_Code.Handoff` (Pure composite constants, `use type`, line length)
- **Gate:** `build`
- **Check / Message:**
  - `one_time_code-challenges.ads:44,45,47: error: non-static constant in preelaborated unit` (`Empty_Challenge` referencing `Zero_Challenge_Id`, `Empty_Subject`, `Zero_Hash`)
  - `one_time_code-challenges.ads:120,174,187,223,243: error: operator for type "Bounded_Subject" is not directly visible`
  - `one_time_code-handoff.ads:32,34: error: non-static constant in preelaborated unit` (`Empty_Handoff` referencing `Empty_Subject`, `Zero_Challenge_Id`)
  - `one_time_code-handoff.ads:58,88,135: error: operator for type "Bounded_Subject" is not directly visible`
  - `one_time_code-handoff.ads:99,146: error: operator for type "Session_Record" is not directly visible`
  - `one_time_code-handoff.ads:103,106` and `one_time_code-handoff.adb:57,110`: line too long (`[-gnatyM]`)
- **Counterexample (if any):** N/A
- **Diagnosis:** In `Pure` packages, constant aggregates must use literal sub-aggregates rather than referencing non-static composite constants (`RM 4.9(2)`). `Bounded_Subject` and `Session_Record` equality operators require `use type` visibility. Four lines were 80–81 chars.
- **Fix / Diff Summary:**
  1. Replace constant references in `Empty_Challenge` and `Empty_Handoff` (and matching record defaults) with inline literal aggregates (`[others => 0]` / `(Data => [others => 0], Length => 0)`).
  2. Add `use type App_Session_Management.Types.Bounded_Subject;` to `challenges.ads` and `handoff.ads`, and `use type App_Session_Management.Lifecycle.Session_Record;` to `handoff.ads`.
  3. Wrap the four 80–81 char lines in `handoff.ads` and `handoff.adb`.
- **Outcome:** Re-running Milestone 2 gates (`build` + `--no-subprojects` `gnatprove`).

### Iteration 7 — `One_Time_Code.Handoff` (unused assignments, `Flow.Issue_Session` postcondition gap, `Verify_For_Handoff` status exclusion)
- **Gate:** `gnatprove` (`--no-subprojects --level=2 --mode=all --warnings=error --checks-as-errors=on`)
- **Check / Message:**
  - `one_time_code-handoff.adb:106:25: warning: unused assignment` (`Updated_Challenge := Challenge;`)
  - `one_time_code-handoff.adb:107:25: warning: unused assignment` (`Needs_Persist := False;`)
  - `one_time_code-handoff.ads:89:20: medium: postcondition might fail, cannot prove Session.Subject = Handoff.Subject`
  - `one_time_code-handoff.ads:153:18: medium: postcondition might fail, cannot prove Updated_Challenge = Challenge`
- **Counterexample (if any):** Provers reached time limit before completing the proof.
- **Diagnosis:**
  - All other 5 units (`One_Time_Code`, `Types`, `Codes`, `Challenges`, `Store`, including `PG_OTP_Repository` and `PG_OTP_Single_Query`) proved 100% with 0 warnings and 0 unproved VCs.
  - `handoff.adb:106-107`: initial assignments to `Updated_Challenge` and `Needs_Persist` are overwritten on every return path.
  - `handoff.ads:89`: `App_Session_Management.Flow.Issue_Session` does NOT expose `Session.Subject = Subject` or `Session.Created_At = Now` in its postcondition (`app_session_management-flow.ads:30-41`), whereas `App_Session_Management.Lifecycle.Create_Session` does (`app_session_management-lifecycle.ads:119,117`). We cannot modify `app_session_management`.
  - `handoff.ads:153`: `Verify_For_Handoff`'s postcondition does not exclude `Status = Status_Session_Error`, so `Complete_Login_With_OTP` could not prove the `V_Stat /= Status_OK` branch never returns `Status_Session_Error` with a modified `Updated_Challenge` (`Attempt_Count + 1`).
- **Fix / Diff Summary:** Adopted **Option B** (zero contract weakening):
  1. In `one_time_code-challenges.ads` (`Verify_Challenge_And_Zeroize`): add `and then Status /= Status_Session_Error` to the `Post` condition.
  2. In `one_time_code-handoff.ads` (`Verify_For_Handoff`): add `and then Status /= Status_Session_Error` to the `else` branch `Post`, and clarify doc comments on `Issue_Session_From_Handoff` and `Complete_Login_With_OTP`.
  3. In `one_time_code-handoff.adb` (`Issue_Session_From_Handoff`): replace `App_Session_Management.Flow.Issue_Session` with the underlying `Cookies.Is_Valid_Cookie_Config` + `Lifecycle.Create_Session` + `Lifecycle.Remaining_TTL` + `Cookies.Format_Set_Cookie` calls so `Session.Subject = Handoff.Subject` and `Session.Created_At = Handoff.Verified_At` remain formally proved without modifying `app_session_management`. Remove the two dead initial assignments in `Complete_Login_With_OTP`.
  4. In `tests/src/test_one_time_code.adb` (`Test_Handoff`): add a direct call passing `Handoff.Subject` and `Handoff.Verified_At` straight into `App_Session_Management.Flow.Issue_Session`.
- **Outcome:** Re-running all three gates (`build`, `gnatprove`, `test`).

### Iteration 8 — `Test_One_Time_Code` (test build warnings & aliasing)
- **Gate:** `test` (`alr -n test` compiling `tests/one_time_code_tests.gpr`)
- **Check / Message:**
  - `test_one_time_code.adb:6:13: warning: unit "PG_Wire.Crypto" is not referenced [-gnatwu]`
  - `test_one_time_code.adb:365:80: (style) this line is too long: 80 [-gnatyM]`
  - `test_one_time_code.adb:842:10: warning: writable actual for "Challenge" overlaps with actual for "Updated_Challenge" [-gnatw.i]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Unused `with PG_Wire.Crypto;`, one 80-char line, and passing `Upd_Ch` as both `Challenge` (in) and `Updated_Challenge` (out) in the replay test.
- **Fix / Diff Summary:** Remove `with PG_Wire.Crypto;`, wrap line 365, and introduce `Upd_Ch2` for the replay call in `Test_Handoff`.
- **Outcome:** Re-running `alr -n test`.

### Iteration 9 — `Test_One_Time_Code` (comment line length)
- **Gate:** `test`
- **Check / Message:** `test_one_time_code.adb:364:80: (style) this line is too long: 80 [-gnatyM]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Comment line above rejection-sampling test was 80 chars (limit 79).
- **Fix / Diff Summary:** Wrap line 364 in `tests/src/test_one_time_code.adb`.
- **Outcome:** Re-running `alr -n test`.

### Iteration 10 — `Test_One_Time_Code.Test_Store` (missing `ParseComplete` / `BindComplete` frames in mock wire responses)
- **Gate:** `test`
- **Check / Message:** `FAIL: round-trip unconsumed row` (`raised PROGRAM_ERROR`)
- **Counterexample (if any):** `Test_Types`, `Test_Codes`, and `Test_Challenges` all passed.
- **Diagnosis:** The mock PostgreSQL Extended Query responses in `Test_Store` omitted the mandatory leading `ParseComplete` (`'1'`) and `BindComplete` (`'2'`) frames before `RowDescription` / `CommandComplete` / `ReadyForQuery`.
- **Fix / Diff Summary:** Prepend `Backend_Tag_Parse_Complete` and `Backend_Tag_Bind_Complete` frames to each mock PG Extended Query response in `Test_Store` (matching `app_session_management/tests/src/test_app_session_management.adb`).
- **Outcome:** Re-running `alr -n test`.

### Final Milestone — `one_time_code` Complete Crate (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (0 errors, 0 warnings, 0 style issues across all 6 library units: `One_Time_Code`, `Types`, `Codes`, `Challenges`, `Store`, `Handoff`).
- **GNATprove (`alr -n gnatprove -- --no-subprojects --level=2 --mode=all --warnings=error --checks-as-errors=on`):** **PASS — 2595/2595 checks proved** (1913 Initialization, 28 Non-Aliasing, 156 Run-time Checks [CVC5 98%, Z3 2%], 30 Assertions [CVC5 88%, Trivial 9%, Z3 3%], 131 Functional Contracts [CVC5 81%, Trivial 5%, Z3 13%, altergo 1%], 337 Termination; 2278 Flow / 317 Provers; 0 Justified, 0 Unproved; max steps 8822; no check > 1s; includes concrete `PG_OTP_Repository` and `PG_OTP_Single_Query` generic instantiations).
- **Test (`alr -n test`):** PASS (all 5 suites green: `Test_Types`, `Test_Codes`, `Test_Challenges`, `Test_Store`, `Test_Handoff`).
- **SPARK Gold & Sans-I/O Audit (`one_time_code/src/`):**
  - 11/11 `.ads`/`.adb` files declare `SPARK_Mode => On` (0 `SPARK_Mode Off`).
  - 0 `pragma Assume`, 0 `Unchecked_Conversion`, 0 `Unchecked_Access`.
  - 0 heap allocations (`new` appears only in one doc comment and the two generic instantiations `PG_OTP_Repository` and `PG_OTP_Single_Query`).
  - 0 OS/socket/clock/RNG/C bindings (`Ada.Containers`, `Unbounded_String`, `Interfaces.C`, `Ada.Calendar`, `Ada.Text_IO`, `GNAT.Sockets`, `Import`, `urandom`).
- **Upstream Cleanliness (`git status --short`):** Zero modifications to existing crates (only `one_time_code/` and `trajectory/one_time_code.md` added).


---

## Dependency Graph Simplification Milestone
- **Change:** Tightened `one_time_code/alire.toml` from 7 internal deps (`pg_wire`, `pg_data`, `app_session_management`, `http2`, `http2_router`, `json_binder`, `json_parser`) to 3 direct deps (`pg_wire`, `pg_data`, `app_session_management`), and dropped transitive `http2_router` / `app_auth` from the closure via `app_session_management`.
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (0 warnings).
- **GNATprove (`--level=2 --mode=all --warnings=error --checks-as-errors=on --no-subprojects`):** PASS — **3,076 / 3,076 checks proved**, 0 unproved, 0 justified, 0 `pragma Assume`.
- **Test (`alr -n test`):** PASS.


### Iteration (Decouple & split) — `Test_One_Time_Code`
- **Gate:** `test` (after library `build` PASS with 0 warnings, 0 errors)
- **Check / Message:** `test_one_time_code.adb:34:01: (style) multiple blank lines [-gnatyu]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Extra blank line after `Check` procedure when splitting out PG wire helpers and `Test_Store`/`Test_Handoff`.
- **Fix / Diff Summary:** Removed duplicate blank line in `one_time_code/tests/src/test_one_time_code.adb`.
- **Outcome:** Pending re-run.

### Milestone (Decoupled & Split) — `one_time_code` -> `crypto` only (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (0 warnings, 0 errors)
- **GNATprove (`--level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (**173/173 checks proved**, 0 unproved, 0 warnings)
- **Test (`alr -n test`):** PASS (`ALL ONE_TIME_CODE TESTS PASSED` — `Test_Types`, `Test_Codes`, `Test_Challenges`)
- **Decoupling:** Removed `One_Time_Code.Handoff` and all dependencies on `app_session_management`, `http2`, `pg_wire`, and `pg_data`; depends solely on `crypto`.
