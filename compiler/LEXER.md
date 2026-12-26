# AIL lexer (draft 0)

The lexer converts source bytes into tokens. It does not build syntax trees or decide whether a program is valid.

## Output contract

Each token stores only:
- `kind`: token category;
- `start`: inclusive byte offset in the original UTF-8 source;
- `end`: exclusive byte offset.

The original spelling is recovered as `source[start..end]`. This avoids allocating a separate string for every token and keeps diagnostics anchored to the source.

The token array is bounded by `source.len + 1`; the final token is always `eof`. Whitespace and `//` line comments are omitted. Unknown characters and unterminated strings become `invalid` tokens and increment `invalid_count`.

## Initial token set

- Names and keywords: identifiers; `project use fn entity let var if else while for return true false null and or not`.
- Literals: decimal integers, decimal fractions, quoted strings with backslash escapes.
- Delimiters: `() {} , : .`.
- Operators: `+ - * / = == ! != < <= > >= -> && ||`.

This is deliberately a small first slice. It is not yet the complete AIL grammar. In particular, escape sequences are preserved as source text rather than decoded here, and numeric range/type validation belongs to later compiler stages.

## AI-oriented design choices

1. **No copied lexeme strings:** token ranges point into the original source.
2. **Stable compact output:** downstream stages receive a small enum and two offsets.
3. **Deterministic errors:** invalid input remains represented in the token stream instead of being silently discarded.
4. **No parser assumptions:** lexing classifies spelling, not program meaning.

The next stage is parser construction over this token contract.
