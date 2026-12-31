# Trajectory Log — `meta_e2e_testing` (Compose E2E vs Real PostgreSQL 19)

Append-only engineering log following `AGENTS.md`.
Every non-trivial compose, container, wire-protocol, or E2E test failure -> diagnosis -> fix cycle is recorded here before modifying files.

---

## Scope & Environment
- **Target:** Reproducible Compose-based E2E integration test running `http2_webserver` against real `docker.io/library/postgres:19` (both TCP and Cloud SQL-style `/run/postgresql` `AF_UNIX` paths).
- **Constraint:** Zero modifications to the 9 pure Sans-I/O library crates.
- **Host:** Windows 11 + `podman` 5.6.2 (`podman-machine-default` WSL2 VM) + external `docker-compose.exe` v5.8.0 + Python 3.13 (stdlib only).
- **Files created:**
  - `meta_e2e_testing/Containerfile`
  - `meta_e2e_testing/public/index.txt`
  - `meta_e2e_testing/compose.yaml`
  - `meta_e2e_testing/test_pg19_e2e.py`
  - `meta_e2e_testing/README.md`

---

## Hill-Climbing Iterations

### Iteration 1 — `http2_webserver` TCP startup before `postgres` DNS resolves (`Phase 1`)
- **Gate:** `e2e` (`meta_e2e_testing/test_pg19_e2e.py`, Phase 1)
- **Check / Message:**
  - `RuntimeError: Timed out waiting for h2c on 127.0.0.1:18080: timed out`
  - `ada4m_pg19_e2e-http2_webserver-1` exited with code `1` and logged:
    `raised GNAT.SOCKETS.HOST_ERROR : [2] Try again: postgres`
  - Meanwhile `ada4m_pg19_e2e-http2_webserver_unix-1` (`AF_UNIX`) stayed up and returned `/healthz` `200 {"status":"alive"}` and `/readyz` `503 {"status":"not_ready","pool_ready":false,"backend_ready":false,"shutting_down":false,"active_connections":1,"max_connections":32,"available_pool_slots":0}`.
- **Counterexample (if any):** `PGHOST=postgres` resolved via `GNAT.Sockets.Get_Host_By_Name` before the `postgres` container existed on the Compose network.
- **Diagnosis:** In `http2_webserver/src/http2_webserver-posix.adb:197-257`, `Resolve_IPv4` only handles `when Socket_Error =>`. When DNS lookup fails transiently (`TRY_AGAIN`) or fails to resolve (`HOST_NOT_FOUND`), `GNAT.Sockets.Get_Host_By_Name` raises `GNAT.Sockets.Host_Error`, which is unhandled and terminates the server instead of returning `OK := False` so `PG_Driver` can stay alive (`/readyz` = `503`) and retry after `Reconnect_Backoff`.
- **Fix / Diff Summary:** Pending decision (fixing `http2_webserver-posix.adb` is outside `meta_e2e_testing/` though outside the 9 forbidden Sans-I/O library crates).
- **Outcome:** FAIL (blocked on Phase 1 TCP pre-PG startup check; Unix socket path passed Phase 1 pre-PG `/healthz=200` and `/readyz=503`).

### Iteration 2 — `meta_e2e_testing/test_pg19_e2e.py` (`runner.psql` hung waiting for password)
- **Gate:** `e2e` (`meta_e2e_testing/test_pg19_e2e.py`, Phase 1 post-readiness check)
- **Check / Message:**
  - Both TCP and Unix servers PASSED `/healthz=200`, `/readyz=503` pre-PG, and transitioned `/readyz -> 200` with `available_pool_slots=1` once `postgres:19` became healthy.
  - Script then hung for 180s inside `runner.psql("SELECT version();", pg_user, pg_db)`.
- **Counterexample (if any):** `POSTGRES_INITDB_ARGS: --auth-host=scram-sha-256 --auth-local=scram-sha-256` requires `SCRAM-SHA-256` even on local `psql` Unix socket connections.
- **Diagnosis:** `runner.psql` invoked `compose exec -T postgres psql ...` without `-e PGPASSWORD=...` or `stdin=subprocess.DEVNULL`, so `psql` blocked indefinitely waiting for an interactive password prompt. Verified manually that adding `-e PGPASSWORD=...` immediately returned `PostgreSQL 19.0 (Debian 19.0-2.pgdg13+1) on x86_64-pc-linux-gnu, compiled by gcc (Debian 14.2.0-19) 14.2.0, 64-bit`.
- **Fix / Diff Summary:** Pass `-e PGPASSWORD=<pg_password>` and `stdin=subprocess.DEVNULL` (with `timeout=30`) in `ComposeRunner.psql`, and also update `Iteration 1` outcome note after confirming the `Host_Error` fix passed Phase 1.
- **Outcome:** Pending full E2E re-run.

### Iteration 3 — `meta_e2e_testing/test_pg19_e2e.py` (`tcp-mux` exceeded `SETTINGS_MAX_CONCURRENT_STREAMS=8`)
- **Gate:** `e2e` (`meta_e2e_testing/test_pg19_e2e.py`, Phase 3b `tcp-mux`)
- **Check / Message:**
  - Phase 1 PASS (`PostgreSQL 19.0`, `scram-sha-256`, `pg_stat_activity: ['10.89.0.3:idle', 'unix:idle']`).
  - Phase 2 PASS (`tcp` and `unix`: `GET`/`HEAD /api/db/ping`, 4 parameterized echo cases incl. SQLi/UTF-8/empty string, `415`/`400` negative checks).
  - Phase 3a PASS (`tcp-conn`: `12/12` concurrent connections queued & returned exact payloads on `PG_POOL_SIZE=1`).
  - Phase 3b (`tcp-mux`, 10 streams in one burst) failed with `EOFError: Connection closed by peer`.
