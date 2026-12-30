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
5. Verify instruction types, SSA value ordering, branch targets, boolean conditions, returns, reachability, cross-block dominance, and edge-specific phi inputs.
6. Fold literal numeric and boolean expressions.
7. Simplify branches whose conditions are known boolean constants and remove unreachable CFG blocks.
8. Analyze interprocedural effects, evaluate eligible constant pure calls, inline bounded small pure calls, rerun local folding, and remove dead pure computations while retaining observable effects.
9. Run SCCP over executable CFG edges, merge Phi constants from executable predecessors, rewrite proven scalar constants, and prune newly unreachable CFG blocks.\n10. Emit C99 for the supported primitive IR subset.\n11. Build a host-native executable with Zig for the AIL compiler and a system C99 compiler for generated code.

## IR model

- Function-local SSA ValueIds and explicit primitive types: void, number, string, boolean.
- Two-input `phi` instructions at block entry, with each operand explicitly associated with one predecessor edge.
- Phi values are materialized by assignments on predecessor edges in the C99 backend; this also supports loop-carried values when the loop header has exactly two predecessors.
- Flat instruction and operand arrays.
- Explicit basic blocks and terminators: branch, conditional, return, trap.
- Source byte spans retained on instructions.
- Local storage and parameters represented as explicit IR instructions.
- Calls represented in IR with module function indices; builtin print and user-defined calls are lowered, verified against module signatures, and emitted by the C99 backend.

## Verification

The IR verifier checks:
- contiguous block instruction ranges and terminated blocks;
- operand ranges and definition-before-use, with edge-scoped forward references permitted only for phi operands;
- phi placement at block entry, exact two-predecessor coverage, incoming-edge identity, operand type agreement, and dominance at each incoming predecessor;
- contiguous, unique SSA result IDs;
- opcode operand shapes and primitive type rules;
- local storage and parameter instruction shape;
- valid branch targets and boolean branch conditions;
- return value type consistency.

The control-flow verifier performs entry reachability and iterative dominator analysis using packed 64-bit bitsets rather than a byte-per-pair matrix. This reduces dominator storage by approximately 8x while preserving the classical fixed-point solution, including CFGs spanning multiple machine words. Ordinary values must be defined in their use block or a dominating block. Each phi operand is checked against its own incoming predecessor: its definition must be in that predecessor or dominate it. The current phi form supports exactly two distinct predecessor edges; blocks with more incoming edges need a future generalized phi representation. CFG pruning preserves surviving two-input Phis and collapses them when only one incoming edge remains.

## Optimization passes

- Constant folding for numeric arithmetic, comparisons, equality, and boolean operators.
- Constant branch simplification and unreachable basic-block pruning.
- SSA-aware dead-code elimination with value renumbering, including phi operand dependency propagation.
- Phi-aware C99 edge lowering and CFG branch pruning that removes unreachable predecessors, collapses single-input Phi nodes, and remaps surviving block/value IDs.
- Interprocedural call-graph effect summaries with transitive `print` propagation.
- Dead-call elimination for unused, effect-free, non-recursive, loop-free functions; potentially diverging or unknown calls are retained.
- Interprocedural constant evaluation replaces calls with constants only when every argument is known and the callee is proven removable and consists of a single straight-line block of supported primitive operations and local loads/stores.
- The evaluator does not mutate shared callees, does not speculate across control flow or nested calls, and leaves division by zero and unknown values untouched.
- Sparse conditional constant propagation (SCCP) computes a scalar constant lattice across executable CFG edges, merges two-input Phi values only from executable predecessors, materializes proven numeric/boolean constants, and invokes CFG pruning to remove newly unreachable blocks.
- Basic-block common-subexpression elimination reuses identical pure arithmetic, comparison, and boolean expressions within one block, canonicalizes commutative operands, and resets its value table at CFG boundaries; Phi-bearing functions are skipped.
- Basic-block local load forwarding replaces a local_load with the most recent preceding local_store value in the same block; facts are reset at every block boundary and after calls, and Phi-bearing functions are conservatively skipped.
- Bounded inlining clones small, pure callees with a linear CFG into single-block callers. It flattens only unconditional block-to-next-block chains, remaps SSA values and local slots, and rejects conditional control flow, nested calls, Phi nodes, recursive/effectful targets, and bodies above 16 IR instructions. Total added instructions per caller are capped at max(8, twice the caller's original instruction count).
- Division by zero is not folded.

The compile pipeline computes module-wide call effects after lowering, uses the summaries to gate interprocedural constant evaluation and bounded inlining, reruns local constant folding, then runs effect-aware DCE. Calls are removable only when the callee and its entire call chain are effect-free and conservatively non-diverging; recursive functions, functions with CFG backedges, builtin print, and unknown targets are retained. The pipeline records folded constants, interprocedural constants, inlined calls, forwarded local loads, common expressions, SCCP scalar constants, SCCP-rewritten constants, executable blocks, removed instructions, and removed blocks. SCCP materializes proven numeric/boolean values (including constant Phi results), then invokes CFG simplification to prune newly unreachable branches where safe block remapping is possible.

## Native backend and limitations

The current backend emits C99 source for primitive values, parameters, local slots, arithmetic, comparisons (including string-content equality via `strcmp`), boolean operations, CFG labels and branches, two-input phi edge assignments, returns, builtin print, and typed user-defined calls. It emits forward declarations for all module functions, enabling forward references and recursion. The native build driver compiles the AIL compiler with Zig 0.14.1 and invokes a host C99 compiler on the generated source.

CI builds and runs Hello AIL, control-flow, primitive, string-equality, user-function-call, and interprocedural-constant examples. Non-void functions must declare their return type for call-site typing; implicit return inference is not yet propagated across function boundaries. These tests establish a working experimental host-native slice, not a production-ready universal compiler.

Not yet supported end to end:
- generalized phi nodes for more than two predecessor edges and automatic phi construction from source-level mutable-variable dataflow;
- complete return-path analysis and a finalized error model;
- ownership/borrowing, aggregates, generics, modules, concurrency, and runtime libraries;
- direct native machine-code generation without the C intermediary;
- cross-compilation and real ARM/mobile runtime validation;
- performance, memory, startup, binary-size, and energy benchmarks.

A successful compilation means every accepted function in the supported subset has verified IR and generated C. Unsupported constructs must fail rather than be silently omitted.
