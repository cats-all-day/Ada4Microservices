# Trajectory Log — `dns_resolver`

Pure Ada 2022 / SPARK Gold, zero-allocation, Sans-I/O RFC 1035 DNS stub resolver leaf crate.

### Iteration 1 — `alire.toml` manifest
- **Gate:** `build`
- **Check / Message:** `Loading release from manifest: alire.toml: description: Description string is too long (must be no more than 72)`
- **Counterexample (if any):** N/A (Alire manifest validation)
- **Diagnosis:** The crate `description` string exceeded Alire's 72-character limit.
- **Fix / Diff Summary:** Shortened `description` in `dns_resolver/alire.toml` to 65 characters (`"Pure SPARK Gold zero-allocation Sans-I/O RFC 1035 DNS resolver"`).
- **Outcome:** Pending re-run.

### Iteration 2 — `DNS_Resolver.Types` & `DNS_Resolver.Codec`
- **Gate:** `build`
- **Check / Message:**
  - `dns_resolver-types.ads:92:15, 93:15, 150:29, 151:40: error: non-static constant in preelaborated unit / static expression must have scalar or string type (RM 4.9(2))`
  - `dns_resolver-codec.adb:5:80, 12:80: (style) this line is too long: 80 [-gnatyM]`
- **Counterexample (if any):** N/A (Ada `Pure` preelaboration rules RM 10.2.1 / RM 4.9(2) and `-gnatyg` 79-column limit)
- **Diagnosis:** Library-level composite constants `Empty_Answer` and `Empty_Response` in `Pure` package `DNS_Resolver.Types` referenced other composite constants (`Zero_IPv4`, `Zero_IPv6`, `Empty_Header`, `Empty_Answer`), which are not static expressions under RM 4.9(2). Two function headers in `dns_resolver-codec.adb` reached column 80.
- **Fix / Diff Summary:** Replaced nested composite constant references in `Empty_Answer` and `Empty_Response` with direct literal aggregates (`[others => 0]`, etc.) in `dns_resolver-types.ads`; wrapped lines 5 and 12 in `dns_resolver-codec.adb` to <= 79 characters.
- **Outcome:** Pending re-run.

### Iteration 3 — `DNS_Resolver.Client.Make_Empty_Slot`
- **Gate:** `build`
- **Check / Message:** `dns_resolver-client.adb:7:04: (style) subprogram body has no previous spec [-gnatys]`
- **Counterexample (if any):** N/A (`-gnatyg` style check)
- **Diagnosis:** Private helper function `Make_Empty_Slot` in `dns_resolver-client.adb` lacked a forward declaration.
- **Fix / Diff Summary:** Added forward spec `function Make_Empty_Slot return Query_Slot;` above the body in `dns_resolver-client.adb`.
- **Outcome:** Pending re-run.

### Iteration 4 — Full GNATprove pass (496/516 proved, 20 unproved + 2 flow warnings)
- **Gate:** `gnatprove` (`--level=2 --mode=all --warnings=error --checks-as-errors=on`)
- **Check / Message:**
  - `dns_resolver-types.adb:22, 53`: flow warnings: initialization/assignment of `Has_Label` unused.
  - `dns_resolver-types.adb:42`: `medium: loop invariant might not be preserved: Wire_Len <= 1 + (I - Name'First) + 1`.
  - `dns_resolver-codec.ads:24, 69`, `dns_resolver-codec.adb:201, 202, 203`, `dns_resolver-framing.adb:32, 121`, `dns_resolver-framing.ads:38, 74`: 10 checks failing because `Read_U16` was an opaque body function and `Write_U16` lacked frame-preservation postcondition.
  - `dns_resolver-codec.ads:39`: `postcondition might fail: Status = Status_OK` in `Encode_Name` because `Is_Valid_Hostname` was an opaque body function.
  - `dns_resolver-codec.ads:44`, `dns_resolver-codec.adb:97`, `dns_resolver-client.adb:112`: 3 integer overflow checks on `Array'First + Offset - 1` and `Lbl_Start + Lbl_Len <= Eff_Last`.
  - `dns_resolver-client.ads:80`: `range check might fail` in recursive `Count_Active_From` (missing upper-bound postcondition `<= Slot_Index'Last - Idx + 1`).
  - `dns_resolver-client.ads:128, 158, 225`: `postcondition might fail: Slots_Well_Formed (State)` in `Start_Query`, `On_UDP_Datagram`, `On_Tick` due to opaque `Is_Valid_Hostname` and missing loop invariants (`State = State'Loop_Entry` in `On_Tick`, `Found` invariant in `On_UDP_Datagram`).
