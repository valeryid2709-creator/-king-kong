# Front-end pipeline

The front end is assembled in `frontend.zig`.

## Pipeline

1. `lexer.tokenize` scans source and produces byte-span tokens.
2. `parser.parse` builds top-level function declarations with typed parameter ranges and optional return-type spans.
3. For each successfully parsed function, the front end extracts its body token range and appends a synthetic EOF token.
4. `statements.parse` builds a statement tree for the function body.
5. `symbols.analyzeWithSignature` registers typed parameters, resolves local variable references in source order, and checks known return expressions against the declared return type.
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
- Known argument types are checked for literals, numeric/boolean operators, calls with declared return types, and identifiers resolved to local variables or parameters; known mismatches are rejected.
- Local initializers infer primitive types from literals, identifiers, unary expressions, and supported binary expressions.
- Explicit local annotations are checked against the inferred type when it is known.
- Arithmetic requires numeric operands; relational operators require numbers; logical operators require booleans; equality requires matching known operand types.
- `if` and `while` conditions must be boolean whenever their type can be inferred.
- Function-call expressions still produce an unknown type in local symbol inference; call-result propagation into local declarations remains pending.
- Annotated return expressions are checked against inferred local and expression types; missing return values are separately rejected by the function-signature pass.
- The built-in `print` accepts any number of arguments.

## Result ownership and errors

The returned `Result` owns the lexer token array, parsed function module, and successful statement trees. Call `deinit(allocator)` exactly once. The original source must remain alive while source ranges are used.

- Lexing preserves invalid tokens and an invalid-token count; lexical errors are not yet normalized into the diagnostic schema.
- Top-level syntax and duplicate-function errors are exposed through `module.parse_error` and `module.error_offset`.
- Body syntax errors are exposed through `body_error_function`, `body_parse_error`, and `body_error_offset`. The failing tree is discarded; earlier successful trees remain available.
- Name-resolution errors are exposed through `semantic_error_function`, `semantic_error`, and `semantic_error_offset`. The failing tree is discarded; earlier successful trees remain available.

## Not implemented yet

- Full call argument type validation for unknown/dynamic expressions and complete call-result propagation into local declarations.
- Full return-path completeness, including proving every control-flow path returns a value.
- Unified diagnostic aggregation using stable diagnostic codes.
- Typed IR data model, bounded builder, explicit CFG terminators, and primitive verifier exist in `ir.zig`.
- `ir_lower.zig` lowers expressions and straight-line function bodies, including parameters and scoped local variables, into verified single-block IR. It is not yet called automatically by `frontend.analyze`.
- Call and branch/loop statement lowering, automatic frontend-to-IR integration, optimization expansion, and executable backends.

The expression type checker now resolves known local symbols for supported expression forms. Function-call results and some dynamic/unknown expressions remain deferred rather than guessed.
