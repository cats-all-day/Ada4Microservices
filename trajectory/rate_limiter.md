# Trajectory Log — `rate_limiter` (Pure SPARK Gold Sans-I/O Rate Limiter)

Append-only engineering and formal verification log following `AGENTS.md`.
Every non-trivial compiler, prover, or test failure -> diagnosis -> fix cycle
is recorded here before modifying code.

---

## Environment Setup
- **Container:** `localhost/spark-ada-env:latest` (Ubuntu 24.04 LTS, Alire 2.1.0,
  FSF GNAT 16.1.0, GPRbuild 26.0.1, GNATprove 16.2.0 with Alt-Ergo, CVC5, Z3).
- **Gates:**
  - `alr -n build -- -gnatwae -gnatyg -gnat2022`
  - `alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on`
  - `alr -n exec -- gnatprove -P tests/rate_limiter_tests.gpr --level=2 --mode=all --warnings=error --checks-as-errors=on -u spark_rate_limiter_verify.adb`
  - `alr -n test`

---

## Hill-Climbing Iterations

### Iteration 1 — `rate_limiter/alire.toml`
- **Gate:** `build`
- **Check / Message:** `description: Description string is too long (must be no more than 72)`
- **Counterexample (if any):** N/A
- **Diagnosis:** Alire manifest `description` was 79 characters, exceeding the 72-character limit.
- **Fix / Diff Summary:** Shortened `description` to `"Pure SPARK Gold Sans-I/O bounded rate limiter crate"` (51 chars).
- **Outcome:** Pending re-run of `build`.

### Iteration 2 — `Rate_Limiter.Types` / `Rate_Limiter.Memory_Table`
- **Gate:** `build`
- **Check / Message:**
  - `rate_limiter-types.ads:192,197: error: this expression must be parenthesized`
  - `rate_limiter-types.adb:121: warning: "Integer_64" is already use-visible [-gnatwr/-gnatwu]`
  - `rate_limiter-types.adb:124, rate_limiter-memory_table.adb:336: (style) line too long: 80 [-gnatyM]`
  - `rate_limiter-memory_table.ads:44,46: error: prefix of attribute "Old" that is potentially unevaluated ...`
  - `rate_limiter-memory_table.ads:141: error: aspect specification must appear on initial declaration`
- **Counterexample (if any):** N/A
- **Diagnosis:**
  1. `Reset_At = Window_Start + ...` and `Reset_At - Now_Seconds in ...` inside `and then` needed extra parentheses / cleaner wording or checking operator precedence with `in`. Actually in `rate_limiter-types.ads` line 192: `Reset_At = Window_Start + ...` Wait: `Window_Start + Interfaces.Integer_64 (Window_Seconds)` vs `=>`? Let's check exact lines 192/197: probably `Interfaces.Integer_64 (Window_Seconds)` in `1 .. Interfaces.Integer_64 (Window_Seconds)` or `and then Window_Start <= ...`. Line 192 is inside `Compute_Window_Bounds` postcondition: `Reset_At =` followed by `Window_Start + ...`, and line 197 is `Reset_At - Now_Seconds in 1 .. Interfaces.Integer_64 (Window_Seconds)` — wait, let's check line numbers directly before editing!
  2. Redundant `use type Interfaces.Integer_64;` in `rate_limiter-types.adb`.
  3. Two lines at exactly 80 chars.
  4. `Active_Count (Table)'Old` inside `and then` violates RM 6.1.1(27) unless `Active_Count (Table)` is unconditionally evaluated or written without short-circuit (using `and` or `pragma Unevaluated_Use_Of_Old (Allow)` — using `and` for the boolean conjunction or declaring `Table_Count_Old`? Actually `Purged = Active_Count (Table)'Old - Active_Count (Table)` is a potentially unevaluated right operand of `and then`! Replacing `and then` with `and` OR simply using `pragma Unevaluated_Use_Of_Old`? Wait: `Table_Invariant (Table) and Active_Count (Table) <= ...` or checking `Active_Count` directly is safe because `Active_Count` has no precondition!). Even cleaner: `Table.Count'Old` isn't public, so `Active_Count (Table)` with `and` (Wait: `Table_Invariant` is `Ghost`, can't mix ghost in non-ghost `and`? Yes, `and` evaluates both sides, fine inside `Post` where assertions evaluate ghost too). Actually simplest: `Active_Count (Table) <= Active_Count (Table)'Old` is fine if not after `and then`! Wait: let's just check exact lines in `types.ads` and `memory_table.ads`.
  5. `Table_Invariant` had `with Ghost;` on both initial declaration and completion. Remove `with Ghost` from completion.
- **Fix / Diff Summary:** Parenthesized range/relational expressions in `rate_limiter-types.ads`, removed duplicate `use type` in `rate_limiter-types.adb`, wrapped two 80-col lines, removed duplicate `with Ghost` on `Table_Invariant` completion, and restructured `Purge_Expired` postcondition without unevaluated `'Old`.
- **Outcome:** Pending re-run of `build`.