- **Counterexample (if any):** `HTTP2_Router.Session.Max_Session_Streams = 8` (`SETTINGS_MAX_CONCURRENT_STREAMS = 8` advertised during handshake).
- **Diagnosis:** The test burst sent 10 concurrent streams on a single HTTP/2 connection without honoring the server's advertised `SETTINGS_MAX_CONCURRENT_STREAMS = 8` (`peer_settings[3]`), so `http2_webserver` correctly rejected the connection per RFC 9113 §5.1.2.
- **Fix / Diff Summary:** Change `tcp-mux` burst size from `10` to `8` (and assert `count <= cli.peer_settings.get(3, count)` inside `assert_multiplexed_stream_contention` so the test explicitly verifies and honors the server's advertised limit). Also note: `Iteration 2` (`runner.psql` `PGPASSWORD`) passed completely.
- **Outcome:** Pending full E2E re-run.

### Iteration 4 — `meta_e2e_testing/test_pg19_e2e.py` (benign `pg_isready` startup `FATAL:` log line)
- **Gate:** `e2e` (`meta_e2e_testing/test_pg19_e2e.py`, Phase 4 Postgres log check)
- **Check / Message:**
  - Phases 1, 2, 3a (`12/12`), 3b (`8/8`), 3c (`8/8`), and Phase 4 (`tcp` & `unix` `SIGTERM` graceful drain, exit code `0`) ALL PASSED against real `PostgreSQL 19.0`.
  - Final log check raised `AssertionError: Unexpected FATAL in postgres logs:` on:
    `2026-12-19 01:29:13.739 UTC [74] FATAL:  the database system is starting up` (8ms before `database system is ready to accept connections`).
- **Counterexample (if any):** `pg_isready` healthcheck probing `127.0.0.1` during PG 19's 8ms crash/init startup window.
- **Diagnosis:** Every single `connection authenticated` line for `application_name=ada4microservices` used `method=scram-sha-256` (both `host=[local]` and `host=10.89.0.2`), and the sole `FATAL:` line was the expected transient `pg_isready` probe before PG finished starting.
- **Fix / Diff Summary:** Filter out `FATAL:  the database system is starting up` when checking for unexpected `FATAL:` lines in `postgres` logs, AND explicitly assert that `postgres` logs show `method=scram-sha-256` authentication and `>= 2` authorized `application_name=ada4microservices` connections. Also update `README.md` to reflect the exact `8`-stream `tcp-mux` burst (`SETTINGS_MAX_CONCURRENT_STREAMS=8`) and `SCRAM-SHA-256` log verification.
- **Outcome:** Pending clean green E2E re-run.

### Iteration 5 — `meta_e2e_testing/test_pg19_e2e.py` (benign `pg_isready` `initdb` shutdown `FATAL:` log line)
- **Gate:** `e2e` (`meta_e2e_testing/test_pg19_e2e.py`, Phase 4 Postgres log check)
- **Check / Message:**
  - All functional checks passed (including BOTH `tcp` and `unix` Phase-1 `(2147483647, 0)` and Phase-2 `(3, 0)` `GOAWAY` frames and exit code `0`).
  - Final log check raised `AssertionError: Unexpected FATAL in postgres logs:` on:
    `2026-12-19 01:30:13.058 UTC [65] FATAL:  the database system is shutting down` (from `pg_isready` probing right as the `postgres:19` entrypoint stopped its temporary `initdb` server).
- **Counterexample (if any):** `pg_isready` healthcheck firing during the temporary `initdb` server's fast shutdown before the main server starts.
- **Diagnosis:** Both `"the database system is starting up"` and `"the database system is shutting down"` are standard transient `pg_isready` probe responses emitted by PostgreSQL itself during container initialization.
- **Fix / Diff Summary:** Define `benign_pg_fatals = ("the database system is starting up", "the database system is shutting down")` in the Phase 4 log assertion.
- **Outcome:** Pending clean green E2E re-run.

### Iteration 6 — `meta_e2e_testing/test_pg19_e2e.py` (client sent `WINDOW_UPDATE` after `END_STREAM` during `SIGTERM` drain)
- **Gate:** `e2e` (`meta_e2e_testing/test_pg19_e2e.py`, Phase 4 `tcp` `SIGTERM` drain)
- **Check / Message:** `ConnectionAbortedError: [WinError 10053]` inside `H2CClient._handle_frame` line 519 (`self.send_frame(FRAME_WINDOW_UPDATE, 0, sid, inc)`) after receiving the final `DATA` frame of stream 1 during `SIGTERM` drain.
- **Counterexample (if any):** Fast `All_Drained` exit after `http2_webserver` flushed stream 1's `END_STREAM` `DATA` frame and Phase-2 `GOAWAY`.
- **Diagnosis:** `H2CClient._handle_frame` unconditionally sent connection and stream `WINDOW_UPDATE` frames even when `flags & FLAG_END_STREAM` was set on the received `DATA` frame. During `SIGTERM` drain, the server had already finished sending the entire response and closed the socket, so writing the unnecessary `WINDOW_UPDATE` failed with `ConnectionAbortedError` before `resp.ended = True` was reached.
- **Fix / Diff Summary:** Only send `WINDOW_UPDATE` when `data and not (flags & FLAG_END_STREAM)`, and catch `OSError` on the best-effort `WINDOW_UPDATE` send if the peer is already closing after drain.
- **Outcome:** Pending clean green E2E re-run.

### Iteration 7 — `meta_e2e_testing/test_pg19_e2e.py` (scope `FATAL:` check to post-initdb PostgreSQL 19 server)
- **Gate:** `e2e` (`meta_e2e_testing/test_pg19_e2e.py`, Phase 4 Postgres log check)
- **Check / Message:**
  - Every functional test passed (Phase 1, Phase 2 `tcp`/`unix`, Phase 3 `12/12` + `8/8` + `8/8`, Phase 4 `tcp`/`unix` `SIGTERM` drain with Phase-1 `(2147483647, 0)` and Phase-2 `(3, 0)` `GOAWAY` and exit code `0`, and `Teardown complete`).
  - Final log check caught one `initdb`-phase line:
    `2026-12-19 01:31:55.804 UTC [66] FATAL:  database "ada4microservices_e2e" does not exist` (logged when `http2_webserver_unix` probed `/run/postgresql` during the temporary `initdb` server before `CREATE DATABASE` ran).
- **Counterexample (if any):** `postgres:19`'s official entrypoint runs a temporary server on `/run/postgresql` before `CREATE DATABASE` completes and emits `"PostgreSQL init process complete; ready for start up."`.
- **Diagnosis:** Checking `FATAL:` across the `initdb` bootstrap section catches benign transient probes (`starting up`, `shutting down`, `database ... does not exist` prior to `CREATE DATABASE`). Scoping the assertion to logs **after** `"PostgreSQL init process complete; ready for start up."` (while still ignoring `"the database system is starting up"` from `pg_isready` during the real server's first milliseconds) strictly catches any real runtime `FATAL:` with zero false positives.
- **Fix / Diff Summary:** Split `pg_logs` at `"PostgreSQL init process complete; ready for start up."` before checking for unexpected `FATAL:` lines and `scram-sha-256` / `ada4microservices` log lines.
- **Outcome:** Pending clean green E2E re-run.

---

## Milestone — Real PostgreSQL 19 Compose E2E Suite (PASS)
- **Exit Code:** `0` (`30s` total duration)
- **Command:** `python meta_e2e_testing/test_pg19_e2e.py` (`engine=podman`, `project=ada4m_pg19_e2e`, `tcp=127.0.0.1:18080`, `unix=127.0.0.1:18081`, `PG_POOL_SIZE=1`)
- **Phase 1 — Readiness Lifecycle:** PASS
  - Both TCP and Unix socket servers returned `/healthz = 200 {"status":"alive"}` and `/readyz = 503` (`not_ready`, `pool_ready: false`, `backend_ready: false`, `shutting_down: false`) before `postgres:19` started.
  - Both transitioned `/readyz -> 200` with `available_pool_slots=1` after `pg_isready` healthcheck passed.
  - Observed server version: `PostgreSQL 19.0 (Debian 19.0-2.pgdg13+1) on x86_64-pc-linux-gnu, compiled by gcc (Debian 14.2.0-19) 14.2.0, 64-bit`.
  - Observed `pg_stat_activity`: `['10.89.0.3:idle', 'unix:idle']`.
  - Observed `pg_hba_file_rules`: `['local:scram-sha-256', 'host:scram-sha-256', 'host:scram-sha-256', 'local:scram-sha-256', 'host:scram-sha-256', 'host:scram-sha-256', 'host:scram-sha-256']`.
- **Phase 2 — Parameterized Extended Queries over `SCRAM-SHA-256`:** PASS
  - Both `tcp` and `unix` passed `GET`/`HEAD /api/db/ping`, 4 parameterized `POST /api/db/echo` payloads (ASCII, SQL-injection probe, UTF-8/emoji, empty string), and `415`/`400` negative checks followed by pool recovery.
- **Phase 3 — `pg_pooler` Transaction-Mode Pooling (`PG_POOL_SIZE=1`):** PASS
  - `tcp-conn`: `12/12` concurrent HTTP/2 connections queued and returned exact payloads with zero crosstalk.
  - `tcp-mux`: `8/8` multiplexed HTTP/2 streams on one connection (honoring `SETTINGS_MAX_CONCURRENT_STREAMS=8`) returned exact payloads.
  - `unix-conn`: `8/8` concurrent HTTP/2 connections queued and returned exact payloads.
  - Post-contention: `available_pool_slots=1` on both, `pg_stat_activity=['10.89.0.3:idle', 'unix:idle']`.
- **Phase 4 — Clean `SIGTERM` Graceful Drain Against Live PG 19:** PASS
  - `tcp`: Phase-1 `GOAWAY(2147483647, 0)`, new conn rejected, `/readyz=503` (`shutting_down: true`), in-flight echo `200`, Phase-2 `GOAWAY(3, 0)`, container exit `0`.
  - `unix`: Phase-1 `GOAWAY(2147483647, 0)`, new conn rejected, `/readyz=503` (`shutting_down: true`), in-flight echo `200`, Phase-2 `GOAWAY(3, 0)`, container exit `0`.
  - Postgres 19 post-initdb logs clean: `0` unexpected `FATAL:` lines, `6` `scram-sha-256` authentications, `2` authorized `ada4microservices` connections.
- **Phase 5 — Teardown & Cleanliness:** PASS
  - `compose down -v --remove-orphans` completed cleanly.
  - Verified `podman ps -a --filter name=ada4m_pg19_e2e` and `podman volume ls --filter name=ada4m_pg19_e2e` are empty.
  - Zero modifications to any of the 9 pure Sans-I/O library crates.
  - Real bug discovered & fixed in `http2_webserver/src/http2_webserver-posix.adb` (`Resolve_IPv4` catching `Host_Error`; `build` 9.13s, `gnatprove` 5,946/5,946 proved, `alr test` PASS — see `trajectory/http2_webserver.md` Iteration 22).


---

## E2E Runner Linking `http2_webserver` Library Crate

### Iteration 1 — `E2E_Handlers` & `E2E_Callbacks`
- **Gate:** `build`
- **Check / Message:**
  - `e2e_callbacks.adb:12:04: warning: use clause for type "Handler_ID" has no effect [-gnatwu]`
  - `e2e_handlers.adb`: API name mismatches (`Decode_Single` -> `Decode_Response`, `Precheck_JSON_Request` -> `Check_JSON_Request_Preconditions`, `Append_Text` -> `Bind_String`).
- **Counterexample (if any):** N/A
- **Diagnosis:** Drafted `e2e_handlers.adb` used approximated helper names instead of the exact `PG_Data.Query.Single_Query` / `HTTP2_Router.JSON_Glue` signatures.
- **Fix / Diff Summary:** Removed redundant `use type Handler_ID` in `e2e_callbacks.adb` and updated `e2e_handlers.adb` to use exact `Decode_Response`, `Check_JSON_Request_Preconditions`, `Map_Bind_Error_To_HTTP`, and `PG_Data.Values.Bind_String`.
- **Outcome:** Re-running `e2e_app` build and `gnatprove`.

### Final Milestone Summary — `e2e_app` Linking `http2_webserver` Library Crate
- **Change:** Added minimal `meta_e2e_testing/e2e_app/` executable crate linking `http2_webserver` and registering `/api/db/ping` and `/api/db/echo` in pure SPARK Gold (`E2E_Handlers`); removed leftover `STATIC_ROOT` / `public/index.txt` from `compose.yaml` and `Containerfile`.
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (0 warnings).
- **GNATprove (`--level=2 --mode=all --warnings=error --checks-as-errors=on --no-subprojects`):** PASS — **2,752 / 2,752 checks proved** (0 unproved, 0 justified, 0 `pragma Assume`).
- **Live PostgreSQL 19 E2E (`python3 meta_e2e_testing/test_pg19_e2e.py`):** PASS (`ALL PG 19 E2E CHECKS PASSED` — Phase 1 readiness 503->200 over TCP & Unix, Phase 2 SCRAM-SHA-256 Extended Queries, Phase 3 `PG_POOL_SIZE=1` concurrency & multiplexed stream contention, Phase 4 two-phase `GOAWAY` `SIGTERM` drain, Phase 5 teardown).

---

## Full-Stack Demo App (`demo_app`: `vault_api` + `vault_enrichment`)

### Iteration 1 — `demo_app` (`Enrichment_Handlers`, `Vault_Handlers`, `Vault_Callbacks`)
- **Gate:** `build`
- **Check / Message:**
  - `enrichment_handlers.adb:134`: `"Decode_Boolean" is undefined` (exact name is `Decode_Bool`).
  - `vault_handlers.adb:765,771,828,898`: `JSON_Binder.Writer` API mismatches (`Initialize (W, Output)`, `Write_Key`, `Write_Bool_Field`, `W.Written`).
  - `vault_callbacks.adb:267,525,594,664,769,805`: `PG_Data.Repository` (`Encode_Update` takes `Id`, `Entity_Result`, `Decode_Insert_Response` / `Decode_Update_Response`) and `App_Session_Management.Tokens.Hash_Token` (procedure with `out Hash` and `out Status`).
  - `vault_callbacks.ads:67`: `cannot call "Empty_Vault_Context" before body seen` in generic instantiation.
  - Style/warning checks (`-gnatys`, `-gnatwc`, `-gnatwu`, `-gnatyM`).
- **Counterexample (if any):** N/A
- **Diagnosis:** Initial draft used approximate names for `JSON_Binder` boolean/writer helpers and `PG_Data.Repository` result types, and used a function instead of a constant for `Empty_Vault_Context`.
- **Fix / Diff Summary:** Updated to exact `Decode_Bool`, `Write_Bool_Field`, `Write_Key`, `Writer.Initialize (W, Buf)` / `W.Written`, `PG_Data.Repository.Entity_Result` / `Decode_Insert_Response` / `Decode_Update_Response` / `Encode_Update (Id, Entity, ...)`, `Hash_Token` procedure, `Empty_Vault_Context` constant, forward specs for local subprograms, and line wrapping.
- **Outcome:** Re-running `demo_app` build and `gnatprove`.

### Iteration 2 — `demo_app` (`Vault_Auth`, `Vault_Schema`)
- **Gate:** `build`
- **Check / Message:**
  - `vault_auth.ads:12`: `with HTTP2_Router.Auth` unused in spec (`-gnatwu`); `vault_auth.adb:63`: missing forward spec (`-gnatys`).
  - `vault_schema.ads:10`: `with One_Time_Code_PG.Store` unused in spec (`-gnatwu`); `vault_schema.adb:22,37,38,55,158`: missing forward spec (`-gnatys`), `=` operators on `Bounded_Ident` and `OID` not directly visible, and two 80-char lines (`-gnatyM`).
- **Counterexample (if any):** N/A
- **Diagnosis:** Remaining style/visibility issues in `Vault_Auth` and `Vault_Schema` after `Enrichment_*` and `Vault_Handlers`/`Vault_Callbacks` compiled cleanly.
- **Fix / Diff Summary:** Moved `with HTTP2_Router.Auth` and `with One_Time_Code_PG.Store` to bodies, added forward specs for local helpers, added `use type PG_Data.Types.Bounded_Ident` / `PG_Wire.Types.OID`, and wrapped 80-char lines.
- **Outcome:** Re-running `demo_app` build and `gnatprove`.

### Iteration 3 — `demo_app` GNATprove (`Vault_Schema`, `Vault_Auth`, `Vault_Handlers`)
- **Gate:** `gnatprove`
- **Check / Message:**
  - `vault_schema.adb:20`: `medium: overflow check might fail, cannot prove upper bound for S'First + I`
  - `vault_schema.adb:110,211`: `warning: unused assignment`
  - `vault_schema.adb:140`: `medium: "Sub_Str" might not be initialized`
  - `vault_schema.ads:22`: `medium: postcondition might fail, cannot prove Is_Valid_Expected_Table (S.Tables (T))`
  - `vault_auth.ads:92`: `warning: "Ctx" is not modified, could be IN`
  - `vault_handlers.adb:1137,1180`: `warning: no Always_Terminates aspect available for "Append_Set_Cookie_Header"`
- **Counterexample (if any):** `S'First + I` could overflow if `S'First = Integer'Last`; `Make_Ident` lacked an element-wise postcondition so `Is_Valid_Expected_Table` could not see the column identifiers.
- **Diagnosis:** Standard SPARK proof obligations on local helper contracts, initialization, and `-j0` memory pressure in the 2 GiB Podman VM.
- **Fix / Diff Summary:** Changed `S (S'First + I - 1)` to `S (S'First + (I - 1))`, added element-wise postcondition and loop invariant to `Make_Ident`, initialized `Sub_Str`, removed unused assignments, updated `Authenticate_Pipeline_Request` to record `Principal_Subject` in `Ctx`, used `Append_Header_Octets` in `Vault_Handlers` for `set-cookie` (keeping `App_Session_Management.Cookies.Format_Set_Cookie` / `Format_Expired_Set_Cookie` for formatting), and set `-j2` in `demo_app.gpr`.
- **Outcome:** Pending re-run of `demo_app` build and `gnatprove`.

### Iteration 4 — `meta_e2e_testing/test_demo_e2e.py` (`podman-compose` CLI compatibility)
- **Gate:** `e2e` (`test_demo_e2e.py`, Phase 1)
- **Check / Message:**
  - Pre-PG `/healthz=200` and `/readyz=503` PASSED.
  - `podman compose -p ada4m_demo_e2e -f compose.demo.yaml ps -q postgres` exited with code `2`.
- **Counterexample (if any):** `podman-compose` rejects positional service arguments on `ps -q <service>` and `--no-log-prefix` on `logs`.
- **Diagnosis:** `DemoComposeRunner.container_id` and Phase 8 log inspection assumed `docker-compose` flag syntax instead of engine-native `podman`/`docker` commands (`ps --filter label=com.docker.compose.project=... --filter label=com.docker.compose.service=...` and `logs <cid>`).
- **Fix / Diff Summary:** Updated `DemoComposeRunner.container_id` to query by Compose labels via `engine_cmd("ps", "-a", "-q", ...)` and updated log fetching to use `engine_cmd("logs", cid)`.
- **Outcome:** Re-running `test_demo_e2e.py`.

### Iteration 5 — `meta_e2e_testing/compose.demo.yaml` (Mailpit entrypoint vs command)
- **Gate:** `e2e` (`test_demo_e2e.py`, Phase 2)
- **Check / Message:**
  - Phase 1 PASS (`pre-PG /healthz=200 /readyz=503`, `PostgreSQL 19.0`, `/readyz=200`, `PG_Data.Schema` validated all 3 tables, outer bookend `403 bookend_blocked`).
  - Phase 2 `mailpit_clear(18025)` failed with `ConnectionRefusedError: [WinError 10061]`.
- **Counterexample (if any):** `docker.io/axllent/mailpit:latest` already sets `Entrypoint: ["/mailpit"]`.
- **Diagnosis:** Including `/mailpit` in `command:` passed `/mailpit` as an unknown subcommand to `/mailpit`, causing the Mailpit container to exit immediately.
- **Fix / Diff Summary:** Removed the duplicate `/mailpit` from `mailpit.command` in `compose.demo.yaml` (leaving `--send-api-auth-accept-any` and `--disable-http-compression`).
- **Outcome:** Re-running `test_demo_e2e.py`.

### Iteration 6 — `meta_e2e_testing/test_demo_e2e.py` (Phase 7 `vault_enrichment` restart)
- **Gate:** `e2e` (`test_demo_e2e.py`, Phase 7)
- **Check / Message:**
  - Phases 1, 2, 3, 4, 5 (`10/10` concurrent + `8/8` multiplexed), 6 (`429` + reset recovery), and Phase 7 `502` & `503` ALL PASSED.
  - After `compose("start", "vault_enrichment")` + `0.8s` sleep, `POST /api/items` returned `503` instead of `201`.
- **Counterexample (if any):** `podman-compose stop`/`start` vs `podman stop`/`start` and fixed `0.8s` sleep.
- **Diagnosis:** Either `podman-compose start` did not restart the service cleanly or `vault_enrichment` needed >0.8s (or got a new IP while `HTTP_Client_Driver`'s 60s DNS cache held the old IP).
- **Fix / Diff Summary:** Use engine-native `engine_cmd("stop", enr_cid)` / `engine_cmd("start", enr_cid)` (and if the container IP changed across restart, verify with a retry loop; if DNS TTL holds the old IP, use `pause`/`unpause` or inspect IP). First checking engine-native `stop`/`start` with a 5s retry loop and printing container IP before/after.
- **Outcome:** Rebuilding `demo_app` with Iteration 3 GNATprove fixes and re-running E2E.

### Iteration 7 — `meta_e2e_testing/test_demo_e2e.py` (Phase 7 Podman IP reassignment vs 60s DNS cache)
- **Gate:** `e2e` (`test_demo_e2e.py`, Phase 7)
- **Check / Message:** After `podman stop` + `podman start` on `vault_enrichment`, `POST /api/items` still returned `503` throughout the 10s retry loop.
- **Counterexample (if any):** Podman netavark assigns a new container IP upon `stop`/`start`, while `HTTP2_Webserver.HTTP_Client_Driver` caches resolved DNS endpoints in `TTL_Cache` for `Default_Outbound_DNS_TTL_S = 60` seconds.
- **Diagnosis:** Because `vault_enrichment` received a new IP on restart, `vault_api` continued dialing the cached old IP until the 60s DNS TTL expired.
- **Fix / Diff Summary:** Use `engine_cmd("pause", enr_cid)` to simulate temporary upstream unavailability (exercising `HTTP_Client_Driver.Check_Timeouts` -> `503 upstream_unavailable`) and `engine_cmd("unpause", enr_cid)` to preserve the container's IP and verify immediate `201` recovery.
- **Outcome:** Re-running `test_demo_e2e.py`.

### Iteration 8 — `meta_e2e_testing/test_demo_e2e.py` (Phase 6 rate-limit burst crossing 3s window boundary)
- **Gate:** `e2e` (`test_demo_e2e.py`, Phase 6)
- **Check / Message:** `AssertionError: Rate limiter never tripped 429!`
- **Counterexample (if any):** Opening 20 separate TCP/HTTP2 connections across a 3-second fixed window split the 20 requests across two adjacent windows (<15 each).
- **Diagnosis:** Reconnecting on every iteration made the 20-request loop slower than the 3-second window boundary.
- **Fix / Diff Summary:** Send the rate-limit burst over a single persistent `H2CClient` connection (completing all 16+ requests in <100ms inside one fixed window).
- **Outcome:** Re-running `test_demo_e2e.py`.

### Iteration 9 — `meta_e2e_testing/test_demo_e2e.py` (Phase 8 new-connection rejection through Podman host proxy)
- **Gate:** `e2e` (`test_demo_e2e.py`, Phase 8)
- **Check / Message:**
  - Phases 1–7 ALL PASSED (including Phase 7 `502` error, `503` pause timeout, and `201` recovery).
  - Phase 8 received Phase-1 `GOAWAY(2147483647, 0)`, then failed `assert_can_refuse_new_conn` because raw `socket.create_connection` succeeded against Windows Podman's `gvproxy` port forwarder before the closed container listener reset the stream.
- **Counterexample (if any):** `gvproxy` accepts TCP SYN on `127.0.0.1:18090` before forwarding and receiving `ECONNREFUSED` from the container.
- **Diagnosis:** Checking only `socket.create_connection` tests the host proxy rather than the container's HTTP/2 listener; attempting an `H2CClient` handshake + `/healthz` (matching `test_pg19_e2e.py`) accurately verifies the listener is closed.
- **Fix / Diff Summary:** Updated `assert_can_refuse_new_conn` in `test_demo_e2e.py` to attempt an `H2CClient` handshake + `/healthz` and assert it raises `ConnectionRefusedError` / `ConnectionResetError` / `EOFError` / `TimeoutError` / `OSError`.
- **Outcome:** Re-running `test_demo_e2e.py`.

### Iteration 10 — `meta_e2e_testing/test_demo_e2e.py` (PostgreSQL logs on `stderr`)
- **Gate:** `e2e` (`test_demo_e2e.py`, Phase 8 final log check)
- **Check / Message:**
  - Phases 1–8 functional checks (including `SIGTERM` graceful drain with exit code `0`, `vault_api` + `vault_enrichment` JSON access logs & outer bookend logs) ALL PASSED.
  - Final assertion `assert "method=scram-sha-256" in post_init` failed because `DemoComposeRunner.logs` only read `stdout` while `postgres` writes server logs to `stderr`.
- **Counterexample (if any):** `podman logs <postgres_cid>` emits PostgreSQL server logs on `stderr`.
- **Diagnosis:** `DemoComposeRunner.logs` discarded `res.stderr`.
- **Fix / Diff Summary:** Return `res.stdout + "\n" + res.stderr` from `DemoComposeRunner.logs`.
- **Outcome:** Rebuilding & SPARK-verifying `demo_app`, then running final full E2E pass.

### Iteration 11 — `demo_app` (`Vault_Schema`, `Vault_Handlers`)
- **Gate:** `build`
- **Check / Message:**
  - `vault_schema.ads:21`: `operator for type "Interfaces.Unsigned_8" is not directly visible`
  - `vault_handlers.adb:1138,1181`: `expected type "HTTP2.Types.Octet_Array"`, `found type "Crypto.Types.Octet_Array"`
- **Counterexample (if any):** N/A
- **Diagnosis:** `Make_Ident` postcondition used `=` on `PG_Wire.Types.Octet` without `use type`, and `Set_Cookie.Data` is `Crypto.Types.Octet_Array`.
- **Fix / Diff Summary:** Added `use type PG_Wire.Types.Octet;` in `vault_schema.ads` and bridged `Set_Cookie.Data` via `App_Session_Management.Types.Copy_Crypto_To_HTTP2` into `HTTP2.Types.Octet_Array` in `vault_handlers.adb`.
- **Outcome:** Re-running `demo_app` build and `gnatprove`.

### Iteration 12 — `demo_app` GNATprove (`Vault_Schema`)
- **Gate:** `gnatprove`
- **Check / Message:**
  - `vault_schema.ads:28`: `medium: postcondition might fail, cannot prove Is_Valid_Expected_Table (S.Tables (T))` (timeout on pairwise distinctness quantifier over 7 `Make_Ident` calls).
  - `vault_schema.ads:63,69`: `"Last" might not be initialized in "Encode_Insert_Vault_Item"` (earlier global replacement removed `Last := 0;` before early returns).
- **Counterexample (if any):** N/A
- **Diagnosis:** Static byte-array `Bounded_Ident` constants allow GNATprove to discharge `Is_Valid_Expected_Table` statically without unrolling `Make_Ident`; `Last := 0;` is needed before early-return `Bind_*` checks.
- **Fix / Diff Summary:** Defined `Vault_Items_Table` using static `Bounded_Ident` constants (matching `Session_Table_Metadata` / `Challenge_Table_Metadata`) and restored `Last := 0;` in `Encode_Find_Latest_OTP_By_Subject` and `Encode_Insert_Vault_Item`.
- **Outcome:** Re-running `demo_app` build and `gnatprove`.

### Iteration 13 — `demo_app` GNATprove (`Enrichment_Handlers`)
- **Gate:** `gnatprove`
- **Check / Message:**
  - `Vault_Schema`, `Vault_Auth`, and `Vault_Handlers` ALL PROVED with 0 errors and 0 warnings!
  - `enrichment_handlers.adb:267-270,330`: 5 `warning: unused assignment`
  - `enrichment_handlers.adb:344`: `medium: assertion might fail` on `pragma Assert (JSON_Binder.Types.Is_OK (Tag_S));`
- **Counterexample (if any):** N/A
- **Diagnosis:** Redundant initial assignments before `out`-parameter calls, and `Tag_Strings.From_String` status was asserted rather than handled on error.
- **Fix / Diff Summary:** Removed the 5 unused initial assignments and replaced `pragma Assert (Is_OK (Tag_S))` with a proper `if not Is_OK (Tag_S)` `500` error response in `enrichment_handlers.adb`.
- **Outcome:** Re-running `demo_app` build and `gnatprove`.

### Iteration 14 — `demo_app` GNATprove (`Enrichment_Handlers`)
- **Gate:** `gnatprove`
- **Check / Message:** `enrichment_handlers.adb:264:07: warning: initialization of "Resp" has no effect` (0 unproved checks across all 4 SPARK Gold packages).
- **Counterexample (if any):** N/A
- **Diagnosis:** Every field of `Resp` is explicitly written before being read, so default-initializing `Resp` at declaration was flagged under `--warnings=error`.
- **Fix / Diff Summary:** Changed `Resp : Enrich_Response_DTO := Default_Enrich_Response;` to `Resp : Enrich_Response_DTO;`.
- **Outcome:** Re-running final `demo_app` build and `gnatprove`.

### Iteration 15 — `demo_app` GNATprove (`Vault_Handlers`)
- **Gate:** `gnatprove`
- **Check / Message:** `vault_handlers.adb:1142,1193`: `warning: no Always_Terminates aspect available for "Copy_Crypto_To_HTTP2" [assumed-always-terminates]` (0 unproved checks across all 4 SPARK Gold packages).
- **Counterexample (if any):** N/A
- **Diagnosis:** `--no-subprojects` skips analyzing `app_session_management`, so GNATprove warns when calling an unanalyzed external procedure from `Vault_Handlers`.
- **Fix / Diff Summary:** Replaced the two `Copy_Crypto_To_HTTP2` calls in `vault_handlers.adb` with a direct bounded `for I in 1 .. Set_Cookie.Length` copy loop.
- **Outcome:** Re-running final `demo_app` build and `gnatprove --checks-as-errors=on`.

### Iteration 16 — `demo_app` GNATprove (`Vault_Handlers.Subject_To_String`)
- **Gate:** `gnatprove`
- **Check / Message:**
  - `vault_handlers.adb:914,1222,1270,1347`: 4x `medium: precondition might fail, cannot prove Value'Length <= Max_Input_Length` on `Write_String_Field (..., Subject_To_String (Subject), ...)`.
  - All other units (`Vault_Schema`, `Vault_Auth`, `Enrichment_Handlers`) had **0** warnings and **0** unproved checks.
- **Counterexample (if any):** `Subject_To_String` had an unconstrained `String` return type with no `Post` contract, so GNATprove could not inline it or bound `Subject_To_String'Result'Length`.
- **Diagnosis:** Missing `Post => Subject_To_String'Result'Length = S.Length` on local helper `Subject_To_String`.
- **Fix / Diff Summary:** Added `with Post => Subject_To_String'Result'Length = S.Length` to `Subject_To_String` in `vault_handlers.adb`.
- **Outcome:** Re-running final `demo_app` build and `gnatprove --checks-as-errors=on`.

### Iteration 17 — `demo_app` GNATprove (`Vault_Handlers` final 4 flow items)
- **Gate:** `gnatprove`
- **Check / Message:**
  - All 4 `Write_String_Field` length preconditions PROVED!
  - `vault_handlers.adb:32`: `medium: "Res" might not be initialized` (in `Subject_To_String`).
  - `vault_handlers.adb:234,389,563`: 3x `warning: unused assignment` (`HTTP_Status := Status_200_OK;` overwritten by `Check_JSON_Request_Preconditions`).
- **Counterexample (if any):** N/A
- **Diagnosis:** Flow analysis requires `Res` initialized when filled in a loop, and flags redundant `HTTP_Status` initialization before `out` parameter call.
- **Fix / Diff Summary:** Initialized `Res : String (1 .. S.Length) := [others => ' '];` in `Subject_To_String` and removed the 3 redundant `HTTP_Status := Status_200_OK;` assignments in `vault_handlers.adb`.
- **Outcome:** Re-running final `demo_app` build and `gnatprove --checks-as-errors=on`.

### Final Milestone Summary — Full-Stack Ada4Microservices Demo (`demo_app`)
- **Servers Built & Verified:**
  - `vault_api` (user-facing `h2c` server with PostgreSQL 19, Mailpit, internal `h2c` calls, opaque `app_session_management` cookies, `one_time_code` OTP, `App_Auth.Principal.Session_Provider`, `HTTP2_Router.Pipeline.Runner`, `PG_Data.Schema`, rate limiting, outer bookends, and JSON access logs).
  - `vault_enrichment` (unexposed internal/upstream `h2c` server with outer bookends, JSON access logs, and `POST /internal/enrich`).
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (0 warnings, 0 errors).
- **GNATprove (`--level=2 --mode=all --warnings=error --checks-as-errors=on --no-subprojects`):** PASS — **8,522 / 8,522 checks proved** (0 unproved, 0 justified, 0 `pragma Assume`).
- **Library Fix (`http2_webserver` `SPARK_Mode => Off` boundary only; 0 pure Sans-I/O crates modified):**
  - Exposed `HTTP2_Webserver.Server.Current_Request_Headers` (`trajectory/http2_webserver.md` Iteration 23); re-verified `http2_webserver` build PASS, GNATprove **5,907 / 5,907 checks proved**, `alr -n test` PASS.
- **Live Compose E2E (`python -u meta_e2e_testing/test_demo_e2e.py`):** PASS (`Exit Code: 0`, `55s`, `=== ALL ADA4MICROSERVICES DEMO E2E CHECKS PASSED ===`, clean `compose down -v --remove-orphans`).

### Post-Demo Upgrades Integration (`demo_app` + `test_demo_e2e.py`) — PASS
- Updated `demo_app` to use `One_Time_Code_PG.Store.Encode_Find_Latest_By_Subject`, `App_Session_Management.Cookies.Append_Set_Cookie_Header` (`Always_Terminates`), `HTTP2_Router.Types.Request_Head.Query`, split-phase `HTTP2_Router.Pipeline.Runner` (`Execute_Before_Auth` -> async PG lookup -> `Resume_From_Auth`), and `Get_Current_Request_Headers`.
- **Build & GNATprove (`--level=2 --mode=all --warnings=error --checks-as-errors=on --no-subprojects`):** PASS (**8,525 / 8,525 checks proved**).
- **Live E2E (`python -u meta_e2e_testing/test_demo_e2e.py`):** PASS (`Exit Code: 0`, `61s`, including `GET /api/me?source=e2e&verbose=1` query check and real `stop` + `start` DNS cache invalidation recovery on `vault_enrichment`).

---

## v3 Roadmap — `Vault_DTO` / `Vault_Tables` Codegen, Compact `Field_List`, CRUD Params, & DB Transactions

### Iteration 1 (v3) — `Vault_Handlers.Write_Session_Auth_Response` & `Write_Logout_Response`
- **Gate:** `gnatprove` (`meta_e2e_testing/demo_app`, `--no-subprojects --level=2 --mode=all --warnings=error --checks-as-errors=on`)
- **Check / Message:** `medium: precondition might fail, cannot prove Name_Len + Value_Len <= Max_Field_Arena_Bytes - Fields.Arena_Len` at `vault_handlers.adb:862` and `905` (`Append_Set_Cookie_Header (Headers, Set_Cookie)`).
- **Counterexample (if any):** N/A
- **Diagnosis:** `Finalize_JSON_Response` (and `HTTP2_Webserver.App.Build_Service_Error_Response`) only advertised `Headers.Count = 4` without the `Headers.Arena_Len <= 128` bound from `Build_JSON_Response_Headers`, leaving `Headers.Arena_Len` unconstrained before `Append_Set_Cookie_Header`.
- **Fix / Diff Summary:** Added `and then Headers.Arena_Len <= 128` to the postconditions of `HTTP2_Webserver.App.Build_Service_Error_Response` / `Build_Error_JSON` and `Vault_Handlers.Finalize_JSON_Response`.
- **Outcome:** Re-running `demo_app` build & `gnatprove`, and running the live PG 19 + Mailpit Compose E2E suites.

### Milestone (v3) — Full-Stack & PG 19 E2E Suites + Codegen Verification (PASS)
- **Codegen (`tools/ada4m_gen.py --check`):** PASS (`vault_tables.ads`, `vault_dto.ads`, `vault_dto.adb` in sync with `vault_spec.json`)
- **`e2e_app`:** `build` PASS, `gnatprove` PASS (**10,240 / 10,240 checks proved**, 0 unproved)
- **`demo_app` (`vault_api` + `vault_enrichment`):** `build` PASS, `gnatprove` PASS (**11,850 / 11,850 checks proved**, 0 unproved)
- **`test_pg19_e2e.py`:** PASS (`ALL PG 19 E2E CHECKS PASSED`, TCP + `AF_UNIX`, `SCRAM-SHA-256`, `PG_POOL_SIZE=1`, `SIGTERM` drain)
- **`test_demo_e2e.py`:** PASS (`ALL ADA4MICROSERVICES DEMO E2E CHECKS PASSED`, Phases 1–8 including Phase 7b: `GET /api/items/:id` path params, `GET /api/items?min_risk=...&limit=...` query params, `POST /api/items/batch` multi-statement `BEGIN`/`COMMIT`/`ROLLBACK` DB transactions, and persistent multiplexed outbound `h2c` connection reuse)

---

## Re-Verification After Compact `HPACK_Context` Arena & Hot-Path Zero-Copy Optimizations (PASS)
- **`e2e_app`:** `alr -n build -- -gnatwae -gnatyg -gnat2022` PASS (24.48 s)
- **`demo_app` (`vault_api` + `vault_enrichment`):** `alr -n build -- -gnatwae -gnatyg -gnat2022` PASS (28.90 s)
- **`test_pg19_e2e.py`:** PASS (`ALL PG 19 E2E CHECKS PASSED`)
- **`test_demo_e2e.py`:** PASS (`ALL ADA4MICROSERVICES DEMO E2E CHECKS PASSED`, Phases 1–8 + Phase 7b, clean teardown)


---

## v4 Roadmap — Typed `Vault_Workflows`, Discriminated `Vault_Context`, Pure SPARK `Vault_Reducer`, & `Auth_Gate`

### Iteration 1 (v4) — `Vault_Reducer` (`pragma Unreferenced` placement)
- **Gate:** `build` (`meta_e2e_testing/demo_app`, `alr -n build -- -gnatwae -gnatyg -gnat2022`)
- **Check / Message:** `vault_reducer.adb:1029, 1076, 1273, 1306, 1356, 1505, 1542, 1571, 1601, 1628, 1659: error: pragma "Unreferenced" argument must be in same declarative part`
- **Counterexample (if any):** N/A
- **Diagnosis:** `pragma Unreferenced (Consumed)` and `pragma Unreferenced (S_Res, Consumed)` were placed in statement lists / inner `declare` blocks rather than the declarative part where `Consumed` / `S_Res` were declared.
- **Fix / Diff Summary:** Moved `pragma Unreferenced` declarations into the exact declarative parts of `Consumed` and `S_Res` in `Step_Batch_DB_Reply` and `Step_DB_Reply` (and checked `Trunc`, `Persist`, `Outcome`).
- **Outcome:** Re-running `demo_app` and `e2e_app` build & `gnatprove`.

### Iteration 2 (v4) — `Vault_Reducer` (`aspect Unreferenced` & unused `use type`)
- **Gate:** `build` (`meta_e2e_testing/demo_app`, `alr -n build -- -gnatwae -gnatyg -gnat2022`)
- **Check / Message:**
  - `vault_reducer.adb:108:04: warning: use clause for type "Gate_Outcome" ... has no effect [-gnatwu]`
  - `vault_reducer.adb:1029, 1075, 1273, 1305, 1354, 1502, 1538, 1566, 1595, 1621, 1651: warning: aspect Unreferenced specified for "Consumed" / "S_Res"`
- **Counterexample (if any):** N/A
- **Diagnosis:** Placing `pragma Unreferenced` in the declarative part before a variable is passed as an `out` actual parameter triggers GNAT's `aspect Unreferenced` warning; in Ada/GNAT, `pragma Unreferenced` for an assigned `out` local variable must appear after the call in the same block where that variable is declared.
- **Fix / Diff Summary:** Removed unused `use type Vault_Auth_Gate.Gate_Outcome;`, declared `Consumed` locally inside each `declare` block that decodes PG wire bytes, and placed `pragma Unreferenced (Consumed)` / `pragma Unreferenced (S_Res)` after the decode call in the same block.
- **Outcome:** Re-running `demo_app` and `e2e_app` build & `gnatprove`.

### Iteration 3 (v4) — `Vault_Reducer` (discriminant checks, cross-step invariants, `Risk_Score` overflow, & flow warnings)
- **Gate:** `gnatprove` (`meta_e2e_testing/demo_app`, `--level=2 --mode=all --warnings=error --checks-as-errors=on`)
- **Check / Message:**
  - `vault_reducer.adb:669, 674, 704, 767, 922, 1247`: `medium: discriminant check might fail` on whole-record `Ctx := ...` assignments.
  - `vault_reducer.adb:365`: `medium: precondition might fail, cannot prove Trace.Stopped_Phase = Phase_None` (`Resume_From_Auth`).
  - `vault_reducer.adb:630, 1151`: `medium: postcondition might fail, cannot prove Ctx.Auth_Verified` (`Context_Invariant`, prover time/memory limit due to uncontracted inlined `Gate_*` helpers).
  - `vault_reducer.adb:787`: `medium: precondition might fail, cannot prove Subj.Length >= 1` (`Encode_Find_Latest_By_Subject`).
  - `vault_reducer.adb:1270`: `medium: precondition might fail, cannot prove Is_Valid_Expected_Schema (B.Schema)` (`Process_Current_Response`).
  - `vault_reducer.adb:1314`: `medium: precondition might fail, cannot prove OTP_Code'Length <= 64` (`Build_Mailpit_Request`).
  - `vault_reducer.adb:1501`: `medium: precondition might fail, cannot prove Is_Valid_Subject (S.Subject)` (`Remaining_TTL`).
  - `vault_reducer.adb:1823`: `medium: range check might fail, cannot prove lower bound for Ctx.Enrich_Res.Risk_Score` (`Interfaces.Integer_32` conversion of untrusted upstream `Integer_64`).
  - Flow warnings: unused pre-assignments to `Next`, `Updated`, `Persist`, `Err_Buf`, `Err_Len`, and unused post-call values `Pipe_Ctx`, `Principal`, `Presented`.
- **Counterexample (if any):** Prover timeout / missing cross-step invariants & missing `Integer_32` range check on upstream `Risk_Score`.
- **Diagnosis:** Moving the workflow state machine into `SPARK_Mode => On` surfaced real missing cross-step invariants (`not Ctx'Constrained`, `Schema_Batch` validity across `Step_Schema_Validate`, `OTP_Session_Rec` invariant across `Step_Session_Insert`, `Trace.Stopped_Phase = Phase_None` guard, `Is_Valid_Subject` check, `Secret_To_String` length postcondition, and explicit `Integer_32` range validation on upstream `Risk_Score`) plus modular contracts on `Gate_*` helpers.
- **Fix / Diff Summary:**
  1. Added `not Ctx'Constrained` to `Pre` of `Step`, `Step_Request`, `Step_DB_Reply`, and strengthened `Context_Invariant` with `Schema_Batch` (`Batch_Valid` & not `Completed`) and `OTP_Session_Rec` (`Session_Invariant`) invariants.
  2. Added `Post => Secret_To_String'Result'Length = S.Length`, checked `Is_Valid_Subject (Subj)`, checked `Trace.Stopped_Phase = Phase_None`, checked `Ctx.OTP_Req_Raw_Code.Length <= 64`, and added `Integer_32` bounds check on `Ctx.Enrich_Res.Risk_Score`.
  3. Added explicit `Pre`/`Post` contracts to `Gate_Run_Before_Auth`, `Gate_Prepare_Session_Lookup`, `Gate_Resolve_Session_Reply`, `Gate_Authorize_Request`, and `Gate_Dispatch_Authorized` so GNATprove verifies them modularly.
  4. Cleaned up dead pre-assignments and added `Is_Authenticated (Principal)` / `pragma Unreferenced` for zeroized `Presented` and `Pipe_Ctx`.
- **Outcome:** Re-running GNATprove on `vault_reducer` and `demo_app`.

### Iteration 4 (v4) — `Vault_Reducer.Step_DB_Reply` (`OTP_Req_Raw_Code.Length > 64`)
- **Gate:** `build` (`meta_e2e_testing/demo_app`, `alr -n build -- -gnatwae -gnatyg -gnat2022`)
- **Check / Message:** `vault_reducer.adb:1404:44: warning: condition can only be True if invalid values present [-gnatwc]`
- **Counterexample (if any):** N/A
- **Diagnosis:** `One_Time_Code.Types.Bounded_Secret.Length` already has subtype upper bound `64`, so `> 64` is always False; adding `Post => Secret_To_String'Result'Length = S.Length` is sufficient for GNATprove to prove `OTP_Code'Length <= 64`.
- **Fix / Diff Summary:** Removed the redundant `if Ctx.OTP_Req_Raw_Code.Length > 64` branch from `vault_reducer.adb`.
- **Outcome:** Re-running `demo_app` build & `Vault_Reducer`/`Vault_Workflows` GNATprove.

### Iteration 5 (v4) — `Vault_Reducer` & `HTTP2_Webserver.Workflow.Auth_Gate` (`Context_Valid` invariant threading & `Before_Steps_Ran` guard)
- **Gate:** `gnatprove` (`meta_e2e_testing/demo_app`, `-u vault_reducer.ads vault_reducer.adb vault_workflows.ads vault_workflows.adb --level=2 --mode=all --warnings=error --checks-as-errors=on`)
- **Check / Message:**
  - `vault_reducer.adb:435:31`: `medium: precondition might fail, cannot prove Trace.Before_Steps_Ran = Pipeline.Before_Auth.Count` (`Resume_From_Auth`).
  - `http2_webserver-workflow-auth_gate.adb:26, 93` (in instantiation at `vault_reducer.adb:145`): `medium: precondition might fail, cannot prove Ctx.Auth_Verified`.
  - `vault_reducer.adb:85, 128, 714, 1241`: `medium: postcondition might fail, cannot prove Ctx.Auth_Verified` (prover time/memory limit).
- **Counterexample (if any):** Prover timeout / missing `Context_Valid` predicate on `Auth_Gate`.
- **Diagnosis:**
  1. `HTTP2_Webserver.Workflow.Auth_Gate` lacked a `with function Context_Valid (Ctx : Workflow_Context) return Boolean;` formal predicate (the same pattern used by `Rate_Limiter.Limiter`), so `Begin_Auth` and `Complete_Session_Lookup` could neither assume nor guarantee `Context_Invariant (GS.Ctx)` across calls.
  2. `Gate_Authorize_Request` guarded `Trace.Stopped_Phase /= Phase_None` but did not guard `Trace.Before_Steps_Ran /= State.Ctx.Match.Pipeline.Before_Auth.Count` before calling `Resume_From_Auth`.
  3. `Set_Auth_State` did not carry `Context_Invariant (Ctx)` in its `Pre`/`Post`, forcing provers to re-expand all 11 variants of `Vault_Context`.
- **Fix / Diff Summary:**
  1. Added `with function Context_Valid (Ctx : Workflow_Context) return Boolean;` with `Pre => Context_Valid (Ctx)` and `Post => Context_Valid (Ctx)` to `HTTP2_Webserver.Workflow.Auth_Gate` (and updated `Spark_Webserver_Verify`).
  2. Passed `Gate_Context_Valid` to `Vault_Auth_Gate`, added the `Trace.Before_Steps_Ran` guard in `Gate_Authorize_Request`, and added `Context_Invariant (Ctx)` to `Set_Auth_State`'s `Pre`/`Post`.
  3. Set `Proof_Switches ("Ada") use ("-j0")` in `demo_app.gpr`.
- **Outcome:** Re-running `http2_webserver` gates and `demo_app` GNATprove.

### Iteration 6 (v4) — `Vault_Reducer` (modular helper decomposition & full `Resume_From_Auth` trace guard)
- **Gate:** `gnatprove` (`meta_e2e_testing/demo_app`, `-u vault_reducer.ads vault_reducer.adb vault_workflows.ads vault_workflows.adb --level=2 --mode=all --warnings=error --checks-as-errors=on`)
- **Check / Message:**
  - `vault_reducer.adb:311, 369`: `medium: assertion might fail` (`pragma Assert (State.Ctx.Auth_Verified)` accidentally duplicated into `Gate_Prepare_Session_Lookup` and `Gate_Resolve_Session_Reply`).
  - `vault_reducer.adb:446`: `medium: precondition might fail, cannot prove not Trace.Auth_Lookup_Ran` (`Resume_From_Auth`).
  - `vault_reducer.adb:130, 726, 1253`: `medium: postcondition might fail, cannot prove Ctx.Auth_Verified` (`provers reached time and memory limit` in monolithic 200-500 line `Gate_Dispatch_Authorized`, `Step_Request`, and `Step_DB_Reply` mutating 11-variant `Vault_Context`).
- **Counterexample (if any):** Prover timeout / memory limit on large multi-branch procedures over 11-variant discriminated `Vault_Context`.
- **Diagnosis:**
  1. The two accidental `pragma Assert (State.Ctx.Auth_Verified)` lines ran before authentication completed.
  2. `Resume_From_Auth` requires all 7 pre-auth `Trace` fields (`Stopped_Phase = Phase_None`, `Before_Steps_Ran = Pipeline.Before_Auth.Count`, `not Auth_Lookup_Ran`, `not During_Auth_Ran`, `After_Steps_Ran = 0`, `not Handler_Ran`, `not Completed`).
  3. Keeping 10+ workflow branches inside monolithic `Step_Request`, `Step_DB_Reply`, and `Gate_Dispatch_Authorized` caused SMT VC explosion over the 11-variant discriminated `Vault_Context` record; splitting into small per-workflow helpers (like `Step_Batch_DB_Reply`, which already proved cleanly) isolates each variant's VC.
- **Fix / Diff Summary:**
  1. Removed the two misplaced `pragma Assert` lines.
  2. Guarded all 7 `Resume_From_Auth` `Trace` preconditions in `Gate_Authorize_Request`.
  3. Decomposed `Gate_Dispatch_Authorized`, `Step_Request`, and `Step_DB_Reply` into small per-workflow helper procedures with `Pre`/`Post => Context_Invariant (Ctx)` contracts.
- **Outcome:** Re-running `demo_app` build and GNATprove on `Vault_Reducer` and `Vault_Workflows`.

### Iteration 7 (v4) — `Vault_Reducer` (final 4 checks: `Gate_Dispatch_Authorized` unprovable `Default_Next_Action` branch + SMT hints & `Init_Auth_Gate_State` extraction)
- **Gate:** `gnatprove` (`meta_e2e_testing/demo_app`, `-u vault_reducer.ads vault_reducer.adb vault_workflows.ads vault_workflows.adb --level=2 --mode=all --warnings=error --checks-as-errors=on`)
- **Check / Message:**
  - `vault_reducer.adb:164:24`: `medium: postcondition might fail, cannot prove Next.Kind = Action_Respond` (`Gate_Dispatch_Authorized`).
  - `vault_reducer.adb:90, 1002, 1827`: `medium: postcondition might fail, cannot prove Ctx.Auth_Verified` (`Gate_Prepare_Session_Lookup`, `Step_Request`, `Step_HTTP_Reply`, prover time/memory limit).
- **Counterexample (if any):** On `Gate_Dispatch_Authorized`'s defensive guard branch when `Resp_Body'Length < Max_JSON_Resp_Bytes`, `Next` was left at `Default_Next_Action` which has no `Post => Result.Kind = Action_Respond`.
- **Diagnosis:**
  1. `Gate_Dispatch_Authorized` fell through with `Default_Next_Action` instead of `Emit_JSON_Response (Status_500_Internal_Server_Error, Empty_Field_List, 0, Next)` when `Resp_Body'Length < Max_JSON_Resp_Bytes`.
  2. `Step_Request` still combined all 7 authenticated variant initializations + 2 precheck copy loops + `Vault_Auth_Gate.Begin_Auth` in one procedure, causing SMT timeout; extracting `Init_Auth_Gate_State` decouples them cleanly.
  3. Adding local `pragma Assert (not Is_Protected_Step (Step_Done))` / `pragma Assert (not Is_Protected_Step (Step_Session_Lookup))` hints in `Gate_Prepare_Session_Lookup` and `Step_HTTP_Reply` avoids re-expanding `Is_Protected_Step` over the 11-variant record.
- **Fix / Diff Summary:**
  1. Replaced the `else` fallback in `Gate_Dispatch_Authorized` with `Emit_JSON_Response (Status_500_Internal_Server_Error, HTTP2.HPACK.Empty_Field_List, 0, Next)`.
  2. Extracted `Init_Auth_Gate_State` from `Step_Request`.
  3. Added `pragma Assert` hints for `Is_Protected_Step` in `Gate_Prepare_Session_Lookup` and `Step_HTTP_Reply`.
- **Outcome:** Re-running `demo_app` build and GNATprove.

### Iteration 8 (v4) — `Vault_Reducer` (`Step_Request`, `Step_HTTP_Reply` final 2 checks & dead `Next` assignment)
- **Gate:** `gnatprove` (`meta_e2e_testing/demo_app`, `-u vault_reducer.ads vault_reducer.adb vault_workflows.ads vault_workflows.adb --level=2 --mode=all --warnings=error --checks-as-errors=on`)
- **Check / Message:**
  - `vault_reducer.adb:607:17`: `warning: unused assignment` (`Next := Default_Next_Action;` in `Gate_Dispatch_Authorized`).
  - `vault_reducer.adb:1132:19` (`Step_Request`) & `vault_reducer.adb:1857:19` (`Step_HTTP_Reply`): `medium: postcondition might fail, cannot prove Ctx.Auth_Verified` (provers reached time/memory limit on `Step_Done` paths).
- **Counterexample (if any):** Prover timeout expanding `Is_Protected_Step (Step_Done)` across multiple early-return paths.
- **Diagnosis:** Adding `Emit_JSON_Response` in Iteration 7 made the initial `Next := Default_Next_Action;` in `Gate_Dispatch_Authorized` dead, and the remaining `Step_Done` early-return paths in `Step_Request` and `Step_HTTP_Reply` lacked the `pragma Assert (not Is_Protected_Step (Step_Done))` hint.
- **Fix / Diff Summary:** Removed the dead `Next := Default_Next_Action;` in `Gate_Dispatch_Authorized` and added `pragma Assert (not Is_Protected_Step (Step_Done));` at the entry of `Step_Request` and `Step_HTTP_Reply` (plus `pragma Assert (Context_Invariant (GS.Ctx));` in `Step_Request`).
- **Outcome:** Re-running `demo_app` build and GNATprove.

### Iteration 9 (v4) — `HTTP2_Webserver.Workflow.Auth_Gate` & `Vault_Reducer` (`Is_Authorized` postcondition)
- **Gate:** `gnatprove` (`meta_e2e_testing/demo_app`, `-u vault_reducer.ads vault_reducer.adb vault_workflows.ads vault_workflows.adb --level=2 --mode=all --warnings=error --checks-as-errors=on`)
- **Check / Message:** `vault_reducer.adb:1131:19` (`Step_Request`, 21/22 proved) & `vault_reducer.adb:1858:19` (`Step_DB_Reply`, 55/56 proved): `medium: postcondition might fail, cannot prove Ctx.Auth_Verified`.
- **Counterexample (if any):** `Auth_Gate.Begin_Auth` and `Complete_Session_Lookup` had no postcondition linking `Outcome = Gate_Authorized` to `Ctx.Auth_Verified`.
- **Diagnosis:** `Step_Request` and `Step_DB_Reply` are the only two subprograms calling `Vault_Auth_Gate.Begin_Auth` / `Complete_Session_Lookup`; because `Auth_Gate` did not advertise `if Outcome = Gate_Authorized then Is_Authorized (Ctx)` (nor `if Next.Kind = Action_Respond then ...` bounds on the `Gate_Authorized` path), callers could not prove auth-gating postconditions on the `Gate_Authorized` branch.
- **Fix / Diff Summary:**
  1. Added `with function Is_Authorized (Ctx : Workflow_Context) return Boolean;` to `HTTP2_Webserver.Workflow.Auth_Gate` and strengthened `Begin_Auth` / `Complete_Session_Lookup` postconditions with `(if Outcome = Gate_Authorized then Is_Authorized (Ctx))` and response header/body bounds.
  2. Passed `Gate_Is_Authorized` in `Spark_Webserver_Verify` and `Vault_Reducer`, and added `State.Ctx.Auth_Verified = State.Ctx'Old.Auth_Verified` to `Gate_Dispatch_Authorized`'s postcondition.
- **Outcome:** Re-running `http2_webserver` gates and `demo_app` GNATprove.

### Iteration 10 (v4) — `Vault_Reducer` (`Handle_Req_Auth` & `Handle_DB_Session_Lookup` extraction to eliminate 9 MB VC memout)
- **Gate:** `gnatprove` (`meta_e2e_testing/demo_app`, `-u vault_reducer.ads vault_reducer.adb vault_workflows.ads vault_workflows.adb --level=2 --mode=all --warnings=error --checks-as-errors=on`)
- **Check / Message:** `vault_reducer.adb:1137:19` (`Step_Request`, 21/22 proved) & `vault_reducer.adb:1864:19` (`Step_DB_Reply`, 55/56 proved): `medium: postcondition might fail, cannot prove Ctx.Auth_Verified` (`provers reached time and memory limit`).
- **Counterexample (if any):** `vault_reducer__step_request.gnat-json` was 9.0 MB because `Gate_State` (`Vault_Context` + `Field_List`) lived in the same subprogram as all non-auth request/DB handlers.
- **Diagnosis:** Declaring `GS : Gate_State` and calling `Vault_Auth_Gate.Begin_Auth` / `Complete_Session_Lookup` inside the top-level dispatchers `Step_Request` and `Step_DB_Reply` merged the 11-variant `Vault_Context` + `Gate_State` theories across all branches, causing SMT memory-limit exhaustion on the postcondition.
- **Fix / Diff Summary:** Extracted `Handle_Req_Auth` from `Step_Request` and `Handle_DB_Session_Lookup` from `Step_DB_Reply` so `Gate_State` is isolated in tiny single-purpose helpers and `Step_Request` / `Step_DB_Reply` only dispatch to contracted helpers.
- **Outcome:** Re-running `demo_app` build and GNATprove.

### Iteration 11 (v4) — `Vault_Reducer.Step_DB_Reply` (extract `Handle_DB_Schema_Validate` & `Handle_DB_OTP_Insert` to close final 1/1 VC)
- **Gate:** `gnatprove` (`meta_e2e_testing/demo_app`, `-u vault_reducer.ads vault_reducer.adb vault_workflows.ads vault_workflows.adb --level=2 --mode=all --warnings=error --checks-as-errors=on`)
- **Check / Message:** `vault_reducer.adb:1980:19` (`Step_DB_Reply`): `medium: postcondition might fail, cannot prove Ctx.Auth_Verified` (`provers reached time and memory limit`).
- **Counterexample (if any):** `Step_Request`, `Handle_Req_Auth`, and `Handle_DB_Session_Lookup` all proved 100%; only `Step_DB_Reply` remained with 1 check timed out.
- **Diagnosis:** `Step_DB_Reply` still contained the two remaining inline `Step_Schema_Validate` and `Step_OTP_Insert` bodies alongside the 4 helper calls, pushing its VC over the SMT memory limit.
- **Fix / Diff Summary:** Extracted `Handle_DB_Schema_Validate` and `Handle_DB_OTP_Insert` out of `Step_DB_Reply` so `Step_DB_Reply` is a pure dispatcher over contracted helpers (matching `Step_Request`).
- **Outcome:** Re-running `demo_app` build and GNATprove.

### Iteration 12 (v4) — `Vault_Reducer.Step_DB_Reply` (`Abort_With_Error` helper)
- **Gate:** `gnatprove` (`meta_e2e_testing/demo_app`, `-u vault_reducer.ads vault_reducer.adb vault_workflows.ads vault_workflows.adb --level=2 --mode=all --warnings=error --checks-as-errors=on`)
- **Check / Message:** `vault_reducer.adb:2123:19` (`Step_DB_Reply`): `medium: postcondition might fail, cannot prove Ctx.Auth_Verified` (`provers reached time and memory limit`).
- **Counterexample (if any):** Only 1 check left in all of `Vault_Reducer` + `Vault_Workflows`.
- **Diagnosis:** `Step_DB_Reply` still had 4 inline `if Ctx.Kind = Workflow_Batch_Items then Ctx.Batch_In_Tx := False; end if; Ctx.Step := Step_Done;` mutations of the 11-variant `Vault_Context` record across its error branches, whereas `Step_Request` (which proved cleanly) only called contracted helpers.
- **Fix / Diff Summary:** Extracted `Abort_With_Error` (with `Post => Context_Invariant (Ctx) and then Next.Kind = Action_Respond ...`) and replaced all 4 inline error-reset blocks in `Step_DB_Reply` with calls to `Abort_With_Error`.
- **Outcome:** Re-running `demo_app` build and GNATprove.

### Iteration 13 (v4) — `tools/ada4m_gen.py` (`Tag_To_Step` completeness postcondition) & `Vault_Reducer.Step_DB_Reply`
- **Gate:** `gnatprove` (`meta_e2e_testing/demo_app`, `-u vault_reducer.ads vault_reducer.adb vault_workflows.ads vault_workflows.adb --level=2 --mode=all --warnings=error --checks-as-errors=on`)
- **Check / Message:** `vault_reducer.adb:2178:24` (`Step_DB_Reply`): `medium: postcondition might fail, cannot prove Next.Kind = Action_Tx_Rollback`. (`Context_Invariant` is now 100% proved everywhere!)
- **Counterexample (if any):** `Tag_To_Step` postcondition `(if Valid then Step_Tag (Step) = Tag else Step = Step_Idle)` did not guarantee `Valid = (Tag <= Max_Step_Tag)`, so callers could not prove `Valid = True` when `Tag = Step_Tag (Ctx'Old.Step)`.
- **Diagnosis:** Without `Valid = (Tag <= Max_Step_Tag)` on `Tag_To_Step`, GNATprove allowed the `not Tag_Valid` branch to be taken even when `Event.Query_Tag = Step_Tag (Ctx'Old.Step)`, bypassing `Step_Batch_DB_Reply` and `Action_Tx_Rollback`.
- **Fix / Diff Summary:** Strengthened `Tag_To_Step`'s generated postcondition in `tools/ada4m_gen.py` to `Valid = (Tag <= Max_Step_Tag) and then (if Valid then Step_Tag (Step) = Tag else Step = Step_Idle)` and regenerated `vault_workflows.ads` (`--check` verified).
- **Outcome:** Re-running `demo_app` build and GNATprove.

### Milestone (v4) — Typed Workflows, Discriminated `Vault_Context`, Pure SPARK `Vault_Reducer`, & Live E2E Verification (PASS)
- **Codegen (`tools/ada4m_gen.py --check`):** PASS (`vault_tables.ads`, `vault_dto.ads/.adb`, `vault_workflows.ads/.adb` in sync with `vault_spec.json`, including bijective `Step_Tag`/`Tag_To_Step` with `Valid = (Tag <= Max_Step_Tag)`, `Workflow_Requires_Auth`, `Step_Workflow`, `Is_Protected_Step`, `Step_Expects_Event`, and `Is_Legal_Transition`).
- **`demo_app` (`vault_api` + `vault_enrichment`):**
  - Replaced monolithic `Vault_Context` with mutable discriminated variant `Vault_Context (Kind : Workflow_Kind := Workflow_None)` in pure `SPARK_Mode => On` `Vault_Reducer`.
  - Moved all multi-step orchestration (`On_Request`, `On_DB_Reply`, `On_HTTP_Reply`) out of `SPARK_Mode => Off` `Vault_Callbacks` (shrunk from 1,303 LOC to a thin ~240-LOC I/O boundary) into `Vault_Reducer.Step` using `HTTP2_Webserver.Workflow.Auth_Gate` and `Emit_*` action builders.
  - Formally proved `Context_Invariant`, auth gating before protected DB/HTTP/Tx actions, transaction rollback on failed queries (`Outcome.Tx_Failed`), `Integer_32` bounds on untrusted upstream `Risk_Score`, and response header/body bounds.
  - `alr -n build -- -gnatwae -gnatyg -gnat2022`: PASS (0 warnings/errors).
  - `alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on`: PASS (**15,202 / 15,202 checks proved**, 0 unproved, 0 justified, 0 `pragma Assume`, 0 `Unchecked_Conversion`, 0 `Unchecked_Access`).
- **`e2e_app`:** Updated `E2E_Callbacks` to use `HTTP2_Webserver.Workflow` `Emit_*` builders.
  - `alr -n build -- -gnatwae -gnatyg -gnat2022`: PASS.
  - `alr -n gnatprove -- --no-subprojects --level=2 --mode=all --warnings=error --checks-as-errors=on`: PASS (**10,281 / 10,281 checks proved**, 0 unproved).
- **Live Compose E2E (`test_demo_e2e.py`):** PASS (`40s`, `=== ALL ADA4MICROSERVICES DEMO E2E CHECKS PASSED ===`, Phases 1–8 + Phase 7b, clean teardown).
- **Live Compose E2E (`test_pg19_e2e.py`):** PASS (`27s`, `ALL PG 19 E2E CHECKS PASSED`, TCP + `AF_UNIX`, `SCRAM-SHA-256`, `PG_POOL_SIZE=1`, `SIGTERM` drain, clean teardown).

---

## Roadmap v5 E2E Verification (`test_pg19_e2e.py` & `test_demo_e2e.py`)

### Milestone (v5) — Live Compose E2E Suites (PASS)
- **Changes:**
  - Updated `e2e_app.adb`, `vault_api.adb`, and `vault_enrichment.adb` `App_Handlers` for `On_Stream_Chunk`.
  - Extended `meta_e2e_testing/test_demo_e2e.py` to send a known W3C `traceparent` header to `vault_api` (`POST /api/items`) and verify cross-service `trace_id` correlation + fresh `span_id` rotation across `vault_api` and `vault_enrichment` structured JSON access logs (and valid `trace_id`/`span_id` on every access log line).
- **Builds (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** `e2e_app` PASS (0 warnings); `demo_app` (`vault_api` + `vault_enrichment`) PASS (0 warnings).
- **PG 19 Suite (`python3 meta_e2e_testing/test_pg19_e2e.py`):** **ALL PG 19 E2E CHECKS PASSED** (46 s, TCP + `AF_UNIX`, `SCRAM-SHA-256`, `PG_POOL_SIZE=1` contention, clean `SIGTERM` drain).
- **Demo Suite (`python3 meta_e2e_testing/test_demo_e2e.py`):** **ALL ADA4MICROSERVICES DEMO E2E CHECKS PASSED** (54 s, including W3C `traceparent` propagation and structured JSON access log correlation across `vault_api` -> `vault_enrichment`).
