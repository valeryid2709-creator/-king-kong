# AIL Roadmap

## Phase 0 — Language design
- [x] Name and project goal
- [x] One shared syntax for humans and AI
- [x] Gradual syntax with static checking as selected direction
- [ ] Freeze lexical rules
- [x] Define initial expression precedence draft
- [x] Define initial declarations, scopes, and function syntax
- [ ] Decide numeric types and conversions
- [ ] Decide memory and error models

## Phase 1 — First compiler slice
- [x] Zig lexer with source positions
- [x] Lexer tests
- [x] Top-level function parser and compact declaration AST
- [x] Parser tests
- [x] Function-body statement parser (blocks, variables, return, if, while, expression statements)
- [x] Stable diagnostic data structure and source-location mapping
- [ ] Unified diagnostic emission from all compiler stages
- [ ] First executable example / runnable compiler command

## Phase 2 — Static semantics
- [x] Lexical symbol table and nested scope resolution
- [x] Function parameter binding
- [x] Duplicate local declaration checks
- [x] Unknown local identifier checks
- [x] Standalone expression type inference/checking
- [ ] Integrate type checking with local symbols and annotations
- [x] Duplicate top-level function name validation
- [x] Function existence and argument-count validation
- [ ] Return type and control-flow validation
- [x] Negative tests for duplicate names, unknown functions, and wrong argument counts
- [ ] Broader negative tests across the integrated pipeline

## Phase 3 — AI tooling
- [ ] Project symbol index
- [ ] Dependency lookup
- [ ] Context retrieval
- [ ] Targeted patch format
- [ ] Stale-patch detection
- [ ] Validation feedback

## Phase 4 — Backends and benchmarks
- [ ] Select first backend based on implementation cost
- [ ] Runtime tests
- [ ] Native/WebAssembly evaluation
- [ ] Token benchmark against a baseline
- [ ] Correctness and repair-rate benchmark
- [ ] Performance and binary-size benchmarks

A checkbox means the corresponding artifact exists and its tests have passed in CI. The front end remains experimental; checked semantic items do not imply a complete executable language.
