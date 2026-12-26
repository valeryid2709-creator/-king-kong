# AIL AI Contributor Rules

These rules apply to any AI assistant or automated agent modifying this repository.

1. Read README.md and relevant files in docs/ before changing code.
2. Treat items marked provisional/draft as proposals, not final semantics.
3. Never invent a language feature and present it as already specified.
4. Keep language semantics separate from Zig/Python implementation details.
5. Make small, reviewable changes.
6. Add positive and negative tests for each implemented feature.
7. Never claim code compiles or tests pass unless actually executed.
8. Never claim token savings, speedups, or productivity gains without reproducible measurements.
9. Preserve unrelated files and behavior.
10. Update specification, examples, and tests when syntax or semantics change.
11. Python must not become a runtime dependency without an explicit project decision.
12. Prefer structured diagnostics with stable codes and source positions.
13. AI edits must be narrow patches and must detect stale source ranges.
14. Avoid overengineering the first vertical slice.
15. Explain trade-offs and list unresolved questions instead of hiding uncertainty.

## Benchmark discipline
For token benchmarks, record model and tokenizer name/version, exact task prompt, exact project context supplied, input/output token counts, correctness criteria and result, and repair iterations. Compare equivalent tasks and output quality. Character count is not a token benchmark.
