# Trajectory Log — `http_client`

### Iteration 1 — `HTTP_Client` Initial Build
- **Gate:** `build`
- **Check / Message:**
  - `http_client-types.ads:156:29`: `error: non-static constant in preelaborated unit` (referencing `HTTP2.HPACK.Empty_Field_List` inside a `Pure` package constant).
  - `http_client-types.adb:404:80`: `(style) this line is too long: 80 [-gnatyM]`.
  - `http_client-http1.adb:135:42` & `http_client-http2_adapter.adb:73:44`: `warning: condition is always True [-gnatwc]` on redundant `Loop_Invariant (Count < 12)` / `(D_Count < 6)` already guarded by `while`.
  - `http_client-http2_adapter.ads:35:31`: `error: operator for type "Endpoint_Role" is not directly visible`.
- **Counterexample (if any):** N/A (compile-time Ada 2022 / `-gnatwae -gnatyg` checks)
- **Diagnosis:** Preelaborated/Pure constants cannot reference another non-static record constant; missing `use type HTTP2.Types.Endpoint_Role;`; one 80-col line; two redundant loop invariants already checked in the `while` header.
- **Fix / Diff Summary:** Replaced `Empty_Response_Head` with a `Pure` function; wrapped line 404 in `http_client-types.adb`; moved loop invariants after the increment (`Count in 1 .. 12` / `D_Count in 1 .. 6`); added `use type HTTP2.Types.Endpoint_Role;` to `http_client-http2_adapter.ads`.
- **Outcome:** Pending re-run.

### Iteration 2 — `HTTP_Client` Tight Subtype & Warning Cleanup (`-gnatwae`)
- **Gate:** `build`
- **Check / Message:**
  - `http_client-types.adb:77, 99`: `H.Length > Max_Host_Length` / `T.Length > Max_Target_Length` always False (already enforced by subtype range).
  - `http_client-types.adb:226`, `http_client-http1.adb:629, 853`, `http_client-http2_adapter.adb:231`: `>=` on subtype upper bound can be replaced by `=`.
  - `http_client-http2_adapter.adb:13`: unused `use type Interfaces.Unsigned_32;`.
- **Counterexample (if any):** N/A (`-gnatwc` / `-gnatwu` treated as errors)
- **Diagnosis:** Redundant upper-bound checks on constrained subtypes and one unused `use type` clause.
- **Fix / Diff Summary:** Removed redundant `> Max_*` checks where subtype already guarantees upper bound; replaced `>=` with `=` at subtype maxima; removed unused `use type Interfaces.Unsigned_32;`.
- **Outcome:** Pending re-run.

### Iteration 3 — `HTTP_Client` First GNATprove Run
- **Gate:** `gnatprove` (`--no-subprojects --level=2 --mode=all --warnings=error --checks-as-errors=on`)
- **Check / Message:**
  - `http_client-types.adb:354, 370, 373`: overflow on `Pos + 1` / `Colon_Pos + 1` and array index check in `Parse_URL`.
  - `http_client-http1.adb:164-166, 177-179`: unused initializations on `Has_Host`/`Has_CL`/`Has_TE` and unused `Idx` from `Find_Header`.
  - `http_client-http1.adb:349, 358-378, 412-423`: `Octet_Array` has `Natural` index range (`Val'First` check, `End_Pos - 1` lower bound, `Last_Comma + 1` overflow, missing `Loop_Variant`s for `Always_Terminates` in `Value_Has_Token_CI` and `Transfer_Encoding_Ends_Chunked`).
  - `http_client-http1.ads:88, 96`: postcondition `if Status = Status_OK then P.State = State_Complete` could fail if `P.State = State_Error` with `P.Error_Status = Status_OK`.
  - `http_client-http2_adapter.adb:60, 81, 171, 447, 475`: unused `Out_Len := 0`, off-by-1 `D_Count < 6` vs `Max_Host_Length + 6`, missing `Is_Valid_Request` postcondition linking to `Is_Valid_Host`, unused `WU_Stat`, and `Fail_Exchange` missing `Exch.Rx_Len = Exch.Rx_Len'Old` postcondition.
- **Counterexample (if any):** `Pos = Natural'Last` (`Parse_URL`), `End_Pos = 0` (`Value_Has_Token_CI`).
- **Diagnosis:** Missing loop invariants/variants, missing `Is_Valid_Request` and `Fail_Exchange` postconditions, `D_Count` bound of 6 for 5-digit port, and unguarded `P.Error_Status` when `P.State = State_Error`.
- **Fix / Diff Summary:**
  - Added `Post => (if Is_Valid_Request'Result then Is_Valid_Host (Req.Host) and then Is_Valid_Target (Req.Target))` and `Has_Header` boolean helper to `HTTP_Client.Types`; guarded `Pos = URL'Last` and added `Colon_Pos` loop invariant in `Parse_URL`.
  - Used `Has_Header` in `Encode_Request_Head`; added `Pre => Val'First >= 1 and then Val'Last < Positive'Last` and `Loop_Variant`s to `Value_Has_Token_CI` and `Transfer_Encoding_Ends_Chunked`; ensured `Feed`/`Feed_EOF` never return `Status_OK` in `State_Error`.
  - Tightened `Digits_Buf` to `1 .. 5` (max port `65535` is 5 digits), removed unused `Out_Len := 0`, checked `WU_Stat`, and added `Exch.Rx_Len = Exch.Rx_Len'Old` to `Fail_Exchange`.
