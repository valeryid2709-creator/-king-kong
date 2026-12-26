# Front-end pipeline

The front end is assembled in `frontend.zig`.

## Pipeline

1. `lexer.tokenize` scans the source once and produces source-range tokens.
2. `parser.parse` builds top-level function declarations, including typed parameters and optional return types.
3. For each successfully parsed function, the front end extracts its braced body token range and appends a synthetic EOF token.
4. `statements.parse` builds the function's statement tree.

The returned `Result` owns the token array, function module, and all statement trees. Call `deinit(allocator)` exactly once to release them. The original source must remain alive while source ranges are used.

## Error behavior

- Lexing currently preserves invalid tokens and an invalid-token count; the current pipeline does not yet convert all lexical errors into one unified diagnostic.
- A top-level syntax error is available through `module.parse_error` and `module.error_offset`.
- A body syntax error is identified by `body_error_function`. The failing statement tree is discarded; successfully parsed earlier bodies remain available.
- Function body parse errors currently have their own offset in the returned temporary tree only before it is discarded. A later diagnostic aggregation layer will preserve this offset in a unified diagnostic object.

## Deliberate limitations

This stage does not yet resolve names, bind parameter symbols, type-check declarations against initializer expressions, validate return types, or emit IR. Those are semantic-front-end milestones, not behavior this module claims to provide.
