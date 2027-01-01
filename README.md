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

**Ada4Microservices** is a monorepo of formally verified **Ada 2022 / SPARK (Gold)** crates implementing a microservice stack (HTTP/2, outbound HTTP/1.1 & HTTP/2 client, generic TTL caching, JSON, typed JSON record binding, authentication & fail-closed route authorization, three-phase & split-phase route middleware pipelines, PostgreSQL wire protocol v3.2, transaction-mode connection pooling with Unit-of-Work & RLS context bindings, typed data access / limited ORM & Postgres-native helpers, sessions, OTP authentication, in-memory & PostgreSQL-backed bounded rate limiting, an isolated client-only TLS wrapper, a synchronous dual-stack HTTP client runtime, a thin Linux serverless runtime with unified DB/HTTP continuations, configurable global outer bookends, and structured JSON logging, and real PostgreSQL 19 + Mailpit Compose E2E suites) together with append-only proof-engineering trajectory logs.

---

### Architectural Principles & Constraints

- **Sans-I/O Core + Isolated I/O & FFI Shells:**
  - **17 of 20 top-level Alire crates** are pure, platform-independent Sans-I/O static libraries with `SPARK_Mode => On` on every `.ads`/`.adb` file, zero OS/socket/filesystem/clock/RNG/C bindings (`Interfaces.C`, `GNAT.Sockets`, `Ada.Text_IO`, `Ada.Calendar`, `Ada.Containers`, `Unbounded_String`, `Import`), and zero heap allocations / `access` types.
  - All operating-system interaction (`poll(2)`, `signalfd(2)`, non-blocking dual-stack TCP & `AF_UNIX` sockets, `getaddrinfo(3)`, `/dev/urandom`, wall-clock & monotonic timestamps, unbuffered structured JSON logging to `stdout`, environment/CLI loading) is confined exclusively to explicitly annotated `SPARK_Mode => Off` boundary units inside:
    - `http2_webserver` (6 I/O units: `POSIX`, `Logger`, `Env`, `PG_Driver`, `HTTP_Client_Driver`, `Server`, plus the minimal C11 dual-stack helper `ada4m_ws_net.c`),
    - `http_client_sync` (2 I/O units: `POSIX`, `Client`, plus `ada4m_net_sync.c`), and
    - `tls_client` (1 FFI unit: `TLS_Client.Shim`, wrapping `s2n-tls` `v1.7.17` and `AWS-LC` `v5.19.0` behind `c_shim/ada4m_tls.c`/`.h`), while `TLS_Client`, `TLS_Client.Types`, and `TLS_Client.Session` remain formally proved in SPARK Gold.
  - Static file serving and demo routes are kept outside `http2_webserver` so applications own their own startup, route tables, handlers, and middleware.
- **Statically Bounded Memory:** Every pure library crate operates over fixed-capacity arenas, ring buffers, bounded strings, and caller-provided octet buffers with deterministic memory bounds and zero garbage collection.
- **Pure Ada/SPARK Cryptography in Core Crates:** The zero-dependency `crypto` leaf crate implements FIPS 180-4 SHA-256, RFC 2104 HMAC-SHA-256, PBKDF2-HMAC-SHA-256, RFC 1321 MD5, strict RFC 4648 Base64, strict unpadded RFC 4648 §5 Base64URL, lowercase hex encoding, and constant-time equality directly in verified SPARK; `pg_wire`, `app_session_management`, and `one_time_code` depend on `crypto` with zero C crypto bindings (`s2n-tls`/`AWS-LC` are confined exclusively to `tls_client`).
- **SPARK Gold Anti-Cheating Invariants (from [`AGENTS.md`](AGENTS.md)):**
  - **0** `pragma Assume` across all 20 crates' `src/` directories.
  - **0** `Unchecked_Conversion` and **0** `Unchecked_Access` across all 20 crates' `src/` directories.
  - **0** `SPARK_Mode => Off` inside any of the 17 pure Sans-I/O library crates.
  - Contracts (`Pre`, `Post`, `Contract_Cases`, `Always_Terminates`, subtype bounds) are never weakened to silence `gnatprove`; generic crates (`ttl_cache`, `json_binder`, `app_auth`, `http2_router`, `pg_data`, `rate_limiter`, `rate_limiter_pg`, `http2_webserver`) ship dedicated SPARK instantiation harnesses (`spark_ttl_cache_verify`, `spark_binder_verify`, `spark_auth_verify`, `spark_router_verify`, `spark_repo_verify`, `spark_orm_verify`, `spark_rate_limiter_verify`, `spark_rate_limiter_pg_verify`, `spark_webserver_verify`) so concrete generic instantiations are formally proved alongside library units.
- **Strict Compiler, Style, & Line-Ending Enforcement:**
  - Every crate `.gpr` compiles with `-gnat2022 -gnatwae -gnatyg -gnata` (Ada 2022, all warnings as errors, GNAT style checks including 79-column line limit, and runtime contract assertions active); C11 shims compile with `-std=c11 -O2 -Wall -Wextra -Werror`.
  - `.gitattributes` enforces `LF` line endings for `*.ads`, `*.adb`, `*.gpr`, `*.toml`, `Containerfile`, and `*.sh` because `-gnatyg` rejects `CRLF`.
