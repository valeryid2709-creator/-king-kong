# AIL Roadmap

## Phase 0 — Language design
- [x] Name and project goal
- [x] One shared syntax for humans and AI
- [x] Gradual syntax with static checking as selected direction
- [ ] Freeze lexical rules
- [ ] Define expression precedence
- [ ] Define declarations, scopes, and function semantics
- [ ] Decide numeric types and conversions
- [ ] Decide memory and error models

## Phase 1 — First compiler slice
- [ ] Zig project skeleton
- [ ] Lexer with source positions
- [ ] Lexer tests
- [ ] Parser and AST for a tiny subset
- [ ] Parser tests
- [ ] Structured diagnostics
- [ ] First executable example

## Phase 2 — Static semantics
- [ ] Name and scope resolution
- [ ] Type inference
- [ ] Type checking
- [ ] Negative tests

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

A checkbox means completed only when the corresponding artifact exists and has been verified.
