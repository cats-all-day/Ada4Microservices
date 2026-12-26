# `meta_e2e_testing` — Real PostgreSQL 19 Compose E2E Suite

Reproducible Compose-based end-to-end integration test running `http2_webserver` against a real `docker.io/library/postgres:19` container, exercising wire-level interoperability across `pg_wire`, `pg_pooler`, `pg_data`, and `http2_webserver`.

## Services (`compose.yaml`)

| Service | Transport to PG 19 | Host Binding | Notes |
| :--- | :--- | :--- | :--- |
| `postgres` | TCP `5432` + `/run/postgresql` | *(none)* | `postgres:19`, `SCRAM-SHA-256` auth, `pg_isready` healthcheck, data volume at `/var/lib/postgresql` |
| `http2_webserver` | TCP (`PGHOST=postgres`) | `127.0.0.1:18080:8080` | `PG_POOL_SIZE=1`, `init: true`, `stop_signal: SIGTERM`, read-only binary bind mount |
| `http2_webserver_unix` | `AF_UNIX` (`PG_SOCKET_PATH=/run/postgresql`) | `127.0.0.1:18081:8080` | Cloud SQL-style Unix socket path over shared `pg_socket` volume, `PG_POOL_SIZE=1`, `init: true` |

All host port bindings are restricted to `127.0.0.1`. `postgres` is not exposed on the host.

## Quick Start

Requires Python 3.10+ (stdlib only) and either `podman compose` or `docker compose`.

```bash
python3 meta_e2e_testing/test_pg19_e2e.py
```

### Options

- `--engine {podman,docker}` — Force container engine (auto-detected by default).
- `--project NAME` — Compose project name (default: `ada4m_pg19_e2e`).
- `--tcp-port PORT` / `--unix-port PORT` — Host loopback ports (defaults: `18080` / `18081`).
- `--rebuild-binary` — Rebuild `meta_e2e_testing/e2e_app/bin/e2e_app` (linking `http2_webserver`) via `localhost/spark-ada-env:latest` before running.
- `--keep-up` — Skip `compose down -v --remove-orphans` after the run for debugging.

### Manual Compose Usage

```bash
cd meta_e2e_testing
podman compose -p ada4m_pg19_e2e up -d --build
# ... inspect logs or probe 127.0.0.1:18080 / 127.0.0.1:18081 ...
podman compose -p ada4m_pg19_e2e down -v --remove-orphans
```

## Test Phases (`test_pg19_e2e.py`)

1. **Readiness Lifecycle:** Starts both webservers before `postgres:19`, asserts `/healthz` is `200` and `/readyz` is `503`, then starts `postgres:19`, waits for `pg_isready` healthcheck, and asserts `/readyz` transitions to `200` with `available_pool_slots == 1`. Confirms PostgreSQL 19.x version, `scram-sha-256` `pg_hba_file_rules`, and 2 active `ada4microservices` backend connections (1 TCP + 1 Unix socket).
2. **Extended Queries over `SCRAM-SHA-256`:** Runs `GET`/`HEAD /api/db/ping`, parameterized `POST /api/db/echo` (ASCII, SQL-injection probe, UTF-8/emoji, empty string), and `415`/`400` negative checks followed by pool recovery on both TCP and Unix socket servers.
3. **Transaction-Mode Pooling Contention (`PG_POOL_SIZE=1`):** Fires 12 concurrent TCP connections (`threading.Barrier`), 8 multiplexed streams on a single TCP HTTP/2 connection (matching the server's advertised `SETTINGS_MAX_CONCURRENT_STREAMS=8`), and 8 concurrent Unix socket connections with distinct payloads. Asserts zero crosstalk, zero errors, `available_pool_slots == 1`, and exactly 1 backend per service after contention.
4. **Clean `SIGTERM` Graceful Drain:** On both TCP and Unix servers, opens an in-flight `POST /api/db/echo` stream (`PING` barrier), sends `SIGTERM`, asserts Phase-1 `GOAWAY(2^31-1, NO_ERROR)`, asserts new connections are rejected, asserts `/readyz` on the existing connection flips to `503` (`shutting_down: true`), completes the in-flight `POST /api/db/echo` with `200` against live PostgreSQL 19, and asserts container exit code `0`. Checks Postgres logs for zero unexpected `FATAL:` entries (allowing the transient `pg_isready` startup probe) and confirms `method=scram-sha-256` authentication for `application_name=ada4microservices`.
5. **Teardown:** Unconditionally runs `compose down -v --remove-orphans`.

---

## Full-Stack Two-Server Demo (`compose.demo.yaml` + `demo_app/` + `test_demo_e2e.py`)

Exercises the full `Ada4Microservices` stack across two `http2_webserver` services (`vault_api` user-facing `h2c` + `vault_enrichment` internal/unexposed `h2c`), real `postgres:19` (`SCRAM-SHA-256` + `PG_Data.Schema` validation of `demo_app/migrations/001_init.sql`), and local `axllent/mailpit` for end-to-end OTP email delivery:

```bash
python3 meta_e2e_testing/test_demo_e2e.py
```

Covers:
1. Pre-PG readiness (`/healthz=200`, `/readyz=503 -> 200`), `PG_Data.Schema` validation across `app_sessions`, `otp_challenges`, and `vault_items`, and global outer bookend short-circuiting (`403 bookend_blocked`).
2. End-to-end `one_time_code` OTP via Mailpit (request -> Mailpit API fetch -> verify -> mint `Set-Cookie`), attempt lockout, and single-use replay rejection.
3. Negative auth (`401` missing/invalid/duplicate/expired/revoked sessions; `403` insufficient grants) and full 3-phase `HTTP2_Router.Pipeline.Runner` (`before_auth -> during_auth -> after_auth`) + 3-action continuation (`Action_Query_DB -> Action_Call_HTTP (h2c) -> Action_Query_DB -> Action_Respond`).
4. Payload validation (`415`, `400`, `413`) and edge cases (SQL-injection strings, UTF-8/emoji, empty body).
5. `PG_POOL_SIZE=1` concurrency (`10` parallel connections + `8` multiplexed HTTP/2 streams, zero `Stream_Context` crosstalk).
6. Rate limiting (`429` + `retry-after`) and window reset recovery (`200`).
7. Upstream fault handling (`502` on upstream error status, `503` when upstream is temporarily unavailable, and `201` recovery).
8. Clean two-phase `GOAWAY` `SIGTERM` graceful drain (exit code `0`), structured JSON access + outer bookend logs on both servers, PG 19 `SCRAM-SHA-256` log verification, and `compose down -v --remove-orphans`.
