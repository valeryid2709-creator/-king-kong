# AIL AI + Runtime Optimization Architecture
VERSION=0.1-draft
STATUS=DESIGN_BASELINE
AUDIENCE=AI_COMPILER_AND_TOOLING_AGENTS

## 0. Authority
This document records engineering direction, not implemented capability. Every feature requires code and tests. Every performance claim requires reproducible benchmarks. Correctness and safety invariants outrank token or runtime optimization.

AIL has two independent budgets:
- GENERATION_BUDGET: model tokens, context size, ambiguity, invalid generations, repair rounds.
- EXECUTION_BUDGET: CPU time, memory, allocations, startup time, binary size, energy, and compile time.

## 1. Product target
AIL is designed exclusively for AI-authored software. Human-oriented source readability is not a product requirement. The canonical distributable and AI handoff is one deterministic ZIP archive: a navigable machine-context package, not merely a compressed source folder.

Target application classes: systems software, games and engines, mobile applications, servers, developer tools, and WebAssembly modules.

## 2. Two-plane architecture
PLANE_A = ZIP -> BOOT -> INDEX -> TARGETED_CONTEXT -> PLAN -> PATCH -> VALIDATE -> REPAIR
- Stable file and symbol identifiers.
- Machine-readable index with roles, load priorities, and dependency edges.
- Load only sufficient context, but include all semantic dependencies.
- Patch by stable source ranges or symbol identity; reject stale ranges.
- Compiler diagnostics are structured machine interfaces.
- Python may orchestrate indexing, packaging, tokenizer measurements, test runs, adapters, and benchmark analysis.

PLANE_B = AIL_SOURCE -> LEX -> PARSE -> RESOLVE -> TYPECHECK -> OWNERSHIP_CHECK -> IR -> VERIFY_IR -> OPTIMIZE -> TARGET_BACKEND
- Zig implements compiler-critical components, IR, optimizer, runtime-critical code, and backends.
- Python is not a required dependency of compiled AIL programs.
- IR is independent of source syntax and carries explicit types, effects, ownership, and source mappings.

## 3. Memory and ownership baseline
DESIGN_STATUS=PROPOSED_FOR_IMPLEMENTATION
MEMORY_MODEL=STATIC_OWNERSHIP_WITH_INFERRED_BORROW_REGIONS
GC_DEFAULT=NO

Rust-inspired ownership is the default design, adapted for AI generation:
1. Primitive scalar values and explicitly Copy aggregates are copied by value.
2. Non-Copy owned values have one owner. Assignment, argument passing, and return transfer ownership unless the operation explicitly borrows.
3. A move invalidates the previous binding; use-after-move is a compile-time error.
4. Immutable borrows may alias. Mutable borrows are exclusive for the borrow region.
5. The compiler infers borrow regions and lifetime constraints where the result is unique. Ordinary cases do not require source-level lifetime annotations.
6. If inference is ambiguous or would weaken safety, compilation fails with a stable diagnostic; the AI must make ownership intent explicit.
7. Destruction is deterministic at the end of the owning scope, or at an earlier compiler-proven last use when observable behavior is preserved.
8. Cloning an owned resource is explicit; no hidden deep copy.
9. Arena/region allocation may be an explicit opt-in for short-lived object groups. It never silently replaces ordinary ownership.
10. Unsafe operations, if ever introduced, must be explicit, isolated, and outside the default safe subset.

This is a design baseline, not compiler support. The borrow checker, drop semantics, Copy rules, and region allocator are not implemented.

## 4. Typed IR contract
Each IR value carries a stable value ID, concrete type ID, definition/use references, ownership state (owned, borrowed-immutable, borrowed-mutable, copied), effect summary, source span, and originating symbol.

IR invariants:
- no unresolved names or implicit dynamic type holes;
- no invalid ownership transitions;
- explicit control-flow edges;
- preserved source-visible side effects;
- deterministic serialization for cache keys and AI diagnostics.

## 5. Optimization pipeline

Constant-branch simplification converts branches with known boolean conditions into direct jumps and prunes unreachable blocks while remapping SSA/block IDs. Dead-code elimination marks return/branch inputs and side-effecting stores/calls as roots, traces dependencies backward, removes unused pure instructions, compacts operands, and renumbers surviving SSA values. It verifies the IR before and after the rewrite.

The first typed-IR constant-folding pass and SSA-aware dead-code elimination now exist for numeric arithmetic, numeric comparisons, equality on known numeric/boolean constants, and boolean operators. It preserves value IDs and source spans, and deliberately leaves division by zero unchanged.
Initial deterministic pass candidates:
1. Constant folding and compile-time evaluation of pure expressions.
2. Local value numbering and common-subexpression elimination.
3. Copy propagation and dead-store elimination.
4. Dead-code elimination using control-flow reachability.
5. Inlining with bounded code-size and compile-time budgets.
6. Escape analysis and stack/region placement when lifetime proof permits.
7. Scalar replacement and allocation elimination.
8. Loop-invariant code motion and induction-variable simplification.
9. Bounds-check elimination only when statically proven safe.
10. Devirtualization and monomorphization where applicable.
11. SIMD/vectorization when legality and target support are proven.
12. Optional link-time and profile-guided optimization.

Each pass declares preconditions, preserved invariants, invalidated analyses, and deterministic diagnostics. No pass removes checks or changes observable behavior without proof. Optimization levels must be reproducible.

## 6. Device and backend targets
Initial target priority:
- AARCH64: primary modern ARM/mobile target.
- ARMV7: secondary compatibility target only if maintenance cost justifies it.
- X86_64: development and desktop target.
- WASM32: portable sandbox target after an executable backend exists.

Goals: low peak memory, predictable allocation, small binaries, fast cold start, efficient ARM code, bounded compiler memory, and optional CPU-specific tuning without breaking baseline compatibility. A target is supported only after a real build and runtime test on that target.

## 7. AI token and context optimization
- Measure with named tokenizer versions; character count is not a token metric.
- Store compact stable IDs and machine-readable metadata in the ZIP index.
- Separate bootstrap, specification, implementation status, examples, compiler source, and benchmarks.
- Every indexed file declares role, load priority, and dependencies.
- Retrieve by task and include semantic dependencies.
- Keep authoritative rules in one place; avoid duplicated explanations.
- Record input/output tokens, repair turns, correctness, and task completion.
- Do not shorten source at the expense of correctness or measured runtime.

## 8. Benchmark protocol
Compare equivalent workloads against Rust, Zig, C, and Python where relevant. Record exact source/compiler versions, target CPU/OS/ABI/build flags, compile time, peak compiler memory, runtime variance, peak resident memory, allocations, executable size, cold-start time, energy where measurable, correctness, and tokenizer/context/repair metrics.

Never claim "Rust-level", "faster", "smaller", or "more token-efficient" without reproducible results. Rust is a safety and performance reference, not a guarantee.

## 9. Implementation gates
GATE_1 integrated type checking and function signatures.
GATE_2 typed, control-flow-aware IR.
GATE_3 ownership checker and deterministic resource destruction.
GATE_4 interpreter or first executable backend.
GATE_5 baseline correctness-preserving optimizer.
GATE_6 native AArch64 and x86_64 builds.
GATE_7 indexed ZIP retrieval and tokenizer benchmarks.
GATE_8 reproducible performance, memory, binary-size, and repair-rate comparisons.

No gate is complete from documentation alone.
