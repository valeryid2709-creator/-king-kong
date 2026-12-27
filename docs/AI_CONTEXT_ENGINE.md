# AIL AI Context Engine

STATUS=IMPLEMENTED_EXPERIMENTAL
SCHEMA=ail.symbol-index.v1
RETRIEVAL=SYMBOL_MATCH_PLUS_CALL_DEPENDENCY_CLOSURE
PATCHING=HASH_BOUND_ATOMIC_SINGLE_FILE_PATCH
BUDGET=APPROXIMATE_UTF8_BYTES_DIVIDED_BY_FOUR

## Purpose

The Context Engine reduces unnecessary repository context. It ranks AIL functions,
retrieves matching source ranges, and optionally adds functions called by those
matches. It also builds indexes for ordinary AIL project directories and provides
stale-safe targeted source patches.

## Generated index

The package builder creates SYMBOLS.json from packaged .ail sources. Each function
record contains a stable ID, file path, signature, parameter names and primitive
type spellings, return type, known same-project calls, inclusive line range, UTF-8
byte range, and source SHA-256. File hashes make stale indexes fail closed.

For a real project, build an index from the project root:

    python TOOLS/ail_context.py build --root ./my-project --output ./my-project/.ail-index.json

The scanner excludes common generated/dependency directories such as .git,
node_modules, dist, build, .venv, and target. It indexes top-level fn declarations
in the currently supported AIL subset. It is a deterministic navigation scanner,
not a full language parser. Compiler validation remains authoritative.

## Retrieval

From a packaged ZIP:

    python TOOLS/ail_context.py query --archive AIL_AI_PACKAGE.zip --query "function name or task" --max-tokens 4000

From a project directory:

    python TOOLS/ail_context.py query --root ./my-project --index ./my-project/.ail-index.json --query "main" --max-tokens 4000

The result is machine-readable JSON. items contains complete function snippets;
role distinguishes direct matches from call dependencies. omitted_due_to_budget
lists snippets that did not fit. matches preserves ranked direct matches even
when their source snippets do not fit. Any changed indexed source causes retrieval
to fail with a stale-index error; rebuild the index after edits.

The default token estimate is ceil(UTF-8 source bytes / 4). This is a planning
heuristic only; it is not an actual model tokenizer count. Replace it with the
target model tokenizer when one is available. The tool never claims measured
token savings.

## Targeted patch protocol

1. Ask the tool for a line-range patch template:

       python TOOLS/ail_context.py patch-template --root ./my-project --path src/main.ail --start-line 10 --end-line 14

2. Fill the returned JSON replacement field. Do not change the path, source hash,
   line range, or expected range hash.
3. Validate without writing:

       python TOOLS/ail_context.py apply --root ./my-project --patch patch.json --dry-run

4. Apply only after the dry run reports the expected target:

       python TOOLS/ail_context.py apply --root ./my-project --patch patch.json

The patch is accepted only when both the whole-file SHA-256 and exact target-range
SHA-256 match. A stale patch is rejected. Successful writes use a temporary file
and atomic replacement. Rebuild the project symbol index after applying patches.
Replacement text is inserted byte-for-byte; preserve the intended line endings.

## Invariants

- Deterministic ordering and stable symbol IDs.
- UTF-8 byte offsets and 1-based inclusive line numbers.
- SHA-256 verification before retrieval or patch application.
- No path traversal or duplicate indexed paths.
- Dependency expansion is bounded by the requested context budget.
- The index does not claim semantic resolution beyond its documented scanner scope.
- Patch application is single-file and does not provide a multi-file transaction.
