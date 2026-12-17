# Trajectory Log — `http2` (RFC 9113 SPARK Gold)

Append-only engineering and formal verification log following `AGENTS.md`.
Every non-trivial compiler, prover, or test failure -> diagnosis -> fix cycle
is recorded here before modifying code.

---

## Environment Setup
- **Containerfile:** `Containerfile` (Ubuntu 24.04 LTS, Alire 2.1.0, FSF GNAT 16.1.0, GPRbuild 26.0.1, GNATprove 16.2.0 with Alt-Ergo 2.6.5, CVC5 1.4.2, Z3 5.4.1).
- **Note:** Initial Ubuntu 22.04 build hit `GLIBC_2.38 not found` for GNATprove 16.2.0's bundled Z3 binary; upgraded base image to `ubuntu:24.04` (`GLIBC 2.39`) and registered Alire global alias `gnatprove = "exec -P1 gnatprove"`.
- **Gates Verified:**
  - `alr build -- -gnatwae -gnatyg -gnat2022`
  - `alr gnatprove -- --level=2 --mode=all --warnings=error`
  - `alr test`

---

## Hill-Climbing Iterations

### Iteration 1 — `http2/alire.toml`
- **Gate:** `build`
- **Check / Message:** `ERROR: Loading release from manifest: alire.toml: tags: Tag string is too long (must be no more than 15)`
- **Counterexample (if any):** N/A
- **Diagnosis:** Alire enforces a 15-character maximum length per tag; `"formal-verification"` is 19 characters.
- **Fix / Diff Summary:** Shortened tag `"formal-verification"` to `"verification"` in `http2/alire.toml`.
- **Outcome:** Re-running gates.

### Iteration 2 — `HTTP2.Types`
- **Gate:** `build`
- **Check / Message:**
  - `http2-types.ads:9:04: warning: use clause for type "Interfaces.Unsigned_16" has no effect [-gnatwu]`
  - `http2-types.ads:55:47: warning: array aggregate using () is an obsolescent syntax, use [] instead [-gnatwj]`
  - `http2-types.ads:61:06: warning: array aggregate using () is an obsolescent syntax, use [] instead [-gnatwj]`
- **Counterexample (if any):** N/A
- **Diagnosis:** GNAT 16 under `-gnat2022 -gnatwae` treats unused `use type` clauses and pre-Ada-2022 `(...)` array aggregates as errors.
- **Fix / Diff Summary:** Removed unused `use type Interfaces.Unsigned_16;` and `Interfaces.Unsigned_32;` in `http2-types.ads` (keeping `Interfaces.Unsigned_8` used by bitwise flag operators), and converted array aggregates to Ada 2022 `[...]` syntax in `http2-types.ads` and `tests/src/test_http2.adb`.
- **Outcome:** Re-running gates.

### Iteration 3 — `http2/alire.toml` (`alr test` action)
- **Gate:** `test`
- **Check / Message:** `ERROR: Cannot run action: Command not found [gprbuild]: Action description [Test run: gprbuild -P tests/http2_tests.gpr -p (from ${CRATE_ROOT}/.)]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Alire `[[actions]]` commands execute without injecting the Alire-managed toolchain (`gprbuild`, `gnat`) into `PATH` unless wrapped with `alr exec --`. (Gate 1 build and Gate 2 `gnatprove` already passed with 31/31 checks proved.)
- **Fix / Diff Summary:** Changed the test build action in `http2/alire.toml` to `["alr", "-n", "exec", "--", "gprbuild", "-P", "tests/http2_tests.gpr", "-p"]`.
- **Outcome:** Re-running gates.

### Iteration 4 — `Test_HTTP2` (`tests/src/test_http2.adb`)
- **Gate:** `test`
- **Check / Message:**
  - `test_http2.adb:7:04: (style) subprogram body has no previous spec [-gnatys]`
  - `test_http2.adb:43:51: error: operator for type "Interfaces.Unsigned_8" is not directly visible`
- **Counterexample (if any):** N/A
- **Diagnosis:** `-gnatyg` enforces `-gnatys` (separate specs for nested subprograms), and comparing `Frame_Flags` (`Interfaces.Unsigned_8`) requires `use type Interfaces.Unsigned_8;`.
- **Fix / Diff Summary:** Added `with Interfaces; use type Interfaces.Unsigned_8;` and forward specs for `Assert` and `Test_Types` in `tests/src/test_http2.adb`.
- **Outcome:** Re-running gates.

### Milestone 1 — Dev Environment & `HTTP2.Types` (PASS)
- **Build (`alr build -- -gnatwae -gnatyg -gnat2022`):** PASS
- **GNATprove (`alr gnatprove -- --level=2 --mode=all --warnings=error`):** PASS (31/31 checks proved, 0 unproved)
- **Test (`alr test`):** PASS (`Test_Types`: stream parity/ownership, 24-octet client connection preface, flag masks, status constructors)

---

