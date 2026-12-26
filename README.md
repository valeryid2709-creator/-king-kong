# AIL — AI-first programming language

AIL is an experimental universal programming language designed for AI-assisted software development.

**Core idea:** one syntax for humans and AI. No separate human/AI source modes.

## Current status

The first compiler front-end components now exist in Zig:
- Lexer with source-range tokens and explicit invalid tokens.
- Structural parser producing compact function-declaration AST nodes.
- Typed parameter and optional return-type syntax.
- Source-offset to line/column diagnostic mapping.
- GitHub Actions tests pinned to Zig 0.14.1.

This is an early front-end milestone, not a usable general-purpose compiler yet. Function bodies are currently retained as token ranges; statements, expressions, semantic analysis, IR, and code generation remain future work.

## Design decisions

- Project name: AIL
- Primary goal: AI-first development
- Scope: universal programming language
- Priority: AI efficiency first, with simple and predictable syntax
- One shared source syntax for humans and AI
- Gradual syntax with static type checking
- Compiler/core implementation: Zig
- Support tooling and prototypes: Python
- Python is not intended to be a required runtime dependency for compiled AIL programs

## Start here

1. [Architecture and core specification](docs/CORE_SPEC.md)
2. [Provisional syntax](docs/SYNTAX_DRAFT.md)
3. [Lexer contract](compiler/LEXER.md)
4. [Parser and AST contract](compiler/PARSER.md)
5. [AI contributor rules](AI_RULES.md)
6. [Roadmap](ROADMAP.md)
7. [Hello AIL example](examples/hello.ail)

## Important

Token savings and performance improvements are goals, not proven claims. They must be measured with reproducible benchmarks against equivalent tasks and named model tokenizers.

AIL is experimental. Syntax and semantics may change before version 0.1 is frozen.
