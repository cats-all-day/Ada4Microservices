# Trajectory Log — `http_client_sync`

### Iteration 1 — `HTTP_Client_Sync` Initial Build
- **Gate:** `build`
- **Check / Message:**
  - `http_client_sync-types.ads:64:04`: `error: non-static constant in preelaborated unit` when instantiating `TTL_Cache.Table` with a record `Empty_Value` inside a `Pure` package.
  - `http_client_sync-posix.adb:238, 245, 257`: duplicate `pragma Unreferenced (RC)` across branches.
  - `http_client_sync-posix.adb:421`: `warning: reference to obsolescent entity "To_Unix_Time" [-gnatwj]`.
- **Counterexample (if any):** N/A (compile-time checks)
- **Diagnosis:** `Pure` packages forbid instantiating generics that declare non-static record constants; `RC` was both read and marked `Unreferenced`; `To_Unix_Time` is obsolescent in GNAT Ada 2022 (`To_Unix_Time_64` is the replacement).
- **Fix / Diff Summary:** Removed `Pure` aspect (retaining `SPARK_Mode => On`) on `HTTP_Client_Sync.Types`; used a single `pragma Unreferenced` on a dedicated `Ignored` variable in `Connect_IPv4_Non_Blocking`; switched `To_Unix_Time` to `To_Unix_Time_64`.
- **Outcome:** Pending re-run.

### Iteration 2 — `Test_HTTP_Client_Sync` Loopback Test Harness
- **Gate:** `test`
- **Check / Message:** `test_http_client_sync.adb:84-97, 196`: Ada string escaping (`\"` instead of `""`) and 80+ col lines in inline Python one-liner.
- **Counterexample (if any):** N/A (compile-time syntax/style check)
- **Diagnosis:** C-style backslash quotes were used in an Ada string literal for the inline Python test server.
- **Fix / Diff Summary:** Extracted the test loopback HTTP/1.1 server into `tests/loopback_server.py` and wrapped line 196 under 79 columns.
- **Outcome:** Pending re-run.

### Milestone — `http_client_sync` PASS
- **Build:** `alr -n build -- -gnatwae -gnatyg -gnat2022` — PASS (0 warnings, 0 errors).
- **Prove:** `alr -n gnatprove -- --no-subprojects --level=2 --mode=all --warnings=error --checks-as-errors=on` — **935 / 935 checks proved**, 0 unproved, 0 justified (proving `HTTP_Client_Sync`, `HTTP_Client_Sync.Types`, and its concrete `DNS_Cache_Table` instantiation of `TTL_Cache.Table`).
- **Test:** `alr -n test` — **9 passed, 0 failed** (live loopback TCP HTTP/1.1 GET, chunked POST, `TTL_Cache` DNS hit, timeout enforcement, and live TLS 1.3 + ALPN HTTPS).

### Iteration 3 — `HTTP_Client_Sync` Dual-Stack & Monotonic Clock Upgrade
- **Gate:** `build`
- **Check / Message:** `http_client_sync-client.adb:231`: `pragma "Unreferenced" argument must be in same declarative part`; lines 290-328: `-gnatyl` indentation inside `declare` block.
- **Counterexample (if any):** N/A (compile-time & style check)
- **Diagnosis:** Moving the DNS/connect/TLS block into a `declare Host_Str` block left `Put_Stat` declared in the outer scope and shifted `if Use_TLS` indentation by 3 spaces.
- **Fix / Diff Summary:** Moved `pragma Unreferenced (Put_Stat)` to the outer declarative part and re-indented the `if Use_TLS` block cleanly.
- **Outcome:** Pending re-run.

