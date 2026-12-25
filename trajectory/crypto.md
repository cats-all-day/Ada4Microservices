# Trajectory Log — `crypto`

### Iteration 1 — `Crypto.Types`, `Crypto.MD5`
- **Gate:** `build`
- **Check / Message:**
  - `crypto-types.ads:8:04: warning: use clause for type "Interfaces.Unsigned_8" has no effect [-gnatwu]`
  - `crypto-types.ads:9:04: warning: use clause for type "Interfaces.Unsigned_16" has no effect [-gnatwu]`
  - `crypto-types.ads:10:04: warning: use clause for type "Interfaces.Unsigned_32" has no effect [-gnatwu]`
  - `crypto-md5.ads:9:04: warning: use clause for type "Interfaces.Unsigned_8" has no effect [-gnatwu]`
- **Counterexample (if any):** N/A
- **Diagnosis:** Unused `use type` clauses treated as errors under `-gnatwae`.
- **Fix / Diff Summary:** Removed unused `use type` clauses in `crypto-types.ads` and `crypto-md5.ads`.
- **Outcome:** Pending re-run.

### Iteration 2 — `Test_Crypto`
- **Gate:** `test`
- **Check / Message:** `-gnatyg` / `-gnatwae` in `test_crypto.adb`: unused `use Crypto.MD5;`, missing prior subprogram specs (`-gnatys`), and two 80-character lines (`-gnatyM` at lines 151, 180).
- **Counterexample (if any):** N/A
- **Diagnosis:** Test project compiles with `-gnatwae -gnatyg -gnat2022`, requiring forward specs for nested subprograms and <=79 columns.
- **Fix / Diff Summary:** Removed unused `use Crypto.MD5;`, added forward specs for all nested test procedures/functions, and wrapped lines 151 and 180 under 79 columns.
- **Outcome:** Pending re-run.

### Iteration 3 — `Crypto.SHA256`, `Crypto.MD5`, `Crypto.Encoding`
- **Gate:** `gnatprove` (downstream `--no-subprojects` consumer `pg_wire`)
- **Check / Message:** `warning: no Always_Terminates aspect available for "MD5_Init" / "MD5_Update" / "MD5_Final" [assumed-always-terminates]`
- **Counterexample (if any):** N/A
- **Diagnosis:** When downstream crates run `gnatprove --no-subprojects`, SPARK requires explicit `Always_Terminates` on imported library procedures to avoid `[assumed-always-terminates]` warnings under `--warnings=error`.
- **Fix / Diff Summary:** Added `Always_Terminates` aspect to all public procedures in `Crypto.SHA256`, `Crypto.MD5`, and `Crypto.Encoding`.
- **Outcome:** Pending re-run.

### Milestone 1 — Standalone `crypto` Leaf Crate (PASS)
- **Build (`alr -n build -- -gnatwae -gnatyg -gnat2022`):** PASS (0 warnings, 0 errors)
- **GNATprove (`alr -n gnatprove -- --level=2 --mode=all --warnings=error --checks-as-errors=on`):** PASS (481/481 checks proved, 0 unproved, 0 warnings)
- **Test (`alr -n test`):** PASS (25 passed, 0 failed — FIPS 180-4 SHA-256, RFC 4231 HMAC-SHA-256, PBKDF2-HMAC-SHA-256, RFC 1321 MD5, strict RFC 4648 Base64, strict unpadded RFC 4648 §5 Base64URL, hex encoding, constant-time equality)

### Milestone 2 — Strengthen `Base64URL_Encode_Unpadded` Postcondition (PASS)
- **Change:** Added biconditional `Is_OK (Status) = (Input'Length <= Max_Base64_Input_Length and then Output'Length >= Base64URL_Encoded_Length (Input'Length))` to `Crypto.Encoding.Base64URL_Encode_Unpadded` so callers (e.g., `One_Time_Code.Codes.Derive_Magic_Token`) can prove unconditional success for valid fixed-size buffers.
- **Build & Test:** PASS (25/25 passed)
- **GNATprove (`crypto-encoding.adb`):** PASS (**336/336 checks proved**, 0 unproved, 0 warnings)
