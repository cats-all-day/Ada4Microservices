# Trajectory Log — `http2_router` (SPARK Gold Sans-I/O HTTP/2 Router)

Append-only engineering and formal verification log following `AGENTS.md`.
Every non-trivial compiler, prover, or test failure -> diagnosis -> fix cycle
is recorded here before modifying code.

---

## Environment Setup
- **Container:** `localhost/spark-ada-env:latest` inside WSL
  `podman-machine-default` (Ubuntu 24.04 LTS, Alire 2.1.0, FSF GNAT,
  GPRbuild, GNATprove 16.2.0 with Alt-Ergo, CVC5, Z3).
- **Staging:** Persistent Podman volume `hr_prove_cache` mounted at `/work`
  so relative pins (`../http2`, `../json_binder`, `../json_parser`) resolve
  and upstream proof artifacts stay cached across runs.
- **Gates:**
  - `alr -n build -- -gnatwae -gnatyg -gnat2022`
  - `alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on`
  - `alr -n exec -- gnatprove -P tests/http2_router_tests.gpr -u spark_router_verify.ads --level=2 --mode=all --warnings=error --checks-as-errors=on` (from Milestone 3 onward)
  - `alr -n test`

---

## Hill-Climbing Iterations

### Iteration 1 — `alire.toml` manifest
- **Gate:** `build`
- **Check / Message:** `ERROR: Loading release from manifest: alire.toml: description: Description string is too long (must be no more than 72)`
- **Counterexample (if any):** N/A
- **Diagnosis:** The `description` field was 95 characters, exceeding Alire's 72-character limit.
- **Fix / Diff Summary:** Shortened `description` in `http2_router/alire.toml` to 65 characters.
- **Outcome:** Re-running Milestone 1 gates.

### Iteration 2 — Milestone 1 style line length (`-gnatyM`)
- **Gate:** `build`
- **Check / Message:** `http2_router.ads:1:80: (style) this line is too long: 80 [-gnatyM]` (also lines >= 80 cols in `http2_router-types.ads:39`, `http2_router-types.adb:338`, `test_http2_router.adb:62,170,186`).
- **Counterexample (if any):** N/A
- **Diagnosis:** Several lines were 80–82 characters, violating the 79-column `-gnatyg` limit.
- **Fix / Diff Summary:** Wrapped all 6 lines to <= 79 columns.
- **Outcome:** Re-running Milestone 1 gates.

### Iteration 3 — `HTTP2_Router.Types` & `HTTP2_Router.Dispatch` (`Pure` aggregates & visibility)
- **Gate:** `build`
- **Check / Message:**
  - `http2_router-types.ads:191,195`: `error: non-static constant in preelaborated unit` (`Empty_Path`, `Empty_Header_Text` referenced inside `Empty_Request_Head` aggregate).
  - `http2_router-dispatch.ads:39,41,54`: `error: non-static constant in preelaborated unit` (`Empty_Path`, `Empty_Route`).
  - `http2_router-dispatch.ads:99,102,103`: `error: operator for type "Interfaces.Unsigned_8" is not directly visible`.
  - `http2_router-dispatch.adb:127`: `error: "Interfaces" is not visible`.
- **Counterexample (if any):** N/A
- **Diagnosis:** In Ada `Pure`/preelaborated units, a composite constant cannot reference another composite constant in its initializer (RM 10.2.1), and `HTTP2_Router.Dispatch` lacked `with Interfaces; use type Interfaces.Unsigned_8;`.
- **Fix / Diff Summary:** Inlined composite aggregate literals inside `Empty_Request_Head`, `Empty_Route`, and `Empty_Route_Table`, and added `with Interfaces;` (`use type Interfaces.Unsigned_8;`) to `http2_router-dispatch.ads`.
- **Outcome:** Re-running Milestone 1 gates.

### Iteration 4 — `HTTP2_Router.Dispatch.Add_Route` (`-gnatwc`)
- **Gate:** `build`
- **Check / Message:** `http2_router-dispatch.adb:16:22: warning: can never be greater than, could replace by "=" [-gnatwc]`
- **Counterexample (if any):** N/A
- **Diagnosis:** `Table.Count` has subtype `Route_Count_Type` (`0 .. Max_Routes`).
- **Fix / Diff Summary:** Replaced `Table.Count >= Max_Routes` with `Table.Count = Max_Routes`.
- **Outcome:** Re-running Milestone 1 gates.

### Iteration 5 — `HTTP2_Router.Types.Make_Path` & `Make_Header_Text` (overflow on `S'First + I - 1`)
- **Gate:** `gnatprove`
- **Check / Message:**
  - `http2_router-types.adb:139:59: medium: overflow check might fail, cannot prove upper bound for S'First + I`
  - `http2_router-types.adb:152:59: medium: overflow check might fail, cannot prove upper bound for S'First + I`
  - (All other Milestone 1 checks — including `HTTP2_Router.Dispatch.Match_Route` `Contract_Cases` — proved with 0 errors and 0 warnings; upstream `json_parser`, `json_binder`, and `http2` proved cleanly and cached in `hr_prove_cache`.)
