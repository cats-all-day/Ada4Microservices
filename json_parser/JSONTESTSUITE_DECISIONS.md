# JSONTestSuite Conformance & Implementation-Defined Decisions (`json_parser`)

This document records the results of running Nicolas Seriot's **JSONTestSuite** (`https://github.com/nst/JSONTestSuite`) against the formally verified SPARK Gold `json_parser` crate, along with every decision made where RFC 8259 / JSONTestSuite leaves behavior implementation-defined (`test_parsing/i_*.json` and `test_transform/*.json`).

---

## 1. Suite Metadata & Overall Summary

- **Submodule Path:** `json_parser/tests/JSONTestSuite`
- **Pinned Commit SHA:** `1ef36fa01286573e846ac449e8683f8833c5b26a`
- **Test Runner:** [`jsontestsuite_runner.ads`](tests/src/jsontestsuite_runner.ads) / [`jsontestsuite_runner.adb`](tests/src/jsontestsuite_runner.adb), invoked from [`test_json_parser.adb`](tests/src/test_json_parser.adb)
- **`test_parsing/` (318 files):**
  - `y_*.json` (must accept): **95 / 95 accepted** (0 rejected)
  - `n_*.json` (must reject): **188 / 188 rejected** (0 accepted)
  - `i_*.json` (implementation-defined): **35 / 35** (**10 accepted** at syntax/DOM layer with bounded typed-conversion rejections, **25 rejected**)
  - Total `test_parsing/`: **105 accepted, 213 rejected**
- **`test_transform/` (22 files):**
  - **16 accepted** at syntax/DOM layer (valid RFC 8259 numbers, objects, and escaped NUL)
  - **6 rejected** (lone/repeated UTF-16 surrogates, escaped or raw)
- **Cross-Entry-Point Consistency:** All four whole-document paths (`Reader.Validate_JSON`, `Reader.Initialize` + `Next_Event`, `Reader.Initialize` + `Skip_Value`, and `Document.Parse`) agreed 100% on Accept/Reject and exact `(Error_Kind, Offset)` across all **340** files, with zero unhandled exceptions and zero memory/capacity violations.

---

## 2. Contextual Safety Policy

Where RFC 8259 permits a parser to either accept or reject input, `json_parser` chooses the **contextually safer** option:

1. **Invalid / Non-UTF-8 / Overlong / Truncated Byte Encodings -> REJECT:**
   RFC 8259 §8.1 requires UTF-8 (RFC 3629). Accepting overlong UTF-8 encodings (e.g., 2-byte/6-byte NUL or `/`), Latin-1, UTF-16 (with or without BOM), lone continuation bytes, truncated sequences, or out-of-range sequences (`> U+10FFFF`) violates UTF-8 invariants, enables security filter bypasses, and creates parser differentials with downstream UTF-8 consumers.
2. **Unpaired, Incomplete, Inverted, or Raw UTF-8 Surrogates -> REJECT:**
   Surrogate code points (`U+D800..U+DFFF`) are not Unicode scalar values and have no valid RFC 3629 UTF-8 encoding. Rejecting them (both `\uD800`..`\uDFFF` escapes and raw `ED A0 80` byte sequences, in both string values and object keys) guarantees that every accepted string/key unescapes to strictly valid UTF-8 without WTF-8 smuggling or silent `U+FFFD` replacement corruption.
3. **Excessive Nesting Depth (`500` nested arrays) -> REJECT (`Error_Max_Depth_Exceeded`):**
   RFC 8259 §9 explicitly allows implementations to set nesting limits. Enforcing `Default_Options.Max_Depth = 64` (bounded by `Max_Allowed_Depth = 128`) guarantees O(1) bounded stack memory and prevents stack-exhaustion / algorithmic DoS attacks.
4. **Leading UTF-8 Byte Order Mark (BOM) -> REJECT by default (`Error_Unexpected_Token`):**
   RFC 8259 §8.1 states implementations must not add a BOM and may ignore it on receipt. Rejecting a leading `EF BB BF` under `Default_Options` (`Allow_Leading_BOM => False`) prevents byte-offset and header-smuggling differentials between strict and lenient receivers, while `Parse_Options.Allow_Leading_BOM => True` remains available as an explicit opt-in (tested and verified on `i_structure_UTF-8_BOM_empty_object.json` vs `n_structure_UTF8_BOM_no_data.json`).
