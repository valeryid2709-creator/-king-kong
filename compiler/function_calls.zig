const std = @import("std");
const lexer = @import("lexer.zig");
const parser = @import("parser.zig");
const expression = @import("expression.zig");
const statements = @import("statements.zig");

pub const ErrorKind = enum {
    unknown_function,
    wrong_argument_count,
    unsupported_call_target,
    malformed_expression,
};

pub const Result = struct {
    error_kind: ?ErrorKind = null,
    error_function: ?usize = null,
    error_offset: usize = 0,
};

fn parameterCount(tokens: []const lexer.Token) usize {
    if (tokens.len == 0) return 0;
    var count: usize = 1;
    for (tokens) |token| {
        if (token.kind == .comma) count += 1;
    }
    return count;
}

fn functionIndex(source: []const u8, module: parser.Module, name_start: usize, name_end: usize) ?usize {
    for (module.functions, 0..) |function, index| {
        if (std.mem.eql(
            u8,
            source[function.name_start..function.name_end],
            source[name_start..name_end],
        )) return index;
    }
    return null;
}

/// Validates calls against the module's top-level function declarations.
/// "print" is the first built-in and accepts a variable number of arguments.
pub fn validate(comptime Body: type,
    allocator: std.mem.Allocator,
    source: []const u8,
    tokens: []const lexer.Token,
    module: parser.Module,
    bodies: []const Body,
) !Result {
    for (bodies) |body| {
        const function = module.functions[body.function_index];
        const body_global_start = function.body_token_start - 1;

        for (body.tree.nodes) |statement| {
            if (statement.expression_start == null or statement.expression_end == null) continue;
            const start = statement.expression_start.?;
            const end = statement.expression_end.?;
            if (end <= start) continue;

            const expression_len = end - start;
            const expression_tokens = try allocator.alloc(lexer.Token, expression_len + 1);
            defer allocator.free(expression_tokens);
            @memcpy(
                expression_tokens[0..expression_len],
                tokens[body_global_start + start .. body_global_start + end],
            );
            const eof_offset = expression_tokens[expression_len - 1].end;
            expression_tokens[expression_len] = .{ .kind = .eof, .start = eof_offset, .end = eof_offset };

            var parsed = try expression.parse(allocator, source, expression_tokens);
            defer parsed.deinit(allocator);
            if (parsed.parse_error != null) {
                return .{
                    .error_kind = .malformed_expression,
                    .error_function = body.function_index,
                    .error_offset = parsed.error_offset,
                };
            }

            for (parsed.nodes) |node| {
                if (node.kind != .call) continue;
                const target_id = node.left orelse {
                    return .{ .error_kind = .unsupported_call_target, .error_function = body.function_index, .error_offset = node.start };
                };
                const target = parsed.nodes[target_id];
                if (target.kind != .identifier) {
                    return .{ .error_kind = .unsupported_call_target, .error_function = body.function_index, .error_offset = target.start };
                }

                const name = source[target.start..target.end];
                if (std.mem.eql(u8, name, "print")) continue;

                const target_function = functionIndex(source, module, target.start, target.end) orelse {
                    return .{ .error_kind = .unknown_function, .error_function = body.function_index, .error_offset = target.start };
                };
                const declaration = module.functions[target_function];
                const expected = parameterCount(tokens[declaration.parameter_token_start..declaration.parameter_token_end]);
                if (node.argument_count != expected) {
                    return .{ .error_kind = .wrong_argument_count, .error_function = body.function_index, .error_offset = target.start };
                }
            }
        }
    }
    return .{};
}

test "accepts declared function calls and builtin print" {
    const source =
        "fn add(a: number, b: number) -> number { return a + b }\n" ++
        "fn main() { let value = add(1, 2)\n print(value) }";
    const lexed = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(lexed.tokens);
    var module = try parser.parse(std.testing.allocator, source, lexed.tokens);
    defer module.deinit(std.testing.allocator);

    const Body = struct { function_index: usize, tree: statements.Tree };
    var bodies = std.ArrayList(Body).init(std.testing.allocator);
    defer {
        for (bodies.items) |*body| body.tree.deinit(std.testing.allocator);
        bodies.deinit();
    }
    for (module.functions, 0..) |function, index| {
        const open = function.body_token_start - 1;
        const close = function.body_token_end;
        const len = close - open + 1;
        const body_tokens = try std.testing.allocator.alloc(lexer.Token, len + 1);
        defer std.testing.allocator.free(body_tokens);
        @memcpy(body_tokens[0..len], lexed.tokens[open .. close + 1]);
        body_tokens[len] = .{ .kind = .eof, .start = lexed.tokens[close].end, .end = lexed.tokens[close].end };
        const tree = try statements.parse(std.testing.allocator, source, body_tokens);
        try bodies.append(.{ .function_index = index, .tree = tree });
    }

    const result = try validate(Body, std.testing.allocator, source, lexed.tokens, module, bodies.items);
    try std.testing.expect(result.error_kind == null);
}

test "rejects calls to undeclared functions" {
    const source = "fn main() { launch() }";
    const lexed = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(lexed.tokens);
    var module = try parser.parse(std.testing.allocator, source, lexed.tokens);
    defer module.deinit(std.testing.allocator);

    const function = module.functions[0];
    const open = function.body_token_start - 1;
    const close = function.body_token_end;
    const len = close - open + 1;
    const body_tokens = try std.testing.allocator.alloc(lexer.Token, len + 1);
    defer std.testing.allocator.free(body_tokens);
    @memcpy(body_tokens[0..len], lexed.tokens[open .. close + 1]);
    body_tokens[len] = .{ .kind = .eof, .start = lexed.tokens[close].end, .end = lexed.tokens[close].end };
    var tree = try statements.parse(std.testing.allocator, source, body_tokens);
    defer tree.deinit(std.testing.allocator);
    const Body = struct { function_index: usize, tree: statements.Tree };
    const bodies = [_]Body{.{ .function_index = 0, .tree = tree }};
    const result = try validate(Body, std.testing.allocator, source, lexed.tokens, module, &bodies);
    try std.testing.expectEqual(ErrorKind.unknown_function, result.error_kind.?);
    try std.testing.expectEqual(@as(usize, std.mem.indexOf(u8, source, "launch").?), result.error_offset);
}

test "rejects wrong function argument count" {
    const source = "fn run(value: number) {}\nfn main() { run() }";
    const lexed = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(lexed.tokens);
    var module = try parser.parse(std.testing.allocator, source, lexed.tokens);
    defer module.deinit(std.testing.allocator);

    const function = module.functions[1];
    const open = function.body_token_start - 1;
    const close = function.body_token_end;
    const len = close - open + 1;
    const body_tokens = try std.testing.allocator.alloc(lexer.Token, len + 1);
    defer std.testing.allocator.free(body_tokens);
    @memcpy(body_tokens[0..len], lexed.tokens[open .. close + 1]);
    body_tokens[len] = .{ .kind = .eof, .start = lexed.tokens[close].end, .end = lexed.tokens[close].end };
    var tree = try statements.parse(std.testing.allocator, source, body_tokens);
    defer tree.deinit(std.testing.allocator);
    const Body = struct { function_index: usize, tree: statements.Tree };
    const bodies = [_]Body{.{ .function_index = 1, .tree = tree }};
    const result = try validate(Body, std.testing.allocator, source, lexed.tokens, module, &bodies);
    try std.testing.expectEqual(ErrorKind.wrong_argument_count, result.error_kind.?);
}