### Iteration 3 — `Rate_Limiter.Memory_Table.Purge_Expired`
- **Gate:** `build`
- **Check / Message:** `rate_limiter-memory_table.ads:47:19: error: mixed logical operators in expression`
- **Counterexample (if any):** N/A
- **Diagnosis:** Mixed `and` and `and then` at the same precedence level in `Purge_Expired`'s postcondition.
- **Fix / Diff Summary:** Parenthesized the `and` pair before `and then Table_Invariant (Table)` (and simplified to the exact relation `Long_Long_Integer (Active_Count (Table)'Old) = Long_Long_Integer (Active_Count (Table)) + Long_Long_Integer (Purged)` which also implies `Active_Count (Table) <= Active_Count (Table)'Old`).
- **Outcome:** Pending re-run of `build`.

### Iteration 4 — `Rate_Limiter.Memory_Table` / `Rate_Limiter.Limiter` / `Spark_Rate_Limiter_Verify`
- **Gate:** `gnatprove` (`tests/rate_limiter_tests.gpr -u spark_rate_limiter_verify.adb`)
- **Check / Message:**
  - `spark_rate_limiter_verify.adb:25: medium: precondition might fail, cannot prove Slot_Valid (Table.Slots (I), Table.Seq)`
  - `rate_limiter-limiter.adb:17: medium: precondition might fail, cannot prove Slot_Valid ...` (in both `Small_Limiter` and `Large_Limiter`)
  - `rate_limiter-memory_table.ads:28,29 & .adb:166,168: low: "Table.Slots" might not be set in "Initialize"`
  - `rate_limiter-memory_table.adb:101,260: medium: cannot prove not Keys_Equal (Table.Slots (I).Key, Key)`
  - `rate_limiter-memory_table.adb:203: medium: assertion might fail (Count_Occupied_Up_To after Rebase_Sequences)`
  - `rate_limiter-memory_table.adb:333,334,344: warning: unused out params in Inspect`
- **Counterexample (if any):** Provers reached time limit on hash-short-circuit `Keys_Equal` negation, `Rebase_Sequences` count preservation, and generic `Limiter` invariant propagation.
- **Diagnosis:**
  1. `Rate_Limiter.Limiter` did not take a generic `State_Valid` ghost/predicate function, so `Execute_Check`'s invariant could not be stated in `Evaluate`, `Evaluate_String_Key`, or `Evaluate_Composite_Key`.
  2. `Initialize` assigned `Table.Slots (I)` in a loop, triggering a flow warning that `Table.Slots` might not be fully initialized.
  3. `Scan_Table` skipped `Keys_Equal` when `Key_Hash /= Hash_Key (Key)` without stating `Keys_Equal (A, B) => Hash_Key (A) = Hash_Key (B)`.
  4. `Rebase_Sequences` lacked a recursive ghost lemma proving `Count_Occupied_Up_To` is preserved when every slot's `Occupied` flag is unchanged.
  5. `Inspect` reused `Scan_Table` and ignored its eviction outputs (`Has_Free`, `Free_Idx`, `Has_Expired`, `Expired_Idx`, `LRU_Idx`) and `Win_Start`.
