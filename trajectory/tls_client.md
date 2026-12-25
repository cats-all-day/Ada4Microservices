# Trajectory Log — `tls_client` (Isolated Client-Only TLS Wrapper)

Append-only engineering and formal verification log following `AGENTS.md`.
Every non-trivial compiler, prover, or test failure -> diagnosis -> fix cycle
is recorded here before modifying code.

---

## Environment Setup
- **Container:** `localhost/spark-ada-env-tls:latest` (derived from
  `localhost/spark-ada-env:latest` — Ubuntu 24.04 LTS, Alire 2.1.0,
  FSF GNAT 16.1.0, GPRbuild 26.0.1, GNATprove 16.2.0 with Alt-Ergo, CVC5, Z3,
  plus `cmake`, `ninja-build`, and `openssl`).
- **Submodules:**
  - `third_party/aws-lc` pinned at tag `v5.19.0`
  - `third_party/s2n-tls` pinned at tag `v1.7.17`
- **Gates:**
  - Native CMake + C shim build: `make -C tls_client all`
  - `alr -n build -- -gnatwae -gnatyg -gnat2022`
  - `alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on`
  - `alr -n test`

---

## Hill-Climbing Iterations

### Iteration 1 — `tls_client/Makefile` (AWS-LC CMake Configure)
- **Gate:** `build` (`make all` -> CMake configure for `aws-lc`)
- **Check / Message:**
  `CMake Error at .../CMakeDetermineSystem.cmake:246 (configure_file): Operation not permitted`
  `CMake Error at .../CheckTypeSize.cmake:146 (try_compile): Cannot copy output executable ... Operation not permitted (output)`
- **Counterexample (if any):** N/A
- **Diagnosis:** Running CMake's build/install tree directly inside `/workspace/tls_client/build` on a Windows-to-WSL/Podman bind mount fails when CMake calls `chmod` on newly configured/copied files owned by UID 0 (drvfs) from UID 1000 (`spark`).
- **Fix / Diff Summary:** Updated `tls_client/Makefile` to stage CMake configure/build/install in a local POSIX directory (`CMAKE_WORK_DIR ?= /tmp/ada4m_tls_cmake`) and copy the resulting headers (`include/`) and static archives (`libcrypto.a`, `libs2n.a`) into `tls_client/build/install/` without `chmod`/permission-preservation failures.
- **Outcome:** Pending re-run of `make all`.

### Iteration 2 — `tls_client/Makefile` (AWS-LC In-Source Header Modification)
- **Gate:** `build` (`make clean all` -> CMake configure for `aws-lc`)
- **Check / Message:**
  `CMake Error at CMakeLists.txt:1800 (configure_file): Operation not permitted`
  `CMake Error at CMakeLists.txt:1801 (configure_file): Operation not permitted`
- **Counterexample (if any):** N/A
- **Diagnosis:** By default, `third_party/aws-lc/CMakeLists.txt` enables `ENABLE_SOURCE_MODIFICATION=ON`, which attempts to overwrite `include/openssl/base.h` and `include/openssl/opensslv.h` inside the `third_party/aws-lc` submodule tree. Passing `-DENABLE_SOURCE_MODIFICATION=OFF` keeps the submodule source tree completely read-only and clean.
- **Fix / Diff Summary:** Added `-DENABLE_SOURCE_MODIFICATION=OFF` to the AWS-LC CMake configure command in `tls_client/Makefile`.
- **Outcome:** Pending re-run of `make clean all`.

### Iteration 3 — `tls_client/c_shim/ada4m_tls.c` (`SSIZE_MAX` under `-std=c11`)
- **Gate:** `build` (`make all` -> `ada4m_tls.c`)
- **Check / Message:**
  `c_shim/ada4m_tls.c:169:34: error: 'SSIZE_MAX' undeclared`
  `c_shim/ada4m_tls.c:199:34: error: 'SSIZE_MAX' undeclared`
- **Counterexample (if any):** N/A
- **Diagnosis:** Under strict `-std=c11 -Wpedantic`, POSIX `SSIZE_MAX` is not exposed by `<limits.h>` unless `_POSIX_C_SOURCE` is defined. Clamping chunk sizes to `INT_MAX` (from standard C11 `<limits.h>`) is both strictly ISO C11 and matches Ada `Natural'Last` on 32/64-bit targets.
- **Fix / Diff Summary:** Clamped `buf_len` to `INT_MAX` instead of `SSIZE_MAX` in `ada4m_tls_read` and `ada4m_tls_write`.
- **Outcome:** Pending re-run of `make all` and Ada gates.

