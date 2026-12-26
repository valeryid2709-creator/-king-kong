const std = @import("std");
const lexer = @import("lexer.zig");

pub const NodeKind = enum { number, string, boolean, identifier, unary, binary, call };

pub const Node = struct {
    kind: NodeKind,
    start: usize,
    end: usize,
    token_kind: lexer.Kind,
    left: ?usize = null,
    right: ?usize = null,
    first_argument: ?usize = null,
    argument_count: usize = 0,
};

pub const ParseError = enum {
    expected_expression,
    expected_right_paren,
    expected_right_call_paren,
    expected_comma_or_call_end,
    trailing_tokens,
    invalid_token,
};

pub const Expression = struct {
    nodes: []Node,
    root: ?usize,
    parse_error: ?ParseError,
    error_offset: usize,

    pub fn deinit(self: *Expression, allocator: std.mem.Allocator) void {
        allocator.free(self.nodes);
        self.* = .{ .nodes = &.{}, .root = null, .parse_error = null, .error_offset = 0 };
    }
};

const Parser = struct {
    allocator: std.mem.Allocator,
    source: []const u8,
    tokens: []const lexer.Token,
    nodes: []Node,
    count: usize = 0,
    index: usize = 0,

    fn add(self: *Parser, node: Node) !usize {
        const n = self.count;
        self.nodes[n] = node;
        self.count += 1;
        return n;
    }

    fn current(self: *Parser) lexer.Token {
        return self.tokens[@min(self.index, self.tokens.len - 1)];
    }

    fn expression(self: *Parser, min_precedence: u8) anyerror!usize {
        var left = try self.prefix();
        while (true) {
            const op = self.current();
            const prec = precedence(op.kind);
            if (prec == 0 or prec < min_precedence) break;
            self.index += 1;
            const right = try self.expression(prec + 1);
            left = try self.add(.{
                .kind = .binary, .start = self.nodes[left].start, .end = self.nodes[right].end,
                .token_kind = op.kind, .left = left, .right = right,
            });
        }
        return left;
    }

    fn prefix(self: *Parser) anyerror!usize {
        const token = self.current();
        if (token.kind == .invalid) return error.InvalidToken;
        if (token.kind == .minus or token.kind == .bang) {
            self.index += 1;
            const child = try self.expression(7);
            return self.add(.{ .kind = .unary, .start = token.start, .end = self.nodes[child].end, .token_kind = token.kind, .left = child });
        }

        var node: usize = undefined;
        switch (token.kind) {
            .number => {
                self.index += 1;
                node = try self.add(.{ .kind = .number, .start = token.start, .end = token.end, .token_kind = token.kind });
            },
            .string => {
                self.index += 1;
                node = try self.add(.{ .kind = .string, .start = token.start, .end = token.end, .token_kind = token.kind });
            },
            .identifier => {
                self.index += 1;
                node = try self.add(.{ .kind = .identifier, .start = token.start, .end = token.end, .token_kind = token.kind });
            },
            .keyword => {
                if (!std.mem.eql(u8, self.source[token.start..token.end], "true") and
                    !std.mem.eql(u8, self.source[token.start..token.end], "false"))
                    return error.ExpectedExpression;
                self.index += 1;
                node = try self.add(.{ .kind = .boolean, .start = token.start, .end = token.end, .token_kind = token.kind });
            },
            .left_paren => {
                self.index += 1;
                node = try self.expression(1);
                if (self.current().kind != .right_paren) return error.ExpectedRightParen;
                self.index += 1;
            },
            else => return error.ExpectedExpression,
        }

        while (self.current().kind == .left_paren) {
            self.index += 1;
            const first = self.count;
            var argc: usize = 0;
            if (self.current().kind != .right_paren) {
                while (true) {
                    _ = try self.expression(1);
                    argc += 1;
                    if (self.current().kind == .comma) {
                        self.index += 1;
                        continue;
                    }
                    if (self.current().kind == .right_paren) break;
                    return error.ExpectedCommaOrCallEnd;
                }
            }
            if (self.current().kind != .right_paren) return error.ExpectedRightCallParen;
            const end = self.current().end;
            self.index += 1;
            node = try self.add(.{ .kind = .call, .start = self.nodes[node].start, .end = end, .token_kind = .left_paren, .left = node, .first_argument = if (argc == 0) null else first, .argument_count = argc });
        }
        return node;
    }
};