- **Counterexample (if any):** Provers timed out because for an unconstrained `String`, `S'First + I` can overflow 32-bit `Integer` before `- 1` is evaluated when `S'Last = Positive'Last`.
- **Diagnosis:** Left-associative `(S'First + I) - 1` overflows at the upper bound of `Positive`, whereas `S'First + (I - 1)` is bounded by `S'Last`.
- **Fix / Diff Summary:** Parenthesized `S'First + (I - 1)` in `Make_Path` and `Make_Header_Text` (specs and bodies) and in `Copy_String_To_HTTP2` / `Format_Allow_Header` where similar `First + I` patterns exist.
- **Outcome:** `build` PASS, `gnatprove` PASS (**4333/4333 checks proved**, 0 errors, 0 warnings, 0 `pragma Assume`). `test` failed on style/unused clause.

### Iteration 6 — `Test_HTTP2_Router` (`-gnatwu`, `-gnatys`)
- **Gate:** `test`
- **Check / Message:**
  - `test_http2_router.adb:12:04: warning: use clause for type "Interfaces.Unsigned_8" has no effect [-gnatwu]`
  - `test_http2_router.adb:16,24,110:04: (style) subprogram body has no previous spec [-gnatys]`
- **Counterexample (if any):** N/A
- **Diagnosis:** `Unsigned_8` operators were unused in Milestone 1 tests, and nested procedures lacked forward specs required by `-gnatys` inside `-gnatyg`.
- **Fix / Diff Summary:** Removed unused `use type Interfaces.Unsigned_8;` (and `Unsigned_64` if unused) and added forward declarations for `Check`, `Test_Types_And_Head`, and `Test_Dispatch`.
- **Outcome:** Re-running `test` gate.

