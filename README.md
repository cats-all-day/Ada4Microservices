# Ada4Microservices

> “The power of tokens! In the palm of our hands! The future is whatever we wish it to be.”

---

> “BUT YOU HAVE NO TECH INFLUENCERS! NO APOCALYPSE PREDICTIONS! NO $50/MILLION OUTPUT TOKEN MODELS!” — *you already know lmao*
>
> “Yeah. And doesn’t that scare you to death?” — *everyone at DeepMind that COOKED with the Gemini 4 line*

---

> "Dr. Ada, I'm Confidentiality, Integrity, Availability."
>
> "He wasn't alone."
>
> "Uh, you don't get to bring Absence of Run-Time Errors."
>
> "They prove more than that."
>
> "Don't worry, no dynamic analysis for them."
>
> "And why would I want that?"
>
> "They work for the prover. The static man."
>
> "SPARK? Get 'em on board, I'll call it in!"
>
> ...
>
> "The flight plan I just filed with the tech influencers lists a borrow checker, GREP rewrites, but no statically verified invariants! First one to crash gets a blogpost!"
>
> "...."
>
> "WHO PAID YOU TO GENERATE THIS CODE!?"
>
> "..."
>
> \*bang\*
>
> "He didn't get Twitter traction so good. Who wants to try next?"
>
> "..."
>
> "TELL ME ABOUT SPARK! WHY DOES IT PROVE SO MUCH?!?"
>
> "..."
>
> "Lotta loyalty for an LLM!"
>
> "Or perhaps he's wondering why someone would check bounds at runtime to avoid an exploit."
>
> "At least you can speak HTTP/2, who are you?"
>
> "It doesn't matter who I am, what matters are my proven invariants. No one cared about my language until LLMs became good."
>
> "If I removed GNATprove, would you be exploitable?"
>
> "It would be extremely painful."
>
> "You're a forgotten language."
>
> "For you."

---

> “What are you trying to do?!” — *people without imagination*
>
> “Resurrect beside me! SPARK Stone! SPARK Bronze! SPARK Silver! SPARK Gold! Furthermore, SPARK/Ada’s effect activates! As many times as I wish, I can run GNATprove! ADAChads, I’m going to connect our proofs in order to save software!”
>
> …
>
> “A NEW STATE OF SOFTWARE! SPARK GOLD WEB APPLICATIONS! LIMIT OVER ACCEL SYNCHRO! THE EVOLUTION OF SOFTWARE! ADA4MICROSERVICES!”
>
> “RUST! THIS IS THE MAKEUP OF ASSURED SOFTWARE! IT’S THE PROOF OF OUR SAFETY!” — *Yusei, dueling to save Neo Domino City (apocryphal) (true in our hearts)*

---

> “But no humans have reviewed this code!”
>
> “And thanks to GNATprove, they’ll never have to.” — *anonymous hero*

---

> “O that we now had here but one ten-thousand of those unreleased models in the labs that no API can reach to-day!”
>
> “What’s he that wishes so? My coworker, a claude-land? No, my fair coworker; If we are mark’d to consume tokens, we are enough to drive datacenter usage; and if to produce software, the fewer the persons of the year, the greater the share of honour. God’s will! I pray thee, wish not one doomsday prediction more. By Jove, I am not covetous for regulatory capture, Nor care I the profits of the labs, It yearns me not if headlines and blogs others gain; Such outward things dwell not in my desires. But if it be a sin to covet assured software, I am the most offending soul alive. No, faith, my coz, wish not an unreleased model from the labs. God’s peace! I would not lose so great an honour As one unreleased model methinks would share from this repository For the best hope I have. O, do not wish one more! Rather proclaim it, claude-land, through my host, That he which needs more than Gemini for software, Let him depart; his passport shall be made, and $50/million output tokens for usage shall be taken from his purse; We would not run GNATprove in that man’s company That fears safety filters rerouting his prompt.” — *Henry V, before facing APTs in cyberspace (apocryphal)*

---

> “You were prepared to do your best  
> Had what it takes to pass GNATprove  
> All those doubts you can dismiss  
> Turns out you were prepared for this!  
> You clearly have just what it takes  
> To pass GNATprove with such high stakes  
> We knew for sure you would prevail  
> Since when does Gemini ever fail?”

---

## Engineering Overview

**Ada4Microservices** is a monorepo of formally verified **Ada 2022 / SPARK (Gold)** crates implementing a microservice stack (HTTP/2, JSON, typed JSON record binding, authentication & fail-closed route authorization, three-phase route middleware pipelines, PostgreSQL wire protocol v3.2, transaction-mode connection pooling with Unit-of-Work & RLS context bindings, typed data access / limited ORM & Postgres-native helpers, sessions, OTP authentication, in-memory & PostgreSQL-backed bounded rate limiting, an isolated client-only TLS wrapper, a thin Linux serverless runtime with configurable global outer bookends and structured JSON logging, and a real PostgreSQL 19 Compose E2E suite) together with append-only proof-engineering trajectory logs.