fn precedence(kind: lexer.Kind) u8 {
    return switch (kind) {
        .or_or => 1,
        .and_and => 2,
        .equal_equal, .bang_equal => 3,
        .less, .less_equal, .greater, .greater_equal => 4,
        .plus, .minus => 5,
        .star, .slash => 6,
        else => 0,
    };
}

/// Parses one expression. Node children and call arguments refer to indices
/// in the returned node array. The source must outlive the returned AST.
pub fn parse(allocator: std.mem.Allocator, source: []const u8, tokens: []const lexer.Token) !Expression {
    if (tokens.len == 0) return .{ .nodes = try allocator.alloc(Node, 0), .root = null, .parse_error = .expected_expression, .error_offset = 0 };
    var p = Parser{ .allocator = allocator, .source = source, .tokens = tokens, .nodes = try allocator.alloc(Node, tokens.len) };
    errdefer allocator.free(p.nodes);
    const root = p.expression(1) catch |err| {
        const compact = try allocator.realloc(p.nodes, p.count);
        const parse_error: ParseError = switch (err) {
            error.InvalidToken => .invalid_token,
            error.ExpectedRightParen => .expected_right_paren,
            error.ExpectedRightCallParen => .expected_right_call_paren,
            error.ExpectedCommaOrCallEnd => .expected_comma_or_call_end,
            else => .expected_expression,
        };
        return .{ .nodes = compact, .root = null, .parse_error = parse_error, .error_offset = p.current().start };
    };
    var parse_error: ?ParseError = null;
    var error_offset: usize = 0;
    if (p.current().kind != .eof) {
        parse_error = .trailing_tokens;
        error_offset = p.current().start;
    }
    const compact = try allocator.realloc(p.nodes, p.count);
    return .{ .nodes = compact, .root = root, .parse_error = parse_error, .error_offset = error_offset };
}

test "operator precedence builds multiplication below addition" {
    const source = "1 + 2 * 3";
    const lexed = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(lexed.tokens);
    var expr = try parse(std.testing.allocator, source, lexed.tokens);
    defer expr.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(?ParseError, null), expr.parse_error);
    const root = expr.nodes[expr.root.?];
    try std.testing.expectEqual(NodeKind.binary, root.kind);
    try std.testing.expectEqual(lexer.Kind.plus, root.token_kind);
    try std.testing.expectEqual(lexer.Kind.star, expr.nodes[root.right.?].token_kind);
}

test "parses unary and grouped expressions" {
    const source = "!(2 + 3)";
    const lexed = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(lexed.tokens);
    var expr = try parse(std.testing.allocator, source, lexed.tokens);
    defer expr.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(?ParseError, null), expr.parse_error);
    try std.testing.expectEqual(NodeKind.unary, expr.nodes[expr.root.?].kind);
}

test "parses nested function calls" {
    const source = "sum(1, max(2, 3))";
    const lexed = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(lexed.tokens);
    var expr = try parse(std.testing.allocator, source, lexed.tokens);
    defer expr.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(?ParseError, null), expr.parse_error);
    const call = expr.nodes[expr.root.?];
    try std.testing.expectEqual(NodeKind.call, call.kind);
    try std.testing.expectEqual(@as(usize, 2), call.argument_count);
}

test "reports trailing tokens" {
    const source = "1 2";
    const lexed = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(lexed.tokens);
    var expr = try parse(std.testing.allocator, source, lexed.tokens);
    defer expr.deinit(std.testing.allocator);
    try std.testing.expectEqual(ParseError.trailing_tokens, expr.parse_error.?);
}