- **Outcome:** Pending re-run.

### Iteration 4 — `HTTP_Client.HTTP2_Adapter.Feed_Bytes`
- **Gate:** `gnatprove`
- **Check / Message:** `http_client-http2_adapter.ads:70:19: medium: postcondition might fail, cannot prove HTTP2.Connection.Connection_Valid (Exch.Conn)` (only 1 remaining check across the entire crate; `Types`, `HTTP1`, and `Session` all 100% proved).
- **Counterexample (if any):** Provers reached time limit.
- **Diagnosis:** Two inner loops in `Feed_Bytes` mutated fields of `Exch` (`Exch.Rx_Buf` and `Exch.Resp`) without preserving `Exchange_Valid (Exch)` (or `Exch.Conn = Exch.Conn'Loop_Entry`) in their `Loop_Invariant`, causing the prover to havoc `Exch.Conn`.
- **Fix / Diff Summary:** Added `pragma Loop_Invariant (Exchange_Valid (Exch));` to both the input-copy loop and the response-header copy loop in `Feed_Bytes`.
- **Outcome:** Pending re-run.

### Iteration 5 — `HTTP_Client.HTTP2_Adapter.Feed_Bytes` Decomposition
- **Gate:** `gnatprove`
- **Check / Message:** `http_client-http2_adapter.ads:70:19: medium: postcondition might fail, cannot prove HTTP2.Connection.Connection_Valid (Exch.Conn)` (provers reached time limit).
- **Counterexample (if any):** Timeout due to SMT path explosion inside the monolithic `while` + `case` + inner loops of `Feed_Bytes`.
- **Diagnosis:** Combining the outer frame-slicing `while` loop with the 12-branch `Inbound_Event` dispatch and nested loops created a single huge VC for `Feed_Bytes`.
- **Fix / Diff Summary:** Extracted `Process_One_Frame` with explicit `Pre`/`Post` preserving `Exchange_Valid (Exch)`, `Body_Len <= Body_Buf'Length`, and `Exch.Rx_Len = Exch.Rx_Len'Old`.
- **Outcome:** Pending re-run.

### Iteration 6 — `Test_HTTP_Client` Build
- **Gate:** `test`
- **Check / Message:** `test_http_client.adb:17-19: warning: use clause for type ... has no effect [-gnatwu]`
- **Counterexample (if any):** N/A (`-gnatwae` warning)
- **Diagnosis:** Three unused `use type` clauses (`Unsigned_8`, `Unsigned_32`, `UInt24`) in `test_http_client.adb`.
- **Fix / Diff Summary:** Removed the three unused `use type` clauses (and unused `with Interfaces;`).
- **Outcome:** Pending re-run.

### Milestone — `http_client` PASS
- **Build:** `alr -n build -- -gnatwae -gnatyg -gnat2022` — PASS (0 warnings, 0 errors).
- **Prove:** `alr -n gnatprove -- --no-subprojects --level=2 --mode=all --warnings=error --checks-as-errors=on` — **670 / 670 checks proved**, 0 unproved, 0 justified.
- **Test:** `alr -n test` — **122 passed, 0 failed** (URL parsing, CRLF/NUL injection rejection, HTTP/1.1 Content-Length/chunked/1xx/HEAD/204/EOF/smuggling rejection, and full in-memory HTTP/2 client↔server loopback).

### Milestone — `http_client` RFC 3986 Bracketed IPv6 Literal Support PASS
- **Changes:** Added RFC 3986 bracketed IPv6 literal validation (`Is_Valid_Host`), `Parse_URL` support (`http://[::1]:8080/...`, `https://[2001:db8::1]/`), and pure `Unbracket_Host` helper in `HTTP_Client.Types`.
- **Build:** `alr -n build -- -gnatwae -gnatyg -gnat2022` — PASS.
- **Prove:** `alr -n gnatprove -- --no-subprojects --level=2 --mode=all --warnings=error --checks-as-errors=on` — **696 / 696 checks proved**, 0 unproved, 0 justified.
- **Test:** `alr -n test` — **126 passed, 0 failed**.

---

## v3 Roadmap — Compact `HTTP2.HPACK.Field_List` Arena Adaptation

### Iteration 1 (v3) — `HTTP_Client.HTTP2_Adapter.Process_One_Frame`
- **Gate:** `gnatprove` (`--no-subprojects --level=2 --mode=all --warnings=error --checks-as-errors=on`)
- **Check / Message:** `warning: "Add_OK" is set by "Try_Append_Field" but not used after the call` (`http_client-http2_adapter.adb:358:67`)
- **Counterexample (if any):** N/A (all proof checks proved)
- **Diagnosis:** `Try_Append_Field` wrote `Add_OK`, which was intentionally ignored for best-effort response header capture, triggering SPARK flow warning under `--warnings=error`.
- **Fix / Diff Summary:** Checked `HTTP2.HPACK.Can_Append (Exch.Resp.Headers, Name'Length, Val'Length)` directly and called `HTTP2.HPACK.Append_Field`.
- **Outcome:** Re-running `build`, `gnatprove`, and `test`.

### Milestone (v3) — Compact `Field_List` Arena Adaptation (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (0 warnings/errors)
- **GNATprove (`--no-subprojects --level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (**2,534 / 2,534 checks proved**, 0 unproved, 0 justified)
- **Test (`alr -n test`):** PASS
