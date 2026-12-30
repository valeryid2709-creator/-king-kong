const std = @import("std");
const lexer = @import("lexer.zig");

pub const Kind = enum { block, variable, return_stmt, expression_stmt, if_stmt, while_stmt };
pub const ParseError = enum { expected_statement, expected_name, expected_equal, expected_expression, expected_block, expected_right_brace, expected_condition, invalid_token };

pub const Node = struct {
    kind: Kind,
    start: usize,
    end: usize,
    name_start: ?usize = null,
    name_end: ?usize = null,
    type_start: ?usize = null,
    type_end: ?usize = null,
    expression_start: ?usize = null,
    expression_end: ?usize = null,
    first_child: ?usize = null,
    child_count: usize = 0,
    next_sibling: ?usize = null,
    is_const: bool = false,
};

pub const Tree = struct {
    nodes: []Node,
    root: ?usize,
    parse_error: ?ParseError,
    error_offset: usize,
    pub fn deinit(self: *Tree, allocator: std.mem.Allocator) void {
        allocator.free(self.nodes);
        self.* = .{ .nodes = &.{}, .root = null, .parse_error = null, .error_offset = 0 };
    }
};

const Parser = struct {
    source: []const u8,
    tokens: []const lexer.Token,
    nodes: []Node,
    count: usize = 0,
    index: usize = 0,

    fn current(self: *Parser) lexer.Token {
        return self.tokens[@min(self.index, self.tokens.len - 1)];
    }
    fn word(self: *Parser, value: []const u8) bool {
        const t = self.current();
        return t.kind == .keyword and std.mem.eql(u8, self.source[t.start..t.end], value);
    }
    fn add(self: *Parser, node: Node) usize {
        const id = self.count;
        self.nodes[id] = node;
        self.count += 1;
        return id;
    }
    fn expressionEnd(self: *Parser, stop_at_brace: bool) usize {
        const start = self.index;
        var parens: usize = 0;
        while (self.current().kind != .eof) {
            const k = self.current().kind;
            if (parens == 0 and self.index > start) {
                const previous = self.tokens[self.index - 1];
                const next_token = self.current();
                if (std.mem.indexOfScalar(u8, self.source[previous.end..next_token.start], '\n') != null) break;
            }
            if (parens == 0 and (k == .right_brace or (stop_at_brace and k == .left_brace))) break;
            if (k == .left_paren) parens += 1;
            if (k == .right_paren) {
                if (parens == 0) break;
                parens -= 1;
            }
            self.index += 1;
        }
        return if (self.index == start) start else self.index;
    }
    fn block(self: *Parser) anyerror!usize {
        if (self.current().kind != .left_brace) return error.ExpectedBlock;
        const start = self.current().start;
        self.index += 1;
        const id = self.add(.{ .kind = .block, .start = start, .end = start });
        var children: usize = 0;
        var previous_child: ?usize = null;
        while (self.current().kind != .right_brace and self.current().kind != .eof) {
            const child = try self.statement();
            if (previous_child) |previous| self.nodes[previous].next_sibling = child else self.nodes[id].first_child = child;
            previous_child = child;
            children += 1;
        }
        if (self.current().kind != .right_brace) return error.ExpectedRightBrace;
        const end = self.current().end;
        self.index += 1;
        self.nodes[id].child_count = children;
        self.nodes[id].end = end;
        return id;
    }
    fn statement(self: *Parser) anyerror!usize {
        const t = self.current();
        if (t.kind == .invalid) return error.InvalidToken;
        if (wordAt(self.source, t, "let") or wordAt(self.source, t, "const") or wordAt(self.source, t, "var")) {
            const immutable = wordAt(self.source, t, "const");
            const start = t.start;
            self.index += 1;
            if (self.current().kind != .identifier) return error.ExpectedName;
            const name = self.current();
            self.index += 1;
            var ts: ?usize = null;
            var te: ?usize = null;
            if (self.current().kind == .colon) {
                self.index += 1;
                if (self.current().kind != .identifier) return error.ExpectedName;
                ts = self.current().start;
                te = self.current().end;
                self.index += 1;
            }
            if (self.current().kind != .equal) return error.ExpectedEqual;
            self.index += 1;
            const es = self.index;
            const ee = self.expressionEnd(false);
            if (ee == es) return error.ExpectedExpression;
            return self.add(.{ .kind = .variable, .start = start, .end = self.tokens[ee - 1].end, .name_start = name.start, .name_end = name.end, .type_start = ts, .type_end = te, .expression_start = es, .expression_end = ee, .is_const = immutable });
        }
        if (wordAt(self.source, t, "return")) {
            const start = t.start;
            self.index += 1;
            const es = self.index;
            const ee = self.expressionEnd(false);
            return self.add(.{ .kind = .return_stmt, .start = start, .end = if (ee > es) self.tokens[ee - 1].end else t.end, .expression_start = if (ee > es) es else null, .expression_end = if (ee > es) ee else null });
        }
        if (wordAt(self.source, t, "if") or wordAt(self.source, t, "while")) {
            const is_if = wordAt(self.source, t, "if");
            const start = t.start;
            self.index += 1;
            const es = self.index;
            const ee = self.expressionEnd(true);
            if (ee == es) return error.ExpectedCondition;
            const condition_end = self.tokens[ee - 1].end;
            const id = self.add(.{ .kind = if (is_if) .if_stmt else .while_stmt, .start = start, .end = condition_end, .expression_start = es, .expression_end = ee });
            self.index = ee;
            const first_block = try self.block();
            self.nodes[id].first_child = first_block;
            var previous_child = first_block;
            var children: usize = 1;
            if (is_if and wordAt(self.source, self.current(), "else")) {
                self.index += 1;
                if (wordAt(self.source, self.current(), "if")) {
                    const else_child = try self.statement();
                    self.nodes[previous_child].next_sibling = else_child;
                    previous_child = else_child;
                } else {
                    const else_child = try self.block();
                    self.nodes[previous_child].next_sibling = else_child;
                    previous_child = else_child;
                }
                children += 1;
            }
            self.nodes[id].child_count = children;
            self.nodes[id].end = self.nodes[self.count - 1].end;
            return id;
        }
        if (t.kind == .left_brace) return self.block();
        const es = self.index;
        const ee = self.expressionEnd(false);
        if (ee == es) return error.ExpectedStatement;
        return self.add(.{ .kind = .expression_stmt, .start = t.start, .end = self.tokens[ee - 1].end, .expression_start = es, .expression_end = ee });
    }
};