- **Fix / Diff Summary:**
  1. Add `with function State_Valid (State : Backend_State) return Boolean;` (and `Pre => State_Valid (State), Post => State_Valid (State) and then Decision_Consistent (Decision)`) to `Rate_Limiter.Limiter` and pass `Table_Invariant` in `Spark_Rate_Limiter_Verify` (and `Always_Valid` in `Test_Rate_Limiter`'s mock).
  2. Assign `Table.Slots := [others => Empty_Slot];` in `Memory_Table.Initialize` (and `Reset`).
  3. Add ghost helper `Lemma_Hash_Congruent` in `Rate_Limiter.Types` (or `Memory_Table` body) and `Lemma_Count_All_Unchanged` in `Memory_Table` body.
  4. Add focused `Find_Match` helper for `Inspect` and use/check `Win_Start` (`pragma Assert (Win_Start >= 0)`) or add `Window_Start` check cleanly.
- **Outcome:** Pending re-run of `build`, `gnatprove`, and `test`.

### Iteration 5 — `Rate_Limiter.Memory_Table.Scan_Table`
- **Gate:** `gnatprove` (`tests/rate_limiter_tests.gpr -u spark_rate_limiter_verify.adb`)
- **Check / Message:**
  - `rate_limiter-memory_table.adb:134:47: medium: postcondition might fail, cannot prove Table.Slots (I).Occupied` (both `Small_Table` and `Large_Table` instantiations)
- **Counterexample (if any):** Provers reached time limit before completing the proof (true postcondition bug on early-return path).
- **Diagnosis:** `Scan_Table` returns early when `Matched = True` before scanning slots `Match_Idx + 1 .. Max_Entries`, so `not Has_Free` only implies all slots are occupied when `not Matched`. The postcondition omitted `not Matched and then`.
- **Fix / Diff Summary:** Strengthen the guard in `Scan_Table`'s postcondition from `(if not Has_Free then ...)` to `(if not Matched and then not Has_Free then ...)`. Also note `rate_limiter` library itself passed **106/106 checks proved**.
- **Outcome:** Pending re-run of `build`, `gnatprove`, and `test`.

### Iteration 6 — `Rate_Limiter.Memory_Table.Check_And_Record`
- **Gate:** `gnatprove` (`tests/rate_limiter_tests.gpr -u spark_rate_limiter_verify.adb`)
- **Check / Message:**
  - `rate_limiter-memory_table.ads:68:19: medium: postcondition might fail, cannot prove No_Duplicate_Keys (Table.Slots)` (in `Large_Table`, `Max_Entries => 256`; `Small_Table` proved 100%).
- **Counterexample (if any):** Provers reached time limit before completing the proof.
- **Diagnosis:** Inside `Check_And_Record`, the `No_Duplicate_Keys` doubly-quantified invariant was discharged directly across both the `Matched` and `not Matched` branches without splitting out a simple ghost assertion connecting `Keys_Equal` symmetry (`Keys_Equal (A, B) = Keys_Equal (B, A)`) and key preservation. Also cleared a stale `tests/obj/gnatprove` spin in `phase1`.
- **Fix / Diff Summary:** Add a tiny ghost assertion helper `Lemma_Keys_Equal_Sym` / `Assert_No_Duplicate_After_Update` for the `Matched` and `not Matched` branches in `Check_And_Record`.
- **Outcome:** Pending re-run of `build`, `gnatprove`, and `test`.

### Iteration 7 — `Rate_Limiter.Memory_Table.Check_And_Record` (`Slot_Valid`)
- **Gate:** `gnatprove` (`tests/rate_limiter_tests.gpr -u spark_rate_limiter_verify.adb`)
- **Check / Message:**
  - `rate_limiter-memory_table.ads:68:19: medium: postcondition might fail, cannot prove Slot_Valid (Table.Slots (I), Table.Seq)` (in `Small_Table`; `Large_Table` and `No_Duplicate_Keys` both proved 100%).
- **Counterexample (if any):** Provers reached time limit before completing the proof.
- **Diagnosis:** Inside `Check_And_Record`, both branches advance `Table.Seq` to `Next_Seq = Old_Seq + 1` and update one slot, and the combined postcondition VC for `Slot_Valid` across the unrolled `Small_Table` timed out before connecting `Last_Access_Seq <= Old_Seq < Next_Seq` for unchanged slots and `Slot_Valid` for the updated slot.
- **Fix / Diff Summary:** Add explicit per-branch `pragma Assert (Slot_Valid (...))` and `Old_Seq` monotonic helper assertion in `Check_And_Record` right after updating `Match_Idx` and `Victim`.
- **Outcome:** Pending re-run of `build`, `gnatprove`, and `test`.

### Iteration 8 — `Test_Rate_Limiter` (`tests/src/test_rate_limiter.adb`)
- **Gate:** `test` (`alr -n test`)
- **Check / Message:**
  - `test_rate_limiter.adb:55:80: (style) this line is too long: 80 [-gnatyM]`
  - `test_rate_limiter.adb:229:80: (style) this line is too long: 81 [-gnatyM]`
  - `test_rate_limiter.adb:297:19: warning: condition can only be False if invalid values present [-gnatwc]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Two lines in `test_rate_limiter.adb` exceeded 79 columns, and `Mock_Valid` tested `State.Calls >= 0` on `Natural`. Also note `spark_rate_limiter_verify.adb` proved **446/446 checks** (0 unproved, 0 warnings).
- **Fix / Diff Summary:** Wrapped lines 55 and 229 and changed `Mock_Valid` to `State.Calls < Natural'Last`.
- **Outcome:** Pending re-run of library `gnatprove` and `alr -n test`.

### Milestone 1 — `rate_limiter` Pure Sans-I/O SPARK Gold Crate (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (1.20s, 0 errors, 0 warnings)
- **GNATprove Library (`--level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (**106/106 checks proved**, 0 unproved, 0 warnings)
- **GNATprove Generic Harness (`spark_rate_limiter_verify.adb`):** PASS (**446/446 checks proved**, 0 unproved, 0 warnings; covers `Max_Entries => 4`, `Max_Entries => 256`, and `Rate_Limiter.Limiter`)
- **Test (`alr -n test`):** PASS (`Success: Test ended successfully.`)
- **Anti-cheating audit:** 0 `pragma Assume`, 0 `Unchecked_Conversion`, 0 `Unchecked_Access`, 0 `SPARK_Mode => Off`.
- **Note:** Real postcondition bug caught & fixed in `Scan_Table` (Iteration 5: missing `not Matched and then` before `not Has_Free`).