- **Counterexample (if any):** Provers reached time limit on opaque body functions (`Read_U16`, `Is_Valid_Hostname`) and unconstrained `'First` overflow checks.
- **Diagnosis:** Turning `Read_U16`, `Read_U32`, and `Is_Valid_Hostname` into transparent expression functions, adding frame-preservation postconditions to `Write_U16`, re-associating `'First + (K - 1)` to avoid `Integer` overflow near `Positive'Last`, adding the inductive upper-bound postcondition to `Count_Active_From`, and adding loop invariants in `Client` will resolve all 20 checks and 2 warnings without weakening any contract.
- **Fix / Diff Summary:**
  - `dns_resolver-types.ads/.adb`: Made `Is_Valid_Hostname` a quantified expression function in spec (removed body implementation and unused `Has_Label`).
  - `dns_resolver-codec.ads/.adb`: Made `Read_U16` and `Read_U32` expression functions in spec; added element-level and frame-preservation postconditions to `Write_U16`; rewrote `Buffer'First + (Written - 1)` and `Lbl_Len <= Eff_Last - Lbl_Start` to prevent integer overflow; added `Buffer (Buffer'First + I) = ...` / header preservation invariants.
  - `dns_resolver-client.ads/.adb`: Added `Post => Count_Active_From'Result <= Slot_Index'Last - Idx + 1`; rewrote `Hostname (Hostname'First + (K - 1))`; added loop invariants in `On_UDP_Datagram` and `On_Tick`.
- **Outcome:** Pending re-run.

### Iteration 5 — `DNS_Resolver.Client.Start_Query` & `On_UDP_Datagram` (only 2 unproved checks remaining)
- **Gate:** `gnatprove` (`--level=2 --mode=all --warnings=error --checks-as-errors=on`)
- **Check / Message:**
  - `dns_resolver-client.ads:130:08`: `medium: postcondition might fail, cannot prove Is_Valid_Hostname (State.Slots (I).Hostname.Data (1 .. State.Slots (I).Hostname.Length))` in `Start_Query`.
  - `dns_resolver-client.ads:160:08`: `medium: postcondition might fail, cannot prove State.Slots (J).ID /= State.Slots (I).ID` in `On_UDP_Datagram`.
- **Counterexample (if any):** Provers reached time limit on sliding-index congruence for quantified `Is_Valid_Hostname` and on 5 sequential field updates to `State.Slots (Found_Idx)` under doubly-quantified `Slots_Well_Formed`.
- **Diagnosis:**
  1. `Hostname` has arbitrary `'First` while `HB.Data (1 .. HB.Length)` has `'First = 1`; the prover needs an explicit ghost congruence lemma `Lemma_Valid_Hostname_Equal` to transfer `Is_Valid_Hostname` across shifted string bounds.
  2. In `On_UDP_Datagram`, mutating `State.Slots (Found_Idx)` across multiple sequential field assignments exploded the SMT array-update term for `for all I, J => Slots (J).ID /= Slots (I).ID`. Updating a local `Slot` copy and writing `State.Slots (Found_Idx) := Slot` once keeps the array update trivial.
- **Fix / Diff Summary:**
  - Added ghost procedure `Lemma_Valid_Hostname_Equal` to `DNS_Resolver.Types` and called it in `Start_Query`.
  - Refactored `On_UDP_Datagram` to mutate a local `Slot : Query_Slot` variable and perform a single `State.Slots (Found_Idx) := Slot;` writeback on each transition.
- **Outcome:** Pending re-run.

### Iteration 6 — `DNS_Resolver.Types.Lemma_Valid_Hostname_Equal` (`Client`, `Codec`, `Framing` all 100% proved)
- **Gate:** `gnatprove` (`--level=2 --mode=all --warnings=error --checks-as-errors=on`)
- **Check / Message:**
  - `dns_resolver-types.adb:37:21`: `medium: loop invariant might not be preserved: (for some J in B'First + K .. B'First + K + Max_Label_Length => B (J) = '.')`
  - `dns_resolver-types.ads:237:14`: `medium: postcondition might fail: Is_Valid_Hostname (B)`
