# AIL CORE SPECIFICATION
VERSION=0.2.0-draft
STATUS=EXPERIMENTAL
TARGET=AI_GENERATED_PROGRAMS
PRIORITY=AI_GENERATION_EFFICIENCY
HUMAN_READABILITY=NON_GOAL_FOR_CURRENT_PHASE
SYNTAX_MODEL=ONE_SHARED_SOURCE_LANGUAGE
IMPLEMENTATION_CORE=ZIG
SUPPORT_TOOLING=PYTHON

## 1. Design objective
AIL is a universal programming language whose primary author is an AI model. The language and its tooling must minimize ambiguity, context required per task, invalid generations, repair iterations, and runtime cost. Human-friendly syntax is not a design constraint in this phase. Do not add English-like syntax or familiar conventions solely for human comfort.

## 2. Optimization targets
Optimize in this order:
1. Semantic determinism: equivalent input must have predictable meaning.
2. Generation reliability: grammar should be hard for models to misuse.
3. Validation efficiency: compiler diagnostics should identify exact failure locations and stable error codes.
4. Context efficiency: AI should retrieve only required specification sections, symbols, dependencies, and source ranges.
5. Runtime performance and resource efficiency.
6. Token efficiency, measured with named model tokenizers; never inferred from character count.
7. Human readability is deferred and must not override items 1-6.

## 3. Language constraints
- One canonical syntax; no separate AI and human modes.
- Static checking is mandatory. Inference is allowed only where rules are deterministic.
- Unknown/dynamic values must be explicit and bounded.
- No implicit behavior that changes meaning based on formatting or vague context.
- Every construct must have a formal grammar rule, semantic rule, diagnostics, and tests before it is considered implemented.
- Surface syntax is provisional until the parser and semantic tests enforce it.

## 4. Typing direction
Gradual syntax with static checking was selected. Inferred local types are allowed when unambiguous. Public interfaces should carry explicit signatures. Incompatible operations must be rejected before execution. Exact numeric types, conversions, generics, nullability, and inference boundaries remain unresolved.

## 5. Compiler pipeline
SOURCE -> LEX -> PARSE -> RESOLVE -> TYPECHECK -> VALIDATE -> IR -> OPTIMIZE -> BACKEND
The IR must be independent of surface syntax. Each stage must expose structured output suitable for machine consumption. A stage must not silently recover by changing program meaning.

## 6. AI-native project model
Build a compact index containing:
- module/file identifiers
- declarations and symbol IDs
- signatures and inferred/declared types
- imports and dependency edges
- source byte ranges
- diagnostics and test ownership
- public interfaces and change impact

AI workflow:
QUERY -> RETRIEVE_MINIMAL_CONTEXT -> PLAN -> PATCH -> VALIDATE -> DIAGNOSTIC_FEEDBACK -> REPAIR
Never send the whole repository when a verified smaller context is sufficient. Never omit dependencies that can change semantics.

## 7. Diagnostics contract
Diagnostics require stable machine codes, severity, file/module ID, byte start/end, optional related spans, and optional machine-applicable fix. Human prose is secondary; structured fields are authoritative. Diagnostics must be deterministic and suitable for automated repair loops.

## 8. Implementation split
Zig owns compiler, semantic analysis, IR, optimization, runtime-critical code, and backends. Python owns prototypes, orchestration, benchmarks, package generation, and AI adapters. Python must not be a required runtime dependency for compiled programs.

## 9. Evidence policy
No performance, token, correctness, or productivity claim is accepted without reproducible tests. Benchmarks must record model/tokenizer version, exact task, context, output, correctness criteria, repair count, runtime, memory, and binary size where applicable.

## 10. Unresolved semantics
Memory and ownership, error propagation, concurrency, generics, compile-time execution, module/package resolution, numeric widths/conversions, and backend selection remain open. Do not invent final semantics. Implement one vertical slice with tests before expanding the language.
