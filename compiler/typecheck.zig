const std = @import("std");
const expression = @import("expression.zig");
const lexer = @import("lexer.zig");

pub const Type = enum { number, string, boolean, unknown };
pub const CheckError = enum { unknown_identifier, unknown_call, invalid_unary_operand, invalid_binary_operands };

pub const Result = struct {
    inferred: []Type,
    check_error: ?CheckError,
    error_node: ?usize,

    pub fn deinit(self: *Result, allocator: std.mem.Allocator) void {
        allocator.free(self.inferred);
        self.* = .{ .inferred = &.{}, .check_error = null, .error_node = null };
    }
};

/// Standalone expression-only checker retained for isolated tests and tooling.
/// It does not resolve identifiers or calls and is not the integrated front-end
/// type checker; symbol-aware checks live in symbols.zig and function_calls.zig.
pub fn check(allocator: std.mem.Allocator, source: []const u8, expr: expression.Expression) !Result {
    const types = try allocator.alloc(Type, expr.nodes.len);
    errdefer allocator.free(types);
    @memset(types, .unknown);

    for (expr.nodes, 0..) |node, index| {
        switch (node.kind) {
            .number => types[index] = .number,
            .string => types[index] = .string,
            .boolean => types[index] = .boolean,
            .identifier => return .{ .inferred = types, .check_error = .unknown_identifier, .error_node = index },
            .call => return .{ .inferred = types, .check_error = .unknown_call, .error_node = index },
            .unary => {
                const child = node.left.?;
                const child_type = types[child];
                if (node.token_kind == .minus and child_type == .number) {
                    types[index] = .number;
                } else if (node.token_kind == .bang and child_type == .boolean) {
                    types[index] = .boolean;
                } else {
                    return .{ .inferred = types, .check_error = .invalid_unary_operand, .error_node = index };
                }
            },
            .binary => {
                const left = types[node.left.?];
                const right = types[node.right.?];
                if (left != right or left == .unknown)
                    return .{ .inferred = types, .check_error = .invalid_binary_operands, .error_node = index };
                types[index] = switch (node.token_kind) {
                    .plus, .minus, .star, .slash => if (left == .number) .number else return .{ .inferred = types, .check_error = .invalid_binary_operands, .error_node = index },
                    .less, .less_equal, .greater, .greater_equal => if (left == .number) .boolean else return .{ .inferred = types, .check_error = .invalid_binary_operands, .error_node = index },
                    .equal_equal, .bang_equal => .boolean,
                    .and_and, .or_or => if (left == .boolean) .boolean else return .{ .inferred = types, .check_error = .invalid_binary_operands, .error_node = index },
                    else => .unknown,
                };
            },
        }
    }

    _ = source;
    return .{ .inferred = types, .check_error = null, .error_node = null };
}

test "infers arithmetic expression as number" {
    const source = "1 + 2 * 3";
    const tokens = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(tokens.tokens);
    var expr = try expression.parse(std.testing.allocator, source, tokens.tokens);
    defer expr.deinit(std.testing.allocator);
    var result = try check(std.testing.allocator, source, expr);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(?CheckError, null), result.check_error);
    try std.testing.expectEqual(Type.number, result.inferred[expr.root.?]);
}

test "rejects arithmetic on strings" {
    const source = "\"a\" + \"b\"";
    const tokens = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(tokens.tokens);
    var expr = try expression.parse(std.testing.allocator, source, tokens.tokens);
    defer expr.deinit(std.testing.allocator);
    var result = try check(std.testing.allocator, source, expr);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(CheckError.invalid_binary_operands, result.check_error.?);
}

test "infers comparison as boolean" {
    const source = "4 >= 2";
    const tokens = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(tokens.tokens);
    var expr = try expression.parse(std.testing.allocator, source, tokens.tokens);
    defer expr.deinit(std.testing.allocator);
    var result = try check(std.testing.allocator, source, expr);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(Type.boolean, result.inferred[expr.root.?]);
}

test "rejects unary minus on boolean" {
    const source = "-true";
    const tokens = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(tokens.tokens);
    var expr = try expression.parse(std.testing.allocator, source, tokens.tokens);
    defer expr.deinit(std.testing.allocator);
    var result = try check(std.testing.allocator, source, expr);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(CheckError.invalid_unary_operand, result.check_error.?);
}