5. **Extreme RFC 8259 Numbers -> ACCEPT syntax losslessly; REJECT out-of-range typed conversions:**
   - At the syntax/streaming/DOM layer (`Validate_JSON`, `Next_Event`, `Skip_Value`, `Document.Parse`, `Numbers.Scan_Number`), numbers matching RFC 8259 §6 grammar are **accepted** and preserved losslessly as raw ASCII `Byte_Span` slices in O(N) time without silent truncation, overflow, or precision loss.
   - At the typed conversion layer:
     - `Parse_Int64` / `Document.Get_Int64` and `Parse_UInt64` / `Document.Get_UInt64` **reject** non-integers (`Error_Type_Mismatch`) and out-of-range integers (`Error_Number_Out_Of_Range`) with zero wraparound.
     - `Parse_Float64` / `Document.Get_Float64` **rejects** IEEE 754 binary64 magnitude overflows (`Error_Number_Out_Of_Range`, never returning `Inf` or `NaN`), and **accepts** finite binary64 values (including standard IEEE 754 signed-zero flush on underflow).
6. **Valid RFC 8259 Transform Edge Cases -> ACCEPT without silent data loss or normalization:**
   - Duplicate object keys (`{"a":1,"a":2}`): All members are preserved in order; `Has_Duplicate_Keys` reports `True` so security-sensitive callers can reject duplicates, while `Find_Member` (last-wins per RFC 8259 §4) and `Find_First_Member` (first-wins) are both explicitly exposed.
   - NFC vs NFD keys: Kept byte-for-byte distinct per RFC 8259 §8.3 without silent Unicode normalization.
   - Escaped NUL (`\u0000`): Preserved as length-tracked UTF-8 `0x00` bytes with no C-string NUL truncation.

---

## 3. Implementation-Defined Decisions: `test_parsing/i_*.json` (35 Cases)

