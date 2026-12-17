# Trajectory Log — `json_parser` (RFC 8259 SPARK Gold)

Append-only engineering and formal verification log following `AGENTS.md`.
Every non-trivial compiler, prover, or test failure -> diagnosis -> fix cycle
is recorded here before modifying code.

---

## Environment Setup
- **Container:** `localhost/spark-ada-env:latest` inside WSL `podman-machine-default`
  (Ubuntu 24.04 LTS, Alire 2.1.0, FSF GNAT 16.1.0, GPRbuild 26.0.1,
  GNATprove 16.2.0 with Alt-Ergo, CVC5, Z3).
- **Gates:**
  - `alr -n build -- -gnatwae -gnatyg -gnat2022`
  - `alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on`
  - `alr -n test`

---

## Hill-Climbing Iterations

### Iteration 1 — `JSON_Parser.UTF8`
- **Gate:** `build`
- **Check / Message:**
  - `json_parser-utf8.ads:57:80: (style) this line is too long: 83 [-gnatyM]`
  - `json_parser-utf8.adb:42:80: (style) this line is too long: 81 [-gnatyM]`
  - `json_parser-utf8.adb:73:80: (style) this line is too long: 81 [-gnatyM]`
- **Counterexample (if any):** N/A
- **Diagnosis:** `-gnatyg` enforces `-gnatyM` (maximum 79 columns per line); the comment on line 57 of `json_parser-utf8.ads` and two expressions in `json_parser-utf8.adb` exceeded 79 characters.
- **Fix / Diff Summary:** Wrapped line 57 in `json_parser-utf8.ads` and lines 42 and 73 in `json_parser-utf8.adb` to stay within 79 columns.
- **Outcome:** Re-running gates.

### Iteration 2 — `JSON_Parser.UTF8.Is_Valid_UTF8` & Container 9p Build
- **Gate:** `build` / `gnatprove`
- **Check / Message:**
  - `build` directly on `/workspace/json_parser` (9p drvfs): `gprlib: could not copy ALI files to library directory`
  - `gnatprove`: `warning: "CP" is set by "Decode_Code_Point" but not used after the call` at `json_parser-utf8.adb:167:40` (treated as error under `--warnings=error`)
- **Counterexample (if any):** N/A
- **Diagnosis:**
  1. The container runs as `uid=1000(spark)` while the Windows bind mount `/workspace` (`9p` drvfs) reports `root:root` ownership, causing `gprlib` to fail when copying/setting attributes on `.ali` files into `lib/` on the bind mount; staging a clean copy in `/tmp/jp` inside the container's native overlayfs lets `gprbuild`, `gnatprove`, and `alr test` run cleanly.
  2. In `Is_Valid_UTF8`, `CP` returned by `Decode_Code_Point` was not inspected after the call, triggering GNATprove's unused-variable warning under `--warnings=error`.
- **Fix / Diff Summary:** Staged verification commands in `/tmp/jp` inside the container and updated `Is_Valid_UTF8` in `json_parser-utf8.adb` to assert/check `not Is_Scalar_Value (CP)` alongside `not Valid`.
- **Outcome:** Re-running gates.

### Milestone 1 — `json_parser` Scaffold, `JSON_Parser.Types`, `JSON_Parser.UTF8` (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS
- **GNATprove (`alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (120/120 checks proved, 0 unproved)
- **Test (`alr -n test`):** PASS (`Test_Types`, `Test_UTF8` covering all UTF-8 byte lengths, boundaries, overlongs, surrogates, `> U+10FFFF`, truncated sequences, and `Compute_Line_Column`)

---