fn wordAt(source: []const u8, token: lexer.Token, value: []const u8) bool {
    return token.kind == .keyword and std.mem.eql(u8, source[token.start..token.end], value);
}


fn statementAlwaysReturns(tree: Tree, node_id: usize) bool {
    const node = tree.nodes[node_id];
    switch (node.kind) {
        .return_stmt => return true,
        .block => {
            var child = node.first_child;
            while (child) |id| {
                if (statementAlwaysReturns(tree, id)) return true;
                child = tree.nodes[id].next_sibling;
            }
            return false;
        },
        .if_stmt => {
            if (node.child_count != 2) return false;
            const first = node.first_child orelse return false;
            const second = tree.nodes[first].next_sibling orelse return false;
            return statementAlwaysReturns(tree, first) and statementAlwaysReturns(tree, second);
        },
        else => return false,
    }
}

/// Returns true only when every path through this block reaches a return.
/// Loops are deliberately not considered guaranteed to execute.
pub fn alwaysReturns(tree: Tree, root_id: usize) bool {
    return statementAlwaysReturns(tree, root_id);
}

test "return analysis requires both branches of a conditional" {
    const source = "{ if ready { return 1 } else { work() } }";
    const l = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(l.tokens);
    var tree = try parse(std.testing.allocator, source, l.tokens);
    defer tree.deinit(std.testing.allocator);
    try std.testing.expect(!alwaysReturns(tree, tree.root.?));
}