| # | Case File | Input Content / Pattern | Parser / DOM Decision | Exact Error / Typed Numeric Outcome | Safety Rationale |
| :-: | :--- | :--- | :---: | :--- | :--- |
| 1 | `i_number_double_huge_neg_exp.json` | `[123.456e-789]` | **Accept** (syntax/DOM) | `NO_ERROR`; `Int64`/`UInt64`=`ERROR_TYPE_MISMATCH`; `Float64`=`NO_ERROR` (`0.0`) | Valid RFC 8259 §6 syntax preserved losslessly as raw span; integer converters reject non-integer; IEEE 754 binary64 flushes extreme underflow to `0.0`. |
| 2 | `i_number_huge_exp.json` | `[0.4e0066999...]` (137 bytes) | **Accept** (syntax/DOM) | `NO_ERROR`; `Int64`/`UInt64`=`ERROR_TYPE_MISMATCH`; `Float64`=`ERROR_NUMBER_OUT_OF_RANGE` | Valid §6 grammar scanned in O(N) with clamped exponent accumulation; `Float64` safely rejects overflow rather than returning `Inf`. |
| 3 | `i_number_neg_int_huge_exp.json` | `[-1e+9999]` | **Accept** (syntax/DOM) | `NO_ERROR`; `Int64`/`UInt64`=`ERROR_TYPE_MISMATCH`; `Float64`=`ERROR_NUMBER_OUT_OF_RANGE` | Valid §6 grammar preserved as raw span; `Float64` safely rejects magnitude overflow (`> binary64 max`). |
| 4 | `i_number_pos_double_huge_exp.json` | `[1.5e+9999]` | **Accept** (syntax/DOM) | `NO_ERROR`; `Int64`/`UInt64`=`ERROR_TYPE_MISMATCH`; `Float64`=`ERROR_NUMBER_OUT_OF_RANGE` | Valid §6 grammar preserved as raw span; `Float64` safely rejects magnitude overflow rather than producing `Inf`. |
| 5 | `i_number_real_neg_overflow.json` | `[-123123e100000]` | **Accept** (syntax/DOM) | `NO_ERROR`; `Int64`/`UInt64`=`ERROR_TYPE_MISMATCH`; `Float64`=`ERROR_NUMBER_OUT_OF_RANGE` | Valid §6 grammar preserved as raw span; `Float64` safely rejects negative overflow (`< -binary64 max`). |
| 6 | `i_number_real_pos_overflow.json` | `[123123e100000]` | **Accept** (syntax/DOM) | `NO_ERROR`; `Int64`/`UInt64`=`ERROR_TYPE_MISMATCH`; `Float64`=`ERROR_NUMBER_OUT_OF_RANGE` | Valid §6 grammar preserved as raw span; `Float64` safely rejects positive overflow rather than producing `Inf`. |
| 7 | `i_number_real_underflow.json` | `[123e-10000000]` | **Accept** (syntax/DOM) | `NO_ERROR`; `Int64`/`UInt64`=`ERROR_TYPE_MISMATCH`; `Float64`=`NO_ERROR` (`0.0`) | Valid §6 grammar scanned without exponent integer overflow; `Float64` flushes underflow to `0.0` per IEEE 754. |
| 8 | `i_number_too_big_neg_int.json` | `[-123123123123123123123123123123]` | **Accept** (syntax/DOM) | `NO_ERROR`; `Int64`/`UInt64`=`ERROR_NUMBER_OUT_OF_RANGE`; `Float64`=`NO_ERROR` | Valid §6 grammar preserved as exact raw digits; 64-bit integer converters reject overflow without wraparound; finite in `Float64`. |
| 9 | `i_number_too_big_pos_int.json` | `[100000000000000000000]` (`10^20`) | **Accept** (syntax/DOM) | `NO_ERROR`; `Int64`/`UInt64`=`ERROR_NUMBER_OUT_OF_RANGE`; `Float64`=`NO_ERROR` | Valid §6 grammar preserved as exact raw digits; 64-bit integer converters reject overflow without wraparound; finite in `Float64`. |
| 10 | `i_number_very_big_negative_int.json` | `[-2374623746...]` (51 bytes) | **Accept** (syntax/DOM) | `NO_ERROR`; `Int64`/`UInt64`=`ERROR_NUMBER_OUT_OF_RANGE`; `Float64`=`NO_ERROR` | Valid §6 grammar preserved as exact raw digits; 64-bit integer converters reject overflow without wraparound; finite in `Float64`. |
| 11 | `i_object_key_lone_2nd_surrogate.json` | `{"\uDFAA":0}` | **Reject** | `ERROR_INVALID_SURROGATE` | Lone low surrogate `U+DFAA` in an object key is not a Unicode scalar value and cannot be represented in valid UTF-8; prevents key smuggling. |
| 12 | `i_string_1st_surrogate_but_2nd_missing.json` | `["\uDADA"]` | **Reject** | `ERROR_INVALID_SURROGATE` | Unpaired high surrogate `U+DADA` cannot encode to RFC 3629 UTF-8 without WTF-8 or lossy `U+FFFD` substitution. |
| 13 | `i_string_1st_valid_surrogate_2nd_invalid.json` | `["\uD888\u1234"]` | **Reject** | `ERROR_INVALID_SURROGATE` | High surrogate `U+D888` followed by non-low-surrogate `U+1234` is an invalid UTF-16 pair; prevents silent truncation or corruption. |
| 14 | `i_string_UTF-16LE_with_BOM.json` | `FF FE 5B 00 22 00 E9 00 22 00 5D 00` | **Reject** | `ERROR_UNEXPECTED_TOKEN` | UTF-16LE with BOM is not RFC 3629 UTF-8 (RFC 8259 §8.1 mandates UTF-8 for open interchange); avoids charset-sniffing ambiguity. |
| 15 | `i_string_UTF-8_invalid_sequence.json` | `["日ш<FA>"]` (`E6 97 A5 D1 88 FA`) | **Reject** | `ERROR_INVALID_UTF8` | Invalid UTF-8 lead byte `0xFA` (5-byte prefix prohibited by RFC 3629) is rejected rather than replaced with `U+FFFD`. |
| 16 | `i_string_UTF8_surrogate_U+D800.json` | `["<ED A0 80>"]` | **Reject** | `ERROR_INVALID_UTF8` | Raw UTF-8 encoding of surrogate `U+D800` (`ED A0 80`) is forbidden by RFC 3629; prevents surrogate/WTF-8 smuggling. |
| 17 | `i_string_incomplete_surrogate_and_escape_valid.json` | `["\uD800\n"]` | **Reject** | `ERROR_INVALID_SURROGATE` | High surrogate `U+D800` followed by `\n` instead of a low `\uDC00..\uDFFF` escape is an invalid surrogate pair. |
| 18 | `i_string_incomplete_surrogate_pair.json` | `["\uDd1ea"]` | **Reject** | `ERROR_INVALID_SURROGATE` | Lone low surrogate `U+DD1E` (followed by literal `a`) is not a scalar value and cannot produce valid UTF-8. |
| 19 | `i_string_incomplete_surrogates_escape_valid.json` | `["\uD800\uD800\n"]` | **Reject** | `ERROR_INVALID_SURROGATE` | Two consecutive high surrogates `U+D800\uD800` followed by `\n` fail low-surrogate validation. |
| 20 | `i_string_invalid_lonely_surrogate.json` | `["\ud800"]` | **Reject** | `ERROR_INVALID_SURROGATE` | Unpaired high surrogate `U+D800` is not a Unicode scalar value; rejected to preserve strict UTF-8 output invariants. |
| 21 | `i_string_invalid_surrogate.json` | `["\ud800abc"]` | **Reject** | `ERROR_INVALID_SURROGATE` | High surrogate `U+D800` followed by `abc` rather than `\uDC00..\uDFFF` is an unpaired surrogate. |
| 22 | `i_string_invalid_utf-8.json` | `["<FF>"]` | **Reject** | `ERROR_INVALID_UTF8` | `0xFF` is never valid in RFC 3629 UTF-8; rejected rather than passing raw non-UTF-8 bytes through. |
| 23 | `i_string_inverted_surrogates_U+1D11E.json` | `["\uDd1e\uD834"]` | **Reject** | `ERROR_INVALID_SURROGATE` | Low surrogate `U+DD1E` before high surrogate `U+D834` is inverted and invalid in UTF-16; prevents ambiguous decoding. |
| 24 | `i_string_iso_latin_1.json` | `["<E9>"]` | **Reject** | `ERROR_INVALID_UTF8` | Bare ISO-8859-1 byte `0xE9` (missing 2 continuation bytes) is invalid UTF-8; avoids mojibake and charset confusion. |
| 25 | `i_string_lone_second_surrogate.json` | `["\uDFAA"]` | **Reject** | `ERROR_INVALID_SURROGATE` | Lone low surrogate `U+DFAA` is not a Unicode scalar value; rejected to guarantee valid UTF-8 output. |
| 26 | `i_string_lone_utf8_continuation_byte.json` | `["<81>"]` | **Reject** | `ERROR_INVALID_UTF8` | Unpaired UTF-8 continuation byte `0x81` violates RFC 3629; prevents stream-desynchronization bugs. |
| 27 | `i_string_not_in_unicode_range.json` | `["<F4 BF BF BF>"]` | **Reject** | `ERROR_INVALID_UTF8` | 4-byte sequence `F4 BF BF BF` encodes `U+13FFFF` (`> U+10FFFF`), outside the Unicode codespace per RFC 3629. |
| 28 | `i_string_overlong_sequence_2_bytes.json` | `["<C0 AF>"]` | **Reject** | `ERROR_INVALID_UTF8` | 2-byte overlong encoding of ASCII `/` (`U+002F`) is a classic path-traversal/security-filter bypass vector. |
| 29 | `i_string_overlong_sequence_6_bytes.json` | `["<FC 83 BF BF BF BF>"]` | **Reject** | `ERROR_INVALID_UTF8` | 6-byte non-RFC 3629 overlong sequence (`0xFC` lead byte) is illegal in UTF-8. |
| 30 | `i_string_overlong_sequence_6_bytes_null.json` | `["<FC 80 80 80 80 80>"]` | **Reject** | `ERROR_INVALID_UTF8` | 6-byte overlong encoding of NUL (`U+0000`) is a classic NUL-injection / filter-bypass vector. |
| 31 | `i_string_truncated-utf-8.json` | `["<E0 FF>"]` | **Reject** | `ERROR_INVALID_UTF8` | 3-byte UTF-8 lead `0xE0` followed by `0xFF` (not a valid continuation byte) is truncated/malformed UTF-8. |
| 32 | `i_string_utf16BE_no_BOM.json` | `00 5B 00 22 00 E9 00 22 00 5D` | **Reject** | `ERROR_UNEXPECTED_TOKEN` | UTF-16BE starts with `0x00` (not JSON whitespace or value token) and violates RFC 8259 §8.1 UTF-8 mandate. |
| 33 | `i_string_utf16LE_no_BOM.json` | `5B 00 22 00 E9 00 22 00 5D 00` | **Reject** | `ERROR_UNEXPECTED_TOKEN` | UTF-16LE contains NUL `0x00` bytes between ASCII characters, violating RFC 8259 grammar and §8.1 UTF-8 mandate. |
| 34 | `i_structure_500_nested_arrays.json` | `[[[...]]]` (500 levels) | **Reject** | `ERROR_MAX_DEPTH_EXCEEDED` | Exceeds `Default_Options.Max_Depth = 64` (and `Max_Allowed_Depth = 128`); protects against stack/recursion DoS per RFC 8259 §9. |
| 35 | `i_structure_UTF-8_BOM_empty_object.json` | `EF BB BF 7B 7D` | **Reject** (default) | `ERROR_UNEXPECTED_TOKEN` (default); `NO_ERROR` with `Allow_Leading_BOM => True` | Rejecting leading UTF-8 BOM by default per RFC 8259 §8.1 avoids offset/framing differentials while allowing explicit opt-in via `Parse_Options`. |

