# AIL MACHINE DIAGNOSTIC CONTRACT
VERSION=1
STATUS=IMPLEMENTED_SCHEMA_EXPERIMENTAL_PIPELINE

## Encoding
Diagnostics are compiler data, not prose.
- code: stable unsigned 16-bit identifier
- severity: err | warning | note
- file_id: numeric source-unit identifier
- start/end: zero-based UTF-8 byte offsets, end-exclusive
- related_start/related_end: optional related source span
- message_id: stable optional message-template identifier

## Stable code registry
| Code | Meaning |
|---:|---|
| 1001 | Invalid lexical token |
| 2001 | Expected top-level function |
| 2002 | Expected identifier/name |
| 2003 | Expected type |
| 2004 | Expected expression |
| 2005 | Expected block |
| 3001 | Duplicate declaration |
| 3002 | Unknown identifier |
| 3003 | Use before declaration |
| 4001 | Type mismatch |
| 9001 | Unsupported feature |

Codes are reserved even when the corresponding full semantic check is not implemented. A reserved code is not proof that its diagnostic is currently emitted.

## Source mapping
All compiler source ranges are UTF-8 byte offsets. Convert offsets to line/byte-column only for display. Never rewrite byte offsets as Unicode character indexes.

## AI repair loop
1. Read code and source span.
2. Retrieve only the relevant declaration and dependencies.
3. Patch the smallest valid range.
4. Re-run the compiler.
5. Reject stale patches if the original source range no longer matches.
