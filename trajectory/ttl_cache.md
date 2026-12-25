# Trajectory Log — `ttl_cache`

### Iteration 1 — `TTL_Cache.Types` & `TTL_Cache.Table`
- **Gate:** `build`
- **Check / Message:**
  - `ttl_cache-types.ads:9:04: warning: use clause for type "Interfaces.Integer_64" has no effect [-gnatwu]`
  - `ttl_cache-table.ads:83:33, 86:33, 96:52, 97:47: error: prefix of attribute "Old" that is potentially unevaluated must statically name an entity or be eligible for conditional evaluation (RM 6.1.1 (27))`
- **Counterexample (if any):** N/A (compile-time Ada 2022 RM 6.1.1(27) & `-gnatwae` check)
- **Diagnosis:** `Interfaces.Integer_64` operators are not used in `TTL_Cache.Types` spec, and `Active_Count (Cache)'Old` appeared inside short-circuit `and then` / `if` expressions where the function call prefix is potentially unevaluated.
- **Fix / Diff Summary:** Removed unused `use type Interfaces.Integer_64;` from `ttl_cache-types.ads`; replaced `Active_Count (Cache)'Old` with `Active_Count (Cache'Old)` in `ttl_cache-table.ads` postconditions (where `Cache` is statically named).
- **Outcome:** Pending re-run.

### Iteration 2 — `TTL_Cache.Types.Lemma_Hash_Congruence`
- **Gate:** `gnatprove`
- **Check / Message:** `ttl_cache-types.adb:32:22: medium: assertion might fail: pragma Assert (Hash_Key (A) = Hash_Key (B))`
- **Counterexample (if any):** Provers reached time limit; `Hash_Key` was an opaque iterative function body, so the prover could not link the local loop in `Lemma_Hash_Congruence` to `Hash_Key`.
- **Diagnosis:** Without a recursive specification function or postcondition, `Hash_Key`'s return value is opaque to callers/lemmas.
- **Fix / Diff Summary:** Added ghost recursive expression function `Hash_Prefix (K, Len)` and postcondition `Hash_Key'Result = Hash_Prefix (K, K.Length)` (with loop invariant `H = Hash_Prefix (K, I)` in `Hash_Key`), then proved `Lemma_Hash_Congruence` by induction over `Hash_Prefix (A, I) = Hash_Prefix (B, I)`.
- **Outcome:** Pending re-run.

### Iteration 3 — `Spark_TTL_Cache_Verify.Exercise_Small`
- **Gate:** `gnatprove`
- **Check / Message:** `spark_ttl_cache_verify.adb:31:22: warning: statement has no effect` / `"G_Val" and "G_Stat" set by "Peek" but not used after the call` (all proof checks inside both generic instantiations proved!).
- **Counterexample (if any):** N/A (SPARK flow analysis warning treated as error under `--warnings=error`)
- **Diagnosis:** `Small_Int_Cache.Peek` wrote `G_Val` and `G_Stat`, which were immediately overwritten by `Small_Int_Cache.Get`.
- **Fix / Diff Summary:** Conditionalized the `Get` call on `G_Stat = Lookup_Hit` and `G_Val = Val` so both `Peek` outputs are genuinely consumed in flow analysis.
- **Outcome:** Pending re-run.

### Iteration 4 — `Test_TTL_Cache`
- **Gate:** `test`
- **Check / Message:** `test_ttl_cache.adb:16:04, 26:04: (style) subprogram body has no previous spec [-gnatys]`
- **Counterexample (if any):** N/A (`-gnatyg` style check)
- **Diagnosis:** Local subprograms `Check` and `Key_Of` lacked forward specs.
- **Fix / Diff Summary:** Added forward declarations for `Check` and `Key_Of` in `test_ttl_cache.adb`.
- **Outcome:** Pending re-run.

### Milestone — `ttl_cache` PASS
- **Build:** `alr -n build -- -gnatwae -gnatyg -gnat2022` — PASS (0 warnings, 0 errors).
- **Prove:**
  - `ttl_cache.gpr` (`--level=2 --mode=all --warnings=error --checks-as-errors=on`): **48 / 48 checks proved**, 0 unproved, 0 justified.
  - `tests/ttl_cache_tests.gpr` (`-u spark_ttl_cache_verify.adb`, `--no-subprojects --level=2 --mode=all --warnings=error --checks-as-errors=on`): **340 / 340 checks proved**, 0 unproved, 0 justified.
- **Test:** `alr -n test` — **51 passed, 0 failed**.
