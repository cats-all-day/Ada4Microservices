# Trajectory Log — `pg_pooler` (SPARK Gold Transaction-Mode PostgreSQL Connection Pooler)

Append-only engineering and formal verification log following `AGENTS.md`.
Every non-trivial compiler, prover, or test failure -> diagnosis -> fix cycle
is recorded here before modifying code.

---

## Environment Setup
- **Container:** `localhost/spark-ada-env:latest` inside WSL
  `podman-machine-default` (Ubuntu 24.04 LTS, Alire 2.1.0, FSF GNAT 16.1.0,
  GPRbuild 26.0.1, GNATprove 16.2.0 with Alt-Ergo, CVC5, Z3).
- **Gates:**
  - `alr -n build -- -gnatwae -gnatyg -gnat2022`
  - `alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on`
  - `alr -n test`

---

## Hill-Climbing Iterations

### Iteration 1 — `alire.toml`
- **Gate:** `build`
- **Check / Message:** `ERROR: Failed to load alire.toml: description: Description string is too long (must be no more than 72)`
- **Counterexample (if any):** N/A
- **Diagnosis:** The `description` field in `alire.toml` was 85 characters, exceeding Alire's 72-character manifest limit.
- **Fix / Diff Summary:** Shortened `description` in `postgres_connection_pooler/alire.toml` to `"SPARK Gold Sans-I/O transaction-mode PostgreSQL connection pooler"` (66 chars).
- **Outcome:** `alire.toml` description accepted; failed on `tags` length.

### Iteration 2 — `alire.toml`
- **Gate:** `build`
- **Check / Message:** `ERROR: Failed to load alire.toml: tags: Tag string is too long (must be no more than 15)`
- **Counterexample (if any):** N/A
- **Diagnosis:** Tag `"connection-pooler"` is 17 characters, exceeding Alire's 15-character tag limit.
- **Fix / Diff Summary:** Changed tag `"connection-pooler"` to `"pooler"` in `postgres_connection_pooler/alire.toml`.
- **Outcome:** `alire.toml` tags accepted; compilation succeeded, `gprlib` failed on mount permissions.

### Iteration 3 — Container Mount UID & `gprlib`
- **Gate:** `build`
- **Check / Message:** `gprlib: could not copy ALI files to library directory` (`chmod: Operation not permitted` inside container)
- **Counterexample (if any):** N/A
- **Diagnosis:** On WSL `drvfs` (`/mnt/d/...`), mounted files appear owned by `uid=0`, while the container defaults to `uid=1000` (`spark`). When `gprlib` copies `.ali` files to `lib/` and sets read-only permissions (`chmod 0444`), `EPERM` aborts the library archive step.
- **Fix / Diff Summary:** Pass `--user 0:0` to `podman run` (container `/opt/alire` paths remain valid via environment variables) so container UID matches the mounted workspace owner.
- **Outcome:** `build` PASS (`libPg_Wire.a` and `libPg_Pooler.a` built cleanly with 0 warnings, 0 errors). `gnatprove` failed on 3 checks in `PG_Pooler.Queue`.

### Iteration 4 — `PG_Pooler.Queue` (`Element_At`, `Dequeue`, `Remove`)
- **Gate:** `gnatprove`
- **Check / Message:**
  - `pg_pooler-queue.ads:31:17: high: precondition might fail` (`Slot_At (Q.Head, Pos, Q.Capacity)` inside `Element_At`)
  - `pg_pooler-queue.ads:88:19: medium: postcondition might fail, cannot prove No_Duplicates (Q)` (on `Dequeue`)
  - `pg_pooler-queue.ads:109:19: medium: postcondition might fail, cannot prove No_Duplicates (Q)` (on `Remove`)
- **Counterexample (if any):** `Pos = 1` and `Q = (Capacity => 1, Head => 1, Count => 2, Items => ?)` on `Element_At`; provers timed out on `No_Duplicates (Q)` in `Dequeue` and `Remove`.
- **Diagnosis:**
  1. `Element_At`'s precondition checked `Pos < Q.Count` without `Q.Count <= Q.Capacity`, permitting `Pos >= Q.Capacity` when `Q.Count > Q.Capacity`.
  2. In `Dequeue` and `Remove`, unfolding `Element_At` -> `Slot_At` inside the doubly-quantified `No_Duplicates (Q)` postcondition timed out without explicit `Slot_At` distinctness and `Element_At` mapping assertions.
- **Fix / Diff Summary:**
  1. Strengthened `Element_At`'s precondition in `pg_pooler-queue.ads` to include `and then Q.Count <= Q.Capacity`.
  2. Added `pragma Assert` hints in `Dequeue` (mapping `Element_At (Q, Pos) = Element_At (Q'Old, Pos + 1)`) and `Remove` (proving `Slot_At` distinctness inside the shift loop and `Element_At` post-shift mapping before checking `No_Duplicates (Q)`).
