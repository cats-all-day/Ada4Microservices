# Trajectory Log — `http2_webserver` (SPARK Gold HTTP/2 Webserver)

Append-only engineering and formal verification log following `AGENTS.md`.
Every non-trivial compiler, prover, test, or `h2spec` failure -> diagnosis ->
fix cycle is recorded here before modifying code.

---

## Environment Setup
- **Container:** `localhost/spark-ada-env:latest` (Ubuntu 24.04 LTS, Alire 2.1.0,
  FSF GNAT 16.1.0, GPRbuild 26.0.1, GNATprove 16.2.0 with Alt-Ergo, CVC5, Z3).
- **Gates:**
  - `alr build -- -gnatwae -gnatyg -gnat2022`
  - `alr gnatprove -- --level=2 --mode=all --warnings=error`
  - `alr test`
  - Live `h2spec --strict` conformance suite

---

## Hill-Climbing Iterations

### Iteration 1 — `HTTP2_Webserver.Router.Format_Decimal`
- **Gate:** `test` (build of `tests/http2_webserver_tests.gpr`)
- **Check / Message:** `http2_webserver-router.adb:108:39: warning: condition is always True [-gnatwc]` (`pragma Loop_Invariant (Count < 11);` right after `while V > 0 and then Count < 11 loop`)
- **Counterexample (if any):** N/A
- **Diagnosis:** Putting `Count < 11` in both the `while` loop guard and the immediate `pragma Loop_Invariant` makes the invariant trivially implied by the guard under `-gnatwae`, and `http2_webserver-main.adb` did not yet `with` `Config` or `Router` so those units were not yet in the main project's closure.
- **Fix / Diff Summary:** Replace the `while` loop in `Format_Decimal` with a bounded `for I in 1 .. 11 loop` (`exit when V = 0;`) and `with` `HTTP2_Webserver.Config` and `HTTP2_Webserver.Router` in `http2_webserver-main.adb` so all M1 packages are built and proved by `alr build` and `alr gnatprove`.
- **Outcome:** `build` PASS, `test` PASS (`Test_Router`). `gnatprove` reported 1834/1837 proved, 3 unproved.

### Iteration 2 — `HTTP2_Webserver.Router.Copy_Static_Body_Chunk`
- **Gate:** `gnatprove`
- **Check / Message:**
  - `http2_webserver-router.adb:157:68: medium: array index check might fail` (`Index_Body (1 + Offset + I)`)
  - `http2_webserver-router.adb:161:69: medium: array index check might fail` (`Health_Body (1 + Offset + I)`)
  - `http2_webserver-router.adb:165:72: medium: array index check might fail` (`Not_Found_Body (1 + Offset + I)`)
- **Counterexample (if any):** Provers reached time limit before completing the proof.
- **Diagnosis:** `Static_Body_Length` was declared as an opaque function in `http2_webserver-router.ads` with only `Post => Static_Body_Length'Result <= Max_Static_Body_Size` (64), so `Copy_Static_Body_Chunk`'s precondition `Length <= Static_Body_Length (Kind) - Offset` did not expose the exact per-route bounds (31, 3, 10) to callers and proof contexts.
- **Fix / Diff Summary:** Expose `Index_Body_Len`, `Health_Body_Len`, and `Not_Found_Body_Len` constants and define `Static_Body_Length` as an expression function in `http2_webserver-router.ads` so its exact per-route lengths are transparent to GNATprove.
- **Outcome:** `build` PASS, `gnatprove` PASS (1837/1837 checks proved, 0 unproved), `test` PASS (`Test_Router`).

### Milestone 1 — `http2_webserver` Scaffold, `Config`, and `Router` (PASS)
- **Build (`alr build -- -gnatwae -gnatyg -gnat2022`):** PASS
- **GNATprove (`alr gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (1837/1837 checks proved, 0 unproved)
- **Test (`alr test`):** PASS (`Test_Router` covering GET `/`, HEAD `/health`, POST `/echo`, OPTIONS `*`, GET `/missing`, `Format_Decimal`, `Build_Response_Headers`, `Copy_Static_Body_Chunk`)
