const std = @import("std");
const lexer = @import("lexer.zig");
const functions = @import("parser.zig");
const statements = @import("statements.zig");

pub const FunctionBody = struct {
    function_index: usize,
    tree: statements.Tree,
};

pub const Result = struct {
    lexed: lexer.Lexed,
    module: functions.Module,
    bodies: []FunctionBody,
    body_error_function: ?usize,
    body_parse_error: ?statements.ParseError,
    body_error_offset: usize,

    pub fn deinit(self: *Result, allocator: std.mem.Allocator) void {
        for (self.bodies) |*body| body.tree.deinit(allocator);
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
        for (bodies.items) |*body| body.tree.deinit(allocator);
        bodies.deinit();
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
            try bodies.append(.{ .function_index = function_index, .tree = tree });
        }
    }

    return .{
        .lexed = lexed,
        .module = module,
        .bodies = try bodies.toOwnedSlice(),
        .body_error_function = null,
        .body_parse_error = null,
        .body_error_offset = 0,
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
}

test "reports which function body contains invalid statements" {
    const source = "fn first() {} fn broken() { let = 3 }";
    var result = try analyze(std.testing.allocator, source);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(?usize, 1), result.body_error_function);
    try std.testing.expectEqual(statements.ParseError.expected_name, result.body_parse_error.?);
    try std.testing.expectEqual(@as(usize, std.mem.indexOf(u8, source, "= 3").?), result.body_error_offset);
}
