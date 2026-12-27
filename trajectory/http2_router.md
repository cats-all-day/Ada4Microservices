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

### Iteration 12 — `HTTP2_Router.Session` (`Decode_Header`, `Max_Frame_Size_Val`, unused `with`)
- **Gate:** `build`
- **Check / Message:**
  - `http2_router-session.adb:423:10: error: "Decode_Frame_Header" is undefined`
  - `http2_router-session.adb:629,712: error: no selector "Max_Frame_Size" for type "Settings_State"`
  - `http2_router-session.ads:6,9: warning: unit "Interfaces" / "HTTP2.Streams" is not referenced in spec [-gnatwu]`
- **Counterexample (if any):** N/A
- **Diagnosis:** `HTTP2.Frames` exports function `Decode_Header (Input) return Frame_Header` and `HTTP2.Settings.Settings_State` names the field `Max_Frame_Size_Val`.
- **Fix / Diff Summary:** Switched to `HTTP2.Frames.Decode_Header` (also in `test_http2_router.adb`), switched to `Max_Frame_Size_Val`, removed unused `with Interfaces;` from `http2_router-session.ads`, and moved `with HTTP2.Streams;` to the body.
- **Outcome:** `build` PASS. `gnatprove` reported 3 flow warnings and 1 unproved VC (`Take_Pending_Request` postcondition).

### Iteration 13 — `HTTP2_Router.Session` (`Take_Pending_Request` VC blowup & flow warnings)
- **Gate:** `gnatprove`
- **Check / Message:**
  - `http2_router-session.adb:152:07`: `warning: initialization of "Body_L" has no effect`
  - `http2_router-session.adb:386..388, 429..431`: `warning: "Stat" is set by "Queue_GoAway" but not used after the call` / `statement has no effect` / `unused assignment` (followed by unconditional `Sess.Should_Close := True;`)
  - `http2_router-session.ads:153:19`: `medium: postcondition might fail, cannot prove Slot_Valid (Sess.Slots (I))` in `Take_Pending_Request` (provers reached time and memory limit).
- **Counterexample (if any):** N/A
- **Diagnosis:**
  1. `Body_L` is initialized in every branch of `Send_Builtin_Response`.
  2. Redundant `if not Is_OK (Stat) then Sess.Should_Close := True; end if;` immediately before unconditional `Sess.Should_Close := True;` left `Stat` effectively unused.
  3. In `Take_Pending_Request`, unrolling the 8-slot search loop around the array-copy loop inflated the VC for `Session_Valid` and hit the prover memory limit.
- **Fix / Diff Summary:**
  1. Removed `:= 0` from `Body_L` in `Send_Builtin_Response`.
  2. Closed `Sess.Conn.State := Closed;` when `Queue_GoAway` returns an error (before setting `Sess.Should_Close := True;`).
  3. Separated slot search (`Find_Pending_Slot` helper) from the single-slot body copy and phase transition in `Take_Pending_Request` (keeping `pragma Assert (Slot_Valid (Sess.Slots (Slot)))`).
- **Outcome:** `build` PASS, `gnatprove` (lib) PASS (**4807/4807 checks proved**), `gnatprove` (verify) PASS (**5050/5050 checks proved**). `test` failed on one unqualified enum literal.

### Iteration 14 — `Test_HTTP2_Router.Test_Session_E2E` (`Client` visibility)
- **Gate:** `test`
- **Check / Message:** `test_http2_router.adb:1074:24: error: "Client" is not visible (non-visible declaration at http2-types.ads:30)`
- **Counterexample (if any):** N/A
- **Diagnosis:** `HTTP2.Types` is `with`ed without `use`.
- **Fix / Diff Summary:** Qualified `Client` as `HTTP2.Types.Client` in `Initialize (Cli, HTTP2.Types.Client)`.
- **Outcome:** Re-running `test` gate.

### Iteration 15 — `Test_HTTP2_Router.Test_Session_E2E` (unused `use`)
- **Gate:** `test`
- **Check / Message:** `test_http2_router.adb:792:07: warning: use clause for package "JSON_Glue" has no effect [-gnatwu]`
- **Counterexample (if any):** N/A
- **Diagnosis:** `JSON_Glue` entities were not directly referenced inside `Test_Session_E2E`.
- **Fix / Diff Summary:** Removed unused `use HTTP2_Router.JSON_Glue;` from `Test_Session_E2E`.
- **Outcome:** Re-running `test` gate.