- **Deterministic Verification Gates (per crate):**
  1. **Build:** `alr build -- -gnatwae -gnatyg -gnat2022`
  2. **Prove (SPARK Gold):** `alr gnatprove -- --level=2 --mode=all --warnings=error` (milestone sign-offs additionally pass `--checks-as-errors=on`; `.gpr` files enable `-j0` parallelism)
  3. **Test:** `alr test` (builds and executes each crate's `tests/*_tests.gpr` runner with `-gnata` assertions enabled)
- **Trajectory Capture:** Per [`AGENTS.md`](AGENTS.md), every non-trivial build, prover, or test failure → diagnosis → fix cycle is recorded append-only under [`trajectory/`](trajectory/) rather than squashed or hidden.

---

### Crate Dependency Graph

All inter-crate dependencies are pinned locally via `[[pins]]` in each crate's `alire.toml` (and `with`ed in `.gpr` project files). Core domain crates are completely storage-agnostic; PostgreSQL persistence lives in dedicated per-domain `*_pg` adapter crates at Layer 2:

```text
Layer 0 — Leaf Sans-I/O Crates (0 internal deps) + Isolated FFI:
  crypto   http2   app_auth   json_parser   rate_limiter   ttl_cache   tls_client
                                                                       (s2n-tls/AWS-LC)
Layer 1 — Protocol & Pure Storage-Agnostic Domain:
  pg_wire                -> crypto
  json_binder            -> json_parser
  one_time_code          -> crypto
  app_session_management -> crypto, http2
  http_client            -> http2
  http2_router           -> http2, app_auth, json_parser, json_binder

Layer 2 — Data Access, Per-Domain PostgreSQL Adapters, & Sync Client:
  pg_pooler                 -> pg_wire
  pg_data                   -> pg_wire, json_parser, json_binder
  rate_limiter_pg           -> rate_limiter, pg_data
  app_session_management_pg -> app_session_management, pg_data
  one_time_code_pg          -> one_time_code, pg_data
  http_client_sync          -> http_client, http2, tls_client, ttl_cache

Layer 3 — Serverless Server Runtime:
  http2_webserver -> http2, http2_router, http_client, pg_wire, pg_pooler,
                     rate_limiter, tls_client, ttl_cache
```

---

### Crates & Subdirectories

Across the **20 top-level Alire crates**, the codebase contains **223 Ada/SPARK source files (59,439 non-blank LOC)**, **4 C11 shim files (658 non-blank LOC)** (`tls_client/c_shim/`, `http_client_sync/src/ada4m_net_sync.c`, `http2_webserver/src/ada4m_ws_net.c`), and **44 Ada/SPARK test/verification harness files (16,757 non-blank LOC)** — **267 Ada/SPARK files (76,196 LOC)** and **271 total source/test files (76,854 LOC)** (excluding the E2E applications under `meta_e2e_testing/`). Every crate's latest milestone recorded **0 unproved checks** and **0 justified checks** under GNATprove `--level=2 --mode=all --warnings=error --checks-as-errors=on`.

| Directory | Alire Crate (`Kind`) | Internal Deps | `src` Files / LOC | `tests/src` Files / LOC | SPARK Scope | Recorded GNATprove Milestone |
| :--- | :--- | :--- | :---: | :---: | :--- | :--- |
| [`crypto/`](crypto/) | `crypto` (static lib) | — | 10 / 1,283 | 1 / 229 | 100% SPARK Gold (`Pure`) | 481 / 481 proved |
| [`http2/`](http2/) | `http2` (static lib) | — | 21 / 7,242 | 1 / 895 | 100% SPARK Gold (`Pure`) | 1,868 / 1,868 proved |
| [`json_parser/`](json_parser/) | `json_parser` (static lib) | — | 13 / 3,496 | 3 / 1,751 | 100% SPARK Gold (`Pure`) | 1,236 / 1,236 proved |
| [`json_binder/`](json_binder/) | `json_binder` (static lib) | `json_parser` | 15 / 4,759 | 3 / 1,284 | 100% SPARK Gold | 2,262 / 2,262 lib; 2,619 / 2,619 verify |
| [`app_auth/`](app_auth/) | `app_auth` (static lib) | — | 7 / 578 | 3 / 395 | 100% SPARK Gold (`Pure`) | 122 / 122 lib; 155 / 155 verify |
| [`ttl_cache/`](ttl_cache/) | `ttl_cache` (static lib) | — | 5 / 887 | 3 / 219 | 100% SPARK Gold (`Pure`) | 48 / 48 lib; 340 / 340 verify |
| [`http_client/`](http_client/) | `http_client` (static lib) | `http2` | 9 / 2,488 | 1 / 372 | 100% SPARK Gold (`Pure`) | 2,534 / 2,534 proved (`--no-subprojects`) |
| [`http2_router/`](http2_router/) | `http2_router` (static lib) | `http2`, `json_binder`, `json_parser`, `app_auth` | 21 / 4,210 | 3 / 1,788 | 100% SPARK Gold | 4,022 / 4,022 lib (`--no-subprojects`); 5,309 / 5,309 full verify |
| [`postgres_wire_protocol_pg18_and_later/`](postgres_wire_protocol_pg18_and_later/) | `pg_wire` (static lib) | `crypto` | 17 / 7,373 | 1 / 1,184 | 100% SPARK Gold (`Pure`) | 2,891 / 2,891 proved (`--no-subprojects`) |
| [`postgres_connection_pooler/`](postgres_connection_pooler/) | `pg_pooler` (static lib) | `pg_wire` | 13 / 4,410 | 1 / 1,179 | 100% SPARK Gold (`Pure`) | 3,286 / 3,286 proved (`--no-subprojects`) |
| [`postgres_data_access/`](postgres_data_access/) | `pg_data` (static lib) | `pg_wire`, `json_parser`, `json_binder` | 21 / 7,622 | 5 / 2,521 | 100% SPARK Gold | 4,921 / 4,921 lib; 6,843 / 6,843 verify (`--no-subprojects`) |
| [`app_session_management/`](app_session_management/) | `app_session_management` (static lib) | `crypto`, `http2` | 11 / 2,179 | 1 / 507 | 100% SPARK Gold (`Pure`) | 2,392 / 2,392 proved (`--no-subprojects`) |
| [`app_session_management_pg/`](app_session_management_pg/) | `app_session_management_pg` (static lib) | `app_session_management`, `pg_data` | 3 / 634 | 1 / 377 | 100% SPARK Gold | 329 / 329 proved |
| [`one_time_code/`](one_time_code/) | `one_time_code` (static lib) | `crypto` | 7 / 956 | 1 / 277 | 100% SPARK Gold (`Pure`) | 174 / 174 proved (`--no-subprojects`) |
| [`one_time_code_pg/`](one_time_code_pg/) | `one_time_code_pg` (static lib) | `one_time_code`, `pg_data` | 3 / 781 | 1 / 424 | 100% SPARK Gold | 5,488 / 5,488 proved (`--no-subprojects`) |
| [`rate_limiter/`](rate_limiter/) | `rate_limiter` (static lib) | — | 7 / 1,166 | 3 / 357 | 100% SPARK Gold (`Pure`) | 106 / 106 lib; 446 / 446 verify |
| [`rate_limiter_pg/`](rate_limiter_pg/) | `rate_limiter_pg` (static lib) | `rate_limiter`, `pg_data` | 5 / 1,235 | 3 / 811 | 100% SPARK Gold | 293 / 293 lib; 374 / 374 verify |
| [`tls_client/`](tls_client/) | `tls_client` (static lib) | — *(wraps `s2n-tls` & `AWS-LC`)* | 7 / 646 *(+ 2 C / 358)* | 1 / 313 | Core (`Root`, `Types`, `Session`) SPARK Gold; `Shim` `SPARK_Mode => Off` | 63 / 63 proved |
| [`http_client_sync/`](http_client_sync/) | `http_client_sync` (static lib) | `http_client`, `http2`, `tls_client`, `ttl_cache` | 7 / 969 *(+ 1 C / 150)* | 1 / 238 | Core (`Root`, `Types`) SPARK Gold; `POSIX` & `Client` `SPARK_Mode => Off` | 2,799 / 2,799 proved (`--no-subprojects`) |
| [`http2_webserver/`](http2_webserver/) | `http2_webserver` (static lib) | `dns_resolver`, `http2`, `http2_router`, `http_client`, `pg_wire`, `pg_pooler`, `rate_limiter`, `tls_client`, `ttl_cache` | 27 / 8,890 *(+ 1 C / 150)* | 7 / 2,250 | Core (`Root`, `Config`, `Traceparent`, `App`, `Bookends`, `Bookends.Lifecycle`, `DNS_Local`, `Workflow`, `Workflow.Auth_Gate`) SPARK Gold; 6 I/O units `SPARK_Mode => Off` | 11,331 / 11,331 lib (`--no-subprojects`); 11,500 / 11,500 verify |

> **Note on proof check counts:** Counts reflect each crate's latest recorded milestone run in `trajectory/` (some include upstream subprojects or generic verification instantiations, while others run with `--no-subprojects` against already-verified upstream crates). All runs use `--level=2 --mode=all --warnings=error` with 0 unproved checks.

#### Per-Crate Engineering Summary

1. **`http2/` (`http2` — RFC 9113 HTTP/2 + RFC 7541 HPACK)**
   - **Packages:** `HTTP2`, `Types`, `Frames`, `Settings`, `Flow_Control`, `Streams`, `HPACK_Huffman`, `HPACK`, `Fields`, `TLS`, `Connection`.
   - **Scope & Invariants:** Full Sans-I/O HTTP/2 engine covering connection preface, binary frame codecs, ordered `SETTINGS` application and ACK sync queue, `CONTINUATION` lockstep enforcement, connection/stream flow-control windows, bounded stream state machine with implicit closed-stream tracking, RFC 7541 static (61-entry) + compact 8 KB circular ring-arena dynamic HPACK tables (~10.3 KB per `HPACK_Context` vs ~558 KB, shrinking `HTTP2.Connection` from ~1.17 MB to ~75 KB) + Huffman codecs, compact single-buffer 16 KB `Field_List` header arena (~17 KB vs ~278 KB per list with proved `Span_Valid`/`Field_List_Valid` invariants), RFC 9113 §8 pseudo-header/header/trailer/Cookie/`Content-Length`/`CONNECT` validation, and RFC 9113 §9.2 / Appendix A TLS/ALPN/prohibited-cipher validation.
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

5. **`ttl_cache/` (`ttl_cache` — Pure Leaf Bounded TTL Cache)**
   - **Packages:** `TTL_Cache`, `Types`, `Table`.
   - **Scope & Invariants:** Zero-dependency, caller-clocked, statically bounded key-value TTL cache using pure FNV-1a 64-bit hashing with a proved congruence lemma (`Lemma_Hash_Congruence`), deterministic `update -> free -> expired -> LRU` eviction, read-only `Peek`, mutating `Get`, `Put`, `Delete`, and `Purge_Expired`. Reused by `http_client_sync` and `http2_webserver` for monotonic DNS caching. Generic instantiations are formally proved in `tests/src/spark_ttl_cache_verify.ads`.

6. **`http_client/` (`http_client` — Pure Sans-I/O Outbound HTTP/1.1 & HTTP/2 Client)**
   - **Packages:** `HTTP_Client`, `Types`, `HTTP1`, `HTTP2_Adapter`, `Session`.
   - **Scope & Invariants:** Protocol-agnostic outbound HTTP request/response engine supporting strict URL parsing (`http://` and `https://`, including RFC 3986 bracketed IPv6 literals and `Unbracket_Host`), RFC 9110 header-name/value injection rejection (no CR/LF/NUL/CTLs), HTTP/1.1 (`Content-Length`, chunked transfer-encoding, `1xx` interim responses, `HEAD`/`204`/`304`, response-smuggling rejection), and HTTP/2 (`HTTP2.Connection` client role), unified behind `HTTP_Client.Session`.

7. **`http2_router/` (`http2_router` — Sans-I/O HTTP/2 Routing, Path/Query Params, Auth Policies, Three-Phase & Split-Phase Pipelines, & JSON Glue)**
   - **Packages:** `HTTP2_Router`, `Types`, `Params`, `Dispatch`, `Health`, `Auth`, `Pipeline`, `Pipeline.Runner`, `JSON_Glue`, `JSON_Endpoint`, `Session`.
   - **Scope & Invariants:** Statically bounded compile-time `(Method, Path)` route table supporting `Match_Exact`, `Match_Prefix`, and `Match_Template` (`/api/items/:id` path parameter extraction via `HTTP2_Router.Params`) distinguishing `404 Not Found` from `405 Method Not Allowed` (with exact RFC 9110 `Allow` header union) and `414 URI Too Long`; `Request_Head` extraction preserving bounded `Path` and `Query` (`Has_Query`, `Query`, `Query_Too_Long`) plus `key=value` `%XX` query-parameter parsing (`Parse_Request_Query`, `Find_Query_Param`, `Find_Query_Int64`, `Find_Query_Boolean`); `/healthz` and `/readyz` serverless probe handlers; fail-closed route-level `Route_Auth_Policy` (`Auth_Deny_By_Default`, `Auth_Public_Explicit`, `Auth_Require_Authenticated`, `Auth_Require_All_Grants`, `Auth_Require_Any_Grant`) with RFC 9110 `401`/`403` builders; compile-time fixed-order three-phase route pipeline (`before_auth` [0..8] → explicit fail-closed `during_auth` → `after_auth` [0..8]) with generic `Pipeline.Runner` offering both synchronous `Execute` and split-phase `Execute_Before_Auth` / `Resume_From_Auth` (for async DB/OIDC identity lookup) formally proving `Pipeline_Ordering_Valid` and short-circuiting; request prechecks (`413`/`400`/`415`), generic typed JSON endpoints, and `JSON_Glue.Append_Extra_Headers`; and `HTTP2_Router.Session` driving `HTTP2.Connection`. Generic instantiations are formally proved in `tests/src/spark_router_verify.ads`.

8. **`postgres_wire_protocol_pg18_and_later/` (`pg_wire` — PostgreSQL Wire Protocol v3.2 / PG 18+)**
   - **Packages:** `PG_Wire`, `Types`, `Codec`, `Frontend`, `Backend`, `Crypto`, `Auth`, `Replication`, `Session`.
   - **Scope & Invariants:** Network-byte-order integer and C-string codecs without `Unchecked_Conversion`; frontend/backend message encoders and zero-copy decoders; protocol v3.2 (with v3.0 downgrade via `NegotiateProtocolVersion`), 32-byte v3.2 `BackendKeyData` and out-of-band `CancelRequest`; pure SPARK `Crypto` and `Auth` supporting `SCRAM-SHA-256`, `SCRAM-SHA-256-PLUS` (`tls-server-end-point`), `OAUTHBEARER` (RFC 7628, PG 18), and legacy MD5; streaming replication `CopyData` codecs; full Sans-I/O frontend `Session` state machine (Simple Query, Extended Query pipelining with `Pending_Syncs` and mid-pipeline error recovery, `COPY IN`/`OUT`/`BOTH`, `FunctionCall`, and CVE-2021-23222 / CVE-2024-10977 protocol-smuggling protections).

9. **`postgres_connection_pooler/` (`pg_pooler` — Transaction-Mode Pooler, Unit-of-Work, & RLS Context)**
   - **Packages:** `PG_Pooler`, `Types`, `Queue`, `Wire`, `Pool`, `RLS`, `Transaction`.
   - **Scope & Invariants:** Formally verified Sans-I/O transaction-mode pooler enforcing: (1) strict client-to-server slot mutual exclusion, (2) strict `ReadyForQuery` (`'I'` idle) release discipline, (3) bounded duplicate-free FIFO circular wait queue (zero modulo arithmetic, zero heap), (4) constant-time PostgreSQL v3.2 `CancelRequest` routing, (5) synthetic wire error/control framing built on `PG_Wire`, (6) parameterized transaction-local Row-Level Security (`PG_Pooler.RLS` framing `SELECT set_config($1, $2, true)` with unnamed statements/portals so PostgreSQL auto-resets context on transaction end), and (7) explicit Unit-of-Work transaction state machine (`PG_Pooler.Transaction` for `BEGIN`/`COMMIT`/`ROLLBACK` with isolation/access modes integrated with `Pool`'s `Tx_Status = 'I'` release invariant).

10. **`postgres_data_access/` (`pg_data` — Pooler-Safe Typed Data Access, Limited ORM, & Postgres-Native Helpers)**
    - **Packages:** `PG_Data`, `Types`, `Values`, `Protocol`, `Query`, `Schema`, `CRUD_SQL`, `Repository`, `JSONB`, `Join`, `Postgres`.
    - **Scope & Invariants:** Generic Sans-I/O data-access layer designed for transaction-mode pooling: unnamed Extended Query framing (`Parse`/`Bind`/`Execute`/`Sync`), strict `ReadyForQuery` transaction-status surfacing, binary and text column/parameter codecs with zero heap allocation, validated quoted SQL identifiers and `$1..$N` placeholders (no value interpolation), statically bounded pagination, custom parameterized queries (`PG_Data.Query`), read-only schema introspection (`PG_Data.Schema` — validate-only; never emits DDL), `JSONB` wire codec (`0x01` version prefix + RFC 8259 validation and typed `json_binder` integration), compile-time typed `INNER`/`LEFT` joins via zero-copy `Row_View` slicing (`PG_Data.Join` — zero lazy loading, zero reflection), and PostgreSQL-native helpers (`PG_Data.Postgres`: `ON CONFLICT` upserts with optional `RETURNING`, `FOR UPDATE SKIP LOCKED` / `NOWAIT` locking selects & atomic CTE claims, and generalized batched/scoped TTL cleanup `DELETE` queries). Generic instantiations are formally proved in `tests/src/spark_repo_verify.ads` and `tests/src/spark_orm_verify.ads`.

11. **`crypto/` (`crypto` — Pure Ada/SPARK Cryptographic Primitives)**
    - **Packages:** `Crypto`, `Types`, `SHA256`, `MD5`, `Encoding`, `Constant_Time`.
    - **Scope & Invariants:** Zero-dependency leaf crate providing FIPS 180-4 SHA-256 (one-shot & incremental), RFC 2104 HMAC-SHA-256 (single-, 2-, and 5-part), PBKDF2-HMAC-SHA-256, RFC 1321 MD5, lowercase hex encoding, strict RFC 4648 Base64, strict unpadded RFC 4648 §5 Base64URL, and constant-time equality. Reused by `pg_wire`, `app_session_management`, and `one_time_code`.

12. **`app_session_management/` & `app_session_management_pg/` (Opaque Session Lifecycle, HTTP Cookies, & PG Adapter)**
    - **Core (`app_session_management` -> `crypto`, `http2`):** `App_Session_Management`, `Types`, `Tokens`, `Lifecycle`, `Cookies`, `Flow`. Storage-agnostic URL-safe opaque token derivation (unpadded RFC 4648 §5 Base64URL), SHA-256 hashing (`Crypto.SHA256`), constant-time verification (`Crypto.Constant_Time`), explicit secret zeroization, fixed absolute TTL + optional sliding idle renewal capped at the absolute ceiling + idempotent revocation + atomic rotation, and strict RFC 6265 / 6265bis `Cookie` parsing and `Set-Cookie` formatting (rejecting duplicate cookies including cross-header duplicates in HTTP/2 `Field_List`, enforcing `__Host-`/`__Secure-` and `SameSite` invariants, guarding against header injection, and annotating bridge/append helpers with `Always_Terminates`).
    - **PostgreSQL Adapter (`app_session_management_pg` -> `app_session_management`, `pg_data`):** `App_Session_Management_PG`, `Store` — checked Unix-seconds ↔ `TIMESTAMPTZ` conversion, static metadata for `public.app_sessions`, expired/revoked cleanup query encoding, and concrete `PG_Session_Repository` instantiation of `PG_Data.Repository`.

13. **`one_time_code/` & `one_time_code_pg/` (Standalone OTP & Magic-Link Authentication + PG Adapter)**
    - **Core (`one_time_code` -> `crypto`):** `One_Time_Code`, `Types`, `Codes`, `Challenges`. Completely decoupled from `app_session_management` and storage backends: RFC 9562 UUIDv4 challenge IDs, unbiased 6-digit numeric OTP derivation via rejection sampling, unpadded Base64URL magic-link token derivation via `Crypto.Encoding`, SHA-256 hashing and constant-time comparison, and challenge state machine enforcing expiry, failed-attempt lockout, single-use consumption, and zeroization.
    - **PostgreSQL Adapter (`one_time_code_pg` -> `one_time_code`, `pg_data`):** `One_Time_Code_PG`, `Store` — self-contained `TIMESTAMPTZ` helpers, `public.otp_challenges` metadata, active (`Encode_Find_Active_By_Subject`), latest (`Encode_Find_Latest_By_Subject`), hash (`Encode_Find_By_Code_Hash`), and cleanup query encoders, plus concrete `PG_OTP_Repository` and `PG_OTP_Single_Query` instantiations.

14. **`rate_limiter/` & `rate_limiter_pg/` (Pure Leaf Rate Limiter + PG Adapter)**
    - **Core (`rate_limiter` — 0 internal deps):** `Rate_Limiter`, `Types`, `Memory_Table`, `Limiter`. Zero-heap, caller-clocked fixed-window rate limiter keyed by opaque single or composite (`scope:subject`) keys with pure FNV-1a 64-bit hashing and ghost congruence lemma. Returns a flat `Rate_Decision` (`Outcome_Allowed` / `Outcome_Throttled` / `Outcome_Error`, `Limit`, `Used`, `Remaining`, `Reset_At_Seconds`, `Retry_After_Seconds`, `Evicted_Existing`). Ships generic in-memory `Memory_Table` (static slot capacity, deterministic `free -> expired -> LRU` eviction, no-duplicate-key / exact-count ghost invariants, sequence rebasing) and the backend-agnostic `Limiter` facade. Generic instantiations (`Small_Table`, `Large_Table`, `Small_Limiter`, `Large_Limiter`) are formally proved in `tests/src/spark_rate_limiter_verify.ads`.
    - **PostgreSQL Adapter (`rate_limiter_pg` -> `rate_limiter`, `pg_data`):** `Rate_Limiter_PG`, `Store`, `Backend` — cross-instance shared rate limiting via `PG_Data.Postgres` `ON CONFLICT` upserts and batched TTL cleanup over the pooler-safe unnamed Extended Query wire path. Generic instantiations (`PG_Backend`, `PG_Backend.Limiter`, `Window_Row_Upsert`) are formally proved in `tests/src/spark_rate_limiter_pg_verify.ads`.

15. **`tls_client/` (`tls_client` — Isolated Client-Only TLS Wrapper over `s2n-tls` & `AWS-LC`)**
    - **Packages:** `TLS_Client`, `Types`, `Shim` (`SPARK_Mode => Off`), `Session`, plus minimal C11 shim (`c_shim/ada4m_tls.c`/`.h`) linking static `s2n-tls v1.7.17` (`libs2n.a`) and `AWS-LC v5.19.0` (`libcrypto.a`).
    - **Scope & Invariants:** Kept outside the 17 pure Sans-I/O core crates so none of them require CMake or C crypto libraries. `TLS_Client.Session` is formally proved in SPARK Gold to enforce handle-leak freedom (`State = State_Closed <=> not Is_Open`), strict handshake-before-I/O ordering, buffer bounds, ALPN negotiation (`h2` / `http/1.1`), and validated SNI/CA inputs.

16. **`http_client_sync/` (`http_client_sync` — Synchronous Dual-Stack Linux HTTP/1.1 & HTTP/2 Client)**
    - **Packages:** `HTTP_Client_Sync`, `Types` (SPARK Gold, instantiating `TTL_Cache.Table` for monotonic dual-stack DNS caching), `POSIX` (`SPARK_Mode => Off`, backed by `ada4m_net_sync.c` for `getaddrinfo(3)` `AF_UNSPEC` IPv4+IPv6 resolution and `CLOCK_MONOTONIC`), and `Client` (`SPARK_Mode => Off`).
    - **Scope & Invariants:** Standalone synchronous client for CLI tools, workers, and tests driving `HTTP_Client.Session` and `TLS_Client.Session` with dual-stack IPv4/IPv6 endpoint fallback, monotonic TTL DNS caching, ALPN negotiation, and bounded timeouts.

17. **`http2_webserver/` (`http2_webserver` — Linkable Serverless Linux Outer Runtime Library)**
    - **SPARK Gold Core Packages:** `HTTP2_Webserver`, `Config` (bounded static defaults, port/integer/`Parse_Boolean` parsers, request/PG query/PG transaction timeout defaults, rate-limit & outbound DNS TTL settings, Unix socket path builder), `Log_Format` (pure `Pure, SPARK_Mode => On` RFC 3339 UTC timestamp formatter, strict UTF-8 validator, RFC 8259 JSON escaper, and single-line Cloud Logging access/event JSON formatter), `Traceparent` (pure W3C Trace Context Level 1 `version = 00` parser/validator rejecting `version = ff`, uppercase hex, malformed syntax, and all-zero IDs; `Make_Root`, `Make_Child`, `Format`, `Format_Trace_ID`, `Format_Span_ID`, `Inject_Header`, plus bounded 512-byte `tracestate` pass-through validation and `Inject_Tracestate_Header`), `App` (probe-only `Build_Probe_Route_Table`, `Compute_Readiness`, `Client_Rate_Table` & `Client_Rate_Limiter` instantiations, leftmost trimmed `X-Forwarded-For` / `x-request-id` / `x-cloud-trace-context` / W3C `traceparent` + conditional `tracestate` extraction discarding `tracestate` whenever `traceparent` is missing or invalid, `/healthz` & `/readyz` exemption, `429` + `retry-after`, `504`, and generic service-error JSON response builders), `Bookends`, generic `Bookends.Lifecycle` (proving `On_Request_Enter -> Pipeline -> On_Response_Emit` ordering and short-circuiting), `DNS_Local` (pure `/etc/hosts` & `/etc/resolv.conf` parsers and `ndots:1` search-candidate/Happy-Eyeballs merger), `Server_Logic` (pure `SPARK_Mode => On` Sans-I/O deadline/budget math, poll-timeout planning, effective inbound body ceiling scaling, per-route inbound streaming opt-in gating `Should_Stream_Inbound`, overflow-safe `WINDOW_UPDATE` admission & idle-reap predicates, bookend/access-log entry builders, saturating pending-counter helpers, buffered and uniform-slot streaming inbound `DATA` reducers, and octet shifting), `HTTP_Client_Logic` (pure `SPARK_Mode => On` Sans-I/O ALPN/endpoint matching, dual-query `A`+`AAAA` DNS evaluation & failover `Decide_DNS_Evaluation`, TLS status classification, monotonic deadline wakeup `Compute_Min_Timeout_Ms`, overflow-free ring-buffer & idle-expiry helpers, poll-interest mapping, outbound `traceparent`/`tracestate` propagation, HTTP/2 request header normalization, HTTP/2 response header extraction/1xx counting, and static pool-slot allocation), `PG_Logic` (pure `SPARK_Mode => On` Sans-I/O PostgreSQL backend/cancel slot states, poll-interest mapping, query/tx timeout classification, out-of-band `CancelRequest` packet encoding, synthetic client cancel-key & `ReadyForQuery` status helpers, fail-closed SCRAM/MD5/Cleartext auth-handshake stepping `Step_Auth_Message`, and bounded PG byte-buffer helpers), `Workflow` (unified `Action_Respond` / `Action_Stream_Response` / `Action_Query_DB` / `Action_Call_HTTP` / `Action_Tx_Begin` (with `PG_Pooler.Transaction.Tx_Options` isolation/read-only/deferrable modes) / `Action_Tx_Query` / `Action_Tx_Commit` / `Action_Tx_Rollback` continuation types, pure SPARK one-liner builders `Emit_DB_Query` / `Emit_Tx_Step` / `Emit_HTTP_JSON` / `Emit_JSON_Response` / `Emit_Stream_Response` / `Emit_Error_Response`, pure flow-control chunk sizer `Compute_Stream_Chunk_Size`, `DB_Outcome` with transaction status / `HTTP_Outcome`, and `Max_Steps_Per_Request` guard), and generic `Workflow.Auth_Gate` (reusable auth-before-workflow wrapper formally proving fail-closed auth gating, `Context_Valid` preservation, `Is_Authorized` on authorized dispatch, and response header/body bounds). Concrete generic compositions (`Bookends.Lifecycle` + `HTTP2_Router.Pipeline.Runner` + `App_Auth.Principal.Session_Provider` + `Workflow.Auth_Gate`) are formally proved in `tests/src/spark_webserver_verify.ads`.
    - **Isolated `SPARK_Mode => Off` Boundary Packages:** `POSIX` + `ada4m_ws_net.c` (Linux `poll(2)`, `signalfd(2)`, non-blocking dual-stack TCP, UDP, & `AF_UNIX`, zero `getaddrinfo(3)` / zero `GNAT.Sockets`, `/etc/hosts` & `/etc/resolv.conf` multi-nameserver + `search` loading, peer IP capture, `clock_gettime` wall & monotonic clocks, unbuffered `stdout` writer, `/dev/urandom`), `Logger` (thin `stdout` I/O shell over SPARK Gold `Log_Format`), `Env`, `PG_Driver` (drives `PG_Pooler.Pool`, `PG_Pooler.Transaction`, `PG_Wire.Session`, `PG_Wire.Auth`, and non-blocking `DNS_Resolver.Client` while delegating DNS evaluation, auth-handshake stepping, timeout classification, `CancelRequest` encoding, and ring-buffer/timeout math to `PG_Logic`/`HTTP_Client_Logic`, with `AF_UNIX` & IP-literal zero-DNS fast paths, trust/cleartext/MD5/SCRAM-SHA-256, opaque `Query_Tag` routing, pooled static DB response buffers with zero-copy in-place reply queue delivery via `Peek_Completed_Reply`/`Consume_Completed_Reply`, multi-statement `BEGIN [ISOLATION LEVEL ...] [READ ONLY]`/`COMMIT`/`ROLLBACK` pinned transactions with per-query & pinned-transaction timeouts, non-blocking out-of-band `CancelRequest` + immediate timeout-driven reconnect, stream-level cancellation, automatic abort-on-response leak protection, reconnect backoff, and structured retry/auth/disconnect/pool logs without secrets), `HTTP_Client_Driver` (non-blocking dual-stack outbound HTTP/1.1 & HTTP/2 driver delegating pure state transitions to `HTTP_Client_Logic`, exposing `Next_Timeout_Ms` for deadline-exact `poll(2)` wakeups across DNS retries, active slots, and H2 streams, with parallel `A`+`AAAA` Happy Eyeballs DNS resolution, multi-nameserver failover, `/etc/resolv.conf` `search` domain suffix handling, monotonic `TTL_Cache` DNS caching, automatic DNS cache invalidation on connect failure/timeout/peer disconnect, automatic W3C `traceparent` child-span + unchanged `tracestate` propagation, per-stream cancellation, pooled static body buffers with zero-copy direct reply enqueue/peek delivery, bounded 8-slot cleartext + TLS HTTP/1.1 keep-alive pool with stale-socket retry fallback, and bounded 8-connection × 8-stream persistent multiplexed HTTP/2 (`h2c` & TLS ALPN `h2`) pool), and generic `Server (Stream_Context, Empty_Context)` (single-threaded non-blocking `poll(2)` event loop combining `PG_Driver.Next_Reconnect_Timeout_Ms`, `HTTP_Client_Driver.Next_Timeout_Ms`, and stream/shutdown deadlines via `Server_Logic`, accepting application-supplied `Runtime_Config`, `Route_Table`, unified `App_Handlers` (`On_Request` + `On_DB_Reply` + `On_HTTP_Reply` + pull-based `On_Stream_Chunk` for zero-heap multi-chunk streaming `DATA` responses + optional push-based `On_Request_Chunk` for uniform-slot multi-chunk inbound `DATA` streaming reusing each slot's fixed buffer), and `Outer_Bookends`, with in-place stream-slot reset, monotonic per-stream request deadlines returning `504 Gateway Timeout` with remaining-budget propagation to downstream DB/HTTP calls, active-slice header copying on the request hot path, exposing `Current_Request_Headers` / `Get_Current_Request_Headers` / zero-copy `Find_Current_Request_Header` / `Current_Request_Trace` / `Current_Request_Tracestate` during `On_Request`, fresh `/dev/urandom` root-trace minting on missing/invalid inbound `traceparent`, per-request rate limiting, single-line access logging, and RFC 9113 two-phase `GOAWAY` `SIGTERM` drain).
    - **Static Runtime Limits (`HTTP2_Webserver.Config`) & Build-Time Payload Ceilings:** `Max_HTTP_Connections = 32`, `Max_PG_Servers = 8`, `Max_PG_Clients = 32`, `Max_DB_Query_Bytes` (default `2_048`; build-time configurable via GPR scenario/env var `ADA4M_DB_QUERY_CEILING` = `2k` | `8k` | `32k` | `128k`), `Max_DB_Resp_Bytes` (default `16_384`; build-time configurable via GPR scenario/env var `ADA4M_DB_RESP_CEILING` = `16k` | `64k` | `256k` | `1m`), `Max_Inbound_Body_Bytes` (default `16_384`; build-time configurable via GPR scenario/env var `ADA4M_INBOUND_BODY_CEILING` = `16k` | `64k` | `256k` | `1m`), `Max_Unix_Socket_Path = 107`, `Max_Timeout_Ms = 600_000`, `Default_Request_Timeout_Ms = 30_000`, `Default_PG_Query_Timeout_Ms = 5_000`, `Default_PG_Tx_Timeout_Ms = 15_000`, `Max_Rate_Limit_Entries = 256`, `Max_Rate_Limit_Requests = 1_000_000`, `Max_Rate_Limit_Window_S = 86_400`, `Max_Outbound_HTTP_Requests = 16`, `Max_Outbound_HTTP_Body_Bytes` (default `16_384`; build-time configurable via GPR scenario/env var `ADA4M_OUTBOUND_HTTP_BODY_CEILING` = `16k` | `64k` | `256k` | `1m`), `Max_Outbound_DNS_Entries = 64`, `Default_Outbound_DNS_TTL_S = 60`, `Max_Outbound_DNS_TTL_S = 86_400`, `Default_Outbound_Timeout_Ms = 5_000`.
    - **Built-in Probes:** Only `GET /healthz` and `GET /readyz` (`503` while shutting down or when PG is enabled with 0 active backend servers; both probes are exempt from rate limiting). No demo endpoints or path restrictions are built in; applications register all their own routes and handlers before calling `HTTP2_Webserver.Server.Run`.
    - **Configuration (Env Vars & CLI Overrides):** `HOST` (`--host`, default `0.0.0.0`), `PORT` (`--port`, default `8080`), `SHUTDOWN_TIMEOUT_MS` (`--shutdown-timeout-ms`, default `9000`), `HTTP2_IDLE_TIMEOUT_MS` (`--idle-timeout-ms`, default `2000`), `REQUEST_TIMEOUT_MS` (`--request-timeout-ms`, default `30000`), `PG_QUERY_TIMEOUT_MS` (`--pg-query-timeout-ms`, default `5000`), `PG_TX_TIMEOUT_MS` (`--pg-tx-timeout-ms`, default `15000`), `RATE_LIMIT_ENABLED` (`--rate-limit-enabled`, default `true`), `RATE_LIMIT_REQUESTS` (`--rate-limit-requests`, default `100`), `RATE_LIMIT_WINDOW_SECONDS` (`--rate-limit-window-seconds`, default `60`), `OUTBOUND_DNS_TTL_SECONDS` (`--outbound-dns-ttl-seconds`, default `60`), `PG_SOCKET_PATH` (`--pg-unix`), `PGHOST` (`--pg-host`; paths starting with `/` auto-select `AF_UNIX`, including Cloud SQL paths such as `/cloudsql/<proj>:<region>:<inst>`), `PGPORT` (`--pg-port`, default `5432`), `PGUSER` (`--pg-user`, default `postgres`), `PGDATABASE` (`--pg-database`, default `postgres`), `PGPASSWORD` (`--pg-password`), `PG_POOL_SIZE` (`--pg-pool-size`, default `4`, max `8`).
    - **Platform Note:** The 17 pure library crates are OS-agnostic Ada/SPARK; `http2_webserver`, `http_client_sync`, and `tls_client`'s C shims target **Linux**.

#### Top-Level Support Files & Directories

- [`tools/ada4m_gen.py`](tools/ada4m_gen.py): Zero-dependency Python 3.10+ SPARK Gold code generator producing `-gnatyg`-compliant `JSON_Binder` DTO packages (`Decode_*`/`Encode_*` with full loop invariants), `PG_Data.Schema` `Expected_Table` / `Bounded_Ident` packages, and typed workflow state-machine packages (`Workflow_Kind`, `Workflow_Step`, `Workflow_Event_Kind`, bijective `Step_Tag`/`Tag_To_Step` converters, `Workflow_Requires_Auth`/`Step_Workflow`/`Is_Protected_Step`, and SPARK-verified `Step_Expects_Event`/`Is_Legal_Transition` predicates) from a concise JSON spec (with `--check` CI drift verification).
- [`meta_e2e_testing/`](meta_e2e_testing/): Reproducible Compose-based integration & full-stack demo suites:
  - **PostgreSQL 19 TCP & `AF_UNIX` Suite** (`compose.yaml`, `Containerfile`, `test_pg19_e2e.py`, and minimal `e2e_app/` — **10,281 / 10,281** SPARK checks proved): tests `http2_webserver` against live `postgres:19` over both TCP and Cloud SQL-style `/run/postgresql` `AF_UNIX` sockets with `SCRAM-SHA-256`, readiness lifecycle (`503 -> 200`), `PG_POOL_SIZE=1` concurrency/multiplexing contention, and clean two-phase `GOAWAY` `SIGTERM` graceful drain.
  - **Full-Stack Two-Server Demo** (`compose.demo.yaml`, `test_demo_e2e.py`, and `demo_app/` building `vault_api` + internal unexposed `vault_enrichment` using generated `Vault_DTO`, `Vault_Tables`, and `Vault_Workflows` from `vault_spec.json`, a mutable discriminated variant `Vault_Context (Kind : Workflow_Kind := Workflow_None)`, and pure `SPARK_Mode => On` `Vault_Reducer.Step` + `HTTP2_Webserver.Workflow.Auth_Gate` — **15,202 / 15,202 SPARK Gold checks proved**, 0 unproved, `--checks-as-errors=on`): exercises real `postgres:19` (`SCRAM-SHA-256` + `PG_Data.Schema` validation of `migrations/001_init.sql`), local `axllent/mailpit` OTP email delivery (`one_time_code` + `one_time_code_pg` with lockout and replay protection), opaque `app_session_management` + `app_session_management_pg` sessions (`Cookie`/`Set-Cookie`, `401` missing/invalid/duplicate/expired/revoked), split-phase `HTTP2_Router.Pipeline.Runner` (`Execute_Before_Auth` → async PG lookup → `Resume_From_Auth`) + `App_Auth.Principal.Session_Provider` grant checks (`403`), `Match_Template` path-parameter extraction (`GET /api/items/:id` 200/404/400), `key=value` query-parameter parsing (`GET /api/items?min_risk=...&limit=...` 200/400), built-in multi-statement `BEGIN`/`COMMIT`/`ROLLBACK` DB transaction orchestration (`POST /api/items/batch` verifying atomic commit persistence and rollback non-persistence), persistent multiplexed outbound `h2c` connection reuse + single-request `Action_Query_DB -> Action_Call_HTTP (h2c) -> Action_Query_DB -> Action_Respond` continuations under `PG_POOL_SIZE=1` contention, payload validation (`415`/`400`/`413` + SQLi/UTF-8/empty edge cases), rate limiting (`429` + reset recovery), upstream fault paths (`502`, real container `stop`/`start` `503` + DNS cache invalidation recovery to `201`), global outer bookends + structured JSON logs on both servers, and clean `SIGTERM` drain + `compose down -v --remove-orphans`.
- [`trajectory/`](trajectory/): Append-only hill-climbing logs for all 20 crates plus the E2E suites (`app_auth.md`, `app_session_management.md`, `app_session_management_pg.md`, `crypto.md`, `http2.md`, `http2_router.md`, `http2_webserver.md`, `http_client.md`, `http_client_sync.md`, `json_binder.md`, `json_parser.md`, `meta_e2e_testing.md`, `one_time_code.md`, `one_time_code_pg.md`, `pg_data.md`, `pg_pooler.md`, `pg_wire.md`, `rate_limiter.md`, `rate_limiter_pg.md`, `tls_client.md`, `ttl_cache.md`), recording compiler/prover/test failures, counterexamples, diagnoses, fixes, and final verification summaries.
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

> **Build Tool Note:** CMake and a C compiler are **only** required when building `tls_client` (and its downstream consumers `http_client_sync` / `http2_webserver`). None of the 17 pure Sans-I/O core crates require CMake or `s2n-tls`/`AWS-LC`.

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

For downstream crates with large upstream dependency trees (`app_session_management`, `one_time_code`, `one_time_code_pg`, `http_client`, `http_client_sync`, `http2_router`, `http2_webserver`, `postgres_data_access`, `postgres_connection_pooler`), `--no-subprojects` can be passed to `gnatprove` to verify only the crate's own units (and concrete generic instantiations) without cold re-proving already-verified upstream libraries.

To run the real PostgreSQL 19 Compose E2E suites (requires Python 3.10+ stdlib only and `podman compose` or `docker compose`):

```bash
# Minimal TCP & AF_UNIX PG 19 suite:
python3 meta_e2e_testing/test_pg19_e2e.py

# Full-stack two-server demo suite (PG 19 + Mailpit + vault_api + vault_enrichment):
python3 meta_e2e_testing/test_demo_e2e.py
```

---

### 4. Roadmap v6 & v7 Milestones (Completed)

1. **W3C `tracestate` pass-through alongside `traceparent` (v6):** Implemented in `HTTP2_Webserver.Traceparent`, `HTTP2_Webserver.App`, `HTTP2_Webserver.HTTP_Client_Logic`, `HTTP2_Webserver.HTTP_Client_Driver`, and `HTTP2_Webserver.Server` — captured and forwarded untouched only when inbound `traceparent` parses cleanly, and discarded whenever `traceparent` is missing or invalid.
2. **`PG_Driver` query/transaction timeout + per-stream overall request deadline (v6) & `CancelRequest` fast recovery (v7):** Implemented via `REQUEST_TIMEOUT_MS`, `PG_QUERY_TIMEOUT_MS`, and `PG_TX_TIMEOUT_MS`, `PG_Driver.Check_Timeouts` / `Cancel_For_Stream` (sending non-blocking out-of-band PostgreSQL `CancelRequest` packets with immediate timeout-driven reconnect), `HTTP_Client_Driver.Cancel_For_Stream`, and monotonic per-stream deadlines in `HTTP2_Webserver.Server` returning `504 Gateway Timeout` with remaining-budget propagation to downstream DB/HTTP calls.
3. **Configurable inbound body & DB query ceilings + per-route opt-in uniform-slot inbound `DATA` streaming (v6 & v7):** Implemented via `ADA4M_INBOUND_BODY_CEILING` (`16k` | `64k` | `256k` | `1m`), `ADA4M_DB_QUERY_CEILING` (`2k` | `8k` | `32k` | `128k`), per-route `Stream_Inbound_Body : Boolean` on `HTTP2_Router.Dispatch.Route_Entry`, `PG_Pooler.Transaction.Tx_Options` isolation/read-only modes on `Action_Tx_Begin`, and push-based `On_Request_Chunk` reusing each stream slot's fixed buffer with zero heap allocation.
4. **Shrinking the `SPARK_Mode => Off` footprint in `PG_Driver`, `HTTP_Client_Driver`, and `Server` (v6 & v7):** Extracted pure SPARK Gold Sans-I/O units `HTTP2_Webserver.Server_Logic` (`Pure, SPARK_Mode => On`), `HTTP2_Webserver.HTTP_Client_Logic` (`SPARK_Mode => On`), and `HTTP2_Webserver.PG_Logic` (`SPARK_Mode => On`) covering deadline/budget math, poll planning, inbound `DATA` reduction, trace propagation, H2 request/response header handling, pool-slot allocation, PG auth-handshake stepping, timeout classification, and `CancelRequest` encoding.

---

### 5. Deferred / Explicitly Out of Scope

- **Direct TCP TLS for PostgreSQL (`SSLRequest` + `sslmode=verify-full`):** Deferred while `AF_UNIX` (Cloud SQL Auth Proxy) and private VPC networking cover the primary deployment target. Managed serverless Postgres providers requiring direct public TCP TLS (Neon, Supabase, RDS, AlloyDB) are out of scope for now.
- **OAuth 2.0 / JWT Resource Server Verification:** Can be added later behind the existing `Authenticated_Principal` contract if third-party IdPs or dual-header auth are needed.
- **Valkey / Redis Support (`RESP3`):** Deferred until more thorough support than the wire protocol alone can be implemented.
- **Server-Side TLS Termination:** Out of scope while platforms like Cloud Run terminate public TLS at the front end (`h2c` ingress).
- **Optional HTTP/1.1 Ingress Fallback Alongside `h2c`:** Explicitly out of scope (not likely to ever be implemented; `http2_webserver` stays strictly `h2c` prior-knowledge and `h2spec --strict`).
- **Parallel Fan-Out / Concurrent Continuations:** Deferred / explicitly out of scope. Per-stream workflow steps execute sequentially (`Next_Action` dispatches one `Action_Query_DB` or `Action_Call_HTTP` at a time), keeping the single-threaded state machine small, bounded, and straightforward to prove at SPARK Gold.
- **Workflow Authoring Ergonomics (Beyond Codegen & `Auth_Gate`):** Deferred. Discriminated `Stream_Context` state machines and explicit step transitions (assisted by `tools/ada4m_gen.py` and `Workflow.Auth_Gate`) are the intended trade-off for SPARK Gold Level 2 proof coverage and zero-heap static memory.
### Licensing

- `Ada4Microservices` is released into the public domain under **The Unlicense** (see [`LICENSE.txt`](LICENSE.txt)); all crate `alire.toml` manifests declare `licenses = "Unlicense"`.
- Third-party git submodules (`s2n-tls`, `AWS-LC`, and `JSONTestSuite`) remain under their own respective upstream licenses; see [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).
