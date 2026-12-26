# AIL — AI-first programming language

AIL is an experimental universal programming language designed for AI-assisted software development.

**Core idea:** one syntax for humans and AI. No separate human/AI source modes.

## Current status

AIL is at the architecture and language-design stage. This repository contains the initial specification, provisional syntax rules, examples, and implementation plan. A working compiler does not exist yet.

## Design decisions

- Project name: AIL
- Primary goal: AI-first development
- Scope: universal programming language
- Priority: balanced simplicity, correctness, performance, and AI efficiency
- One shared source syntax
- Gradual syntax with static type checking
- Planned compiler/core implementation: Zig
- Planned support tooling and prototypes: Python
- Python is not intended to be a required runtime dependency for compiled AIL programs

## Start here

1. [Architecture and core specification](docs/CORE_SPEC.md)
2. [Provisional syntax](docs/SYNTAX_DRAFT.md)
3. [Rules for AI contributors](AI_RULES.md)
4. [Roadmap](ROADMAP.md)
5. [Hello AIL example](examples/hello.ail)

## Important

Token savings and performance improvements are goals, not proven claims. They must be measured with reproducible benchmarks against equivalent tasks and named model tokenizers.

AIL is experimental. Syntax and semantics may change before version 0.1 is frozen.
