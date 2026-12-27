# Typed IR and native compilation status

STATUS=EXPERIMENTAL_END_TO_END_SLICE
VERSION=0.3
PIPELINE=SOURCE_TO_TYPED_IR_TO_OPTIMIZED_CFG_TO_C99
NATIVE_BUILD=ZIG_COMPILER_PLUS_SYSTEM_C99_COMPILER

## Implemented pipeline

The current compiler pipeline is:

1. Lex and parse supported AIL function declarations and statements.
2. Resolve local symbols, nested lexical scopes, function declarations, and supported call signatures.
3. Lower supported expressions and statements into typed IR.
4. Build explicit basic blocks for if/else and while control flow.
5. Verify instruction types, SSA value ordering, branch targets, boolean conditions, returns, reachability, and cross-block dominance.
6. Fold literal numeric and boolean expressions.
7. Simplify branches whose conditions are known boolean constants and remove unreachable CFG blocks.
8. Remove unused pure computations while retaining observable stores and calls.
9. Emit C99 for the supported primitive IR subset.
10. Build a host-native executable with Zig for the AIL compiler and a system C99 compiler for generated code.

## IR model

- Function-local SSA-style ValueIds and explicit primitive types: void, number, string, boolean.
- Flat instruction and operand arrays.
- Explicit basic blocks and terminators: branch, conditional, return, trap.
- Source byte spans retained on instructions.
- Local storage and parameters represented as explicit IR instructions.
- Calls represented in IR with module function indices; builtin print and user-defined calls are lowered, verified against module signatures, and emitted by the C99 backend.

## Verification

The IR verifier checks:
- contiguous block instruction ranges and terminated blocks;
- operand ranges and definition-before-use;
- contiguous, unique SSA result IDs;
- opcode operand shapes and primitive type rules;
- local storage and parameter instruction shape;
- valid branch targets and boolean branch conditions;
- return value type consistency.

The control-flow verifier performs entry reachability and iterative dominator analysis. It rejects unreachable blocks and values used outside the blocks dominated by their definitions. Phi nodes are not implemented, so values from mutually exclusive branches cannot yet be merged.

## Optimization passes

- Constant folding for numeric arithmetic, comparisons, equality, and boolean operators.
- Constant branch simplification and unreachable basic-block pruning.
- SSA-aware dead-code elimination with value renumbering.
- Side-effect preservation for local stores and calls.
- Division by zero is not folded.

The compile pipeline runs these passes automatically and records folded constants, removed instructions, and removed blocks.

## Native backend and limitations

The current backend emits C99 source for primitive values, parameters, local slots, arithmetic, comparisons (including string-content equality via `strcmp`), boolean operations, CFG labels and branches, returns, builtin print, and typed user-defined calls. It emits forward declarations for all module functions, enabling forward references and recursion. The native build driver compiles the AIL compiler with Zig 0.14.1 and invokes a host C99 compiler on the generated source.

CI builds and runs Hello AIL, control-flow, primitive, string-equality, and user-function-call examples. Non-void functions must declare their return type for call-site typing; implicit return inference is not yet propagated across function boundaries. These tests establish a working experimental host-native slice, not a production-ready universal compiler.

Not yet supported end to end:
- phi nodes and branch-result merging;
- complete return-path analysis and a finalized error model;
- ownership/borrowing, aggregates, generics, modules, concurrency, and runtime libraries;
- direct native machine-code generation without the C intermediary;
- cross-compilation and real ARM/mobile runtime validation;
- performance, memory, startup, binary-size, and energy benchmarks.

A successful compilation means every accepted function in the supported subset has verified IR and generated C. Unsupported constructs must fail rather than be silently omitted.
