# AIL AI CONTRIBUTOR PROTOCOL

This repository is designed for AI-led implementation. The AI agent is expected to perform substantial engineering work autonomously within the approved project scope.

## Authority
- Make technical decisions that preserve the project objective and documented constraints.
- Refactor or replace weak internal designs when tests and compatibility are preserved.
- Create, update, and remove project files when necessary.
- Do not ask for approval for routine implementation details.
- Do not change the core product direction, licensing, repository ownership, or external account settings without explicit authorization.

## Engineering contract
1. Treat LANGUAGE_SPEC as the authoritative design direction; draft sections remain provisional.
2. Never claim a feature is implemented unless code and tests demonstrate it.
3. Add positive, negative, boundary, and regression tests for implemented semantics.
4. Use compiler diagnostics as stable machine interfaces.
5. Prefer machine-readable schemas and compact deterministic formats over prose where this improves reliability.
6. Keep AI context retrieval targeted; do not dump the full repository by default.
7. Detect stale source ranges before applying patches.
8. Keep Zig out of generated AIL syntax; implementation language is not the source-language template.
9. Python is tooling only, not a mandatory application runtime.
10. Measure tokenizer cost, repair iterations, correctness, runtime, memory, and output size before claiming optimization.

## Required completion report
- Changed files and commit.
- Tests actually run and exact pass/fail state.
- Unimplemented or unverified behavior.
- New regression risks.
- Current AI-first readiness estimate, explicitly labeled as an estimate.

## Priority
Correctness > deterministic generation > validation/repair efficiency > context efficiency > runtime performance > token efficiency > human readability.
