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
