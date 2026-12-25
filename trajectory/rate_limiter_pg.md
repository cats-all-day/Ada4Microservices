# Trajectory Log — `rate_limiter_pg`

Extracted PostgreSQL rate-limiter adapter (`Rate_Limiter_PG.Store`, `Rate_Limiter_PG.Backend`) from `rate_limiter` into a standalone Layer 2 crate depending on `rate_limiter` and `pg_data`.

### Iteration 1 — `Test_Rate_Limiter_PG`
- **Gate:** `test`
- **Check / Message:** `test_rate_limiter_pg.adb:673:54: error: missing "with Rate_Limiter.Limiter;"`
- **Counterexample (if any):** N/A
- **Diagnosis:** `Test_Postgres_Backend_Facade` instantiates `Rate_Limiter.Limiter` directly as `Standalone_Limiter`, requiring `with Rate_Limiter.Limiter;`.
- **Fix / Diff Summary:** Added `with Rate_Limiter.Limiter;` back to `rate_limiter_pg/tests/src/test_rate_limiter_pg.adb`.
- **Outcome:** Pending re-run.

### Milestone 1 — Standalone `rate_limiter_pg` Adapter Crate (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (0 warnings, 0 errors)
- **GNATprove Library (`--level=2 --mode=all --warnings=error --checks-as-errors=on -u rate_limiter_pg.ads rate_limiter_pg-store.adb`):** PASS (**293/293 checks proved**, 0 unproved, 0 warnings)
- **GNATprove Generic Harness (`tests/rate_limiter_pg_tests.gpr -u spark_rate_limiter_pg_verify.adb`):** PASS (**374/374 checks proved**, 0 unproved, 0 warnings)
- **Test (`alr -n test`):** PASS (`ALL RATE_LIMITER_PG TESTS PASSED` — 4/4 suites)