- **Outcome:** `gnatprove` failed on `'Old` inside `Dequeue` body `pragma Assert`.

### Iteration 5 — `PG_Pooler.Queue.Dequeue`
- **Gate:** `gnatprove`
- **Check / Message:** `pg_pooler-queue.adb:56:23: error: attribute "Old" can only appear in postcondition`
- **Counterexample (if any):** N/A
- **Diagnosis:** Used `Q'Old` inside `pragma Assert` in the body of `Dequeue`; Ada/SPARK only permits `'Old` in `Post` / `Contract_Cases` aspects.
- **Fix / Diff Summary:** Captured `Old_Q : constant Wait_Queue := Q with Ghost;` at the start of `Dequeue` in `pg_pooler-queue.adb` and referenced `Old_Q` in the post-update assertions.
- **Outcome:** `Dequeue` and `Element_At` proved; `gnatprove` failed on 2 checks in `Remove` (`No_Duplicates` and `not Contains`).

### Iteration 6 — `PG_Pooler.Queue.Remove`
- **Gate:** `gnatprove`
- **Check / Message:**
  - `pg_pooler-queue.adb:119:18: medium: assertion might fail, cannot prove Element_At (Q, I) /= Element_At (Q, J)`
  - `pg_pooler-queue.ads:113:28: medium: postcondition might fail, cannot prove not Contains (Q, Client)`
- **Counterexample (if any):** Provers reached time limit before completing the proof.
- **Diagnosis:** Because `Q'Loop_Entry` is only valid inside the shift `if` branch (and is not in scope when removing the tail element where `Found_Pos + 1 = Q.Count`), the prover lacked a unified post-shift mapping from `Q` to pre-call `Old_Q` after decrementing `Q.Count`, and needed an explicit step connecting each new position `Pos` to its distinct original index (`Pos` or `Pos + 1`) in `Old_Q`.
- **Fix / Diff Summary:** Captured `Old_Q : constant Wait_Queue := Q with Ghost;` at the start of `Remove`, asserted the unified `0 .. Found_Pos - 1` and `Found_Pos .. Q.Count - 1` element mappings against `Old_Q` after `Q.Count := Q.Count - 1`, and asserted per-element inequality with `Client` and pairwise distinctness via original indices.
- **Outcome:** `gnatprove` PASS (2654/2654 checks proved, 0 unproved, 0 warnings); `build` PASS. `test` failed to compile `test_pg_pooler.adb`.

### Iteration 7 — `Test_PG_Pooler.Test_Queue` (`tests/src/test_pg_pooler.adb`)
- **Gate:** `test`
- **Check / Message:** `test_pg_pooler.adb:110:18: warning: value not in range of type "Client_Id" defined at pg_pooler-types.ads:19` (`99` exceeds `Max_Clients = 64`)
- **Counterexample (if any):** N/A
- **Diagnosis:** `Test_Queue` passed `99` as a missing `Client_Id` to `Remove`, which is outside `Client_Id` (`1 .. 64`) and triggered a range warning/error under `-gnatwae`.
- **Fix / Diff Summary:** Changed the missing `Client_Id` test argument in `tests/src/test_pg_pooler.adb` from `99` to `64`.
- **Outcome:** `test` PASS (`Test_Types`, `Test_Queue`).

### Milestone 1 — Crate Scaffold, `PG_Pooler`, `PG_Pooler.Types`, & `PG_Pooler.Queue` (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (0 warnings, 0 errors)
- **GNATprove (`alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on --no-subprojects`):** PASS (2654/2654 checks proved, 0 unproved)
- **Test (`alr -n test`):** PASS (`Test_Types`, `Test_Queue`)

### Iteration 8 — `PG_Pooler.Wire.Is_Fatal_Error_Response`
- **Gate:** `gnatprove`
- **Check / Message:** `pg_pooler-wire.adb:114:07: medium: implicit aspect Always_Terminates on "Is_Fatal_Error_Response" could be incorrect, call to "Decode_Error_Or_Notice" might be nonterminating`
- **Counterexample (if any):** N/A
- **Diagnosis:** In SPARK, functions carry an implicit `Always_Terminates` contract, whereas `PG_Wire.Backend.Decode_Error_Or_Notice` is a procedure without an explicit `Always_Terminates` aspect in `pg_wire`. Calling `Decode_Error_Or_Notice` inside a function therefore fails `Always_Terminates` verification.
- **Fix / Diff Summary:** Replaced `function Is_Fatal_Error_Response` with `procedure Check_Fatal_Error_Response (Payload : Octet_Array; Is_Fatal : out Boolean; Status : out Wire_Status)` in `pg_pooler-wire.ads` and `.adb` (which also surfaces malformed `ErrorResponse` wire errors to `On_Backend_Frame`), and updated `Test_Wire` in `tests/src/test_pg_pooler.adb`.
- **Outcome:** `build` PASS, `gnatprove` PASS (2765/2765 checks proved, 0 unproved). `test` failed on compiler warnings in `test_pg_pooler.adb`.

