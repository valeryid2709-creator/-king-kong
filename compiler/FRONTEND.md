# Front-end pipeline

The front end is assembled in `frontend.zig`.

## Pipeline

1. `lexer.tokenize` scans source and produces byte-span tokens.
2. `parser.parse` builds top-level function declarations with typed parameter ranges and optional return-type spans.
3. For each successfully parsed function, the front end extracts its body token range and appends a synthetic EOF token.
4. `statements.parse` builds a statement tree for the function body.
5. `symbols.analyzeWithParameters` registers function parameters in the root lexical scope and resolves local variable references in source order.
6. `function_calls.validate` checks calls against declared top-level functions; `print` is recognized as a variadic built-in.

## Verified semantic behavior

- Duplicate top-level function names are rejected at the second declaration.
- Function parameters are visible throughout the function body.
- Local `let`/`const` declarations are registered in lexical scopes and symbol records retain primitive type metadata.
- Duplicate declarations in the same scope are rejected.
- Nested blocks can read declarations from parent scopes; sibling blocks have independent scopes.
- References to unknown identifiers are rejected.
- References before a local declaration are currently rejected as unresolved names.
- Function-call targets are skipped by local variable resolution and checked by the function-signature pass.
- Calls to undeclared functions are rejected.
- Calls with incorrect argument counts are rejected.
- Known argument types are checked for literals, numeric/boolean operators, and calls with declared return types; known mismatches are rejected.
- Primitive literal initializers infer `number`, `string`, or `boolean`; explicit local annotations are checked against known literal types.
- Full expression-based local inference and identifier-derived argument type propagation remain unresolved, so unknown inferred types are not yet rejected.
- The built-in `print` accepts any number of arguments.

## Result ownership and errors

The returned `Result` owns the lexer token array, parsed function module, and successful statement trees. Call `deinit(allocator)` exactly once. The original source must remain alive while source ranges are used.

- Lexing preserves invalid tokens and an invalid-token count; lexical errors are not yet normalized into the diagnostic schema.
- Top-level syntax and duplicate-function errors are exposed through `module.parse_error` and `module.error_offset`.
- Body syntax errors are exposed through `body_error_function`, `body_parse_error`, and `body_error_offset`. The failing tree is discarded; earlier successful trees remain available.
- Name-resolution errors are exposed through `semantic_error_function`, `semantic_error`, and `semantic_error_offset`. The failing tree is discarded; earlier successful trees remain available.

## Not implemented yet

- Full call argument type validation, including local identifier type propagation.
- Type-checking local initializers against annotations.
- Binding identifier expressions to symbol types.
- Return type and control-flow validation.
- Unified diagnostic aggregation using stable diagnostic codes.
- IR generation, optimization, and executable backends.

The standalone expression type checker is not yet fully integrated with symbol information. The signature pass performs conservative type checks for known expression forms; unknown identifier types are deferred rather than guessed.