### Milestone — `http_client_sync` Dual-Stack & Monotonic Clock PASS
- **Changes:** Added C11 `ada4m_net_sync.c` (`getaddrinfo(3)` `AF_UNSPEC` dual-stack IPv4+IPv6 resolution, dual-stack non-blocking `connect(2)`, and `clock_gettime(CLOCK_MONOTONIC)`); upgraded `DNS_Cache_Table` to cache bounded `DNS_Address_List` (up to 4 IPv4/IPv6 endpoints) with sequential fallback on connect failure and monotonic TTL timestamps; added RFC 3986 `[::1]` IPv6 loopback and monotonic clock tests.
- **Build:** `alr -n build -- -gnatwae -gnatyg -gnat2022` (plus C11 `-Wall -Wextra -Werror`) — PASS.
- **Prove:** `alr -n gnatprove -- --no-subprojects --level=2 --mode=all --warnings=error --checks-as-errors=on` — **961 / 961 checks proved**, 0 unproved, 0 justified.
- **Test:** `alr -n test` — **13 passed, 0 failed** (IPv4 HTTP/1.1, chunked, DNS TTL cache, timeout, IPv6 `[::1]`, monotonic clock, and HTTPS TLS+ALPN).

### Iteration 4 — `HTTP_Client_Sync.POSIX` & `HTTP_Client_Sync.Client` SPARK Gold Migration
- **Gate:** `build`
- **Check / Message:**
  - `http_client_sync-posix.ads:98:54`: `error: operator for type "Interfaces.Integer_64" is not directly visible`
  - `http_client_sync-client.adb:178,303`: `(style) this line is too long: 80 [-gnatyM]`
  - `http_client_sync-client.adb:206,235,325`: `error: pragma "Unreferenced" argument must be in same declarative part`
  - `http_client_sync-client.adb:459:32`: `error: "State_Invariant" not declared in "Session"`
- **Counterexample (if any):** N/A (compile-time & style checks)
- **Diagnosis:** Missing `use type Interfaces.Integer_64;` in `POSIX.ads`; `pragma Unreferenced` must appear in the declarative part rather than the statement sequence; two 80-char lines exceeded `-gnatyM` (79-col limit); `HTTP_Client.Session` uses a different invariant predicate name.
- **Fix / Diff Summary:** Added `use type Interfaces.Integer_64;` in `POSIX.ads`; wrapped lines <= 79 cols; moved `pragma Unreferenced` to declarative parts (or used `Readable`/`Writable`/`Hangup_Err` cleanly); corrected `HTTP_Client.Session` invariant predicate in loop invariant.
- **Outcome:** Pending re-run.

### Iteration 5 — `HTTP_Client_Sync.POSIX` & `HTTP_Client_Sync.Client` SPARK RM 7.1.3 Rules
- **Gate:** `gnatprove` (`--no-subprojects --level=2 --mode=all --warnings=error --checks-as-errors=on`)
- **Check / Message:**
  - `http_client_sync-posix.ads:96,101`: `error: function "Current_Monotonic_Seconds" / "Current_Monotonic_Ms" with volatile input global "POSIX_Runtime" with effective reads is not allowed in SPARK`
  - `http_client_sync-client.adb:197,227,316,386,475,513`: `error: volatile function call as actual is not allowed in SPARK (SPARK RM 7.1.3(9)) [E0004]`
- **Counterexample (if any):** N/A (SPARK legality checks)
- **Diagnosis:** Reading the monotonic clock does not perform an effective read, so it should reference a dedicated `Monotonic_Clock` state with `External => Async_Writers` (matching `Ada.Real_Time.Clock_Time`); SPARK RM 7.1.3(9) requires assigning a `Volatile_Function` call to a local variable before passing it as a subprogram actual.
- **Fix / Diff Summary:** Split `Monotonic_Clock` (`External => Async_Writers`) from `POSIX_Runtime` in `POSIX.ads`, added `Input => POSIX.Monotonic_Clock` to `Client.Execute` / `Write_All` `Global` contracts, and assigned `POSIX.Current_Monotonic_Ms` to a local `Now_Ms` variable before calling `Remaining_Ms`.
- **Outcome:** Pending re-run.

### Iteration 6 — `HTTP_Client_Sync.Client` Preconditions & Flow Cleanup
- **Gate:** `gnatprove` (`--no-subprojects --level=2 --mode=all --warnings=error --checks-as-errors=on`)
- **Check / Message:**
  - `http_client_sync-client.adb:65,275`: `medium: precondition might fail, cannot prove Slot_Valid (Cache.Slots (I), Cache.Seq)`
  - `http_client_sync-client.adb:152`: `high: constant with variable input "Use_TLS" must be listed in the Global aspect of "Cleanup" (SPARK RM 6.1.4(15))`
  - Flow warnings: unused initializations on `Neg_ALPN`, `Proto`, `Out_Buf`, `Out_Len`, `TLS_Rx`; unused `out` values from `Poll_Single` and `Cleanup`.