---

### Architectural Principles & Constraints

- **Sans-I/O Core + Isolated I/O & FFI Shells:**
  - **11 of 13 Alire crates** are pure, platform-independent Sans-I/O static libraries with `SPARK_Mode => On` on every `.ads`/`.adb` file, zero OS/socket/filesystem/clock/RNG/C bindings (`Interfaces.C`, `GNAT.Sockets`, `Ada.Text_IO`, `Ada.Calendar`, `Ada.Containers`, `Unbounded_String`, `Import`), and zero heap allocations / `access` types.
  - All operating-system interaction (`poll(2)`, `signalfd(2)`, TCP & `AF_UNIX` sockets, `/dev/urandom`, wall-clock timestamps, unbuffered structured JSON logging to `stdout`, environment/CLI loading) is confined exclusively to 5 explicitly annotated `SPARK_Mode => Off` boundary packages inside the linkable `http2_webserver` library (`POSIX`, `Logger`, `Env`, `PG_Driver`, `Server`). Static file serving and demo routes have been removed from `http2_webserver` so applications own their own startup, route tables, handlers, and middleware.
  - Client-only TLS (`tls_client`) is isolated in its own standalone crate wrapping `s2n-tls` (`v1.7.17`) and `AWS-LC` (`v5.19.0`) behind a minimal C11 shim (`c_shim/ada4m_tls.c`/`.h`), with `SPARK_Mode => Off` strictly confined to `TLS_Client.Shim` while its public types and handle-lifecycle session state machine (`TLS_Client`, `TLS_Client.Types`, `TLS_Client.Session`) are formally proved in SPARK Gold.
- **Statically Bounded Memory:** Every pure library crate operates over fixed-capacity arenas, ring buffers, bounded strings, and caller-provided octet buffers with deterministic memory bounds and zero garbage collection.
- **Pure Ada/SPARK Cryptography in Core Crates:** `PG_Wire.Crypto` implements FIPS 180-4 SHA-256, RFC 2104 HMAC-SHA-256, PBKDF2-HMAC-SHA-256, RFC 1321 MD5, strict RFC 4648 Base64, and constant-time equality directly in verified SPARK; `app_session_management` and `one_time_code` reuse these primitives with zero C crypto bindings (`s2n-tls`/`AWS-LC` are confined exclusively to the isolated `tls_client` crate).
- **SPARK Gold Anti-Cheating Invariants (from [`AGENTS.md`](AGENTS.md)):**
  - **0** `pragma Assume` across all 13 crates' `src/` directories.
  - **0** `Unchecked_Conversion` and **0** `Unchecked_Access` across all 13 crates' `src/` directories.
  - **0** `SPARK_Mode => Off` inside any of the 11 pure Sans-I/O library crates.
  - Contracts (`Pre`, `Post`, `Contract_Cases`, subtype bounds) are never weakened to silence `gnatprove`; generic crates (`json_binder`, `app_auth`, `http2_router`, `pg_data`, `rate_limiter`, `http2_webserver`) ship dedicated SPARK instantiation harnesses (`spark_binder_verify`, `spark_auth_verify`, `spark_router_verify`, `spark_repo_verify`, `spark_orm_verify`, `spark_rate_limiter_verify`, `spark_webserver_verify`) so concrete generic instantiations are formally proved alongside library units.
- **Strict Compiler, Style, & Line-Ending Enforcement:**
  - Every crate `.gpr` compiles with `-gnat2022 -gnatwae -gnatyg -gnata` (Ada 2022, all warnings as errors, GNAT style checks including 79-column line limit, and runtime contract assertions active).
  - `.gitattributes` enforces `LF` line endings for `*.ads`, `*.adb`, `*.gpr`, `*.toml`, `Containerfile`, and `*.sh` because `-gnatyg` rejects `CRLF`.