test "return analysis accepts nested exhaustive conditionals" {
    const source = "{ if a { if b { return 1 } else { return 2 } } else { return 3 } }";
    const l = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(l.tokens);
    var tree = try parse(std.testing.allocator, source, l.tokens);
    defer tree.deinit(std.testing.allocator);
    try std.testing.expect(alwaysReturns(tree, tree.root.?));
}

test "return analysis recognizes a later unconditional return" {
    const source = "{ if ready { return 1 } return 2 }";
    const l = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(l.tokens);
    var tree = try parse(std.testing.allocator, source, l.tokens);
    defer tree.deinit(std.testing.allocator);
    try std.testing.expect(alwaysReturns(tree, tree.root.?));
}

pub fn parse(allocator: std.mem.Allocator, source: []const u8, tokens: []const lexer.Token) !Tree {
    if (tokens.len == 0) return .{ .nodes = try allocator.alloc(Node, 0), .root = null, .parse_error = .expected_statement, .error_offset = 0 };
    var p = Parser{ .source = source, .tokens = tokens, .nodes = try allocator.alloc(Node, tokens.len) };
    errdefer allocator.free(p.nodes);
    const root = p.block() catch |err| {
        const compact = try allocator.realloc(p.nodes, p.count);
        const pe: ParseError = switch (err) {
            error.ExpectedName => .expected_name,
            error.ExpectedEqual => .expected_equal,
            error.ExpectedExpression => .expected_expression,
            error.ExpectedBlock => .expected_block,
            error.ExpectedRightBrace => .expected_right_brace,
            error.ExpectedCondition => .expected_condition,
            error.InvalidToken => .invalid_token,
            else => .expected_statement,
        };
        return .{ .nodes = compact, .root = null, .parse_error = pe, .error_offset = p.current().start };
    };
    var pe: ?ParseError = null;
    var offset: usize = 0;
    if (p.current().kind != .eof) { pe = .expected_statement; offset = p.current().start; }
    const compact = try allocator.realloc(p.nodes, p.count);
    return .{ .nodes = compact, .root = root, .parse_error = pe, .error_offset = offset };
}

test "parses declarations and return inside a block" {
    const source = "{\n let speed: number = 4\n return speed\n}";
    const l = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(l.tokens);
    var tree = try parse(std.testing.allocator, source, l.tokens);
    defer tree.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(?ParseError, null), tree.parse_error);
    const root = tree.nodes[tree.root.?];
    try std.testing.expectEqual(@as(usize, 2), root.child_count);
    try std.testing.expectEqual(Kind.variable, tree.nodes[root.first_child.?].kind);
    const first = root.first_child.?;
    const second = tree.nodes[first].next_sibling.?;
    try std.testing.expectEqual(Kind.return_stmt, tree.nodes[second].kind);
}

test "parses if else and while blocks" {
    const source = "{ if true { work() } else { stop() } while false { wait() } }";
    const l = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(l.tokens);
    var tree = try parse(std.testing.allocator, source, l.tokens);
    defer tree.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(?ParseError, null), tree.parse_error);
    try std.testing.expectEqual(@as(usize, 2), tree.nodes[tree.root.?].child_count);
}

test "direct children remain linked across nested blocks" {
    const source = "{\n let a = 1\n { let b = 2 }\n let c = 3\n}";
    const l = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(l.tokens);
    var tree = try parse(std.testing.allocator, source, l.tokens);
    defer tree.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(?ParseError, null), tree.parse_error);
    const root = tree.nodes[tree.root.?];
    try std.testing.expectEqual(@as(usize, 3), root.child_count);
    const a = root.first_child.?;
    const nested = tree.nodes[a].next_sibling.?;
    const c = tree.nodes[nested].next_sibling.?;
    try std.testing.expectEqual(Kind.variable, tree.nodes[a].kind);
    try std.testing.expectEqual(Kind.block, tree.nodes[nested].kind);
    try std.testing.expectEqual(Kind.variable, tree.nodes[c].kind);
    try std.testing.expect(tree.nodes[c].next_sibling == null);
}
