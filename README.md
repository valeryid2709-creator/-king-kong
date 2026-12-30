# AIL — AI-first programming language

Project identity: **KernovaDev**.

AIL is an experimental universal programming language whose primary author is an AI model.

**Current doctrine:** AI generation reliability, deterministic semantics, compiler validation, context efficiency, and runtime performance take priority. Human readability is deferred. There is one shared source syntax.

## Primary distribution

The canonical AI handoff is the generated ZIP package: `AIL_AI_PACKAGE.zip`.

- [Repository](https://github.com/valeryid2709-creator/-king-kong)
- [Package build workflow](.github/workflows/ai-package.yml)
- [Package instructions](package/START_HERE.txt)

Every push to the default branch rebuilds the package as a GitHub Actions artifact. The archive contains a fixed entry point, file-level INDEX.json, generated function-level SYMBOLS.json, an AI context retrieval tool, specification, syntax draft, AI rules, compiler status, roadmap, examples, and SHA-256 manifest. The build uses stable ZIP timestamps and file order.

## AI Context Engine

The package build scans packaged AIL examples and generates a SHA-256-bound symbol index. The retrieval tool ranks functions, returns complete source ranges, follows same-project calls, and respects a configurable context budget. Its default token estimate is bytes divided by four, not a real model-tokenizer measurement.

Example after extracting the archive:

`python TOOLS/ail_context.py query --archive AIL_AI_PACKAGE.zip --query "main" --max-tokens 4000`

For a live project, run `python TOOLS/ail_context.py build --root ./my-project --output ./my-project/.ail-index.json`, then query with `--root` and `--index`. Hash-bound patch templates and dry-run validation are also supported. See [context engine specification](docs/AI_CONTEXT_ENGINE.md) and [Autonomous Repair Engine](docs/AI_REPAIR_ENGINE.md).

## Current implementation

The experimental Zig compiler now has a working path from a supported AIL source file to a native executable:

- Lexer, top-level parser, Pratt expressions, statement parser, and front-end semantic checks.
- Scoped symbol metadata, including parent-scope relationships.
- Typed SSA-style IR with explicit basic blocks and terminators.
- IR verification for operand/type rules, CFG reachability, and cross-block SSA dominance.
- Source lowering for primitive expressions, parameters, local variables, returns, `if/else`, and `while`.
- Optimizers: constant folding, constant-branch CFG pruning, and SSA-aware dead-code elimination.
- C99 source backend for the implemented IR subset, including builtin `print`.
- Zig command-line compiler and Python build driver.

Build and run the examples from the repository root:

`python tools/build_native.py examples/hello.ail -o hello`

`./hello`

The build requires Zig 0.14.1 and a host C99 compiler (`cc`, GCC, or Clang). CI builds and executes the Hello, control-flow, primitive-type, and string-equality examples.

AIL is **still experimental and incomplete**. User-defined function calls, assignments, phi nodes, a complete type system, ownership/effect analysis, and a direct native backend are not implemented. The current native build works by emitting C99 and invoking the host C compiler; it is not yet a Rust-equivalent compiler. The compiler CI workflow is the verification source; do not infer passing status from source code alone.

## Implementation split

- Zig: compiler, semantic analysis, IR, optimizer, runtime-critical code, backends.
- Python: AI tooling, orchestration, tests, benchmarks, deterministic ZIP packaging.
- Python is not intended as a required runtime dependency for compiled AIL programs.

## Evidence policy

Token savings and performance improvements are hypotheses until measured against equivalent tasks, named model tokenizers, correctness criteria, repair iterations, runtime, memory, and binary size.


The experimental AI repair engine runs configured project checks, emits machine-readable repair requests with relevant source context, applies hash-bound multi-file proposals, and rolls back changes when validation fails. See [repair engine documentation](docs/AI_REPAIR_ENGINE.md).
