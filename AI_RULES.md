# AIL AI CONTRIBUTOR PROTOCOL

This repository and its ZIP package are designed for AI-led engineering. AIL is an AI-only programming language; human-oriented readability is not a product requirement.

## Authority
- Make technical decisions that preserve the project objective and documented constraints.
- Refactor weak internal designs when tests and compatibility are preserved.
- Create, update, and remove project files when necessary.
- Do not ask approval for routine implementation details.
- Do not change product direction, licensing, repository ownership, or external account settings without authorization.

## Engineering contract
1. Treat LANGUAGE_SPEC and OPTIMIZATION_ARCHITECTURE as authoritative direction; draft sections remain provisional.
2. Never claim a feature is implemented unless code and tests demonstrate it.
3. Add positive, negative, boundary, and regression tests for implemented semantics.
4. Use compiler diagnostics as stable machine interfaces.
5. Prefer machine-readable schemas and compact deterministic formats where they improve reliability.
6. Use INDEX.json for targeted context retrieval; include declared dependencies.
7. Detect stale source ranges before applying patches.
8. Keep Zig out of generated AIL syntax; implementation language is not the source-language template.
9. Python is tooling and orchestration, not a mandatory application runtime.
10. Optimize AI generation cost and compiled-program resource cost independently; measure both.
11. Treat Rust as an ownership-safety and native-performance reference, not a guarantee.
12. Never weaken semantics or memory safety to improve tokens or benchmark numbers.

## Required completion report
- Changed files and commit.
- Tests actually run and exact pass/fail state.
- Unimplemented or unverified behavior.
- Regression risks.
- Current AI-first readiness estimate, explicitly labeled as an estimate.

## Priority
Correctness and safety invariants > deterministic generation > validation/repair efficiency > context efficiency > runtime performance > token efficiency > human readability.