### Iteration 4 — `TLS_Client.Shim.Map_Status` (`-gnatys`)
- **Gate:** `build` (`alr -n build -- -gnatwae -gnatyg -gnat2022`)
- **Check / Message:**
  `tls_client-shim.adb:51:04: (style) subprogram body has no previous spec [-gnatys]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Private helper `Map_Status` in `tls_client-shim.adb` lacked a separate subprogram declaration prior to its body, which `-gnatyg` (`-gnatys`) requires.
- **Fix / Diff Summary:** Added forward declaration `function Map_Status (Code : Interfaces.C.int) return Status_Code;` before its body in `tls_client-shim.adb`.
- **Outcome:** Pending re-run of `build`, `gnatprove`, and `test`.

### Iteration 5 — `TLS_Client.Shim` (`Initializes => TLS_Runtime`)
- **Gate:** `gnatprove` (`alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on`)
- **Check / Message:**
  `high: "Shim.TLS_Runtime" is not written in "Shim" (tls_client-shim.ads:14:11)`
  `reason for check: variable is mentioned in the generated Initializes contract`
- **Counterexample (if any):** N/A (flow analysis check)
- **Diagnosis:** `TLS_Client.Shim` declared `Abstract_State => (TLS_Runtime with External => ...)` with a `SPARK_Mode => Off` body, without an explicit `Initializes => TLS_Runtime` aspect on the package spec. Adding `Initializes => TLS_Runtime` states explicitly that the external C runtime state is initialized at the `SPARK_Mode => Off` boundary.
- **Fix / Diff Summary:** Added `Initializes => TLS_Runtime` to `package TLS_Client.Shim` in `tls_client/src/tls_client-shim.ads`.
- **Outcome:** Pending re-run of `build`, `gnatprove`, and `test`.

### Iteration 6 — `Test_TLS_Client` (`tests/src/test_tls_client.adb`)
- **Gate:** `test` (`alr -n test`)
- **Check / Message:**
  - `test_tls_client.adb:18,76,86,96,104,132,205: (style) subprogram body has no previous spec [-gnatys]`
  - `test_tls_client.adb:40:72: error: expected type "Interfaces.C.char", found type "Standard.Character"`
  - `test_tls_client.adb:110,111: (style) this line is too long [-gnatyM]`
  - `test_tls_client.adb:257:55: error: operator for type "Interfaces.C.unsigned" is not directly visible`
  - `test_tls_client.adb:309:07: warning: possibly useless assignment to "RC" [-gnatwm]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Local test helpers lacked forward specs (`-gnatys`), `Sin_Zero` used `ASCII.NUL` instead of `Interfaces.C.nul`, two lines exceeded 79 columns, `Addr'Size / 8` needed explicit conversion to `Interfaces.C.unsigned`, and cleanup `RC` was unassigned/unreferenced.
- **Fix / Diff Summary:** Added forward specs for local subprograms, switched `Sin_Zero` to `Interfaces.C.nul`, wrapped long lines, converted `Interfaces.C.unsigned (Addr'Size / 8)`, and added a helper `Run_Shell_Ignore` for cleanup.
- **Outcome:** Pending re-run of `alr -n test`.

### Iteration 7 — `ada4m_tls.c` (`SIGPIPE` on Closed Peer Socket)
- **Gate:** `test` (`alr -n test`)
- **Check / Message:**
  Tests 1–23 passed through `Open on valid socket transitions to State_Handshaking`, then `Handshake` against the closed `socketpair` peer terminated the test process (`Test action exited with error code -1`, i.e., `SIGPIPE`).
- **Counterexample (if any):** N/A (runtime signal on `write(2)` to closed peer)
- **Diagnosis:** Writing the TLS `ClientHello` to a socket whose peer has already closed raises `SIGPIPE` on Linux unless `SIGPIPE` is ignored. Ignoring `SIGPIPE` in `do_s2n_init()` ensures `s2n-tls` receives `EPIPE` and returns `ADA4M_TLS_ERR_IO` cleanly instead of terminating the caller.
- **Fix / Diff Summary:** Included `<signal.h>` and called `(void)signal(SIGPIPE, SIG_IGN);` in `do_s2n_init()` in `tls_client/c_shim/ada4m_tls.c`.
- **Outcome:** Pending re-run of `make all`, `alr build`, `alr gnatprove`, and `alr test`.

### Milestone 1 — `tls_client` Isolated Client-Only TLS Crate (PASS)
- **Native Build (`make -C tls_client all`):** PASS (`AWS-LC v5.19.0` static `libcrypto.a`, `s2n-tls v1.7.17` static `libs2n.a`, and `c_shim/ada4m_tls.c` compiled with `-std=c11 -O2 -Wall -Wextra -Werror -Wpedantic` into `libada4m_tls.a`)
- **Ada Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (0.94s, 0 errors, 0 warnings)
- **GNATprove (`--level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (**63/63 checks proved**, 0 unproved, 0 justified, 0 warnings; `SPARK_Mode => Off` strictly confined to the private representation and C-binding body of `TLS_Client.Shim`)
- **Tests (`alr -n test`):** PASS (**39/39 checks passed**, including input validators, idempotent `Init_Runtime`, missing-CA error handling without handle leaks, closed-peer and non-TLS garbage handshake failure paths, and an end-to-end verified loopback TLS handshake + encrypted `Write` + decrypted `HTTP/1.0 200` `Read` + `Close`)

### Milestone — `tls_client` ALPN Extension PASS
- **Changes:** Added optional ALPN negotiation (`ALPN_Preference` and `Negotiated_ALPN`) to `c_shim/ada4m_tls.h`, `c_shim/ada4m_tls.c`, `TLS_Client.Types`, `TLS_Client.Shim`, and `TLS_Client.Session` (`Open` defaults `ALPN => ALPN_None` for full backward compatibility; added `Get_Negotiated_ALPN`).
- **Build:** `alr -n build -- -gnatwae -gnatyg -gnat2022` (including C11 shim `-Wall -Wextra -Werror -Wpedantic`) — PASS.
- **Prove:** `alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on` — **68 / 68 checks proved**, 0 unproved, 0 justified.
- **Test:** `alr -n test` — **40 / 40 passed**, 0 failed.