---

## 4. Implementation-Defined & Transform Decisions: `test_transform/*.json` (22 Cases)

| # | Case File | Input Content / Pattern | Parser / DOM Decision | Exact Error / Observed Behavior | Safety Rationale |
| :-: | :--- | :--- | :---: | :--- | :--- |
| 1 | `number_-9223372036854775808.json` | `[-9223372036854775808]` | **Accept** | `NO_ERROR`; `Int64`=`NO_ERROR` (`Integer_64'First`); `UInt64`=`ERROR_NUMBER_OUT_OF_RANGE`; `Float64`=`NO_ERROR` | Exact `Integer_64'First` (`-2^63`) decoded without overflow; `UInt64` rejects negative values cleanly. |
| 2 | `number_-9223372036854775809.json` | `[-9223372036854775809]` | **Accept** (syntax/DOM) | `NO_ERROR`; `Int64`/`UInt64`=`ERROR_NUMBER_OUT_OF_RANGE`; `Float64`=`NO_ERROR` | Raw digits preserved losslessly; `Int64` rejects `-2^63 - 1` without wraparound to positive `Int64'Last`. |
| 3 | `number_1.0.json` | `[1.0]` | **Accept** | `NO_ERROR`; `Int64`/`UInt64`=`ERROR_TYPE_MISMATCH`; `Float64`=`NO_ERROR` (`1.0`) | Preserves `.0` distinction (`Has_Fraction = True`), so integer getters do not silently coerce fractional JSON numbers. |
| 4 | `number_1.000000000000000005.json` | `[1.000000000000000005]` | **Accept** | `NO_ERROR`; `Int64`/`UInt64`=`ERROR_TYPE_MISMATCH`; `Float64`=`NO_ERROR` (`1.0`) | Exact raw text preserved in DOM pool (`Copy_Raw_Number`); `Float64` parses finite binary64 representation. |
| 5 | `number_1000000000000000.json` | `[1000000000000000]` (`10^15`) | **Accept** | `NO_ERROR`; `Int64`=`NO_ERROR`; `UInt64`=`NO_ERROR`; `Float64`=`NO_ERROR` | Exact across all three numeric types within 53-bit and 64-bit integer precision. |
| 6 | `number_10000000000000000999.json` | `[10000000000000000999]` (`10^19 + 999`) | **Accept** | `NO_ERROR`; `Int64`=`ERROR_NUMBER_OUT_OF_RANGE`; `UInt64`=`NO_ERROR`; `Float64`=`NO_ERROR` | Exceeds `Int64'Last` (`9.22e18`) so `Int64` rejects cleanly, while exact within `UInt64` (`1.84e19`). |
| 7 | `number_1e-999.json` | `[1E-999]` | **Accept** | `NO_ERROR`; `Int64`/`UInt64`=`ERROR_TYPE_MISMATCH`; `Float64`=`NO_ERROR` (`0.0`) | Raw text preserved; integer getters reject exponent notation; `Float64` flushes extreme negative exponent to `0.0`. |
| 8 | `number_1e6.json` | `[1E6]` | **Accept** | `NO_ERROR`; `Int64`/`UInt64`=`ERROR_TYPE_MISMATCH`; `Float64`=`NO_ERROR` (`1.0E6`) | Exponent flag rejects implicit integer coercion in `Int64`/`UInt64`; `Float64` yields exact `1_000_000.0`. |
| 9 | `number_9223372036854775807.json` | `[9223372036854775807]` | **Accept** | `NO_ERROR`; `Int64`=`NO_ERROR` (`Integer_64'Last`); `UInt64`=`NO_ERROR`; `Float64`=`NO_ERROR` | Exact `Integer_64'Last` (`2^63 - 1`) decoded cleanly without off-by-one overflow. |
| 10 | `number_9223372036854775808.json` | `[9223372036854775808]` | **Accept** | `NO_ERROR`; `Int64`=`ERROR_NUMBER_OUT_OF_RANGE`; `UInt64`=`NO_ERROR` (`2^63`); `Float64`=`NO_ERROR` | `Int64` rejects `2^63` without wraparound to `Integer_64'First`; `UInt64` accepts exact `2^63`. |
| 11 | `object_key_nfc_nfd.json` | `{"é":"NFC","e\u0301":"NFD"}` (raw UTF-8) | **Accept** | `NO_ERROR`; `Child_Count = 2`, `Has_Duplicate_Keys = False` | RFC 8259 §8.3 requires comparing code-unit sequences without Unicode normalization; keys stay distinct without silent overwrite. |
| 12 | `object_key_nfd_nfc.json` | `{"e\u0301":"NFD","é":"NFC"}` (raw UTF-8) | **Accept** | `NO_ERROR`; `Child_Count = 2`, `Has_Duplicate_Keys = False` | Preserves both members in insertion order without Unicode normalization or silent key collapse. |
| 13 | `object_same_key_different_values.json` | `{"a":1,"a":2}` | **Accept** | `NO_ERROR`; `Child_Count = 2`, `Has_Duplicate_Keys = True` (`Find_First_Member`->`1`, `Find_Member`->`2`) | Preserves all members and flags duplicates via `Has_Duplicate_Keys` so strict callers can reject duplicate-key smuggling while supporting §4 last-wins lookup. |
| 14 | `object_same_key_same_value.json` | `{"a":1,"a":1}` | **Accept** | `NO_ERROR`; `Child_Count = 2`, `Has_Duplicate_Keys = True` | Preserves both entries and detects duplicate keys explicitly via `Has_Duplicate_Keys`. |
| 15 | `object_same_key_unclear_values.json` | `{"a":0, "a":-0}` | **Accept** | `NO_ERROR`; `Child_Count = 2`, `Has_Duplicate_Keys = True` | Preserves both `0` and `-0` raw tokens and flags duplicate key `"a"`. |
| 16 | `string_1_escaped_invalid_codepoint.json` | `["\uD800"]` | **Reject** | `ERROR_INVALID_SURROGATE` | Lone high surrogate escape cannot encode to valid RFC 3629 UTF-8; prevents WTF-8 / `U+FFFD` corruption. |
| 17 | `string_1_invalid_codepoint.json` | `["<ED A0 80>"]` | **Reject** | `ERROR_INVALID_UTF8` | Raw UTF-8 surrogate `U+D800` violates RFC 3629; prevents invalid UTF-8 from entering DOM/application buffers. |
| 18 | `string_2_escaped_invalid_codepoints.json` | `["\uD800\uD800"]` | **Reject** | `ERROR_INVALID_SURROGATE` | Consecutive high surrogate escapes do not form a valid surrogate pair. |
| 19 | `string_2_invalid_codepoints.json` | `["<ED A0 80><ED A0 80>"]` | **Reject** | `ERROR_INVALID_UTF8` | Raw UTF-8 surrogate bytes violate RFC 3629 UTF-8 invariants. |
| 20 | `string_3_escaped_invalid_codepoints.json` | `["\uD800\uD800\uD800"]` | **Reject** | `ERROR_INVALID_SURROGATE` | Unpaired high surrogate escapes rejected before UTF-8 unescaping. |
| 21 | `string_3_invalid_codepoints.json` | `["<ED A0 80><ED A0 80><ED A0 80>"]` | **Reject** | `ERROR_INVALID_UTF8` | Raw UTF-8 surrogate bytes rejected by strict RFC 3629 decoder. |
| 22 | `string_with_escaped_NULL.json` | `["A\u0000B"]` | **Accept** | `NO_ERROR`; `String_Length = 3`, bytes `16#41#, 16#00#, 16#42#` | Valid RFC 8259 `\u0000` escape; `json_parser` uses explicit length-tracked `Byte_Span` / `Octet_Array` so embedded NUL never truncates strings. |

