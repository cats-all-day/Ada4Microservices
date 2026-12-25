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