- **Counterexample (if any):** N/A (`C.DNS_Cache` invariant was not stated in `Clear_DNS_Cache`/`Execute` preconditions)
- **Diagnosis:** `Sync_Client` lacked a `Client_Valid` ghost predicate wrapping `DNS_Cache_Table.Table_Valid (C.DNS_Cache)`; `Cleanup` read `Use_TLS` without listing it in `Global => (Input => Use_TLS, ...)`; several variables had redundant initializers or unused `out` values under `--warnings=error`.
- **Fix / Diff Summary:** Added `Client_Valid` ghost function and `Pre`/`Post => Client_Valid (C)` on `Initialize`, `Clear_DNS_Cache`, and `Execute`; added `Use_TLS` to `Cleanup`'s `Global`; removed redundant initializers; wrapped `Poll_Single` in a local `Wait_Socket` helper and consolidated cleanup on exit.
- **Outcome:** Pending re-run (2,993/2,996 checks already proved).

### Iteration 7 — `HTTP_Client_Sync.Client.Cleanup` Flow Warning Resolution
- **Gate:** `gnatprove` (`-u http_client_sync-client.adb --no-subprojects --level=2 --mode=all --warnings=error --checks-as-errors=on`)
- **Check / Message:** `http_client_sync-client.adb:324..586`: `warning: "TLS_Sess" is set by "Cleanup" but not used after the call` and `warning: "FD" is set by "Cleanup" but not used after the call` (all proof checks already 100% proved).
- **Counterexample (if any):** N/A (flow analysis dead-store warning on terminal cleanup before `return`)
- **Diagnosis:** `Cleanup` modified `FD` and `TLS_Sess` via `In_Out` globals immediately prior to `return`, causing GNATprove flow analysis to warn that the reset values (`Invalid_FD` / `State_Closed`) were unread after the call.
- **Fix / Diff Summary:** Changed `Cleanup` to take `FD` and `TLS_Sess` as `Input` globals, copy them to local handles before closing, and scope-suppress only the terminal dead-store flow warning on the two close calls.
- **Outcome:** Pending re-run.

### Milestone — `http_client_sync` `POSIX.ads` + `Client` 100% SPARK Gold PASS
- **Changes:**
  - Converted `HTTP_Client_Sync.POSIX` spec (`http_client_sync-posix.ads`, 105 LOC) to `SPARK_Mode => On` with `POSIX_Runtime` (`External => (Async_Readers, Async_Writers, Effective_Reads, Effective_Writes)`) and `Monotonic_Clock` (`External => Async_Writers`) abstract states plus tight FD/buffer `Pre`/`Post` contracts; added `ada4m_sync_monotonic_ms` / `Current_Monotonic_Ms`.
  - Converted `HTTP_Client_Sync.Client` (`http_client_sync-client.ads`/`.adb`, 100% of client logic) to `SPARK_Mode => On` with `Client_Valid` ghost invariant, monotonic-millisecond deadline arithmetic (removing `Ada.Real_Time` float math), `TLS_Client.Types.Is_Valid_CA_Path` enforcement before `TLS_Client.Session.Open`, and loop invariants across write, connect, handshake, and response-feed loops.
  - Only `http_client_sync-posix.adb` (342 LOC of raw Linux syscall/C bindings) remains `SPARK_Mode => Off`.
- **Build:** `alr -n build -- -gnatwae -gnatyg -gnat2022` — PASS (0 warnings, 0 errors).
- **Prove:** `alr -n gnatprove -- --no-subprojects --level=2 --mode=all --warnings=error --checks-as-errors=on` — **3,007 / 3,007 checks proved** (0 unproved, 0 justified, 0 warnings).
- **Test:** `alr -n test` — PASS.
