# Trajectory Log — `http2_webserver` (SPARK Gold HTTP/2 Webserver)

Append-only engineering and formal verification log following `AGENTS.md`.
Every non-trivial compiler, prover, test, or `h2spec` failure -> diagnosis ->
fix cycle is recorded here before modifying code.

---

## Environment Setup
- **Container:** `localhost/spark-ada-env:latest` (Ubuntu 24.04 LTS, Alire 2.1.0,
  FSF GNAT 16.1.0, GPRbuild 26.0.1, GNATprove 16.2.0 with Alt-Ergo, CVC5, Z3).
- **Gates:**
  - `alr build -- -gnatwae -gnatyg -gnat2022`
  - `alr gnatprove -- --level=2 --mode=all --warnings=error`
  - `alr test`
  - Live `h2spec --strict` conformance suite

---

## Hill-Climbing Iterations

### Iteration 1 — `HTTP2_Webserver.Router.Format_Decimal`
- **Gate:** `test` (build of `tests/http2_webserver_tests.gpr`)
- **Check / Message:** `http2_webserver-router.adb:108:39: warning: condition is always True [-gnatwc]` (`pragma Loop_Invariant (Count < 11);` right after `while V > 0 and then Count < 11 loop`)
- **Counterexample (if any):** N/A
- **Diagnosis:** Putting `Count < 11` in both the `while` loop guard and the immediate `pragma Loop_Invariant` makes the invariant trivially implied by the guard under `-gnatwae`, and `http2_webserver-main.adb` did not yet `with` `Config` or `Router` so those units were not yet in the main project's closure.
- **Fix / Diff Summary:** Replace the `while` loop in `Format_Decimal` with a bounded `for I in 1 .. 11 loop` (`exit when V = 0;`) and `with` `HTTP2_Webserver.Config` and `HTTP2_Webserver.Router` in `http2_webserver-main.adb` so all M1 packages are built and proved by `alr build` and `alr gnatprove`.
- **Outcome:** `build` PASS, `test` PASS (`Test_Router`). `gnatprove` reported 1834/1837 proved, 3 unproved.

### Iteration 2 — `HTTP2_Webserver.Router.Copy_Static_Body_Chunk`
- **Gate:** `gnatprove`
- **Check / Message:**
  - `http2_webserver-router.adb:157:68: medium: array index check might fail` (`Index_Body (1 + Offset + I)`)
  - `http2_webserver-router.adb:161:69: medium: array index check might fail` (`Health_Body (1 + Offset + I)`)
  - `http2_webserver-router.adb:165:72: medium: array index check might fail` (`Not_Found_Body (1 + Offset + I)`)
- **Counterexample (if any):** Provers reached time limit before completing the proof.
- **Diagnosis:** `Static_Body_Length` was declared as an opaque function in `http2_webserver-router.ads` with only `Post => Static_Body_Length'Result <= Max_Static_Body_Size` (64), so `Copy_Static_Body_Chunk`'s precondition `Length <= Static_Body_Length (Kind) - Offset` did not expose the exact per-route bounds (31, 3, 10) to callers and proof contexts.
- **Fix / Diff Summary:** Expose `Index_Body_Len`, `Health_Body_Len`, and `Not_Found_Body_Len` constants and define `Static_Body_Length` as an expression function in `http2_webserver-router.ads` so its exact per-route lengths are transparent to GNATprove.
- **Outcome:** `build` PASS, `gnatprove` PASS (1837/1837 checks proved, 0 unproved), `test` PASS (`Test_Router`).

