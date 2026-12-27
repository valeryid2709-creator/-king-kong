# Front-end and compilation status

STATUS=EXPERIMENTAL_RESTRICTED_SUBSET
SOURCE=AIL
COMPILER=ZIG_0.14.1
NATIVE_PATH=AIL_TO_TYPED_IR_TO_OPTIMIZED_CFG_TO_C99_TO_HOST_CC

## Implemented pipeline

1. `lexer.tokenize` scans UTF-8 source bytes and emits compact tokens with half-open byte spans. Invalid tokens remain explicit.
2. `parser.parse` accepts top-level `project`/`use` metadata followed by function declarations. It validates function names, parameter syntax, optional return annotations, and balanced bodies.
3. `statements.parse` builds a flat node array with linked child/sibling relationships for blocks, local declarations, returns, expression statements, `if/else`, and `while`.
4. `symbols.analyzeWithSignature` registers parameters, resolves lexical scopes and local references in source order, infers supported primitive types, checks known initializer/condition/return mismatches, and rejects duplicate or unknown names.
5. `function_calls.validate` checks call targets, argument counts, known argument types, annotated return mismatches, and missing values in annotated returns. `print` is a variadic builtin.
6. `compile.compileSource` lowers each accepted function into typed IR, verifies it, folds constants, prunes constant CFG branches, removes dead pure instructions, and emits C99.
7. `tools/build_native.py` builds the Zig compiler and invokes a host C99 compiler to create an executable.

## Implemented semantic subset

- Primitive types: `number` (f64), `string`, and `boolean`.
- Typed function parameters and optional return annotations.
- Local `let`, `const`, and `var` declarations with supported inference and annotation checks.
- Standalone expression statements are checked for known primitive operand mismatches.
- Lexical nested scopes, shadowing, parent-scope reads, duplicate-name rejection, and use-before-declaration rejection.
- Arithmetic, comparisons, equality, boolean operators, unary minus, and logical not for supported primitive operands.
- Boolean `if/else` and `while` control flow.
- Function declaration lookup, argument-count checking, and known primitive argument-type checking.
- Builtin `print` with zero or more arguments.
- Source-to-typed-IR lowering for the subset above, followed by IR and CFG verification.
- Host-native smoke-tested output for Hello, primitive values, branches, and loops.

## Explicit limitations

- User-defined function calls are checked by the front end but are not lowered or emitted by the backend.
- Function return-path completeness is not fully proven for all control-flow paths.
- Function-call results are not fully propagated through local-variable inference.
- Unknown/dynamic expression types are not accepted as proof of compatibility; some unresolved cases are deferred and must not be described as fully type-checked.
- Assignment statements, phi nodes, aggregates, generics, modules/import resolution, ownership/borrowing, effects, concurrency, and standard libraries are not implemented end to end.
- The standalone `typecheck.zig` module is a limited expression checker; integrated symbol-aware checks currently live in `symbols.zig` and `function_calls.zig`.
- Diagnostic data types and stable code reservations exist, but compiler stages do not yet emit one unified structured diagnostic stream.
- The native path emits C99 and delegates machine-code generation/linking to the host C compiler. It is not a direct machine-code backend and has not been validated on ARM devices.

## Ownership and memory

`Result.deinit(allocator)` releases its owned token array, parsed module, statement trees, resolved symbols, and scope-parent arrays. The original source buffer must remain alive while source spans are used. Call each owning result's `deinit` exactly once.

## Newline rule

In the current statement parser, a newline ends an expression at parenthesis depth zero. Newlines inside parentheses do not end the expression. This is an intentional v0 grammar constraint; do not describe newlines as universally insignificant.


## User-defined function calls

The compiler now lowers user-defined calls into module-indexed typed IR. Supported call sites include:
- calls used as local initializers;
- calls nested inside arithmetic and other supported expressions;
- calls nested as arguments to other calls;
- non-void calls in return expressions;
- void calls as expression statements;
- forward references and recursion.

Argument counts and known primitive argument types are checked against function declarations. Non-void callees need an explicit return annotation so callers have a stable return type. The C99 backend emits module-wide prototypes before function bodies and validates call argument/result signatures again during code generation.

This remains a restricted primitive function system: no overloads, closures, function values, indirect calls, variadic user functions, or cross-module imports.
