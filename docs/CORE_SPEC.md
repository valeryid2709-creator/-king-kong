# AIL Core Specification — 0.1.0-draft

## Purpose
AIL is an AI-first, universal programming language. One source syntax must be understandable to people and easy for AI systems to generate, inspect, modify, and validate. AIL is not Python with renamed keywords and is not a Zig wrapper.

## Principles
1. One language and one source syntax.
2. Predictable grammar with few special cases.
3. Human-readable identifiers; avoid cryptic abbreviations.
4. Static validation with gradual type annotation.
5. Precise diagnostics and deterministic formatting.
6. Compiler tooling exposes symbols, types, dependencies, and source ranges.
7. AI tools make small, reviewable patches instead of rewriting whole files.
8. No claimed token or speed improvements without benchmarks.

## Typing model
Decision: gradual syntax with static checking.

```ail
count = 12
name: string = "Alex"
ratio: number = 0.75
```

Local variables may omit annotations when the compiler can infer their types. Explicit annotations are supported and recommended for public APIs. The compiler must reject incompatible assignments before execution. Unknown/dynamic values must be represented explicitly; they must not silently disable type checking across the program.

Exact numeric types, conversions, generics, nullability, and inference boundaries remain undecided.

## Provisional syntax
```ail
project "Example"

use graphics
use physics

entity Player {
    speed: number = 5
    position = vec2(0, 0)

    fn update() {
        move(right * speed)
    }
}

fn main() {
    player = Player()
}
```

This is a syntax sketch, not a frozen grammar. In particular, `entity` may become a library-level convention rather than a core keyword.

## Compiler pipeline
AIL source -> lexer -> parser -> AST -> name/scope resolution -> type inference and checking -> semantic validation -> IR -> optimization -> backend.

The IR must be independent of surface syntax. Initial execution may use a small interpreter or an early backend. WebAssembly and native output are candidates; neither is promised until implemented.

## Implementation split

### Zig core (planned)
- Lexer and parser
- Semantic analysis and type checking
- Intermediate representation
- Code generation
- Runtime-critical components

### Python tools (planned)
- Prototypes and experiments
- AI workflow tools and adapters
- Test orchestration and benchmark scripts
- Documentation generation and developer utilities

Python should not be required to launch ordinary compiled AIL programs. Zig and Python are implementation tools, not syntax templates for AIL.

## AI project intelligence
The compiler/tooling should build an index of files, modules, symbols, signatures, imports, dependencies, public interfaces, source ranges, diagnostics, and test results.

Future operations: find a symbol; retrieve its signature and relevant docs; inspect callers/dependencies; retrieve only necessary source ranges; apply a targeted patch; detect stale patches; run validation and return structured diagnostics.

The goal is to reduce unnecessary context while preserving correctness. The model must receive all context that materially affects the change.

## Diagnostics
Each diagnostic should expose a stable code, severity, message, file, start/end positions, optional related locations, and optional suggested fix.

## Unresolved decisions
Do not silently invent final rules for memory ownership/allocation, error handling, async/concurrency, object/entity/component model, generics, compile-time execution, package management, numeric widths/conversions, or the first production backend. Propose alternatives, document trade-offs, and add tests before freezing a decision.