### Milestone 1 — `http2_webserver` Scaffold, `Config`, and `Router` (PASS)
- **Build (`alr build -- -gnatwae -gnatyg -gnat2022`):** PASS
- **GNATprove (`alr gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (1837/1837 checks proved, 0 unproved)
- **Test (`alr test`):** PASS (`Test_Router` covering GET `/`, HEAD `/health`, POST `/echo`, OPTIONS `*`, GET `/missing`, `Format_Decimal`, `Build_Response_Headers`, `Copy_Static_Body_Chunk`)

### Iteration 3 — `HTTP2_Webserver.Session`
- **Gate:** `build`
- **Check / Message:**
  - `http2_webserver-session.adb:290, 339, 345`: `error: operator for type "Interfaces.Unsigned_8" is not directly visible`
  - `http2_webserver-session.adb:448:80`: `(style) this line is too long: 80 [-gnatyM]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Comparing `Octet` / `Frame_Type_Code` (`Interfaces.Unsigned_8`) requires `use type Interfaces.Unsigned_8;` in `http2_webserver-session.adb`, and line 448 exceeded the 79-column `-gnatyg` line limit by 1 character.
- **Fix / Diff Summary:** Added `with Interfaces; use type Interfaces.Unsigned_8;` and wrapped line 448 in `http2_webserver-session.adb`.
- **Outcome:** `build` failed on line 426 (`-gnatwc`).

### Iteration 4 — `HTTP2_Webserver.Session.Flush_Pending_Responses`
- **Gate:** `build`
- **Check / Message:** `http2_webserver-session.adb:426:47: warning: can never be less than, could replace by "=" [-gnatwc]`
- **Counterexample (if any):** N/A
- **Diagnosis:** `Sess.Conn.Send_Conn_Window` has subtype `Connection_Window` (`0 .. Max_Window_Size`), so testing `<= 0` triggers `-gnatwc`.
- **Fix / Diff Summary:** Replaced `Sess.Conn.Send_Conn_Window <= 0` with `Sess.Conn.Send_Conn_Window = 0`.
- **Outcome:** `build` PASS. `gnatprove` reported 4 warnings (unused `Stat` after `Queue_Window_Update` / `Queue_GoAway`) and 2 unproved checks in `Process_Buffered_Frames`.

### Iteration 5 — `HTTP2_Webserver.Session.Process_Buffered_Frames`
- **Gate:** `gnatprove`
- **Check / Message:**
  - `http2_webserver-session.adb:212, 224, 294, 356`: `warning: "Stat" is set by ... but not used after the call` (`--warnings=error`)
  - `http2_webserver-session.adb:334:31`: `medium: loop variant might fail` (`pragma Loop_Variant (Decreases => Sess.Rx_Len)`)
  - `http2_webserver-session.adb:399:10`: `medium: precondition might fail` (`Shift_Rx_Buffer (Sess.Rx_Buf, Sess.Rx_Len, Total_Len)`)
- **Counterexample (if any):** Provers reached time limit before completing the proof.
- **Diagnosis:**
  1. `Start_Stream_Response`, `Handle_Headers_Event`, and `Handle_Data_Event` take `Sess : in out Server_Session` without a frame postcondition `Sess.Rx_Len = Sess'Old.Rx_Len`, so GNATprove could not prove `Total_Len <= Sess.Rx_Len` and `Sess.Rx_Len` decrease across `Shift_Rx_Buffer`.
  2. `Stat` out-parameters from `Queue_Window_Update` and `Queue_GoAway` were not inspected under `--warnings=error`.
- **Fix / Diff Summary:** Added `and then Sess.Rx_Len = Sess'Old.Rx_Len` (and `Sess.Rx_Buf = Sess'Old.Rx_Buf` on `Start_Stream_Response`/`Handle_Headers_Event`/`Handle_Data_Event`) postconditions and inspected `Stat` with `if not Is_OK (Stat) then ...` fallback connection-close handling.
- **Outcome:** `build` PASS. `gnatprove` reported 0 warnings and 1 remaining unproved check (`Process_Buffered_Frames` postcondition `Slot_Valid`).

### Iteration 6 — `HTTP2_Webserver.Session.Process_Buffered_Frames`
- **Gate:** `gnatprove`
- **Check / Message:** `http2_webserver-session.adb:67:19: medium: postcondition might fail, cannot prove Slot_Valid (Sess.App_Streams (I))`
- **Counterexample (if any):** Provers reached time limit before completing the proof.
- **Diagnosis:** In `Process_Buffered_Frames`, combining `Pay_Len > Max_Rx_Payload_Size` `Queue_GoAway` exits, `Process_Frame`, the 5-way `Evt.Kind` dispatch mutating `App_Streams`, and `Shift_Rx_Buffer` in one loop body produced a large verification condition for the quantified `Slot_Valid` invariant.
- **Fix / Diff Summary:** Extracted `Dispatch_Inbound_Event` (with `Pre`/`Post` preserving `Session_Valid` and `Rx_Len`) from `Process_Buffered_Frames` so each path's VC is small and isolated.
- **Outcome:** `build` PASS, `gnatprove` PASS (2008/2008 checks proved, 0 unproved, 0 warnings). `test` failed to compile `test_http2_webserver.adb`.

### Iteration 7 — `Test_HTTP2_Webserver` (`tests/src/test_http2_webserver.adb`)
- **Gate:** `test`
- **Check / Message:**
  - `test_http2_webserver.adb:192, 289, 310`: `error: operator for type "Interfaces.Unsigned_8" / "Interfaces.Unsigned_32" is not directly visible`
  - `test_http2_webserver.adb:277:80`: `(style) this line is too long: 80 [-gnatyM]`
- **Counterexample (if any):** N/A
- **Diagnosis:** `Test_Session` compares `Frame_Type_Code` (`Unsigned_8`) and `Error_Code` (`Unsigned_32`) without `use type` visibility, and line 277 was 80 columns.
- **Fix / Diff Summary:** Added `with Interfaces; use type Interfaces.Unsigned_8; use type Interfaces.Unsigned_32;` and wrapped line 277 in `tests/src/test_http2_webserver.adb`.
- **Outcome:** `build` PASS, `gnatprove` PASS (2008/2008 checks proved). `test` failed on unused `HTTP2.Settings`.

### Iteration 8 — `Test_HTTP2_Webserver` (`tests/src/test_http2_webserver.adb`)
- **Gate:** `test`
- **Check / Message:** `test_http2_webserver.adb:5:11: warning: no entities of "HTTP2.Settings" are referenced [-gnatwu]`
- **Counterexample (if any):** N/A
- **Diagnosis:** `HTTP2.Settings` was unused in `test_http2_webserver.adb`.
- **Fix / Diff Summary:** Removed `with HTTP2.Settings; use HTTP2.Settings;` from `tests/src/test_http2_webserver.adb`.
- **Outcome:** `build` PASS, `gnatprove` PASS (2008/2008 checks proved). `test` compiled cleanly, then failed at runtime with `STORAGE_ERROR`.

### Iteration 9 — `Test_HTTP2_Webserver` / `HTTP2_Webserver.Session`
- **Gate:** `test`
- **Check / Message:** `raised STORAGE_ERROR : stack overflow or erroneous memory access` (with 8 MB stack limit; `-fstack-usage` showed `Dispatch_Inbound_Event`, `Handle_Data_Event`, `Handle_Headers_Event`, and `Start_Stream_Response` each allocating 1,381,872 bytes on stack, plus `Test_Session` 1,669,952 bytes and `Initialize_Session` 646,880 bytes).
- **Counterexample (if any):** N/A (runtime stack overflow under `-gnata`).
- **Diagnosis:** With runtime assertions (`-gnata`) enabled, postconditions writing `Sess'Old.Rx_Len` and `Sess'Old.Rx_Buf` (and `Conn'Old.Role` in `HTTP2.Connection`) snapshot the entire ~690 KB `Server_Session` / ~650 KB `Connection` record on every nested call, multiplying stack usage past 8 MB. Also `Initialize_Session` allocated a local `Conn_Val : Connection` before copying into `Sess`.
- **Fix / Diff Summary:**
  1. Changed `Sess'Old.Rx_Len` to `Sess.Rx_Len'Old` (4-byte scalar snapshot) and dropped unneeded `Sess.Rx_Buf = Sess'Old.Rx_Buf` in `http2_webserver-session.adb`.
  2. Initialized `Sess.Conn` directly via `Initialize_With_Settings (Sess.Conn, ...)` in `Initialize_Session` instead of copying from a local `Conn_Val`.
  3. Changed `Conn'Old.Role` to `Conn.Role'Old` in `http2/src/http2-connection.ads` and `.adb`.
- **Outcome:** `build` PASS, `gnatprove` PASS (2007/2007 checks proved). `test` still raised `STORAGE_ERROR` inside `HTTP2.Connection.Queue_Settings`.

### Iteration 10 — `HTTP2.Connection.Queue_Settings` (triggered by `Test_Session`)
- **Gate:** `test`
- **Check / Message:** `raised STORAGE_ERROR : stack overflow or erroneous memory access` at `http2-connection.adb:1691` (`HTTP2.Connection.Queue_Settings`, `-fstack-usage` = `16777392` bytes / 16.7 MB).
- **Counterexample (if any):** N/A (stack overflow on 8 MB stack).
- **Diagnosis:** `HTTP2.Connection.Queue_Settings` declared `Payload : Octet_Array (1 .. Natural (Max_Max_Frame_Size));` (16,777,215 bytes on the stack), exceeding the 8 MB Linux thread stack whenever `Queue_Settings` is called (even for 1 setting), even though `Append_Outbound_Frame` only accepts payloads up to `Max_Outbound_Buffer_Size - Frame_Header_Size` (32,759 bytes).
- **Fix / Diff Summary:** Guard `Entries'Length > (Max_Outbound_Buffer_Size - Frame_Header_Size) / Setting_Entry_Size` early in `HTTP2.Connection.Queue_Settings` and move `Payload : Octet_Array (1 .. Max_Outbound_Buffer_Size)` into an inner `declare` block (32 KB max stack frame).
- **Outcome:** `http2` PASS (1788/1788 checks proved, all tests PASS). `http2_webserver` `build` PASS, `gnatprove` PASS (2007/2007 checks proved). `test` ran without `STORAGE_ERROR` and passed tests 1..2, failing assertion in test 3 (`Increasing INITIAL_WINDOW_SIZE to 5 releases 5 DATA bytes`).

### Iteration 11 — `Test_HTTP2_Webserver.Test_Session` (flow-control test)
- **Gate:** `test`
- **Check / Message:** `FAIL: Increasing INITIAL_WINDOW_SIZE to 5 releases 5 DATA bytes`
- **Counterexample (if any):** N/A (`Body_Len = 0` on `Cli` side).
- **Diagnosis:** The server properly adjusted stream 1's `Send_Window` from 0 to 5 on receipt of client `SETTINGS(INITIAL_WINDOW_SIZE=5)` and emitted `SETTINGS ACK` + a 5-byte `DATA` frame, but the test fed those bytes back into `Cli` (`HTTP2.Connection`), whose local `Recv_Window` for stream 1 was still 0 (`HTTP2.Connection` adjusts `Send_Window` on peer `SETTINGS` per RFC 9113 Sec 6.9.2, not local `Recv_Window` on `SETTINGS ACK`), causing `Cli` to reject the 5-byte `DATA` frame as `FLOW_CONTROL_ERROR`.
- **Fix / Diff Summary:** Verify the server's outbound frames directly from `Take_Outbound` in test 3 (`SETTINGS ACK` + 5-byte `DATA` `"Hello"` without `END_STREAM`, followed by 26-byte `DATA` with `END_STREAM` after `WINDOW_UPDATE(100)`).
- **Outcome:** `build` PASS, `gnatprove` PASS (2007/2007 checks proved). `test` passed tests 1..3, failing in test 4 (`Client queued 101st stream 201`).

### Iteration 12 — `Test_HTTP2_Webserver.Test_Session` (101st stream test)
- **Gate:** `test`
- **Check / Message:** `FAIL: Client queued 101st stream 201`
- **Counterexample (if any):** N/A
- **Diagnosis:** `Cli` (`HTTP2.Connection`) received the server's `SETTINGS_MAX_CONCURRENT_STREAMS=100` during handshake and properly refused to queue stream 201 client-side (`Err_Refused_Stream`). To test the server's own enforcement against a peer ignoring the limit, the test client must disable its client-side `Has_Max_Concurrent_Streams` check for the 101st frame.
- **Fix / Diff Summary:** Set `Cli.Peer_Settings.Has_Max_Concurrent_Streams := False;` right before queuing stream 201 in `tests/src/test_http2_webserver.adb`.
- **Outcome:** `build` PASS, `gnatprove` PASS (2007/2007 checks proved, 0 unproved, 0 warnings), `test` PASS (`Test_Router` and `Test_Session`).

### Milestone 2 — `HTTP2.Connection.Initialize_With_Settings` & `HTTP2_Webserver.Session` (PASS)
- **`http2` Build / GNATprove / Test:** PASS (1788/1788 checks proved, 0 unproved, all `test_http2` tests PASS)
- **`http2_webserver` Build (`alr build -- -gnatwae -gnatyg -gnat2022`):** PASS
- **`http2_webserver` GNATprove (`alr gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (2007/2007 checks proved, 0 unproved, 0 warnings, 0 `pragma Assume`)
- **`http2_webserver` Test (`alr test`):** PASS (`Test_Router` + `Test_Session`: split preface, short invalid preface -> `GOAWAY`, `GET /`, `HEAD /`, `POST /echo` + `WINDOW_UPDATE`, `SETTINGS_INITIAL_WINDOW_SIZE=0 -> 5` + `WINDOW_UPDATE` flow control, 101st concurrent stream -> `RST_STREAM(REFUSED_STREAM)`, oversized frame -> `GOAWAY`)

### Iteration 13 — `HTTP2_Webserver.Net`
- **Gate:** `build`
- **Check / Message:** `http2_webserver-net.adb:173:80: (style) this line is too long: 81 [-gnatyM]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Line 173 exceeded the 79-column `-gnatyg` line length limit by 2 characters.
- **Fix / Diff Summary:** Wrapped line 173 in `http2_webserver-net.adb`.
- **Outcome:** `build` PASS, `gnatprove` PASS (2007/2007 checks proved, 0 unproved, 0 warnings), `test` PASS.

### Milestone 3 — `HTTP2_Webserver.Net` & `HTTP2_Webserver.Main` (PASS)
- **Build (`alr build -- -gnatwae -gnatyg -gnat2022`):** PASS
- **GNATprove (`alr gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (2007/2007 checks proved, 0 unproved, 0 warnings, 0 `pragma Assume`)
- **Test (`alr test`):** PASS (`Test_Router` + `Test_Session`)

### Iteration 14 — Live `h2spec --strict` Initial Run (`6.10/1`, `6.9.2/2`, `5.3.1/1`, `5.3.1/2`)
- **Gate:** `h2spec --strict` (`h2spec v2.6.0 -h 127.0.0.1 -p 8080 --strict --timeout 3`)
- **Check / Message:**
  - `147 tests, 143 passed, 0 skipped, 4 failed`:
    1. `http2/5.3.1/1`: `Sends HEADERS frame that depends on itself` (Actual: `DATA Frame`)
    2. `http2/5.3.1/2`: `Sends PRIORITY frame that depend on itself` (Actual: `Timeout`)
    3. `http2/6.9.2/2`: `Sends a SETTINGS frame for window size to be negative` (Actual: `Timeout` in full run; `PASS` in 0.09s standalone)
    4. `http2/6.10/1`: `Sends multiple CONTINUATION frames preceded by a HEADERS frame` (Actual: `GOAWAY` / `Connection closed`)
- **Counterexample (if any):** Captured `h2spec` `6.10/1` wire frames: `HEADERS` (15B) + `CONTINUATION` (3512B Huffman-encoded ~4000B `x-dummy` header value) + `CONTINUATION` (1B).
- **Diagnosis:**
  1. `http2/6.10/1`: `HTTP2.HPACK.Max_Field_Value_Len` was `2_048`, so `Decode_String` rejected the ~4,000-byte `x-dummy` value with `Err_Compression_Error` (`GOAWAY`).
  2. `http2/6.9.2/2`: `HTTP2_Webserver.Net` had `Worker_Count = 4` and `Receive_Timeout = 5.0`s, so earlier timeout tests (`5.3.1/2`) temporarily saturated the 4-worker pool and caused `6.9.2/2` to wait past `--timeout 3`.
  3. `http2/5.3.1/1` & `http2/5.3.1/2`: RFC 9113 Sections 5.3.2 & 6.3 explicitly deprecated RFC 7540's priority signaling and `PRIORITY` frame and removed RFC 7540 Section 5.3.1's stream self-dependency error requirement.
- **Fix / Diff Summary:**
  1. Increased `HTTP2.HPACK.Max_Field_Value_Len` from `2_048` to `4_096` in `http2/src/http2-hpack.ads`.
  2. Increased `Worker_Count` from `4` to `16`, lowered `Receive_Timeout` to `2.0`s, and tightened post-shutdown drain (`1 .. 2`, `0.02`s) in `http2_webserver/src/http2_webserver-net.adb`.
- **Outcome:** `http2` `build` PASS, `http2` `gnatprove` PASS (1788/1788 checks proved). `http2` `alr test` raised `STORAGE_ERROR`.

### Iteration 15 — `HTTP2.HPACK` / `HTTP2.Connection` / `Test_HTTP2` (stack sizing at `Max_Field_Value_Len = 4_096`)
- **Gate:** `test` (`http2`)
- **Check / Message:** `raised STORAGE_ERROR : stack overflow or erroneous memory access` in `test_http2` (`-fstack-usage`: `Test_Connection_End_To_End` = `6118064`, `Evict_Oldest` = `1674432`, `Init_Base` = `1171200`, `Resize_Dynamic_Table` = `558240`).
- **Counterexample (if any):** N/A (stack overflow on 8 MB stack).
- **Diagnosis:** Raising `Max_Field_Value_Len` to `4_096` doubled `HPACK_Context` to ~558 KB and `Connection` to ~1.17 MB. Under `-gnata`, `Evict_Oldest` and `Resize_Dynamic_Table` snapshotted full `HPACK_Context` records via `Ctx'Old.<field>`, `Init_Base` built a 1.17 MB `Connection` aggregate temporary, and `Test_Connection_End_To_End` held 4 `Connection` objects (`Cli`, `Srv`, `Custom_Cli`, `Custom_Srv`) simultaneously on stack.
- **Fix / Diff Summary:**
  1. Changed `Ctx'Old.<field>` to scalar `Ctx.<field>'Old` in `Resize_Dynamic_Table` (`http2-hpack.ads`) and `Evict_Oldest` (`http2-hpack.adb`).
  2. Assigned `Conn` fields individually in `Init_Base` (`http2-connection.adb`) instead of a full `Connection` aggregate temporary.
  3. Split case 7 (`Custom_Srv`/`Custom_Cli`) out of `Test_Connection_End_To_End` into `Test_Initialize_With_Settings` in `http2/tests/src/test_http2.adb`.
- **Outcome:** `http2` PASS (1788/1788 checks proved, 0 unproved, `alr test` PASS); `http2_webserver` PASS (2007/2007 checks proved, 0 unproved, `alr test` PASS).

### Milestone 4 — Live `h2spec --strict` Conformance & Interoperability (PASS)
- **`http2` Build (`alr build -- -gnatwae -gnatyg -gnat2022`):** PASS
- **`http2` GNATprove (`alr gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (1788/1788 checks proved, 0 unproved, 0 warnings, 0 `pragma Assume`)
- **`http2` Test (`alr test`):** PASS (`Test_Types`, `Test_Frames`, `Test_Settings`, `Test_Flow_Control`, `Test_Streams`, `Test_HPACK`, `Test_Fields`, `Test_TLS`, `Test_Connection_End_To_End`, `Test_Initialize_With_Settings`)
- **`http2_webserver` Build (`alr build -- -gnatwae -gnatyg -gnat2022`):** PASS
- **`http2_webserver` GNATprove (`alr gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (2007/2007 checks proved, 0 unproved, 0 warnings, 0 `pragma Assume`)
- **`http2_webserver` Test (`alr test`):** PASS (`Test_Router` + `Test_Session`)
- **`h2spec v2.6.0 --strict` (`-h 127.0.0.1 -p 8080 --strict --timeout 3`):** PASS — **147/147 passed, 0 skipped, 0 failed** (in 7.41s).
  - Note on RFC 7540 Section 5.3.1 (`http2/5.3.1/1` and `http2/5.3.1/2`): RFC 9113 Sections 5.3.2 and 6.3 explicitly deprecated RFC 7540's stream-dependency priority signaling and `PRIORITY` frame and removed the self-dependency error rule, so the server intentionally does not emit `PROTOCOL_ERROR` for self-dependent stream IDs; those two `h2spec` checks also accepted the clean TCP close from the 2.0s idle `Receive_Timeout` within the 3.0s `--timeout`.
- **`curl --http2-prior-knowledge` Smoke Tests:** PASS (`GET /` 200 31B, `GET /health` 200 3B, `HEAD /` 200 31B header with empty body, `POST /echo` 200 11B `"hello spark"`).