---

## 5. Entry Points Coverage Matrix

Every public entry point across all 6 `JSON_Parser` packages was exercised against the JSONTestSuite corpus:

| Package | Public Entry Points Exercised | How Verified Across Corpus |
| :--- | :--- | :--- |
| `JSON_Parser.Types` | `From_String`, `To_String`, `Span_In_Bounds`, `Is_Pure_Integer`, `Status_OK`, `Make_Error`, `Is_OK`, `Is_Whitespace`, `Compute_Line_Column` | `From_String (To_String (Data)) = Data` and `Compute_Line_Column` at `0`, `Status.Offset`, and `Data'Length` on all 340 files; `Is_Pure_Integer` on every number token. |
| `JSON_Parser.UTF8` | `Is_High_Surrogate`, `Is_Low_Surrogate`, `Is_Surrogate`, `Is_Scalar_Value`, `UTF8_Encoded_Length`, `Combine_Surrogates`, `Decode_Code_Point`, `Encode_Code_Point`, `Is_Valid_UTF8` | `Is_Valid_UTF8` + byte-by-byte `Decode_Code_Point` / `Encode_Code_Point` round-trip on all 340 raw files; `Is_Valid_UTF8` asserted on every accepted document, key, and unescaped string. |
| `JSON_Parser.Strings` | `Scan_String`, `Unescape_String`, `String_Equals_UTF8`, `String_Equals`, `Strings_Equal` | Raw `Scan_String` on all non-empty files (`y_`/`n_`/`i_`/transform); `Scan_String`, `Unescape_String`, `String_Equals_UTF8`, `String_Equals`, and `Strings_Equal` on every `Event_String` and `Event_Object_Key` token in accepted documents. |
| `JSON_Parser.Numbers` | `Scan_Number`, `Parse_Int64`, `Parse_UInt64`, `Parse_Float64` | Raw `Scan_Number`, `Parse_Int64`, `Parse_UInt64`, `Parse_Float64` on all non-empty files; exact span/flag parity and typed numeric checks on every `Event_Number` token plus explicit assertions on all 20 `i_number_*` and `test_transform/number_*` files. |
| `JSON_Parser.Reader` | `Reader_Valid`, `Initialize`, `Next_Event`, `Skip_Value`, `Validate_JSON` | All 3 full-document entry points (`Validate_JSON`, `Initialize`+`Next_Event` loop, `Initialize`+`Skip_Value`+EOF) run on all 340 files with 100% status/offset parity, plus `Allow_Leading_BOM => True` verification on BOM test files. |
| `JSON_Parser.Document` | `Pool_Span_Valid`, `Node_Links_Valid`, `Document_Valid`, `Parse`, `Root`, `Kind`, `Child_Count`, `First_Child`, `Next_Sibling`, `Parent`, `Array_Element`, `Has_Key`, `Key_Length`, `Key_Equals` (`Octet_Array` & `String`), `Copy_Key`, `Find_Member` (`Octet_Array` & `String`), `Find_First_Member` (`Octet_Array` & `String`), `Has_Duplicate_Keys`, `Get_Bool`, `String_Length`, `String_Equals` (`Octet_Array` & `String`), `Copy_String`, `Raw_Number_Length`, `Copy_Raw_Number`, `Get_Int64`, `Get_UInt64`, `Get_Float64` | `Parse` run on a mutable copy (immediately zeroed) on all 340 files with exact status/offset parity; full recursive DOM tree traversal exercising every accessor and comparing `Get_Int64`/`Get_UInt64`/`Get_Float64` against `Numbers.Parse_*` on all 121 accepted documents. |
