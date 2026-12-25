# Trajectory Log — `one_time_code_pg`

Extracted PostgreSQL OTP persistence adapter (`One_Time_Code_PG.Store`, `PG_OTP_Repository`, `PG_OTP_Single_Query`, and self-contained `TIMESTAMPTZ` helpers) from `one_time_code` into a standalone Layer 2 crate depending only on `one_time_code` and `pg_data`.

### Iteration 1 — `One_Time_Code_PG.Store`
- **Gate:** `build`
- **Check / Message:** `one_time_code_pg-store.adb:2:01: (style) multiple blank lines [-gnatyu]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Removing `with Interfaces; with App_Session_Management.Store;` left two consecutive blank lines at the top of `one_time_code_pg-store.adb`.
- **Fix / Diff Summary:** Removed the extra blank line at line 2 of `one_time_code_pg/src/one_time_code_pg-store.adb`.
- **Outcome:** Pending re-run.

### Iteration 2 — `Test_One_Time_Code_PG`
- **Gate:** `test` (after library `build` PASS with 0 warnings, 0 errors)
- **Check / Message:** Unused `One_Time_Code.Codes`, `use type Interfaces.Integer_16`, and `Secret_Equals` in `test_one_time_code_pg.adb` (`-gnatwu` under `-gnatwae`).
- **Counterexample (if any):** N/A
- **Diagnosis:** Helpers/imports only needed by `Test_Codes` / `Test_Challenges` remained in `test_one_time_code_pg.adb` after splitting `Test_Store`.
- **Fix / Diff Summary:** Removed `with One_Time_Code.Codes;`, `use type Interfaces.Integer_16;`, and `Secret_Equals` from `one_time_code_pg/tests/src/test_one_time_code_pg.adb`.
- **Outcome:** Pending re-run.

### Milestone 1 — Standalone `one_time_code_pg` Adapter Crate (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (0 warnings, 0 errors)
- **GNATprove (`--level=2 --mode=all --warnings=error --checks-as-errors=on -u one_time_code_pg.ads one_time_code_pg-store.adb`):** PASS (**382/382 checks proved**, 0 unproved, 0 warnings)
- **Test (`alr -n test`):** PASS (`ALL ONE_TIME_CODE_PG TESTS PASSED` — `Test_Store`)
