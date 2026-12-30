const std = @import("std");
const lexer = @import("lexer.zig");
const functions = @import("parser.zig");
const statements = @import("statements.zig");
const symbols = @import("symbols.zig");
const function_calls = @import("function_calls.zig");

pub const FunctionBody = struct {
    function_index: usize,
    tree: statements.Tree,
    resolved_symbols: []symbols.Symbol,
    scope_parents: []?usize = &.{},
};

pub const Result = struct {
    lexed: lexer.Lexed,
    module: functions.Module,
    bodies: []FunctionBody,
    body_error_function: ?usize,
    body_parse_error: ?statements.ParseError,
    body_error_offset: usize,
    semantic_error_function: ?usize,
    semantic_error: ?symbols.ErrorKind,
    semantic_error_offset: usize,
    call_error_function: ?usize = null,
    call_error: ?function_calls.ErrorKind = null,
    call_error_offset: usize = 0,

    pub fn deinit(self: *Result, allocator: std.mem.Allocator) void {
        for (self.bodies) |*body| { body.tree.deinit(allocator); allocator.free(body.resolved_symbols); allocator.free(body.scope_parents); }
        allocator.free(self.bodies);
        self.module.deinit(allocator);
        allocator.free(self.lexed.tokens);
        self.* = .{
            .lexed = .{ .tokens = &.{}, .invalid_count = 0 },
            .module = .{ .functions = &.{}, .parse_error = null, .error_offset = 0 },
            .bodies = &.{},
            .body_error_function = null,
            .body_parse_error = null,
            .body_error_offset = 0,
            .semantic_error_function = null,
            .semantic_error = null,
            .semantic_error_offset = 0,
            .call_error_function = null,
            .call_error = null,
            .call_error_offset = 0,
        };
    }
};

/// Runs lexing, top-level function parsing, then statement parsing for every
/// function body. Source ranges stay byte-based and token text is never copied.
pub fn analyze(allocator: std.mem.Allocator, source: []const u8) !Result {
    const lexed = try lexer.tokenize(allocator, source);
    errdefer allocator.free(lexed.tokens);

    var module = try functions.parse(allocator, source, lexed.tokens);
    errdefer module.deinit(allocator);

    var bodies = std.ArrayList(FunctionBody).init(allocator);
    errdefer {
        for (bodies.items) |*body| { body.tree.deinit(allocator); allocator.free(body.resolved_symbols); }
        bodies.deinit();
    }

    const function_signatures = try allocator.alloc(symbols.FunctionSignature, module.functions.len);
    defer allocator.free(function_signatures);
    for (module.functions, 0..) |declaration, index| {
        function_signatures[index] = .{
            .name_start = declaration.name_start,
            .name_end = declaration.name_end,
            .return_type_start = declaration.return_type_start,
            .return_type_end = declaration.return_type_end,
        };
    }

    if (module.parse_error == null) {
        for (module.functions, 0..) |function, function_index| {
            const open = function.body_token_start - 1;
            const close = function.body_token_end;
            const body_len = close - open + 1;
            const body_tokens = try allocator.alloc(lexer.Token, body_len + 1);
            defer allocator.free(body_tokens);
            @memcpy(body_tokens[0..body_len], lexed.tokens[open .. close + 1]);
            body_tokens[body_len] = .{
                .kind = .eof,
                .start = lexed.tokens[close].end,
                .end = lexed.tokens[close].end,
            };

            var tree = try statements.parse(allocator, source, body_tokens);
            if (tree.parse_error != null) {
                const parse_error = tree.parse_error;
                const error_offset = tree.error_offset;
                tree.deinit(allocator);
                const owned = try bodies.toOwnedSlice();
                return .{
                    .lexed = lexed,
                    .module = module,
                    .bodies = owned,
                    .body_error_function = function_index,
                    .body_parse_error = parse_error,
                    .body_error_offset = error_offset,
                    .semantic_error_function = null,
                    .semantic_error = null,
                    .semantic_error_offset = 0,
                };
            }
            var semantic = try symbols.analyzeWithFunctions(
                allocator,
                source,
                body_tokens,
                tree,
                lexed.tokens[function.parameter_token_start..function.parameter_token_end],
                function.return_type_start,
                function.return_type_end,
                function_signatures,
            );
            defer semantic.deinit(allocator);
            if (semantic.error_kind) |semantic_error| {
                const error_offset = semantic.error_offset;
                tree.deinit(allocator);
                const owned = try bodies.toOwnedSlice();
                return .{
                    .lexed = lexed,
                    .module = module,
                    .bodies = owned,
                    .body_error_function = null,
                    .body_parse_error = null,
                    .body_error_offset = 0,
                    .semantic_error_function = function_index,
                    .semantic_error = semantic_error,
                    .semantic_error_offset = error_offset,
                };
            }
            // An explicitly typed non-void function must return on every
            // reachable path. Loops are intentionally not assumed to execute.
            if (function.return_type_start != null and
                !std.mem.eql(u8, source[function.return_type_start.?..function.return_type_end.?], "void") and
                !statements.alwaysReturns(tree, tree.root.?))
            {
                const error_offset = lexed.tokens[function.body_token_end].start;
                tree.deinit(allocator);
                const owned = try bodies.toOwnedSlice();
                return .{
                    .lexed = lexed,
                    .module = module,
                    .bodies = owned,
                    .body_error_function = null,
                    .body_parse_error = null,
                    .body_error_offset = 0,
                    .semantic_error_function = function_index,
                    .semantic_error = .missing_return,
                    .semantic_error_offset = error_offset,
                };
            }

            const resolved_symbols = try allocator.dupe(symbols.Symbol, semantic.symbols);
            errdefer allocator.free(resolved_symbols);
            const scope_parents = try allocator.dupe(?usize, semantic.scope_parents);
            errdefer allocator.free(scope_parents);
            try bodies.append(.{ .function_index = function_index, .tree = tree, .resolved_symbols = resolved_symbols, .scope_parents = scope_parents });
        }
    }

    const call_check = try function_calls.validate(
        FunctionBody,
        allocator,
        source,
        lexed.tokens,
        module,
        bodies.items,
    );
    if (call_check.error_kind) |call_error| {
        return .{
            .lexed = lexed,
            .module = module,
            .bodies = try bodies.toOwnedSlice(),
            .body_error_function = null,
            .body_parse_error = null,
            .body_error_offset = 0,
            .semantic_error_function = null,
            .semantic_error = null,
            .semantic_error_offset = 0,
            .call_error_function = call_check.error_function,
            .call_error = call_error,
            .call_error_offset = call_check.error_offset,
        };
    }

    return .{
        .lexed = lexed,
        .module = module,
        .bodies = try bodies.toOwnedSlice(),
        .body_error_function = null,
        .body_parse_error = null,
        .body_error_offset = 0,
        .semantic_error_function = null,
        .semantic_error = null,
        .semantic_error_offset = 0,
        .call_error_function = null,
        .call_error = null,
        .call_error_offset = 0,
    };
}