### Milestone 4 — `HTTP2_Router.Session` & End-to-End HTTP/2 Wire Tests (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (`0.78s`, 0 warnings/errors)
- **GNATprove (library `http2_router.gpr`, `--level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (**4807/4807 checks proved**, 0 errors, 0 warnings, 0 `pragma Assume`)
- **GNATprove (generic instantiations `spark_router_verify.ads`):** PASS (**5050/5050 checks proved**, 0 errors, 0 warnings, 0 `pragma Assume`)
- **Test (`alr -n test`):** PASS (`Test_Types_And_Head`, `Test_Dispatch`, `Test_Health`, `Test_Static_Files`, `Test_JSON_Glue`, `Test_Session_E2E` — `ALL TESTS PASSED`)
- **Anti-Cheating / Sans-I/O Audit (`http2_router/src/`):** 0 `pragma Assume`, 0 `Unchecked_Conversion`, 0 `Unchecked_Access`, 0 `SPARK_Mode (Off)`, 0 heap allocators, 0 sockets/file I/O/C bindings.

---



















## Milestone 5 — Authentication & Authorization (`app_auth` Integration & `Route_Auth_Policy`)

### Iteration 16 — `Spark_Router_Verify.Dispatch_Protected_Write` (unused assignment)
- **Gate:** `gnatprove` (`tests/http2_router_tests.gpr -u spark_router_verify.ads`)
- **Check / Message:** `spark_router_verify.adb:197:16: warning: unused assignment` (`Headers := HTTP2.HPACK.Empty_Field_List;`)
- **Counterexample (if any):** N/A (`http2_router` library build passed in `0.96s`; `http2_router` crate proved **4841/4841 checks** with 0 errors and 0 warnings).
- **Diagnosis:** Every return path in `Dispatch_Protected_Write` unconditionally writes `Headers` via `Build_Auth_Error_Response` or `Build_Basic_Response_Headers`, so the initial assignment to `Empty_Field_List` is a dead store (promoted to error by `--warnings=error`).
- **Fix / Diff Summary:** Removed redundant `Headers := HTTP2.HPACK.Empty_Field_List;` in `http2_router/tests/src/spark_router_verify.adb`.
- **Outcome:** Re-running `spark_router_verify.ads` proof and `alr -n test`.

### Iteration 17 — `Test_HTTP2_Router.Test_Auth_Policy_And_Dispatch` (line length `-gnatyM`)
- **Gate:** `test`
- **Check / Message:**
  - `test_http2_router.adb:1221:80: (style) this line is too long: 80 [-gnatyM]`
  - `test_http2_router.adb:1242:80: (style) this line is too long: 80 [-gnatyM]`
- **Counterexample (if any):** N/A (`spark_router_verify.ads` proved **5123/5123 checks**, 0 errors, 0 warnings).
- **Diagnosis:** Two lines in `Test_Auth_Policy_And_Dispatch` were 80 characters, exceeding the 79-column `-gnatyg` limit.
- **Fix / Diff Summary:** Wrapped lines 1221 and 1242 in `http2_router/tests/src/test_http2_router.adb` to <= 79 columns.
- **Outcome:** Re-running `http2_router` test gate.

### Iteration 18 — `Spark_Router_Verify` (redundant `with Interfaces;` in body `-gnatwr`)
- **Gate:** `test`
- **Check / Message:** `spark_router_verify.adb:3:06: warning: redundant with clause in body [-gnatwr]`
- **Counterexample (if any):** N/A
- **Diagnosis:** `with Interfaces;` was added to `spark_router_verify.ads` for `Router_Timestamp`, making the existing `with Interfaces;` in `spark_router_verify.adb` redundant under `-gnatwae`.
- **Fix / Diff Summary:** Removed redundant `with Interfaces;` from `http2_router/tests/src/spark_router_verify.adb`.
- **Outcome:** Re-running `spark_router_verify.ads` proof and `http2_router` test gate.

### Milestone 5 — `app_auth` Integration & `Route_Auth_Policy` (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (`0.96s`, 0 warnings/errors)
- **GNATprove (library `http2_router.gpr`, `--no-subprojects --level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (**4841/4841 checks proved**, 0 errors, 0 warnings, 0 `pragma Assume`)
- **GNATprove (generic instantiations `spark_router_verify.ads`, covering `Lookup_Grants(Subject)`, `Route_Auth_Policy`, `401`/`403` mapping, and `Pre` / `Grant_Witness` checks):** PASS (**5123/5123 checks proved**, 0 errors, 0 warnings, 0 `pragma Assume`)
- **Test (`alr -n test`):** PASS (`Test_Types_And_Head`, `Test_Dispatch`, `Test_Health`, `Test_Static_Files`, `Test_JSON_Glue`, `Test_Auth_Policy_And_Dispatch`, `Test_Session_E2E` — `ALL TESTS PASSED`)
- **Anti-Cheating / Sans-I/O Audit (`app_auth/src/` & `http2_router/src/`):** 0 `pragma Assume`, 0 `Unchecked_Conversion`, 0 `Unchecked_Access`, 0 `SPARK_Mode (Off)` / `SPARK_Mode => Off`, 0 heap allocators, 0 sockets/file I/O/wall-clock syscalls/C bindings.

---

## Milestone 6 — Static File Removal & Three-Phase Route Pipeline

- **Static File Removal:** Deleted `HTTP2_Router.Static_Files` (`src/http2_router-static_files.ads`/`.adb`), removed `Target_Static_Prefix` from `HTTP2_Router.Dispatch.Route_Target_Kind`, removed unused static-streaming chunk constants from `HTTP2_Router.Types`, and updated `Test_HTTP2_Router` to verify unmatched `/static/...` paths return clean `404 Not Found`.
- **Three-Phase Route Pipeline (`HTTP2_Router.Pipeline` & `HTTP2_Router.Pipeline.Runner`):**
  - Added statically bounded `Before_Auth_Chain` (`0 .. 8` steps), explicit fail-closed `During_Auth : Route_Auth_Policy` (default `Auth_Deny_By_Default`), and `After_Auth_Chain` (`0 .. 8` steps) into `Route_Pipeline`, embedded directly into `Route_Entry` and `Match_Result`.
  - Added generic `HTTP2_Router.Pipeline.Runner` enforcing and formally proving `Pipeline_Ordering_Valid`: `before_auth` runs before any identity lookup and short-circuits on error; `during_auth` always runs fail-closed and short-circuits on `401`/`403`; `after_auth` runs only after `during_auth` allows (with verified `Authenticated_Principal` or explicit `Public_Route_Policy`); handler runs only after all three phases succeed.
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (`1.16s`, 0 warnings, 0 errors)
- **GNATprove (library `http2_router.gpr`, `--level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (**4977/4977 checks proved**, 0 unproved, 0 warnings, 0 `pragma Assume`)
- **GNATprove (generic instantiations `spark_router_verify.ads`, including `Demo_Pipeline_Runner`):** PASS (**5309/5309 checks proved**, 0 unproved, 0 warnings, 0 `pragma Assume`)
- **Test (`alr -n test`):** PASS (`Test_Types_And_Head`, `Test_Dispatch`, `Test_Health`, `Test_JSON_Glue`, `Test_Auth_Policy_And_Dispatch`, `Test_Three_Phase_Pipeline`, `Test_Session_E2E` — `ALL TESTS PASSED`)

---

## Post-Demo Enhancements (`Request_Head.Query`, Split-Phase `Pipeline.Runner`, `JSON_Glue.Append_Extra_Headers`)

### Iteration 1 — `http2_router` (`Session` aggregates & line length)
- **Gate:** `build`
- **Check / Message:**
  - `http2_router-json_glue.adb:197:80: (style) this line is too long: 80 [-gnatyM]`
  - `http2_router-session.ads:40,85`: `no value supplied for component "Query" / "Query_Too_Long"`
- **Counterexample (if any):** N/A
- **Diagnosis:** Adding `Query` and `Query_Too_Long` to `Request_Head` required updating the two explicit `Request_Head` aggregates in `HTTP2_Router.Session`.
- **Fix / Diff Summary:** Wrapped line 197 in `http2_router-json_glue.adb` and added `Query`/`Query_Too_Long` defaults to `HTTP2_Router.Session`.
- **Outcome:** Re-running `http2_router` build, `gnatprove`, and `test`.

### Milestone — Post-Demo Enhancements (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS.
- **GNATprove (`--level=2 --mode=all --warnings=error --checks-as-errors=on --no-subprojects`):** PASS (**1,885 / 1,885 checks proved**).
- **Test (`alr -n test`):** PASS.

---

## v3 Roadmap — Compact `Field_List` Arena & `HTTP2_Router.Params` (Path/Query Parameters)

### Iteration 18 — `HTTP2_Router.Session` & `HTTP2_Router.Params`
- **Gate:** `build`
- **Check / Message:**
  - `http2_router-session.ads:53:09, 100:09: error: no value supplied for component "Params"`
  - `http2_router-params.adb:26:18: error: function cannot have parameter of mode "out" or "in out" in SPARK [E0015]`
  - `http2_router-params.adb:48, 105, 162, 246: (style) subprogram body has no previous spec [-gnatys]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Adding `Params : Path_Params` to `Match_Result` requires updating `Match_Result` aggregates in `http2_router-session.ads`. In `http2_router-params.adb`, `Hex_Digit_Value` used a SPARK-illegal `out` parameter on a function, and local helpers lacked forward declarations under `-gnatys`.
- **Fix / Diff Summary:** Added `Params => Empty_Path_Params` in `http2_router-session.ads`, split `Hex_Digit_Value` into pure `Is_Hex_Digit` + `Hex_Digit_Value`, and added forward declarations for all local helpers in `http2_router-params.adb`.
- **Outcome:** Re-running `build`, `gnatprove`, and `test`.

### Iteration 19 — `HTTP2_Router.Types.Build_Basic_Response_Headers` & `Build_Method_Not_Allowed_Headers`
- **Gate:** `gnatprove` (`--no-subprojects --level=2 --mode=all --warnings=error --checks-as-errors=on`)
- **Check / Message:**
  - `http2_router-types.ads:259:28: medium: postcondition might fail, cannot prove Fields.Arena_Len <= 68 + Content_Type'Length`
  - `http2_router-types.ads:268:28: medium: postcondition might fail, cannot prove Fields.Arena_Len <= 137 + Content_Type'Length`
- **Counterexample (if any):** Exact byte sum is `(":status":7+3) + ("content-type":12+Content_Type'Length) + ("content-length":14+<=20) + ("server":6+18) = 80 + Content_Type'Length` (and `+ ("allow":5+<=64) = 149 + Content_Type'Length`).
- **Diagnosis:** Initial upper bound omitted the 12-byte `"content-type"` header name length (`68` instead of `80`, and `137` instead of `149`).
- **Fix / Diff Summary:** Corrected exact postcondition bounds to `80 + Content_Type'Length` and `149 + Content_Type'Length` in `http2_router-types.ads`.
- **Outcome:** Re-running `build`, `gnatprove`, and `test`.

### Iteration 20 — `HTTP2_Router.Params.Match_And_Extract` (flow warnings)
- **Gate:** `gnatprove` (`--no-subprojects --level=2 --mode=all --warnings=error --checks-as-errors=on`)
- **Check / Message:**
  - `http2_router-params.adb:252, 253: warning: initialization of "Pat_Pos"/"Req_Pos" has no effect`
  - `http2_router-params.adb:301..340: warning: unused assignment / statement has no effect, in call inlined at http2_router-params.adb:360`
- **Counterexample (if any):** N/A (0 unproved checks across all `http2_router` units)
- **Diagnosis:** `Pat_Pos`/`Req_Pos` were initialized to `1` then overwritten with `2`. `Match_And_Extract` lacked a contract so GNATprove inlined it into `Path_Matches_Template` where `Ignored` was unused.
- **Fix / Diff Summary:** Removed redundant initializers on `Pat_Pos`/`Req_Pos`, added `Post => (if not Matched then Params.Count = 0)` on `Match_And_Extract` for modular analysis, and checked `Ignored.Count <= Max_Path_Params` in `Path_Matches_Template`.
- **Outcome:** Re-running `build`, `gnatprove`, and `test`.

### Milestone (v3) — Compact `Field_List` Arena + `HTTP2_Router.Params` (Path & Query Parameters) (PASS)
- **Changes:** Adapted `HTTP2_Router.Types` and `JSON_Glue` (zero-copy arena slice append in `Append_Extra_Headers` and exact `Arena_Len` postconditions) to the compact 16 KB `Field_List` arena. Added pure SPARK Gold `HTTP2_Router.Params` (`Match_Template` `/api/items/:id` path-parameter extraction and `key=value` `%XX` query-parameter parsing on `Request_Head.Query`) integrated into `HTTP2_Router.Dispatch.Match_Route`.
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (0 warnings/errors)
- **GNATprove (`--no-subprojects --level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (**4,022 / 4,022 checks proved**, 0 unproved, 0 justified)
- **Test (`alr -n test`):** PASS (including `Test_Path_And_Query_Params`)