- **Counterexample (if any):** Provers reached time limit on the existential witness transfer inside `Lemma_Valid_Hostname_Equal`.
- **Diagnosis:** The inner loop exited upon finding `A (A'First + I + Offset) = '.'` without tracking a `Found_Dot` flag or explicitly asserting the existential on `B` at exit, and the outer loop iterated `0 .. Eff_Len - 1` instead of `B'First .. B'First + (Eff_Len - 1)`.
- **Fix / Diff Summary:** Updated `Lemma_Valid_Hostname_Equal` to iterate `I in B'First .. B'First + (Eff_Len - 1)` directly (matching `Is_Valid_Hostname`'s quantifier bounds) and added `Found_Dot` witness assertions inside/after the inner loop.
- **Outcome:** Pending re-run.

### Iteration 7 — `DNS_Resolver.Types.Lemma_Valid_Hostname_Equal` (1 check remaining)
- **Gate:** `gnatprove` (`--level=2 --mode=all --warnings=error --checks-as-errors=on`)
- **Check / Message:** `dns_resolver-types.adb:60:31: medium: assertion might fail: pragma Assert (Found_Dot)`
- **Counterexample (if any):** Provers reached time limit on contradiction between `for all M in 0 .. Offset - 1 => A (A_Idx + M) /= '.'` and `for some J in A_Idx .. A_Idx + Max_Label_Length => A (J) = '.'`.
- **Diagnosis:** The inner loop used relative index `Offset in 0 .. Max_Label_Length`, forcing the prover to translate between `A_Idx + M` and `J`, and only stated the invariant up to `Offset - 1` rather than `A_Idx .. J` at loop end.
- **Fix / Diff Summary:** Changed the inner loop in `Lemma_Valid_Hostname_Equal` to iterate `J in A_Idx .. A_Idx + Max_Label_Length` directly and assert `for all M in A_Idx .. J => A (M) /= '.'` at the end of the non-dot branch.
- **Outcome:** Pending re-run.

### Iteration 8 — `Test_DNS_Resolver`
- **Gate:** `test`
- **Check / Message:** `test_dns_resolver.adb:170:54: warning: array aggregate using () is an obsolescent syntax, use [] instead [-gnatwj]`
- **Counterexample (if any):** N/A (`-gnatwae` Ada 2022 style warning)
- **Diagnosis:** Used parenthesized array aggregate `(1 .. 61 => 'b')` in `Test_Hostname_Validation`.
- **Fix / Diff Summary:** Replaced `(1 .. 61 => 'b')` with `[1 .. 61 => 'b']` in `tests/src/test_dns_resolver.adb`.
- **Outcome:** Pending re-run.

### Milestone — `dns_resolver` PASS
- **Build:** `alr -n build -- -gnatwae -gnatyg -gnat2022` — **PASS** (0 warnings, 0 errors).
- **Prove:** `alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on` — **597 / 597 checks proved** (109 flow, 488 prover; 0 unproved, 0 justified, 0 `pragma Assume`, max time per check < 1s) across all 5 library units (`DNS_Resolver`, `DNS_Resolver.Types`, `DNS_Resolver.Codec`, `DNS_Resolver.Framing`, `DNS_Resolver.Client`).
- **Test:** `alr -n test` — **168 passed, 0 failed** (hostname validation, `A`/`AAAA` query encoding, `A`/`AAAA`/`CNAME` response decoding & TTL extraction, compression chains & loop/OOB/reserved-tag rejection, full truncation sweep `1..Len-1`, RFC 1035 §4.2.2 2-byte TCP framing & byte-by-byte streaming, `TC = 1` -> TCP fallback transition, `RCODE` handling, 16-slot concurrent multiplexing & unsolicited-ID filtering, and timeout/retry/TCP-error handling).

### Milestone (Roadmap v5) — Parallel `A` + `AAAA` Capacity Bump (`Max_Inflight_Queries = 32`) (PASS)
- **Changes:** Increased `DNS_Resolver.Types.Max_Inflight_Queries` from `16` to `32` so all `16` outbound HTTP slots in `http2_webserver` can execute parallel `A` + `AAAA` queries simultaneously without table exhaustion.
- **Build:** `alr -n build -- -gnatwae -gnatyg -gnat2022` — **PASS** (1.78 s, 0 warnings/errors).
- **Prove:** `alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on` — **597 / 597 checks proved** (0 unproved, 0 justified, 0 `pragma Assume`).
- **Test:** `alr -n test` — **PASS**.