test "analyzes a complete multi-function AIL file" {
    const source =
        "fn add(a: number, b: number) -> number {\n" ++
        "  let result: number = a + b\n" ++
        "  return result\n" ++
        "}\n" ++
        "fn main() {\n" ++
        "  if true { print(1) } else { print(0) }\n" ++
        "}";
    var result = try analyze(std.testing.allocator, source);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(?functions.ParseError, null), result.module.parse_error);
    try std.testing.expectEqual(@as(usize, 2), result.module.functions.len);
    try std.testing.expectEqual(@as(usize, 2), result.bodies.len);
    try std.testing.expectEqual(@as(usize, 2), result.bodies[0].tree.nodes[result.bodies[0].tree.root.?].child_count);
    try std.testing.expectEqual(@as(usize, 1), result.bodies[1].tree.nodes[result.bodies[1].tree.root.?].child_count);
    try std.testing.expect(result.call_error == null);
}

test "reports which function body contains invalid statements" {
    const source = "fn first() {} fn broken() { let = 3 }";
    var result = try analyze(std.testing.allocator, source);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(?usize, 1), result.body_error_function);
    try std.testing.expectEqual(statements.ParseError.expected_name, result.body_parse_error.?);
    try std.testing.expectEqual(@as(usize, std.mem.indexOf(u8, source, "= 3").?), result.body_error_offset);
}

test "integrates parameter-aware semantic analysis" {
    const good = "fn sum(a: number, b: number) { print(a) }";
    var valid = try analyze(std.testing.allocator, good);
    defer valid.deinit(std.testing.allocator);
    try std.testing.expect(valid.semantic_error == null);

    const bad = "fn main() { print(missing) }";
    var invalid = try analyze(std.testing.allocator, bad);
    defer invalid.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(?usize, 0), invalid.semantic_error_function);
    try std.testing.expectEqual(symbols.ErrorKind.unknown_identifier, invalid.semantic_error.?);
    try std.testing.expectEqual(@as(usize, std.mem.indexOf(u8, bad, "missing").?), invalid.semantic_error_offset);
}


