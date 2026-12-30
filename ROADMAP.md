# AIL Roadmap

## Phase 0 — AI-first language and architecture
- [x] AI-only product direction
- [x] Single canonical syntax
- [x] Gradual syntax with mandatory static checking
- [x] Deterministic ZIP as primary AI handoff
- [x] Rust-inspired ownership design baseline documented
- [x] AI generation and runtime optimization separated into measurable budgets
- [ ] Freeze lexical rules
- [ ] Decide numeric types and conversions
- [ ] Formalize error propagation and concurrency

## Phase 1 — First compiler slice
- [x] Zig lexer with source positions and tests
- [x] Top-level function parser and compact declaration AST with tests
- [x] Function-body statement parser (blocks, variables, return, if, while, expression statements)
- [x] Stable diagnostic data structure and source-location mapping
- [ ] Unified diagnostic emission from all compiler stages
- [x] End-to-end source-to-verified-IR pipeline for supported functions
- [x] First executable example / runnable compiler command (CI builds and runs Hello AIL and control-flow smoke tests)

## Phase 2 — Static semantics
- [x] Lexical symbol table and nested scope resolution
- [x] Function parameter binding
- [x] End-to-end user-defined calls with typed arguments, return values, void statements, forward references, and native execution
- [x] Duplicate local declaration checks
- [x] Unknown local identifier checks
- [x] Standalone expression type inference/checking
- [ ] Complete type checking with local symbols and annotations (primitive expressions and user-function argument/return signatures are checked; broader inference remains)
- [x] Duplicate top-level function name validation
- [x] Function existence and argument-count validation
- [x] Function argument type validation for supported primitive calls (literal/operator/call-result and resolved local-variable checks)
- [ ] Complete return/control-flow validation (annotated return-expression mismatches, missing return values, and reachable fallthrough on typed functions are checked; broader path-sensitive flow analysis remains pending)
- [ ] Ownership and borrow checker
- [x] Negative tests for duplicate names, unknown functions, and wrong argument counts
- [ ] Broader negative tests across the integrated pipeline

## Phase 3 — AI tooling and ZIP context engine
- [x] Deterministic ZIP builder and SHA-256 manifest
- [x] Machine-readable ZIP index with file roles, priorities, and dependency edges
- [x] Generated function-level symbol index with UTF-8 byte/line ranges and source hashes
- [x] Query-based context retrieval with ranked symbol matches
- [x] Same-project function-call dependency expansion
- [x] Context budget enforcement with explicit omission reporting
- [x] Stale source-index detection before retrieval
- [x] Hash-bound targeted patch format with line-range checks
- [x] Stale-patch detection using whole-file and target-range SHA-256
- [x] Dry-run validation and atomic single-file patch application
- [x] Configurable validation runner with bounded timeouts and machine-readable results
- [x] Diagnostic/context repair-request generation for failing projects
- [x] Hash-bound multi-file proposal preflight and path confinement
- [x] Transactional patch application with validation-triggered rollback
- [ ] Compiler-native source-span diagnostic integration and automatic AI retry orchestration
- [ ] Tokenizer-specific context and repair benchmarks (requires target-model tokenizer and representative task corpus)

## Phase 4 — IR, optimization, and backends
- [x] Typed IR data model, bounded builder, explicit basic blocks and terminators, primitive verifier
- [x] Lower supported literal/unary/binary expressions into verified single-block typed IR
- [x] Lower straight-line functions with typed parameters, scoped local loads/stores, expression statements, and returns
- [x] CFG reachability and SSA dominance verifier
- [x] Lower if/else and while statements into explicit CFG blocks and loop backedges
- [x] Typed, control-flow-aware IR with explicit if/else and while CFG, module-indexed user function calls, and verified two-predecessor phi nodes
- [x] Two-predecessor SSA phi nodes with predecessor-edge verification and C99 edge assignments
- [ ] Generalized multi-predecessor phi construction and source-level SSA variable merging
- [ ] Ownership/effect metadata in IR
- [x] Typed IR local constant folding for numeric and boolean expressions
- [x] Compile pipeline automatically runs constant folding, constant-branch CFG pruning (including unreachable-predecessor removal and single-input Phi collapse), and SSA dead-code elimination
- [x] SSA-aware dead-code elimination with side-effect preservation and value renumbering
- [x] Interprocedural call-graph effect summaries and conservative dead pure-call elimination
- [x] Safe interprocedural constant evaluation for straight-line pure primitive functions with constant arguments
- [x] Bounded inlining of small pure linear-CFG functions with SSA/local remapping
- [x] Basic-block local load forwarding with SSA renumbering and verifier checks
- [x] Sparse conditional constant propagation with executable-edge tracking, two-input Phi lattice merging, constant materialization, and CFG pruning after constant Phi replacement
- [x] Basic-block common-subexpression elimination with commutative canonicalization and verifier checks
- [x] First C99 source backend for verified primitive IR and CFG
- [x] Compile pipeline emits C99 source for all lowered functions
- [x] Native executable build driver using Zig CLI plus a system C99 compiler
- [x] Runnable Hello AIL example smoke test in CI
- [ ] AArch64 build and device runtime tests
- [x] Host x86_64 native build and runtime smoke tests (Hello, primitive values, string equality, if/else, and while)
- [ ] ARMv7 feasibility decision
- [ ] WASM32 backend evaluation
- [ ] Runtime, memory, startup, binary-size, and energy benchmarks
- [ ] Compare AIL against Rust, Zig, C, and Python on equivalent workloads

The CFG dominator verifier stores sets in packed 64-bit words, reducing its quadratic matrix footprint by approximately 8x; a 130-block regression test crosses multiple word boundaries. A checkbox means the corresponding artifact exists and its tests have passed in CI, or a design artifact is explicitly documented. Documentation does not imply compiler support. A prototype host-native path exists through C99 generation and a system C compiler; this is not a direct machine-code backend and does not establish Rust-class performance. The language and compiler remain experimental and support only a restricted subset.
