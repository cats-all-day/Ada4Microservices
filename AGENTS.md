# AGENTS.md — Ada/SPARK Gold Hill-Climbing & Trajectory Capture

## 1. Mission
This repository builds formally verified **Ada 2022 / SPARK (Gold)** crates while capturing the full engineering process.
Every task serves **two** goals equally:
1. Produce mathematically verified, spec-compliant Ada/SPARK code.
2. **Preserve the complete hill-climbing trajectory** (every failing `gnatprove` check, counterexample, invariant attempt, diff, and fix) as high-signal training data.

**Do NOT squash, discard, or hide failed attempts.** Silent rewrites destroy the trajectory history.

## 2. The Hill-Climbing Loop
For each package or subprogram, iterate in small, logged steps:

1. **Draft Spec & Strong Contracts First:** Write `.ads` files with tightly constrained subtypes and functional `Pre`, `Post`, and `Contract_Cases` reflecting the active specification or target crate.
2. **Run the Deterministic Gates:**
   - **Build** (warnings as errors):
     `alr build -- -gnatwae -gnatyg -gnat2022`
   - **Prove** (SPARK Gold):
     `alr gnatprove -- --level=2 --mode=all --warnings=error`
   - **Test** (contract sanity check):
     `alr test`
3. **Log Every Failure Before Editing:**
   Before changing code to fix a compiler, prover, or test failure, append the exact state and counterexample to `trajectory/` (see Section 4).
4. **Climb One Rung at a Time:**
   Fix the smallest failing check (missing `Loop_Invariant`, tighter subtype, decomposed helper, or ghost lemma) and re-run the gates. Repeat until `gnatprove` reports **0 unproved checks** and tests pass.
5. **Commit Each Passing Milestone** alongside its trajectory log.

## 3. Anti-Cheating Rules (Non-Negotiable)
A green build is worthless if the proof was gamed:
- **Never weaken contracts** (`Pre`, `Post`, `Contract_Cases`, subtype ranges) just to silence `gnatprove`.
- **No `pragma Assume`, `Unchecked_Conversion`, or `Unchecked_Access`** without explicit human sign-off and a documented justification.
- **No `SPARK_Mode (Off)`** inside core verified packages.
- **No trivializing specs** to dodge difficult edge cases, bounds checks, or state transitions.
- If a proof stalls for **3+ consecutive iterations**, stop, log the smallest failing reproducer in `trajectory/`, and state which invariant or subtype bound is missing.

## 4. Required Trajectory Artifacts (`trajectory/`)
Maintain an append-only log per module or crate (e.g., `trajectory/<crate_or_module>.md`). For **every** non-trivial failure -> fix cycle, append an entry with this exact schema:

```markdown
### Iteration N — <package.subprogram>
- **Gate:** `build` | `gnatprove` | `test`
- **Check / Message:** <exact compiler or gnatprove message, including line & severity>
- **Counterexample (if any):** <values reported by gnatprove>
- **Diagnosis:** <why the prover/compiler rejected it>
- **Fix / Diff Summary:** <what changed: e.g., added Loop_Invariant, tightened subtype, split helper>
- **Outcome:** <checks remaining -> e.g., 3/4 proved, 1 remaining | PASS>
