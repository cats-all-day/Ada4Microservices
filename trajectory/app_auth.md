# Trajectory Log — `app_auth` (SPARK Gold Sans-I/O Authentication & Authorization)

Append-only engineering and formal verification log following `AGENTS.md`.
Every non-trivial compiler, prover, or test failure -> diagnosis -> fix cycle
is recorded here before modifying code.

---

## Environment Setup
- **Container:** `localhost/spark-ada-env:latest` inside WSL
  `podman-machine-default` (Ubuntu 24.04 LTS, Alire 2.1.0, FSF GNAT,
  GPRbuild, GNATprove 16.2.0 with Alt-Ergo, CVC5, Z3).
- **Staging:** Persistent Podman volume `aa_prove_cache` mounted at `/work`.
- **Gates:**
  - `alr -n build -- -gnatwae -gnatyg -gnat2022`
  - `alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on`
  - `alr -n exec -- gnatprove -P tests/app_auth_tests.gpr -u spark_auth_verify.ads --level=2 --mode=all --warnings=error --checks-as-errors=on`
  - `alr -n test`

---

## Hill-Climbing Iterations

### Iteration 1 — `App_Auth.Principal` (line length `-gnatyM`)
- **Gate:** `build`
- **Check / Message:** `app_auth-principal.ads:5:80: (style) this line is too long: 80 [-gnatyM]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Header comment line 5 was 80 characters, exceeding the 79-column `-gnatyg` limit.
- **Fix / Diff Summary:** Wrapped comment line 5 in `app_auth/src/app_auth-principal.ads` to <= 79 columns.
- **Outcome:** Re-running `app_auth` build, prove, and test gates.

### Iteration 2 — `App_Auth.Principal.Session_Provider` (flow warnings in instantiation)
- **Gate:** `gnatprove` (`tests/app_auth_tests.gpr -u spark_auth_verify.ads`)
- **Check / Message:**
  - `app_auth-principal-session_provider.adb:12:07: warning: initialization of "Subj" has no effect, in instantiation at spark_auth_verify.ads:54`
  - `app_auth-principal-session_provider.adb:13:07: warning: initialization of "Subj_OK" has no effect, in instantiation at spark_auth_verify.ads:54`
  - `app_auth-principal-session_provider.adb:14:07: warning: initialization of "Grants" has no effect, in instantiation at spark_auth_verify.ads:54`
  - `app_auth-principal-session_provider.adb:15:07: warning: initialization of "Grants_Found" has no effect, in instantiation at spark_auth_verify.ads:54`
- **Counterexample (if any):** N/A (flow analysis warning promoted to error by `--warnings=error`; crate itself proved 122/122 checks).
- **Diagnosis:** `Subj`, `Subj_OK`, `Grants`, and `Grants_Found` are unconditionally written by `out` parameters of `Extract_Subject` and `Lookup_Grants` before being read, so their default initializers are dead stores.
- **Fix / Diff Summary:** Removed redundant initializers on `Subj`, `Subj_OK`, `Grants`, and `Grants_Found` in `app_auth/src/app_auth-principal-session_provider.adb`.
- **Outcome:** Re-running `app_auth` build, prove, and test gates.

### Iteration 3 — `Test_App_Auth` (line length `-gnatyM`)
- **Gate:** `test`
- **Check / Message:** `test_app_auth.adb:218:80: (style) this line is too long: 81 [-gnatyM]`
- **Counterexample (if any):** N/A (`alr build` passed; `gnatprove` passed 122/122 crate checks and 155/155 harness checks).
- **Diagnosis:** Summary failure output line in `test_app_auth.adb` was 81 characters, exceeding the 79-column `-gnatyg` limit.
- **Fix / Diff Summary:** Wrapped line 218 in `app_auth/tests/src/test_app_auth.adb` to <= 79 columns.
- **Outcome:** Re-running `app_auth` test gate.

### Milestone — `app_auth` Complete
- `alr -n build -- -gnatwae -gnatyg -gnat2022`: **PASS** (0 warnings, 0 errors)
- `alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on`: **PASS** (**122/122 checks proved**, 0 `pragma Assume`, 0 `SPARK_Mode => Off`)
- `gnatprove -P tests/app_auth_tests.gpr -u spark_auth_verify.ads --level=2 --mode=all --warnings=error --checks-as-errors=on`: **PASS** (**155/155 checks proved**)
- `alr -n test`: **PASS** (`ALL APP_AUTH TESTS PASSED`)