### Milestone 3 — `JSON_Glue`, `JSON_Endpoint`, and `Spark_Router_Verify` (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS
- **GNATprove (library `http2_router.gpr`, `--level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (4612/4612 checks proved, 0 errors, 0 warnings, 0 `pragma Assume`)
- **GNATprove (generic instantiations `spark_router_verify.ads`):** PASS (4855/4855 checks proved, 0 errors, 0 warnings, 0 `pragma Assume`)
- **Test (`alr -n test`):** PASS (`Test_Types_And_Head`, `Test_Dispatch`, `Test_Health`, `Test_Static_Files`, `Test_JSON_Glue`)

---


### Milestone 1 — `http2_router` Scaffold, `Types`, and `Dispatch` (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS
- **GNATprove (`--level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (4333/4333 checks proved, 0 errors, 0 warnings, 0 `pragma Assume`)
- **Test (`alr -n test`):** PASS (`Test_Types_And_Head`, `Test_Dispatch`)

---

### Iteration 7 — `HTTP2_Router.Static_Files` (`Default_Web_Assets_Config` & `Extension_Matches`)
- **Gate:** `gnatprove`
- **Check / Message:**
  - `http2_router-static_files.adb:69..77`: `warning: "OK" is set by "Add_Allowed_Extension" but not used after the call` (treated as errors under `--warnings=error`).
  - `http2_router-static_files.adb:114:32: medium: overflow check might fail, cannot prove upper bound for Last_Dot + 1` (provers timed out).
  - (All other checks in `HTTP2_Router.Health` and `HTTP2_Router.Static_Files` — including the entire `Decode_And_Validate_Relative` dot-segment/traversal/null-byte proof and `Build_Stream_Descriptor`/`Next_Chunk_Plan` — proved on the first attempt.)
- **Counterexample (if any):** N/A
- **Diagnosis:**
  1. `Default_Web_Assets_Config` overwrote `OK` across 10 sequential `Add_Allowed_Extension` calls without checking intermediate values.
  2. `Last_Dot` and `Last_Slash` in `Extension_Matches` were declared as `Natural` instead of `Path_Length_Type`, so the loop did not carry `Last_Dot <= Rel.Length` to `Last_Dot + 1`.
- **Fix / Diff Summary:**
  1. Populated `Cfg.Allowed_Extensions (1 .. 10)` directly with `Cfg.Allowed_Ext_Count := 10` in `Default_Web_Assets_Config`.
  2. Tightened `Last_Slash` and `Last_Dot` to `Path_Length_Type` in `Extension_Matches`.
- **Outcome:** Re-running Milestone 2 gates.

### Milestone 2 — `HTTP2_Router.Health` and `HTTP2_Router.Static_Files` (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS
- **GNATprove (`--level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (4584/4584 checks proved, 0 errors, 0 warnings, 0 `pragma Assume`)
- **Test (`alr -n test`):** PASS (`Test_Types_And_Head`, `Test_Dispatch`, `Test_Health`, `Test_Static_Files`)

---

### Iteration 8 — `HTTP2_Router.JSON_Glue` (`Pure` categorization & `Status_OK` ambiguity)
- **Gate:** `build`
- **Check / Message:**
  - `http2_router-json_glue.adb:4:06: error: cannot depend on "Codec" (wrong categorization); pure unit cannot depend on non-pure unit`
  - `http2_router-json_glue.adb:68:22: error: "Status_OK" is not visible; multiple use clauses cause hiding` (`http2-types.ads:191` vs `json_binder-types.ads:38`).
- **Counterexample (if any):** N/A
- **Diagnosis:** `JSON_Binder.Codec` is not categorized as `Pure`, and `use HTTP2.Types;` plus `use JSON_Binder.Types;` both export `Status_OK`.
- **Fix / Diff Summary:** Removed `Pure` from `HTTP2_Router.JSON_Glue` (matching `JSON_Binder.Endpoint` and `HTTP2_Router.JSON_Endpoint`) and qualified `JSON_Binder.Types.Status_OK` in `Check_JSON_Request_Preconditions`.
- **Outcome:** `build` PASS, `gnatprove` (library) PASS (0 errors, 0 warnings, 0 unproved checks). `spark_router_verify.adb` failed to parse due to mismatched `JSON_Binder.Decoder` helper signatures.

### Iteration 9 — `Spark_Router_Verify.Decode_Create_Item`
- **Gate:** `gnatprove` (`spark_router_verify.ads`)
- **Check / Message:**
  - `spark_router_verify.adb:44:13`: `error: "Field_Key_Equals" is undefined`
  - `spark_router_verify.adb:45,54:13`: `error: missing argument for parameter "Key_Span" in call to "Mark_Field_Seen"`
  - `spark_router_verify.adb:64:13`: `error: missing argument for parameter "Status" in call to "Handle_Unknown_Field"`
  - `spark_router_verify.adb:71:07`: `error: too many arguments in call to "End_Object"`
- **Counterexample (if any):** N/A
- **Diagnosis:** Used guessed helper names/argument orders instead of `JSON_Binder.Decoder`'s actual API (`Key_Equals`, `Mark_Field_Seen (Tracker, Idx, Input, State, Key_Span, Status)`, `Handle_Unknown_Field (Input, State, Key_Span, Status)`, and `Validate_Required_Fields (Tracker, Input, State, Status)`).
- **Fix / Diff Summary:** Updated `Decode_Create_Item` in `tests/src/spark_router_verify.adb` to match `JSON_Binder.Decoder`'s exact signatures.
- **Outcome:** `gnatprove` (verify) proved all VCs with 0 unproved checks; 1 flow warning remained in `HTTP2_Router.JSON_Endpoint`.

### Iteration 10 — `HTTP2_Router.JSON_Endpoint.Invoke_Head` (redundant init warning)
- **Gate:** `gnatprove` (`spark_router_verify.ads`)
- **Check / Message:** `http2_router-json_endpoint.adb:76:07: warning: initialization of "Req_Buf" has no effect, in instantiation at spark_router_verify.ads:63` (`--warnings=error`).
- **Counterexample (if any):** N/A
- **Diagnosis:** `Copy_HTTP2_To_JSON` has `Dst : out` and initializes `Dst := [others => 0]`, making the default initialization on `Req_Buf` dead.
- **Fix / Diff Summary:** Removed `:= [others => 0]` from `Req_Buf` declaration in `http2_router-json_endpoint.adb`.
- **Outcome:** `build` PASS, `gnatprove` (lib) PASS (**4612/4612 checks proved**), `gnatprove` (verify) PASS (**4855/4855 checks proved**). `test` failed on 3 warnings in `test_http2_router.adb`.

### Iteration 11 — `Test_HTTP2_Router.Test_JSON_Glue` warnings
- **Gate:** `test`
- **Check / Message:**
  - `test_http2_router.adb:499:07: (style) subprogram body has no previous spec [-gnatys]` (`To_Octets`)
  - `test_http2_router.adb:509:07: warning: variable "Small_B" is read but never assigned [-gnatwv]`
  - `test_http2_router.adb:712:39: warning: condition is always True [-gnatwc]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Nested helper lacked forward spec, and placeholder `Small_B` check compared a constant to itself.
- **Fix / Diff Summary:** Added forward spec for `To_Octets`, removed `Small_B`, and replaced the placeholder check with a real `Build_JSON_Error_Response` test verifying both body output and `Head_Only => True`.
- **Outcome:** Re-running `test` gate.

### Milestone 3 — `JSON_Glue`, `JSON_Endpoint`, and `Spark_Router_Verify` (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS
- **GNATprove (library `http2_router.gpr`, `--level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (4612/4612 checks proved, 0 errors, 0 warnings, 0 `pragma Assume`)
- **GNATprove (generic instantiations `spark_router_verify.ads`):** PASS (4855/4855 checks proved, 0 errors, 0 warnings, 0 `pragma Assume`)
- **Test (`alr -n test`):** PASS (`Test_Types_And_Head`, `Test_Dispatch`, `Test_Health`, `Test_Static_Files`, `Test_JSON_Glue`)

---