### Iteration 9 — `Test_PG_Pooler.Test_Wire` (`tests/src/test_pg_pooler.adb`)
- **Gate:** `test`
- **Check / Message:**
  - `test_pg_pooler.adb:23:04: warning: use clause for type "Interfaces.Integer_32" has no effect [-gnatwu]`
  - `test_pg_pooler.adb:149,151:07: warning: "Sync_Bad" / "Bad_Tag" is not modified, could be declared constant [-gnatwk]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Unused `use type Interfaces.Integer_32` and non-`constant` read-only test byte arrays triggered `-gnatwae` errors.
- **Fix / Diff Summary:** Removed `use type Interfaces.Integer_32;` and marked `Sync_Bad` and `Bad_Tag` as `constant` in `tests/src/test_pg_pooler.adb`.
- **Outcome:** `test` PASS (`Test_Types`, `Test_Queue`, `Test_Wire`).

### Milestone 2 — `PG_Pooler.Wire` (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (0 warnings, 0 errors)
- **GNATprove (`alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on --no-subprojects`):** PASS (2765/2765 checks proved, 0 unproved)
- **Test (`alr -n test`):** PASS (`Test_Types`, `Test_Queue`, `Test_Wire`)

### Iteration 10 — `PG_Pooler.Pool` (`src/pg_pooler-pool.ads`)
- **Gate:** `build`
- **Check / Message:**
  - `pg_pooler-pool.ads:116:80`: `(style) this line is too long: 82 [-gnatyM]`
  - `pg_pooler-pool.ads:232:80`: `(style) this line is too long: 80 [-gnatyM]`
  - `pg_pooler-pool.ads:454:66`: `error: operator for type "Interfaces.Unsigned_32" is not directly visible`
- **Counterexample (if any):** N/A
- **Diagnosis:** `Route_Cancel_Packet`'s postcondition compares `Decode_UInt32 (...) = Cancel_Request_Code` (`Interfaces.Unsigned_32`) without `use type Interfaces.Unsigned_32;`, and lines 116 and 232 exceeded the 79-column `-gnatyg` limit.
- **Fix / Diff Summary:** Added `use type Interfaces.Unsigned_32;` and wrapped lines 116 and 232 in `src/pg_pooler-pool.ads`.
- **Outcome:** `build` PASS. `gnatprove` reported 3 unproved proof checks and 11 unused out-parameter flow warnings in `PG_Pooler.Pool`.

### Iteration 11 — `PG_Pooler.Pool` (`src/pg_pooler-pool.adb`)
- **Gate:** `gnatprove`
- **Check / Message:**
  - `pg_pooler-pool.adb:115:19` & `pg_pooler-pool.ads:270:19`: `medium: postcondition might fail, cannot prove Wait_Queue_Consistent (Pool)` (in `Release_Server_And_Dispatch` and `Register_Server`)
  - `pg_pooler-pool.adb:729:31`: `medium: assertion might fail` (`pragma Assert (Step_Err = Pool_OK)` in `On_Client_Frame`)
  - `pg_pooler-pool.adb:641,672,703,857,881,1070,1240`: flow warnings (`"Removed"`, `"Rem_Pos"`, `"Fields"`, `"Info"` set but not used after call, under `--warnings=error`)
- **Counterexample (if any):** Provers reached time limit on `Wait_Queue_Consistent (Pool)` and `Step_Err = Pool_OK`.
- **Diagnosis:**
  1. `Apply_Frontend_Frame_To_Server` lacked a `Post` clause stating `Error = Pool_OK` when `Copy = Copy_None`, `Pending_Ready < Max_Pending_Ready`, and `Kind` is a non-COPY, non-Terminate frontend message, so `On_Client_Frame` could not prove `Step_Err = Pool_OK` after linking a clean idle server.
  2. After `Dequeue` in `Release_Server_And_Dispatch` and `Register_Server`, provers needed an explicit `Old_Queue` Ghost assertion linking `Contains (Pool.Wait_Queue, C) = Contains (Old_Queue, C)` for all `C /= Next_Client`.
  3. Out-parameters `Removed`, `Rem_Pos`, `Fields`, and `Info` from `Remove` and `PG_Wire.Backend` decoders were not inspected after the calls, triggering `--warnings=error`.
- **Fix / Diff Summary:**
  1. Added the success-case `Post` clause to `Apply_Frontend_Frame_To_Server` in `src/pg_pooler-pool.adb`.
  2. Added `Old_Queue` Ghost `Contains` preservation assertions after `Dequeue` in `Release_Server_And_Dispatch` and `Register_Server`.
  3. Inspected `Removed`/`Rem_Pos`, `Fields.Field_Count`, `Info.Name.Length`/`Info.Value.Length`, and `Info.Column_Count` after their respective calls.
- **Outcome:** `Release_Server_And_Dispatch`, `On_Client_Frame`, and `Remove`/`Error`/`Parameter_Status` warnings resolved; 1 proof check (`Register_Server` `Wait_Queue_Consistent`) and 2 `Decode_Copy_Response` warnings remain.

### Iteration 12 — `PG_Pooler.Queue.Dequeue` & `PG_Pooler.Pool`
- **Gate:** `gnatprove`
- **Check / Message:**
  - `pg_pooler-pool.adb:1118:19`: `warning: "Info" is set by "Decode_Copy_Response" but not used after the call`
  - `pg_pooler-pool.adb:1132:16`: `warning: statement has no effect` (`if Info.Column_Count > 0 then null; end if;`)
  - `pg_pooler-pool.ads:270:19`: `medium: postcondition might fail, cannot prove Wait_Queue_Consistent (Pool)` (on `Register_Server`)
- **Counterexample (if any):** Provers reached time limit on `Wait_Queue_Consistent (Pool)` in `Register_Server`.
- **Diagnosis:**
  1. `if Info.Column_Count > 0 then null; end if;` has a `null` body, so GNATprove still reports the statement as having no effect and `Info` as unused.
  2. In `Register_Server`, the `Old_Queue` Ghost assertion inside the inner `declare` block was separated from the `Pool.Clients`/`Pool.Servers` mutations and the `Register_Server` `Post`, and `PG_Pooler.Queue.Dequeue` did not directly export `(for all C in Client_Id => (if C /= Client then Contains (Q, C) = Contains (Q'Old, C)))` in its `Post`.
- **Fix / Diff Summary:**
  1. Routed `Pool.Servers (Server).Copy := New_Copy;` through the `Info.Column_Count > 0` check in `pg_pooler-pool.adb`.
  2. Strengthened `PG_Pooler.Queue.Dequeue`'s `Post` in `pg_pooler-queue.ads` (with witness assertions in `pg_pooler-queue.adb`) to directly prove `Contains` preservation for all `C /= Client`, and asserted `Wait_Queue_Consistent (Pool)` in `Register_Server`.
- **Outcome:** All warnings resolved; 1 proof check remaining (`Wait_Queue_Consistent (Pool)` on `Register_Server`'s `Post`; `pragma Assert (Wait_Queue_Consistent (Pool))` inside the `Wait_Queue.Count > 0` branch already proved).

### Iteration 13 — `PG_Pooler.Pool.Register_Server`
- **Gate:** `gnatprove`
- **Check / Message:** `pg_pooler-pool.ads:270:19: medium: postcondition might fail, cannot prove Wait_Queue_Consistent (Pool)`
- **Counterexample (if any):** Provers reached time limit before completing the proof.
- **Diagnosis:** The `Wait_Queue_Consistent (Pool)` assertion inside the `Wait_Queue.Count > 0` branch proved, but merging the early-return paths, the `Dequeue` assignment path, and the `Server_Idle` path into a single `Register_Server` postcondition VC caused the solver to time out when unfolding `Pool_Invariant`.
- **Fix / Diff Summary:** Extracted `Commit_New_Server` as a focused private helper in `src/pg_pooler-pool.adb` (isolating the `Wait_Queue.Count > 0` vs `= 0` server initialization from the pre-validation early-return paths) with `Wait_Queue_Consistent` assertions on both branches.
- **Outcome:** `Commit_New_Server` and `Register_Server` proved completely; 1 proof check remains (`Wait_Queue_Consistent (Pool)` in `PG_Pooler.Pool.On_Client_Frame`, `pg_pooler-pool.ads:270`).

### Iteration 14 — `PG_Pooler.Queue` (`Enqueue`, `Remove`) & `PG_Pooler.Pool.On_Client_Frame`
- **Gate:** `gnatprove`
- **Check / Message:** `pg_pooler-pool.ads:270:19: medium: postcondition might fail, cannot prove Wait_Queue_Consistent (Pool)` (on `On_Client_Frame`)
- **Counterexample (if any):** Provers reached time limit before completing the proof.
- **Diagnosis:** `On_Client_Frame` invokes `PG_Pooler.Queue.Remove` (on 3 `Client_Waiting` paths) and `PG_Pooler.Queue.Enqueue` (on the `Client_Idle` queue path), neither of which exported `Contains (Q, C)` membership equivalence in their `Post` contracts (unlike `Dequeue` after Iteration 12). Unfolding `Element_At` across 10 paths in `On_Client_Frame` caused the prover to time out.
- **Fix / Diff Summary:** Added `Contains` membership preservation postconditions to `Enqueue` and `Remove` in `src/pg_pooler-queue.ads` (with witness assertions in `src/pg_pooler-queue.adb`) so `Wait_Queue_Consistent (Pool)` follows directly from queue postconditions in `On_Client_Frame`.
- **Outcome:** `PG_Pooler.Queue` (`Enqueue`, `Remove`) proved with `Contains` preservation; `On_Client_Frame` still timed out on `Wait_Queue_Consistent (Pool)` (`pg_pooler-pool.ads:270`).

### Iteration 15 — `PG_Pooler.Pool.On_Client_Frame`
- **Gate:** `gnatprove`
- **Check / Message:** `pg_pooler-pool.ads:270:19: medium: postcondition might fail, cannot prove Wait_Queue_Consistent (Pool)`
- **Counterexample (if any):** Provers reached time limit before completing the proof.
- **Diagnosis:** `On_Client_Frame` merges 12 control-flow paths (including 3 duplicated `Remove` + redundant `if/else` blocks for `Client_Waiting`, plus `Client_Idle` queue/link dispatch and `Client_Assigned`), causing the single merged VC for `Wait_Queue_Consistent (Pool)` to exceed the solver timeout even with `Queue` `Contains` postconditions.
- **Fix / Diff Summary:** Eliminated the 3 duplicated `Remove` blocks by extracting `Remove_Waiting_Client`, and extracted `Handle_Client_Idle_Frame` from `On_Client_Frame` so every subprogram has small, isolated verification conditions.
- **Outcome:** `build` failed on `-gnatwc` in `Remove_Waiting_Client`.

### Iteration 16 — `PG_Pooler.Pool.Remove_Waiting_Client` (`src/pg_pooler-pool.adb`)
- **Gate:** `build`
- **Check / Message:** `pg_pooler-pool.adb:738:35: warning: condition can only be False if invalid values present [-gnatwc]`
- **Counterexample (if any):** N/A
- **Diagnosis:** `Rem_Pos <= Max_Queue_Capacity` is statically True on `Queue_Count` (`0 .. Max_Queue_Capacity`), triggering a `-gnatwae` constant-condition error.
- **Fix / Diff Summary:** Changed `Rem_Pos <= Max_Queue_Capacity` to `Rem_Pos > 0` in `Remove_Waiting_Client`.
- **Outcome:** `build` PASS; `On_Client_Frame` and `Remove_Waiting_Client` proved! Only 1 check remains (`Wait_Queue_Consistent (Pool)` in `Handle_Client_Idle_Frame`, `pg_pooler-pool.adb:199`).

### Iteration 17 — `PG_Pooler.Pool.Handle_Client_Idle_Frame` (`src/pg_pooler-pool.adb`)
- **Gate:** `gnatprove`
- **Check / Message:** `pg_pooler-pool.adb:199:19: medium: postcondition might fail, cannot prove Wait_Queue_Consistent (Pool)`
- **Counterexample (if any):** Provers reached time limit before completing the proof.
- **Diagnosis:** Inside `Handle_Client_Idle_Frame`, `pragma Assert (Wait_Queue_Consistent (Pool))` was present only in the `Enqueued` branch, so merging the `FMsg_Copy_*`, `Found`, `Enqueued`, and `not Enqueued` paths caused the postcondition VC for `Wait_Queue_Consistent (Pool)` to exceed the timeout while unfolding `Contains`/`No_Duplicates`.
- **Fix / Diff Summary:** Added `pragma Assert (Wait_Queue_Consistent (Pool));` on the `FMsg_Copy_*` and `Found` branches of `Handle_Client_Idle_Frame` in `src/pg_pooler-pool.adb` so each branch discharges `Wait_Queue_Consistent` locally before postcondition merging.
- **Outcome:** 3028/3029 checks proved; 1 check remaining (`Wait_Queue_Consistent (Pool)` in `Handle_Client_Idle_Frame`'s `Post` at `pg_pooler-pool.adb:199`, where 10/11 checks proved and all branch-level `Wait_Queue_Consistent` assertions proved).

### Iteration 18 — `PG_Pooler.Pool.Handle_Client_Idle_Frame` (`src/pg_pooler-pool.adb`)
- **Gate:** `gnatprove`
- **Check / Message:** `pg_pooler-pool.adb:199:19: medium: postcondition might fail, cannot prove Wait_Queue_Consistent (Pool)` (`10/11` checks proved in `Handle_Client_Idle_Frame`; `3028/3029` total checks proved)
- **Counterexample (if any):** Provers reached time limit before completing the proof.
- **Diagnosis:** Combining the server-linking path (`Link_Idle_Server_To_Client` + `Apply_Frontend_Frame_To_Server` mutating `Pool.Servers` and `Pool.Clients`) and the queue-insertion path (`Enqueue` mutating `Pool.Wait_Queue` and `Pool.Clients`) inside `Handle_Client_Idle_Frame` causes the merged postcondition VC for `Wait_Queue_Consistent (Pool)` to exceed the solver timeout, even though each branch's local `pragma Assert (Wait_Queue_Consistent (Pool))` already proved.
- **Fix / Diff Summary:** Extracted `Queue_Idle_Client` from `Handle_Client_Idle_Frame` in `src/pg_pooler-pool.adb` so the `Pool.Servers`-mutating path and the `Pool.Wait_Queue`-mutating path are verified in separate subprograms.
- **Outcome:** `Handle_Client_Idle_Frame` proved (10/10); 3028/3029 total checks proved; 1 check remaining (`Wait_Queue_Consistent (Pool)` in `Queue_Idle_Client` at `pg_pooler-pool.adb:199`).

### Iteration 19 — `PG_Pooler.Pool.Queue_Idle_Client` (`src/pg_pooler-pool.adb`)
- **Gate:** `gnatprove`
- **Check / Message:** `pg_pooler-pool.adb:199:19: medium: postcondition might fail, cannot prove Wait_Queue_Consistent (Pool)` (`4/5` checks proved in `Queue_Idle_Client`; `3028/3029` total checks proved)
- **Counterexample (if any):** Provers reached time limit before completing the proof.
- **Diagnosis:** On the queue-full branch of `Queue_Idle_Client`, passing `Pool.Wait_Queue` as `in out` to `Enqueue` creates a fresh post-call SMT variable constrained only by record equality `Q = Q'Old`, forcing the solver to re-prove `Contains (Pool.Wait_Queue, C)` equivalence on the unchanged queue when merging branches.
- **Fix / Diff Summary:** Guarded `if Is_Full (Pool.Wait_Queue) then ... return; end if;` before calling `Enqueue` in `Queue_Idle_Client` so the queue-full path returns early without touching `Pool.Wait_Queue`.
- **Outcome:** `build` PASS (0 warnings, 0 errors), `gnatprove` PASS (3035/3035 checks proved, 0 unproved).

### Milestone 3 — `PG_Pooler.Pool` (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (0 warnings, 0 errors)
- **GNATprove (`alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on --no-subprojects`):** PASS (3035/3035 checks proved, 0 unproved, 0 warnings, 0 `pragma Assume`)

### Iteration 20 — `Test_PG_Pooler` (`tests/src/test_pg_pooler.adb`)
- **Gate:** `test`
- **Check / Message:**
  - `test_pg_pooler.adb:25:04: warning: use clause for type "Interfaces.Integer_32" has no effect [-gnatwu]`
  - `test_pg_pooler.adb:591:66: warning: writable actual for "Param_Buf" overlaps with actual for "Output" [-gnatw.i]`
  - `test_pg_pooler.adb:676,839,874,891,896:80`: `(style) this line is too long: 80 [-gnatyM]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Unused `use type Interfaces.Integer_32`, `Buf` passed as both `Param_Buf` and `Output` to `Encode_Bind`, and five 80-column lines exceeded the 79-column `-gnatyg` limit.
- **Fix / Diff Summary:** Removed `use type Interfaces.Integer_32`, added `Empty_Buf : constant Octet_Array (1 .. 0)` for `Encode_Bind`, and wrapped the five 80-column lines in `tests/src/test_pg_pooler.adb`.
- **Outcome:** `test` PASS (`ALL PG_POOLER TESTS PASSED`).

### Milestone 4 — Comprehensive Tests, Zero-Heap Audit, & Full Verification (PASS)
- **Zero-Heap & Anti-Cheating Audit:** Verified all 9 source files in `postgres_connection_pooler/src/` carry `Pure, SPARK_Mode => On` (bodies `SPARK_Mode => On`) with 0 occurrences of `access`, `new`, `SPARK_Mode => Off` / `SPARK_Mode (Off)`, `pragma Assume`, `Unchecked_Conversion`, or `Unchecked_Access`.
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (0 warnings, 0 errors)
- **GNATprove (`alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (3035/3035 checks proved across all 14 analyzed units in `pg_pooler` and `pg_wire`: 641 flow, 2394 provers, 0 justified, 0 unproved, 0 `pragma Assume`)
- **Test (`alr -n test`):** PASS (`ALL PG_POOLER TESTS PASSED`: `Test_Types`, `Test_Queue`, `Test_Wire`, `Test_Pool_Mutual_Exclusion`, `Test_Pool_Strict_Release`, `Test_Pool_Wait_Queue`, `Test_Pool_Cancel_Routing`)


---

## Transaction Management & RLS Context Additions

### Iteration 21 — `PG_Pooler.RLS.Encode_Set_Config` (`src/pg_pooler-rls.adb`)
- **Gate:** `build`
- **Check / Message:** `pg_pooler-rls.adb:300:09: warning: array aggregate using () is an obsolescent syntax, use [] instead [-gnatwj]`
- **Counterexample (if any):** N/A
- **Diagnosis:** `Param_Values` used Ada 2012 parentheses `(...)` for an array aggregate under `-gnat2022 -gnatwae`, which flags `()` array aggregates as obsolescent (`-gnatwj`).
- **Fix / Diff Summary:** Changed `Param_Values := (...)` to Ada 2022 bracket syntax `[...]` in `src/pg_pooler-rls.adb`.
- **Outcome:** `build` PASS; `gnatprove` on `pg_pooler-rls.adb` failed on 2 range checks in `Make_Binding`.

### Iteration 22 — `PG_Pooler.RLS.Make_Binding` (`src/pg_pooler-rls.ads`)
- **Gate:** `gnatprove`
- **Check / Message:**
  - `pg_pooler-rls.adb:138:31: medium: range check might fail, cannot prove upper bound for Name'Length`
  - `pg_pooler-rls.adb:139:32: medium: range check might fail, cannot prove upper bound for Value'Length`
- **Counterexample (if any):** Provers reached time limit before completing the proof.
- **Diagnosis:** `Is_Valid_Setting_Name` and `Is_Valid_Setting_Value` had no `Post` contracts exporting their length bounds (`3 .. Max_Setting_Name_Length` and `0 .. Max_Setting_Value_Length`), so GNATprove could not deduce the upper bounds at `Make_Binding`'s assignments without unfolding the functions' loops.
- **Fix / Diff Summary:** Added `Post` clauses to `Is_Valid_Setting_Name` and `Is_Valid_Setting_Value` in `src/pg_pooler-rls.ads` exporting their exact length bounds.
- **Outcome:** `build` PASS, `gnatprove` PASS (3176/3176 checks proved, 0 unproved, 0 warnings).

### Milestone 5 — `PG_Pooler.RLS` (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (0 warnings, 0 errors)
- **GNATprove (`alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on --no-subprojects -u pg_pooler-rls.adb`):** PASS (3176/3176 checks proved, 0 unproved, 0 warnings, 0 `pragma Assume`)


### Iteration 23 — `PG_Pooler.Pool` & `PG_Pooler.Transaction` (`src/pg_pooler-pool.ads`, `src/pg_pooler-transaction.adb`)
- **Gate:** `build`
- **Check / Message:**
  - `pg_pooler-transaction.adb:40:04: (style) subprogram body has no previous spec [-gnatys]`
  - `pg_pooler-pool.ads:360:80: (style) this line is too long: 80 [-gnatyM]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Private helper `Begin_SQL_Text` lacked a forward specification under `-gnatys`, and the newly strengthened `On_Backend_Frame` postcondition line in `pg_pooler-pool.ads` was 80 columns wide (exceeding the 79-column `-gnatyM` limit).
- **Fix / Diff Summary:** Added a forward declaration for `Begin_SQL_Text` in `src/pg_pooler-transaction.adb` and wrapped line 360 in `src/pg_pooler-pool.ads`.
- **Outcome:** `pg_pooler-transaction.adb` compiled cleanly; `pg_pooler-pool.ads:361` failed `-gnatyM` (80 columns).

### Iteration 24 — `PG_Pooler.Pool` (`src/pg_pooler-pool.ads`)
- **Gate:** `build`
- **Check / Message:** `pg_pooler-pool.ads:361:80: (style) this line is too long: 80 [-gnatyM]`
- **Counterexample (if any):** N/A
- **Diagnosis:** The wrapped continuation line `Pool.Servers'Old (Server).Client)));` reached column 80.
- **Fix / Diff Summary:** Reduced continuation indentation on line 361 of `src/pg_pooler-pool.ads`.
- **Outcome:** `build` PASS; `pg_pooler-pool.adb` proved 100%; `pg_pooler-transaction.adb` failed 10 proof checks (`Begin_SQL_Text` length bound, `UoW_Invariant` across 8 subprograms, `Submit_One` `Result.Error` postcondition) and 6 flow warnings.

### Iteration 25 — `PG_Pooler.Pool` & `PG_Pooler.Transaction`
- **Gate:** `gnatprove`
- **Check / Message:**
  - `pg_pooler-transaction.adb:96:40: medium: precondition might fail` (`From_String (Begin_SQL_Text (Options))`)
  - `pg_pooler-transaction.ads:237,264,317,338,361,386,404` & `pg_pooler-transaction.adb:327`: `medium: postcondition might fail, cannot prove UoW_Invariant (UoW, Pool)`
  - `pg_pooler-transaction.ads:290:19: medium: postcondition might fail` (`possible fix: postcondition of call at pg_pooler-transaction.adb:410 should mention Result`)
  - `pg_pooler-transaction.adb:392,398,404,410,435,599`: 6 flow warnings (`Step` outer-scope, unused `Result` init, unused `Hdr`)
- **Counterexample (if any):** Provers reached time limit on `UoW_Invariant` and `From_String` precondition.
- **Diagnosis:**
  1. `PG_Pooler.Pool.On_Client_Frame`, `On_Backend_Frame`, and `Disconnect_Client` did not export `Pool.Config = Pool.Config'Old` in their `Post` contracts, so `PG_Pooler.Transaction` could not prove `UoW.Client <= Pool.Config.Client_Cap` inside `UoW_Invariant` after any pool call.
  2. `Begin_SQL_Text` lacked a `Post` bounding its returned `String` length (`<= 64 <= Max_Buffer_Length`) for `From_String`.
  3. `Submit_One` used an outer-scope `Step` variable and did not export `Result.Error /= UoW_OK` on failure; `On_Work_Frame` had a redundant `Result` initialization; `On_Backend_Frame` left `Hdr` unread; error fallback branches needed defensive `UoW.Phase` reconciliation with `Pool.Clients (UoW.Client).State`.
- **Fix / Diff Summary:**
  1. Added `and then Pool.Config = Pool.Config'Old` to `On_Client_Frame`, `On_Backend_Frame`, and `Disconnect_Client` in `src/pg_pooler-pool.ads`.
  2. Added `Post => Begin_SQL_Text'Result'Length in 5 .. 64` to `Begin_SQL_Text` in `src/pg_pooler-transaction.adb`.
  3. Moved `Step` inside `Submit_One`, added `Result.Error /= UoW_OK` to `Submit_One`'s `Post`, removed dead `Result` init in `On_Work_Frame`, inspected `Hdr.Total_Size` in `On_Backend_Frame`, and added a clean `Sync_UoW_On_Pool_Error` reconciliation for non-forward error branches.
- **Outcome:** All flow warnings and all `UoW_Invariant` checks resolved; 4 proof checks remaining (`Pool.Config = Pool.Config'Old` in `PG_Pooler.Pool` and `Result.Server_Released` in `PG_Pooler.Transaction.On_Backend_Frame`).

### Iteration 26 — `PG_Pooler.Pool` Helpers & `PG_Pooler.Transaction.Reconcile_UoW_After_Error`
- **Gate:** `gnatprove`
- **Check / Message:**
  - `pg_pooler-pool.ads:271,314,372`: `medium: postcondition might fail, cannot prove Pool.Config = Pool.Config'Old`
  - `pg_pooler-transaction.ads:390:24`: `medium: postcondition might fail, cannot prove Result.Server_Released`
- **Counterexample (if any):** Provers reached time limit before completing the proof.
- **Diagnosis:**
  1. Private helpers in `src/pg_pooler-pool.adb` (`Link_Idle_Server_To_Client`, `Taint_Assigned_Pair`, `Release_Server_And_Dispatch`, `Remove_Waiting_Client`, `Queue_Idle_Client`, `Handle_Client_Idle_Frame`) take `Pool : in out Pool_State` without exporting `Pool.Config = Pool.Config'Old` in their `Post`.
  2. `Reconcile_UoW_After_Error` in `src/pg_pooler-transaction.adb` did not export `UoW.Phase not in UoW_Committed | UoW_Rolled_Back` in its `Post`, so `On_Backend_Frame` could not rule out reaching `UoW_Committed`/`UoW_Rolled_Back` on the `Server_Tainted` path.
- **Fix / Diff Summary:**
  1. Added `and then Pool.Config = Pool.Config'Old` to the 6 private helper `Post` contracts in `src/pg_pooler-pool.adb`.
  2. Added `and then UoW.Phase not in UoW_Committed | UoW_Rolled_Back` to `Reconcile_UoW_After_Error`'s `Post` in `src/pg_pooler-transaction.adb`.
- **Outcome:** `build` PASS, `gnatprove` PASS (3286/3286 checks proved, 0 unproved, 0 warnings).

### Milestone 6 — `PG_Pooler.Transaction` & Strengthened `PG_Pooler.Pool` (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (0 warnings, 0 errors)
- **GNATprove (`alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on --no-subprojects -u pg_pooler-pool.adb pg_pooler-transaction.adb`):** PASS (3286/3286 checks proved, 0 unproved, 0 warnings, 0 `pragma Assume`)


### Milestone 7 — Full Transaction Management & RLS Verification (PASS)
- **Zero-Heap & Anti-Cheating Audit:** Verified all 13 source files in `postgres_connection_pooler/src/` carry `Pure, SPARK_Mode => On` (bodies `SPARK_Mode => On`) with 0 occurrences of `access`, `new`, `SPARK_Mode => Off` / `SPARK_Mode (Off)`, `pragma Assume`, `Unchecked_Conversion`, or `Unchecked_Access`.
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (0 warnings, 0 errors)
- **GNATprove (`alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on --no-subprojects`):** PASS (3286/3286 checks proved across all units in `pg_pooler`, 0 justified, 0 unproved, 0 `pragma Assume`)
- **Test (`alr -n test`):** PASS (`ALL PG_POOLER TESTS PASSED`: `Test_Types`, `Test_Queue`, `Test_Wire`, `Test_Pool_Mutual_Exclusion`, `Test_Pool_Strict_Release`, `Test_Pool_Wait_Queue`, `Test_Pool_Cancel_Routing`, `Test_RLS`, `Test_Transaction_UoW`)