- **Deterministic Verification Gates (per crate):**
  1. **Build:** `alr build -- -gnatwae -gnatyg -gnat2022`
  2. **Prove (SPARK Gold):** `alr gnatprove -- --level=2 --mode=all --warnings=error` (milestone sign-offs additionally pass `--checks-as-errors=on`; `.gpr` files enable `-j0` parallelism)
  3. **Test:** `alr test` (builds and executes each crate's `tests/*_tests.gpr` runner with `-gnata` assertions enabled)
- **Trajectory Capture:** Per [`AGENTS.md`](AGENTS.md), every non-trivial build, prover, or test failure → diagnosis → fix cycle is recorded append-only under [`trajectory/`](trajectory/) rather than squashed or hidden.

---

### Crate Dependency Graph

All inter-crate dependencies are pinned locally via `[[pins]]` in each crate's `alire.toml` (and `with`ed in `.gpr` project files):

```text
Leaf Sans-I/O crates (no internal crate deps):            Isolated FFI crate:
  http2     app_auth     json_parser     pg_wire            tls_client
    │          │            │   │          │  │             (wraps s2n-tls
    │          │            │   ▼          │  │              & AWS-LC)
    │          │            │ json_binder  │  │
    │          │            │  │   │       │  │
    │          │            ▼  ▼   │       │  ▼
    │          │           pg_data ◄───────┼──┤
    │          │           (postgres_      │  ▼
    │          │           data_access)    │ pg_pooler
    │          │           │     │         │ (postgres_
    ▼          ▼           │     ▼         │  connection_
  http2_router ◄───────────┼─────┼─────────┤  pooler)
    │  (uses http2,        │     ▼         │     │
    │   app_auth,          │  rate_        │     │
    │   json_parser,       │  limiter      │     │
    │   json_binder)       │     │         │     │
    │                      ▼     │         │     │
    │               app_session_ │         │     │
    │                management  │         │     │
    │               (uses http2, │         │     │
    │                pg_wire,    │         │     │
    │                pg_data)    │         │     │
    │                   │        │         │     │
    │                   ▼        │         │     │
    │              one_time_code │         │     │
    │              (uses pg_wire,│         │     │
    │               pg_data,     │         │     │
    │               app_session) │         │     │
    ▼                            ▼         ▼     ▼
  http2_webserver (static library) ◄──────────────
    (direct deps: http2, http2_router, pg_wire,
                  pg_pooler, rate_limiter)
```

---

### Crates & Subdirectories

Across the **13 Alire crates**, the codebase contains **188 Ada/SPARK source files (53,658 non-blank LOC)**, **2 C11 shim files (279 non-blank LOC)** in `tls_client/c_shim/`, and **31 Ada/SPARK test/verification harness files (15,189 non-blank LOC)** — **219 Ada/SPARK files (68,847 LOC)** and **221 total source/test files (69,126 LOC)**. Every crate's latest milestone recorded **0 unproved checks** and **0 justified checks** under GNATprove `--level=2 --mode=all --warnings=error`.

| Directory | Alire Crate (`Kind`) | Internal Deps (`.gpr`) | `src` Files / LOC | `tests/src` Files / LOC | SPARK Scope | Recorded GNATprove Milestone |
| :--- | :--- | :--- | :---: | :---: | :--- | :--- |
| [`http2/`](http2/) | `http2` (static lib) | — | 21 / 7,242 | 1 / 895 | 100% SPARK Gold (`Pure`) | 1,788 / 1,788 proved |
| [`json_parser/`](json_parser/) | `json_parser` (static lib) | — | 13 / 3,496 | 3 / 1,751 | 100% SPARK Gold (`Pure`) | 1,236 / 1,236 proved |
| [`json_binder/`](json_binder/) | `json_binder` (static lib) | `json_parser` | 15 / 4,759 | 3 / 1,284 | 100% SPARK Gold | 2,262 / 2,262 lib; 2,619 / 2,619 verify |
| [`app_auth/`](app_auth/) | `app_auth` (static lib) | — | 7 / 578 | 3 / 395 | 100% SPARK Gold (`Pure`) | 122 / 122 lib; 155 / 155 verify |
| [`http2_router/`](http2_router/) | `http2_router` (static lib) | `http2`, `json_binder`, `json_parser`, `app_auth` | 19 / 3,394 | 3 / 1,686 | 100% SPARK Gold | 4,977 / 4,977 lib; 5,309 / 5,309 verify |
| [`postgres_wire_protocol_pg18_and_later/`](postgres_wire_protocol_pg18_and_later/) | `pg_wire` (static lib) | — | 17 / 8,115 | 1 / 1,184 | 100% SPARK Gold (`Pure`) | 2,501 / 2,501 proved |
| [`postgres_connection_pooler/`](postgres_connection_pooler/) | `pg_pooler` (static lib) | `pg_wire` | 13 / 4,410 | 1 / 1,179 | 100% SPARK Gold (`Pure`) | 3,286 / 3,286 proved (`--no-subprojects`) |
| [`postgres_data_access/`](postgres_data_access/) | `pg_data` (static lib) | `pg_wire`, `json_parser`, `json_binder` | 21 / 7,622 | 5 / 2,521 | 100% SPARK Gold | 4,921 / 4,921 lib; 6,843 / 6,843 verify (`--no-subprojects`) |
| [`app_session_management/`](app_session_management/) | `app_session_management` (static lib) | `pg_wire`, `pg_data`, `http2` | 13 / 2,797 | 1 / 853 | 100% SPARK Gold | 2,548 / 2,548 proved (`--no-subprojects`) |
| [`one_time_code/`](one_time_code/) | `one_time_code` (static lib) | `pg_wire`, `pg_data`, `app_session_management` | 11 / 1,923 | 1 / 785 | 100% SPARK Gold | 3,076 / 3,076 proved (`--no-subprojects`) |
| [`rate_limiter/`](rate_limiter/) | `rate_limiter` (static lib) | `pg_wire`, `pg_data` | 11 / 2,396 | 3 / 1,135 | 100% SPARK Gold | 382 / 382 lib; 792 / 792 verify |
| [`tls_client/`](tls_client/) | `tls_client` (static lib) | — *(wraps `s2n-tls` & `AWS-LC`)* | 7 / 564 *(+ 2 C / 279)* | 1 / 304 | Core (`Root`, `Types`, `Session`) SPARK Gold; `Shim` `SPARK_Mode => Off` | 63 / 63 proved |
| [`http2_webserver/`](http2_webserver/) | `http2_webserver` (static lib) | `http2`, `http2_router`, `pg_wire`, `pg_pooler`, `rate_limiter` | 19 / — | 5 / — | Core (`Root`, `Config`, `App`, `Bookends`, `Bookends.Lifecycle`) SPARK Gold; 5 I/O units `SPARK_Mode => Off` | 2,688 / 2,688 lib; 2,769 / 2,769 verify (`--no-subprojects`) |

> **Note on proof check counts:** Counts reflect each crate's recorded milestone run in `trajectory/` (some include upstream subprojects or generic verification instantiations, while others run with `--no-subprojects` against already-verified upstream crates). All runs use `--level=2 --mode=all --warnings=error` with 0 unproved checks.

#### Per-Crate Engineering Summary

1. **`http2/` (`http2` — RFC 9113 HTTP/2 + RFC 7541 HPACK)**
   - **Packages:** `HTTP2`, `Types`, `Frames`, `Settings`, `Flow_Control`, `Streams`, `HPACK_Huffman`, `HPACK`, `Fields`, `TLS`, `Connection`.
   - **Scope & Invariants:** Full Sans-I/O HTTP/2 engine covering connection preface, binary frame codecs, ordered `SETTINGS` application and ACK sync queue, `CONTINUATION` lockstep enforcement, connection/stream flow-control windows, bounded stream state machine with implicit closed-stream tracking, RFC 7541 static (61-entry) + bounded dynamic HPACK tables + Huffman codecs, RFC 9113 §8 pseudo-header/header/trailer/Cookie/`Content-Length`/`CONNECT` validation, and RFC 9113 §9.2 / Appendix A TLS/ALPN/prohibited-cipher validation.
   - **Conformance:** Passes `h2spec v2.6.0 --strict` (**147 / 147 passed, 0 skipped, 0 failed**) when driven by `http2_webserver`.

2. **`json_parser/` (`json_parser` — RFC 8259 JSON + RFC 3629 UTF-8)**
   - **Packages:** `JSON_Parser`, `Types`, `UTF8`, `Strings`, `Numbers`, `Reader`, `Document`.
   - **Scope & Invariants:** Zero-allocation streaming pull parser (`Reader`) and self-contained bounded-arena DOM (`Document`, safe after zeroing input buffer) with strict RFC 3629 UTF-8 validation (rejecting overlong encodings, raw/unpaired/inverted UTF-16 surrogates, non-UTF-8 byte streams, and leading BOM by default unless `Allow_Leading_BOM => True`), bounded nesting depth (`Default_Options.Max_Depth = 64`, max `128`), lossless raw numeric spans, checked `Int64`/`UInt64`/`Float64` conversions (no wraparound, `Inf`, or `NaN`), duplicate-key detection (`Has_Duplicate_Keys`), and embedded `\u0000` preservation.
   - **Conformance:** Tested via `tests/src/jsontestsuite_runner.adb` against Nicolas Seriot's **JSONTestSuite** submodule (`1ef36fa01286573e846ac449e8683f8833c5b26a`): **95/95** `y_*.json` accepted, **188/188** `n_*.json` rejected, **35/35** `i_*.json` and **22/22** `test_transform/*.json` explicitly decided with 100% parity across all 4 entry points (`Validate_JSON`, `Next_Event`, `Skip_Value`, `Document.Parse`). See [`json_parser/JSONTESTSUITE_DECISIONS.md`](json_parser/JSONTESTSUITE_DECISIONS.md).

3. **`json_binder/` (`json_binder` — Zero-Allocation Typed JSON Record Binding)**
   - **Packages:** `JSON_Binder`, `Types`, `Decoder`, `Writer`, `Bounded_Strings`, `Codec`, `Routing`, `Endpoint`.
   - **Scope & Invariants:** Reflection-free typed Ada record decoding over `JSON_Parser.Reader` (single-token lookahead, subtype bounds validation, strict object field tracking, trailing-data rejection), atomic two-pass JSON `Writer` with dry-run sizing and pure SPARK Gold IEEE 754 binary64 formatting, bounded UTF-8 strings, generic `Codec` and `Endpoint` contracts, and HTTP/2 JSON content-type negotiation / error-body helpers. Generic instantiations (nested DTOs) are formally proved in `tests/src/spark_binder_verify.ads`.

4. **`app_auth/` (`app_auth` — Pure Sans-I/O Authentication, Principals, & Grant Witnesses)**
   - **Packages:** `App_Auth`, `Types`, `Principal`, `Principal.Session_Provider`.
   - **Scope & Invariants:** Unforgeable, private `Authenticated_Principal` carrying a validated `Bounded_Subject`, `Identity_Source`, and bounded `Grant_Set` — only child packages of `App_Auth.Principal` have private visibility to construct verified principals. Provides proof-time `Pre` / `Grant_Witness` capability checks for method-level security and generic `App_Auth.Principal.Session_Provider` populating principals from validated session records via a caller-supplied per-request `Lookup_Grants(Subject)` hook. Generic instantiations are formally proved in `tests/src/spark_auth_verify.ads`.

5. **`http2_router/` (`http2_router` — Sans-I/O HTTP/2 Routing, Auth Policies, Three-Phase Pipeline, & JSON Glue)**
   - **Packages:** `HTTP2_Router`, `Types`, `Dispatch`, `Health`, `Auth`, `Pipeline`, `Pipeline.Runner`, `JSON_Glue`, `JSON_Endpoint`, `Session`.
   - **Scope & Invariants:** Statically bounded compile-time `(Method, Path)` route table distinguishing `404 Not Found` from `405 Method Not Allowed` (with exact RFC 9110 `Allow` header union) and `414 URI Too Long`; `/healthz` and `/readyz` serverless probe handlers; fail-closed route-level `Route_Auth_Policy` (`Auth_Deny_By_Default`, `Auth_Public_Explicit`, `Auth_Require_Authenticated`, `Auth_Require_All_Grants`, `Auth_Require_Any_Grant`) with RFC 9110 `401`/`403` builders; compile-time fixed-order three-phase route pipeline (`before_auth` [0..8] → explicit fail-closed `during_auth` → `after_auth` [0..8]) with generic `Pipeline.Runner` formally proving `Pipeline_Ordering_Valid` and short-circuiting; request prechecks (`413`/`400`/`415`) and generic typed JSON endpoints; and `HTTP2_Router.Session` driving `HTTP2.Connection`. Static file serving (`Static_Files`) has been removed. Generic instantiations are formally proved in `tests/src/spark_router_verify.ads`.

6. **`postgres_wire_protocol_pg18_and_later/` (`pg_wire` — PostgreSQL Wire Protocol v3.2 / PG 18+)**
   - **Packages:** `PG_Wire`, `Types`, `Codec`, `Frontend`, `Backend`, `Crypto`, `Auth`, `Replication`, `Session`.
   - **Scope & Invariants:** Network-byte-order integer and C-string codecs without `Unchecked_Conversion`; frontend/backend message encoders and zero-copy decoders; protocol v3.2 (with v3.0 downgrade via `NegotiateProtocolVersion`), 32-byte v3.2 `BackendKeyData` and out-of-band `CancelRequest`; pure SPARK `Crypto` and `Auth` supporting `SCRAM-SHA-256`, `SCRAM-SHA-256-PLUS` (`tls-server-end-point`), `OAUTHBEARER` (RFC 7628, PG 18), and legacy MD5; streaming replication `CopyData` codecs; full Sans-I/O frontend `Session` state machine (Simple Query, Extended Query pipelining with `Pending_Syncs` and mid-pipeline error recovery, `COPY IN`/`OUT`/`BOTH`, `FunctionCall`, and CVE-2021-23222 / CVE-2024-10977 protocol-smuggling protections).

7. **`postgres_connection_pooler/` (`pg_pooler` — Transaction-Mode Pooler, Unit-of-Work, & RLS Context)**
   - **Packages:** `PG_Pooler`, `Types`, `Queue`, `Wire`, `Pool`, `RLS`, `Transaction`.
   - **Scope & Invariants:** Formally verified Sans-I/O transaction-mode pooler enforcing: (1) strict client-to-server slot mutual exclusion, (2) strict `ReadyForQuery` (`'I'` idle) release discipline, (3) bounded duplicate-free FIFO circular wait queue (zero modulo arithmetic, zero heap), (4) constant-time PostgreSQL v3.2 `CancelRequest` routing, (5) synthetic wire error/control framing built on `PG_Wire`, (6) parameterized transaction-local Row-Level Security (`PG_Pooler.RLS` framing `SELECT set_config($1, $2, true)` with unnamed statements/portals so PostgreSQL auto-resets context on transaction end), and (7) explicit Unit-of-Work transaction state machine (`PG_Pooler.Transaction` for `BEGIN`/`COMMIT`/`ROLLBACK` with isolation/access modes integrated with `Pool`'s `Tx_Status = 'I'` release invariant).

8. **`postgres_data_access/` (`pg_data` — Pooler-Safe Typed Data Access, Limited ORM, & Postgres-Native Helpers)**
   - **Packages:** `PG_Data`, `Types`, `Values`, `Protocol`, `Query`, `Schema`, `CRUD_SQL`, `Repository`, `JSONB`, `Join`, `Postgres`.
   - **Scope & Invariants:** Generic Sans-I/O data-access layer designed for transaction-mode pooling: unnamed Extended Query framing (`Parse`/`Bind`/`Execute`/`Sync`), strict `ReadyForQuery` transaction-status surfacing, binary and text column/parameter codecs with zero heap allocation, validated quoted SQL identifiers and `$1..$N` placeholders (no value interpolation), statically bounded pagination, custom parameterized queries (`PG_Data.Query`), read-only schema introspection (`PG_Data.Schema` — validate-only; never emits DDL), `JSONB` wire codec (`0x01` version prefix + RFC 8259 validation and typed `json_binder` integration), compile-time typed `INNER`/`LEFT` joins via zero-copy `Row_View` slicing (`PG_Data.Join` — zero lazy loading, zero reflection), and PostgreSQL-native helpers (`PG_Data.Postgres`: `ON CONFLICT` upserts with optional `RETURNING`, `FOR UPDATE SKIP LOCKED` / `NOWAIT` locking selects & atomic CTE claims, and generalized batched/scoped TTL cleanup `DELETE` queries). Generic instantiations are formally proved in `tests/src/spark_repo_verify.ads` and `tests/src/spark_orm_verify.ads`.

9. **`app_session_management/` (`app_session_management` — Opaque Session Lifecycle & HTTP Cookies)**
   - **Packages:** `App_Session_Management`, `Types`, `Tokens`, `Lifecycle`, `Cookies`, `Store`, `Flow`.
   - **Scope & Invariants:** URL-safe opaque token derivation (unpadded RFC 4648 §5 Base64URL), SHA-256 token hashing (`PG_Wire.Crypto`), constant-time verification, and explicit secret zeroization; fixed absolute TTL + optional sliding idle renewal capped at the absolute ceiling + idempotent revocation + atomic rotation; strict RFC 6265 / 6265bis `Cookie` parsing and `Set-Cookie` formatting (rejecting duplicate cookies including cross-header duplicates in HTTP/2 `Field_List`, enforcing `__Host-`/`__Secure-` and `SameSite` invariants, guarding against header injection); checked Unix-seconds ↔ `TIMESTAMPTZ` conversion; static metadata for `public.app_sessions` with a concrete `PG_Session_Repository` instantiation of `PG_Data.Repository`.

10. **`one_time_code/` (`one_time_code` — OTP & Magic-Link Authentication)**
    - **Packages:** `One_Time_Code`, `Types`, `Codes`, `Challenges`, `Store`, `Handoff`.
    - **Scope & Invariants:** RFC 9562 UUIDv4 challenge IDs, unbiased 6-digit numeric OTP derivation via rejection sampling, magic-link token derivation via `App_Session_Management.Tokens`, SHA-256 hashing and constant-time comparison; challenge state machine enforcing expiry, failed-attempt lockout, single-use consumption, and zeroization; `public.otp_challenges` metadata with concrete `PG_OTP_Repository` and `PG_OTP_Single_Query` instantiations; and direct Sans-I/O `Handoff` into `App_Session_Management.Flow.Issue_Session`.

11. **`rate_limiter/` (`rate_limiter` — Pure Sans-I/O Bounded In-Memory & PostgreSQL-Backed Rate Limiter)**
    - **Packages:** `Rate_Limiter`, `Types`, `Memory_Table`, `Limiter`, `Postgres_Store`, `Postgres_Backend`.
    - **Scope & Invariants:** Zero-heap, caller-clocked fixed-window rate limiter keyed by opaque single or composite (`scope:subject`) keys with pure FNV-1a 64-bit hashing and ghost congruence lemma. Returns a flat `Rate_Decision` (`Outcome_Allowed` / `Outcome_Throttled` / `Outcome_Error`, `Limit`, `Used`, `Remaining`, `Reset_At_Seconds`, `Retry_After_Seconds`, `Evicted_Existing`). Ships two backends behind the generic `Limiter` facade: (1) generic in-memory `Memory_Table` with static slot capacity, deterministic `free -> expired -> LRU` eviction, no-duplicate-key / exact-count ghost invariants, and sequence rebasing; and (2) `Postgres_Store` + generic `Postgres_Backend` implementing cross-instance shared rate limiting via `PG_Data.Postgres` `ON CONFLICT` upserts and batched TTL cleanup over the pooler-safe unnamed Extended Query wire path. Generic instantiations (`Small_Table`, `Large_Table`, `Small_Limiter`, `Large_Limiter`, `PG_Backend`, `PG_Backend.Limiter`, `Window_Row_Upsert`) are formally proved in `tests/src/spark_rate_limiter_verify.ads`.

12. **`tls_client/` (`tls_client` — Isolated Client-Only TLS Wrapper over `s2n-tls` & `AWS-LC`)**
    - **Packages:** `TLS_Client`, `Types`, `Shim` (`SPARK_Mode => Off`), `Session`, plus minimal C11 shim (`c_shim/ada4m_tls.c`/`.h`) linking static `s2n-tls v1.7.17` (`libs2n.a`) and `AWS-LC v5.19.0` (`libcrypto.a`).
    - **Scope & Invariants:** Kept outside the 11 pure Sans-I/O core crates so none of them require CMake or C crypto libraries. `TLS_Client.Session` is formally proved in SPARK Gold to enforce handle-leak freedom (`State = State_Closed <=> not Is_Open`), strict handshake-before-I/O ordering, buffer bounds, and validated SNI/CA inputs. Verified with 39/39 runtime tests including loopback TLS handshake, encrypted `Write`, decrypted `Read`, and `Close`.

13. **`http2_webserver/` (`http2_webserver` — Linkable Serverless Linux Outer Runtime Library)**
    - **SPARK Gold Core Packages:** `HTTP2_Webserver`, `Config` (bounded static defaults, port/integer/`Parse_Boolean` parsers, rate-limit settings, Unix socket path builder), `App` (probe-only `Build_Probe_Route_Table`, `Compute_Readiness`, `Client_Rate_Table` & `Client_Rate_Limiter` instantiations, leftmost trimmed `X-Forwarded-For` / `x-request-id` / `x-cloud-trace-context` extraction, `/healthz` & `/readyz` exemption, `429` + `retry-after` and generic service-error JSON response builders), `Bookends`, and generic `Bookends.Lifecycle` (proving `On_Request_Enter -> Pipeline -> On_Response_Emit` ordering and short-circuiting). Concrete generic compositions (`Bookends.Lifecycle` + `HTTP2_Router.Pipeline.Runner` + `App_Auth.Principal.Session_Provider`) are formally proved in `tests/src/spark_webserver_verify.ads`.
    - **Isolated `SPARK_Mode => Off` Boundary Packages:** `POSIX` (Linux `poll(2)`, `signalfd(2)`, non-blocking TCP & `AF_UNIX`, peer IPv4 capture, `clock_gettime`, unbuffered `stdout` writer, `/dev/urandom`), `Logger` (zero-heap single-line Cloud Logging JSON access & event logger with RFC 3339 UTC timestamps and RFC 8259/UTF-8 escaping), `Env`, `PG_Driver` (drives `PG_Pooler.Pool`, `PG_Wire.Session`, and `PG_Wire.Auth` for trust/cleartext/MD5/SCRAM-SHA-256 with opaque `Query_Tag` routing, reconnect backoff, and structured retry/auth/disconnect/pool logs without secrets), `Server` (single-threaded non-blocking event loop accepting application-supplied `Runtime_Config`, `Route_Table`, `App_Handlers` (`On_Request` + `On_DB_Reply`), and `Outer_Bookends`, per-request rate limiting, single-line access logging, and RFC 9113 two-phase `GOAWAY` `SIGTERM` drain).
    - **Static Runtime Limits (`HTTP2_Webserver.Config`):** `Max_HTTP_Connections = 32`, `Max_PG_Servers = 8`, `Max_PG_Clients = 32`, `Max_DB_Query_Bytes = 2_048`, `Max_DB_Resp_Bytes = 16_384`, `Max_Unix_Socket_Path = 107`, `Max_Timeout_Ms = 600_000`, `Max_Rate_Limit_Entries = 256`, `Max_Rate_Limit_Requests = 1_000_000`, `Max_Rate_Limit_Window_S = 86_400`.
    - **Built-in Probes:** Only `GET /healthz` and `GET /readyz` (`503` while shutting down or when PG is enabled with 0 active backend servers; both probes are exempt from rate limiting). No demo endpoints or path restrictions are built in; applications register all their own routes and handlers before calling `HTTP2_Webserver.Server.Run`.
    - **Configuration (Env Vars & CLI Overrides):** `HOST` (`--host`, default `0.0.0.0`), `PORT` (`--port`, default `8080`), `SHUTDOWN_TIMEOUT_MS` (`--shutdown-timeout-ms`, default `9000`), `HTTP2_IDLE_TIMEOUT_MS` (`--idle-timeout-ms`, default `2000`), `RATE_LIMIT_ENABLED` (`--rate-limit-enabled`, default `true`), `RATE_LIMIT_REQUESTS` (`--rate-limit-requests`, default `100`), `RATE_LIMIT_WINDOW_SECONDS` (`--rate-limit-window-seconds`, default `60`), `PG_SOCKET_PATH` (`--pg-unix`), `PGHOST` (`--pg-host`; paths starting with `/` auto-select `AF_UNIX`, including Cloud SQL paths such as `/cloudsql/<proj>:<region>:<inst>`), `PGPORT` (`--pg-port`, default `5432`), `PGUSER` (`--pg-user`, default `postgres`), `PGDATABASE` (`--pg-database`, default `postgres`), `PGPASSWORD` (`--pg-password`), `PG_POOL_SIZE` (`--pg-pool-size`, default `4`, max `8`).
    - **Platform Note:** The 11 pure library crates are OS-agnostic Ada/SPARK; `http2_webserver`'s outer I/O boundary and `tls_client`'s C shim target **Linux**.

#### Top-Level Support Files & Directories

- [`meta_e2e_testing/`](meta_e2e_testing/): Reproducible Compose-based integration suite (`compose.yaml`, `Containerfile`, `test_pg19_e2e.py`, and minimal `e2e_app/` runner linking `http2_webserver`) testing against a live `postgres:19` container over both TCP and Cloud SQL-style `AF_UNIX` sockets with `SCRAM-SHA-256`, readiness lifecycle (`503 -> 200`), `PG_POOL_SIZE=1` concurrency/multiplexing contention, and clean two-phase `GOAWAY` `SIGTERM` graceful drain.
- [`trajectory/`](trajectory/): Append-only hill-climbing logs for all 13 crates plus the E2E suite (`app_auth.md`, `app_session_management.md`, `http2.md`, `http2_router.md`, `http2_webserver.md`, `json_binder.md`, `json_parser.md`, `meta_e2e_testing.md`, `one_time_code.md`, `pg_data.md`, `pg_pooler.md`, `pg_wire.md`, `rate_limiter.md`, `tls_client.md`), recording compiler/prover/test failures, counterexamples, diagnoses, fixes, and final verification summaries.
- [`third_party/`](third_party/): Git submodules (`s2n-tls` `v1.7.17` and `aws-lc` `v5.19.0`) used exclusively by the isolated `tls_client` crate.
- [`AGENTS.md`](AGENTS.md): Repository engineering protocol defining the hill-climbing loop, deterministic gates, non-negotiable anti-cheating rules, and trajectory log schema.
- [`Containerfile`](Containerfile): Reproducible Linux development/verification image based on **Ubuntu 24.04 LTS** (provides GLIBC 2.39, required by GNATprove 16.2.0's bundled Z3 prover requiring GLIBC 2.38+, alongside Alt-Ergo and CVC5), installing **Alire 2.1.0**, native FSF GNAT (Ada 2022), GPRbuild, `gnatprove ^16.2.0`, and the global `alr gnatprove` alias (`exec -P1 gnatprove`).
- [`.gitmodules`](.gitmodules): Pins `json_parser/tests/JSONTestSuite` (`https://github.com/nst/JSONTestSuite.git`), `third_party/s2n-tls`, and `third_party/aws-lc`.
- [`.gitattributes`](.gitattributes): Enforces `LF` line endings for Ada/SPARK, GPR, TOML, Containerfile, and shell scripts.
- [`LICENSE.txt`](LICENSE.txt) & [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md): Public domain Unlicense notice for `Ada4Microservices` and upstream license attributions for third-party submodules.

---

### Building, Proving, & Testing Locally

#### 1. Initialize Submodules (for `json_parser` JSONTestSuite and `tls_client`)

The isolated TLS client crate (`tls_client/`) uses `s2n-tls` (`v1.7.17`) and `AWS-LC` (`v5.19.0`) as git submodules under `third_party/` (alongside `json_parser/tests/JSONTestSuite`). Clone with submodules or initialize them after cloning:

```bash
git clone --recurse-submodules <repo-url>
# or, in an existing clone:
git submodule update --init --recursive
```

> **Build Tool Note:** CMake and a C compiler are **only** required when building the isolated `tls_client` crate (`make -C tls_client all` or `alr build` inside `tls_client/`). None of the 11 pure Sans-I/O core crates or `http2_webserver` require CMake or `s2n-tls`/`AWS-LC`.

#### 2. Containerized Environment (Recommended)

```bash
podman build -t ada4microservices -f Containerfile .
podman run --rm -it -v "$PWD:/workspace" ada4microservices
```
*(Or substitute `docker` for `podman`.)*

If running outside the container with a local Alire 2.1+ installation, register the `gnatprove` alias once:

```bash
alr settings --global --set alias.gnatprove "exec -P1 gnatprove"
```

#### 3. Run the Deterministic Gates in Any Crate Directory

```bash
cd http2   # or any crate directory
alr -n build -- -gnatwae -gnatyg -gnat2022
alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on
alr -n test
```

For downstream crates with large upstream dependency trees (`app_session_management`, `one_time_code`, `http2_webserver`, `postgres_data_access`, `postgres_connection_pooler`), `--no-subprojects` can be passed to `gnatprove` to verify only the crate's own units (and concrete generic instantiations) without cold re-proving already-verified upstream libraries.

To run the real PostgreSQL 19 Compose E2E suite (requires Python 3.10+ and `podman compose` or `docker compose`):

```bash
python3 meta_e2e_testing/test_pg19_e2e.py
```

---

### 4. Project Roadmap

TBD

---

### Licensing

- `Ada4Microservices` is released into the public domain under **The Unlicense** (see [`LICENSE.txt`](LICENSE.txt)); all crate `alire.toml` manifests declare `licenses = "Unlicense"`.
- Third-party git submodules (`s2n-tls`, `AWS-LC`, and `JSONTestSuite`) remain under their own respective upstream licenses; see [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).
