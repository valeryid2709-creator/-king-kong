# AIL — AI-first programming language

AIL is an experimental universal programming language whose primary author is an AI model.

**Current doctrine:** AI generation reliability, deterministic semantics, compiler validation, context efficiency, and runtime performance take priority. Human readability is deferred. There is one shared source syntax.

## Primary distribution

The canonical AI handoff is the generated ZIP package: `AIL_AI_PACKAGE.zip`.

- [Repository](https://github.com/valeryid2709-creator/-king-kong)
- [Package build workflow](.github/workflows/ai-package.yml)
- [Package instructions](package/START_HERE.txt)

Every push to the default branch rebuilds the package as a GitHub Actions artifact. The archive contains a fixed entry point, specification, syntax draft, AI rules, compiler status, roadmap, example, and SHA-256 manifest. The build uses stable ZIP timestamps and file order.

## Current implementation

An experimental Zig front end currently contains:
- Lexer and source-range tokens.
- Top-level function parser.
- Pratt expression parser.
- Statement parser for declarations, returns, blocks, `if/else`, and `while`.
- Initial expression type checker.
- Initial declaration/scope collector.
- Integrated source-file front-end pipeline.
- Byte-based source location mapping.

This is **not** a complete executable language. Name resolution, complete type/semantic validation, IR, optimization, runtime, and code generation remain incomplete. The compiler CI workflow is the verification source; do not infer passing status from source code alone.

## Implementation split

- Zig: compiler, semantic analysis, IR, optimizer, runtime-critical code, backends.
- Python: AI tooling, orchestration, tests, benchmarks, deterministic ZIP packaging.
- Python is not intended as a required runtime dependency for compiled AIL programs.

## Evidence policy

Token savings and performance improvements are hypotheses until measured against equivalent tasks, named model tokenizers, correctness criteria, repair iterations, runtime, memory, and binary size.
