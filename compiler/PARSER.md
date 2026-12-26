# Parser and AST contract

Status: first structural milestone; not a complete language parser.

## Input and ownership
- The lexer owns token storage; callers keep it alive during parsing.
- The parser receives the original UTF-8 source and token slice.
- The returned module owns only its FunctionDecl array.
- Call Module.deinit(allocator) exactly once.
- Names and types are byte ranges into the original source; strings are not copied.

## Supported declarations
```ail
fn add(a: number, b: number) -> number {
    return a + b
}
```
Parameters use name: Type and are comma-separated. Return type is optional and follows -> Type.
Function bodies are retained as token ranges with balanced-brace validation. Statements and expressions inside bodies are not yet parsed.

## AST ranges
- name_start/name_end: byte range of function name.
- parameter_token_start/parameter_token_end: half-open token range excluding parentheses.
- return_type_start/return_type_end: optional source byte range.
- body_token_start/body_token_end: token range inside braces; end excludes closing brace.
- declaration_start/declaration_end: full declaration source range.

## Errors
A malformed declaration returns a module with non-null parse_error and exact byte error_offset. Successfully parsed declarations before the error remain available. The caller must still deinitialize the module.

## Current limitations
- Only top-level fn declarations are accepted.
- Project/use/entity/variable declarations are not yet parsed.
- No expression or statement tree yet.
- Type names are syntactic identifiers; semantic resolution comes later.
- Generic types, defaults, and trailing commas are not implemented.