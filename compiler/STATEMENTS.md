# Statement parser

`compiler/statements.zig` parses a braced block into a flat node array. Nodes retain source byte ranges and token ranges rather than copying source text.

Initial statements:
- `let name[: Type] = expression`
- `const name[: Type] = expression`
- `var name[: Type] = expression`
- `return [expression]`
- expression statements
- `if condition { ... } else { ... }`
- `while condition { ... }`
- nested blocks

Expressions are stored as half-open token ranges and can be passed to `expression.parse`. This keeps parsing stages independent and lets later semantic analysis share the same expression parser.

Current limitations:
- The parser accepts a block as its entry point; function declarations are still parsed separately.
- At parenthesis depth zero, a newline ends the current expression and therefore separates statements. Newlines inside parentheses are ignored by expression-boundary detection. This is the current v0 rule; it is not equivalent to fully insignificant newlines.
- Semicolons are not currently tokenized or supported.
- `for`, assignments, member access, entity declarations, and typed declaration validation are not implemented.
- This is syntax parsing only; name resolution and control-flow validation are later passes.