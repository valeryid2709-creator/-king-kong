# Typed IR: current implementation contract

STATUS=FOUNDATION_IMPLEMENTED
VERSION=0.1
SCOPE=IR_DATA_MODEL_BUILDER_AND_VERIFIER
NOT_YET=SOURCE_LOWERING_OPTIMIZATION_BACKENDS_DOMINANCE_ANALYSIS

## Purpose

The typed intermediate representation (IR) is the compiler's syntax-independent boundary between semantic analysis and optimization/code generation. Surface AST nodes and source token indices must not become backend opcodes.

## Data model

- A function owns a flat instruction array, a flat operand array, and an ordered array of basic blocks.
- Every produced value has a stable function-local SSA-style ValueId and one concrete primitive Type.
- Each instruction records its opcode, optional result, result type, operand range, tagged payload, and original source byte span.
- Basic blocks own contiguous instruction ranges and exactly one terminator.
- Terminators are explicit: unconditional branch, conditional branch, return, or trap.
- Conditional branches consume boolean values.
- Function return type is checked against every return terminator.
- Local storage and function calls are explicit operations. Local IDs and function indices are numeric references, not source-name strings.

## Builder contract

`Builder.init` allocates fixed capacities for instructions, operands, and blocks. Capacity exhaustion returns `IrCapacityExceeded`; it never silently drops data. Add a block before emitting instructions. Instructions are appended to the current block. A block can be terminated exactly once. `finish` transfers owned arrays into a Function; the caller must eventually call `Function.deinit`.

The builder deliberately uses bounded preallocation rather than hidden growth. The future lowering pass can size capacities from AST/token counts and report a deterministic capacity error if its estimate is insufficient.

## Verifier guarantees

The verifier currently checks:
- every instruction belongs to one contiguous block range;
- every block has a terminator;
- operand ranges are within the operand table;
- every operand refers to an earlier defined value;
- SSA result IDs are contiguous and unique;
- arithmetic, comparison, logical, unary, and equality operations obey primitive type rules;
- local loads/stores have the required payload and operand shape;
- conditional branch targets exist and their condition is boolean;
- branch targets exist;
- return values match the function return type.

`ir_verify.zig` adds a second verification pass for entry reachability and classical iterative SSA dominators. It rejects unreachable blocks and cross-block uses whose definitions do not dominate their use. Phi-node correctness, ownership transitions, effect legality, and source-AST equivalence remain unverified. Forward uses are rejected. `ir_lower.zig` now lowers literal, unary, and supported binary expression ASTs into verified single-block IR functions. Resolved identifiers now lower to typed local loads using the lexical scope-parent graph. Functions lower parameters, local declarations, expression statements, returns, if/else branches, and while loops into verified CFG IR. The `compile.zig` pipeline integrates front-end analysis with per-function lowering, then automatically runs constant folding and SSA dead-code elimination. It reports the number of folded expressions and removed instructions. Calls, phi nodes, and The first C99 source backend now emits primitive operations, locals, parameters, calls to builtin print, labels, branches, and returns. It emits source, not a native executable; user-defined calls and phi nodes remain unsupported.

## Opcode families

- Constants and inputs: `constant`, `parameter`
- Local storage: `local_load`, `local_store` (parameter values are explicit inputs, then stored into their local slots)
- Unary: `negate`, `logical_not`
- Numeric: `add`, `subtract`, `multiply`, `divide`
- Comparisons: `less`, `less_equal`, `greater`, `greater_equal`, `equal`, `not_equal`
- Boolean: `logical_and`, `logical_or`
- Calls and expression disposal: `call`, `discard`; the built-in `print` uses the reserved function ID `u32.max`.

Call arguments are represented by a contiguous range in the function operand table. A call's function payload is a module function index; signature validation remains a responsibility of semantic analysis and the future IR verifier integration.

## Next implementation gates

1. Extend CFG verification with phi-node correctness, loop-carried values, and more precise unreachable-block policy.
2. SSA-aware dead-code elimination is implemented: observable stores/calls and terminator inputs are roots; unused pure computations are removed and surviving values are renumbered.
2. Constant folding is implemented in `ir_opt.zig` for literal arithmetic, comparisons, and boolean operators; division by zero is left unchanged.
3. Lower parsed expressions into typed instructions using resolved symbol IDs.
4. Lower blocks, if/else, loops, and returns into explicit CFG edges.
6. Verify source-level return-path completeness against generated terminators.
7. Add ownership/effect metadata and verifier rules.
8. Extend correctness-preserving optimization passes.
9. Feed verified IR into a real executable backend.

A module is not considered IR-lowered until all accepted source functions have verified IR and every unsupported construct is rejected with a source diagnostic.