test "rejects a typed function that falls through after a partial branch" {
    const source = "fn value(flag: boolean) -> number { if flag { return 1 } }";
    var result = try analyze(std.testing.allocator, source);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(?usize, 0), result.semantic_error_function);
    try std.testing.expectEqual(symbols.ErrorKind.missing_return, result.semantic_error.?);
    try std.testing.expectEqual(@as(usize, source.len - 1), result.semantic_error_offset);
}

test "accepts a typed function when both if branches return" {
    const source = "fn value(flag: boolean) -> number { if flag { return 1 } else { return 2 } }";
    var result = try analyze(std.testing.allocator, source);
    defer result.deinit(std.testing.allocator);
    try std.testing.expect(result.semantic_error == null);
}

test "does not assume a loop executes when checking returns" {
    const source = "fn value() -> number { while false { return 1 } }";
    var result = try analyze(std.testing.allocator, source);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(symbols.ErrorKind.missing_return, result.semantic_error.?);
}

test "rejects calls to unknown top-level functions" {
    const source = "fn main() { launch() }";
    var result = try analyze(std.testing.allocator, source);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(function_calls.ErrorKind.unknown_function, result.call_error.?);
    try std.testing.expectEqual(@as(usize, std.mem.indexOf(u8, source, "launch").?), result.call_error_offset);
}

test "rejects calls with the wrong number of arguments" {
    const source = "fn run(value: number) {}\nfn main() { run() }";
    var result = try analyze(std.testing.allocator, source);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(function_calls.ErrorKind.wrong_argument_count, result.call_error.?);
}


test "rejects a return value with the wrong annotated type" {
    const source = "fn value() -> number { return \"wrong\" }";
    var result = try analyze(std.testing.allocator, source);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(symbols.ErrorKind.type_mismatch, result.semantic_error.?);
    try std.testing.expectEqual(@as(usize, std.mem.indexOf(u8, source, "\"wrong\"").?), result.semantic_error_offset);
}

test "rejects an empty return in a function with an annotated result" {
    const source = "fn value() -> number { return }";
    var result = try analyze(std.testing.allocator, source);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(function_calls.ErrorKind.missing_return_value, result.call_error.?);
}


test "checks annotated return types through local variables" {
    const source = "fn value() -> number { let text = \"bad\"\n return text }";
    var result = try analyze(std.testing.allocator, source);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(symbols.ErrorKind.type_mismatch, result.semantic_error.?);
    try std.testing.expectEqual(@as(usize, std.mem.indexOf(u8, source, "text }").?), result.semantic_error_offset);
}

test "accepts a return expression matching an inferred local type" {
    const source = "fn value() -> number { let total = 2 + 3\n return total }";
    var result = try analyze(std.testing.allocator, source);
    defer result.deinit(std.testing.allocator);
    try std.testing.expect(result.semantic_error == null);
    try std.testing.expect(result.call_error == null);
}


test "rejects a local variable with the wrong type passed to a function" {
    const source =
        "fn take(value: number) {}\n" ++
        "fn main() { let label = \"wrong\"\n take(label) }";
    var result = try analyze(std.testing.allocator, source);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(function_calls.ErrorKind.wrong_argument_type, result.call_error.?);
    try std.testing.expectEqual(@as(usize, std.mem.indexOf(u8, source, "label)").?), result.call_error_offset);
}

test "accepts a local variable with a matching inferred type as an argument" {
    const source =
        "fn take(value: number) {}\n" ++
        "fn main() { let amount = 12\n take(amount) }";
    var result = try analyze(std.testing.allocator, source);
    defer result.deinit(std.testing.allocator);
    try std.testing.expect(result.call_error == null);
    try std.testing.expect(result.semantic_error == null);
}


test "uses the active lexical scope after a shadowing block for argument inference" {
    const source =
        "fn take(value: number) {}\n" ++
        "fn main() { let item = 9\n { let item = \"inner\"\n print(item) }\n take(item) }";
    var result = try analyze(std.testing.allocator, source);
    defer result.deinit(std.testing.allocator);
    try std.testing.expect(result.semantic_error == null);
    try std.testing.expect(result.call_error == null);
}

test "uses the nearest preceding local declaration for argument inference" {
    const source =
        "fn take(value: number) {}\n" ++
        "fn main() { let item = \"outer\"\n { let item = 7\n take(item) } }";
    var result = try analyze(std.testing.allocator, source);
    defer result.deinit(std.testing.allocator);
    try std.testing.expect(result.semantic_error == null);
    try std.testing.expect(result.call_error == null);
}
