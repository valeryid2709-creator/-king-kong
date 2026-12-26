# AIL — AI-first programming language

AIL is an experimental universal programming language designed for AI-assisted software development.

**Core idea:** one syntax for humans and AI. No separate human/AI source modes.

## Current status

A first integrated compiler front end exists in Zig:
- Lexer with source-range tokens, comments, strings, operators, and explicit invalid tokens.
- Top-level function parser with typed parameters and optional return types.
- Expression parser with precedence, unary operators, grouping, and nested calls.
- Statement parser for declarations, returns, blocks, `if/else`, and `while`.
- Initial expression type checker for literals and operators.
- Initial lexical-scope declaration collector with duplicate-declaration diagnostics.
- Integrated pipeline that parses a source file and each function body.
- Byte-based source location mapping and GitHub Actions tests pinned to Zig 0.14.1.

This is an experimental front end, not a usable general-purpose compiler yet. Name resolution, complete semantic checking, IR, optimization, runtime, and code generation remain incomplete.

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
5. [Integrated front-end pipeline](compiler/FRONTEND.md)
6. [AI contributor rules](AI_RULES.md)
7. [Roadmap](ROADMAP.md)
8. [Hello AIL example](examples/hello.ail)

## Important

Token savings and performance improvements are goals, not proven claims. They must be measured with reproducible benchmarks against equivalent tasks and named model tokenizers.

AIL is experimental. Syntax and semantics may change before version 0.1 is frozen.
