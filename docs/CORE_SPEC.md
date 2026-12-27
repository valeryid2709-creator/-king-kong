# AIL CORE SPECIFICATION
VERSION=0.3.0-draft
STATUS=EXPERIMENTAL
TARGET=AI_GENERATED_PROGRAMS_ONLY
PRIMARY_DISTRIBUTION=DETERMINISTIC_AI_ZIP
PRIORITY=AI_GENERATION_AND_EXECUTION_EFFICIENCY
HUMAN_READABILITY=NON_GOAL
SYNTAX_MODEL=ONE_CANONICAL_LANGUAGE
IMPLEMENTATION_CORE=ZIG
SUPPORT_TOOLING=PYTHON
RUNTIME_GOAL=RUST_CLASS_PERFORMANCE_REFERENCE
DEVICE_TARGETS=AARCH64,ARMV7,X86_64,WASM32

## 1. Design objective
AIL is exclusively designed for AI-authored software. Minimize ambiguity, context required per task, invalid generations, repair iterations, runtime cost, memory use, startup time, and binary size. Human-friendly syntax must not override correctness or measured efficiency.

The main distributable and AI handoff is one deterministic ZIP containing startup instructions, a machine-readable index, specifications, implementation status, examples, compiler sources, and validation instructions.

## 2. Dual optimization targets
AIL has two separate optimization targets:
1. AI generation: semantic determinism, generation reliability, validation efficiency, minimal relevant context, measured tokenizer cost, and fewer repair iterations.
2. Execution: CPU performance, memory use, allocation behavior, startup time, binary size, and device energy use.

Correctness and safety invariants outrank both. Never infer token savings from character count or runtime gains from design intent.

## 3. Language constraints
- One canonical syntax; no separate AI and human modes.
- Static checking is mandatory. Inference is allowed only where rules are deterministic.
- Unknown/dynamic values must be explicit and bounded.
- No implicit behavior that changes meaning based on formatting or vague context.
- Current v0 statement parsing treats newlines at parenthesis depth zero as statement boundaries; newlines inside parentheses are ignored. Semicolons are not supported. This limitation is explicit and must not be described as whitespace-insensitive syntax.
- Every construct needs a grammar rule, semantic rule, diagnostics, and tests before implementation status is granted.
- A draft grammar must match the actual parser's statement-boundary behavior; contradictory examples or rules are specification defects.
- Unsupported features must be rejected, not silently approximated.

## 4. Typing direction
Gradual syntax with static checking was selected. Inferred local types are allowed when unambiguous. Public interfaces should carry explicit signatures. Incompatible operations must be rejected before execution. Exact numeric types, conversions, generics, nullability, and inference boundaries remain unresolved.

## 5. Compiler pipeline
SOURCE -> LEX -> PARSE -> RESOLVE -> TYPECHECK -> OWNERSHIP_CHECK -> VALIDATE -> TYPED_IR -> VERIFY_IR -> OPTIMIZE -> TARGET_BACKEND
The implemented compiler slice includes a bounded typed SSA-style IR builder; primitive instruction/type verification; CFG reachability and dominance checks; source lowering for parameters, locals, returns, if/else, and while; constant folding; constant-branch CFG pruning; SSA-aware dead-code elimination; a C99 source backend; and a CLI/native build driver. The host C compiler turns generated C99 into a host executable. This is a working prototype for a restricted subset, not a production or direct machine-code backend. User-defined calls, phi nodes, complete type/ownership/effect analysis, and broader runtime semantics remain pending. Every stage must expose structured output. No stage silently changes program meaning.

## 6. Memory and runtime direction
The design baseline is Rust-inspired static ownership with compiler-inferred borrow regions, explicit cloning, deterministic destruction, and no default garbage collector. Copy values are copied; owned non-Copy values move; immutable borrows may alias; mutable borrows are exclusive. Ambiguous ownership is rejected rather than guessed. This design is documented in OPTIMIZATION_ARCHITECTURE.txt and is not implemented yet.

Rust is a safety and performance reference, not a performance guarantee. AIL must establish reproducible results.

## 7. AI-native project and ZIP model
The ZIP package contains a machine-readable INDEX.json. Every indexed file has a stable ID, role, load priority, and dependency list. The AI reads bootstrap and index first, then retrieves only task-relevant specification, source, and dependencies.

AI workflow:
BOOT -> INDEX -> QUERY -> RETRIEVE_MINIMAL_CONTEXT -> PLAN -> PATCH -> VALIDATE -> DIAGNOSTIC_FEEDBACK -> REPAIR

## 8. Device and backend targets
Target priority: AArch64 first, ARMv7 as a conditional secondary target, x86_64 for development/desktop, and WASM32 after an executable backend exists. Goals include low peak memory, small binaries, fast cold start, predictable resource use, and minimal runtime dependencies. A target is supported only after it builds and passes runtime tests on that target.

## 9. Implementation split
Zig owns compiler, semantic analysis, typed IR, ownership analysis, optimizer, runtime-critical code, and backends. Python owns orchestration, package/index generation, tokenizer benchmarks, test orchestration, benchmark analysis, and AI adapters. Python is not a required runtime dependency.

## 10. Diagnostics contract
Diagnostics require stable machine codes, severity, file/module ID, byte start/end, optional related spans, and optional machine-applicable fix. Structured fields are authoritative and deterministic.

## 11. Evidence policy
No performance, token, correctness, or productivity claim is accepted without reproducible tests. Record model/tokenizer version, exact task, context, output, correctness criteria, repair count, runtime, memory, binary size, target, and compiler version where applicable.

## 12. Unresolved semantics
Exact numeric widths/conversions, error propagation, concurrency, generics, compile-time execution, module/package resolution, and backend selection remain open. The ownership baseline requires a formal grammar, checker, diagnostics, and tests before implementation.
