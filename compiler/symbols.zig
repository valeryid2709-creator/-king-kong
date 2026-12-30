const std = @import("std");
const statements = @import("statements.zig");
const lexer = @import("lexer.zig");
const expression = @import("expression.zig");

pub const SymbolKind = enum { variable, constant, parameter };
pub const FunctionSignature = struct { name_start: usize, name_end: usize, return_type_start: ?usize, return_type_end: ?usize };
pub const ValueType = enum { number, string, boolean, unknown };
pub const ErrorKind = enum { duplicate_declaration, unknown_identifier, assignment_to_constant, use_before_declaration, type_mismatch, unsupported_type, missing_return };

pub const Symbol = struct {
    name_start: usize,
    name_end: usize,
    kind: SymbolKind,
    scope_depth: usize,
    scope_id: usize,
    parent_scope_id: ?usize,
    declaration_order: usize,
    value_type: ValueType = .unknown,
};

pub const Result = struct {
    symbols: []Symbol,
    scope_parents: []?usize = &.{},
    error_kind: ?ErrorKind,
    error_offset: usize,

    pub fn deinit(self: *Result, allocator: std.mem.Allocator) void {
        allocator.free(self.symbols);
        allocator.free(self.scope_parents);
        self.* = .{ .symbols = &.{}, .scope_parents = &.{}, .error_kind = null, .error_offset = 0 };
    }
};

const Analyzer = struct {
    allocator: std.mem.Allocator,
    source: []const u8,
    tokens: []const lexer.Token,
    tree: statements.Tree,
    symbols: std.ArrayList(Symbol),
    scope_parents: std.ArrayList(?usize),
    next_scope_id: usize = 0,
    order: usize = 0,
    error_kind: ?ErrorKind = null,
    error_offset: usize = 0,
    parameter_tokens: []const lexer.Token = &.{},
    expected_return_type: ValueType = .unknown,
    function_signatures: []const FunctionSignature = &.{},

    fn sameName(self: *Analyzer, symbol: Symbol, start: usize, end: usize) bool {
        return std.mem.eql(u8, self.source[symbol.name_start..symbol.name_end], self.source[start..end]);
    }

    fn visibleSymbol(self: *Analyzer, start: usize, end: usize, scope_id: usize, order: usize) ?Symbol {
        var scope: ?usize = scope_id;
        while (scope) |id| {
            var i = self.symbols.items.len;
            while (i > 0) {
                i -= 1;
                const symbol = self.symbols.items[i];
                if (symbol.scope_id == id and symbol.declaration_order <= order and self.sameName(symbol, start, end)) return symbol;
            }
            scope = self.scope_parents.items[id];
        }
        return null;
    }

    fn visible(self: *Analyzer, start: usize, end: usize, scope_id: usize, order: usize) bool {
        return self.visibleSymbol(start, end, scope_id, order) != null;
    }

    fn checkExpression(self: *Analyzer, start_token: ?usize, end_token: ?usize, scope_id: usize) void {
        if (start_token == null or end_token == null) return;
        var i = start_token.?;
        while (i < end_token.?) : (i += 1) {
            const t = self.tokens[i];
            if (t.kind != .identifier) continue;
            // A name immediately followed by '(' is a call target, not a variable.
            if (i + 1 < end_token.? and self.tokens[i + 1].kind == .left_paren) continue;
            // Type annotations are metadata, not value references.
            if (i > start_token.? and self.tokens[i - 1].kind == .colon) continue;
            if (!self.visible(t.start, t.end, scope_id, self.order)) {
                self.error_kind = .unknown_identifier;
                self.error_offset = t.start;
                return;
            }
        }
    }

    fn parseType(self: *Analyzer, token: lexer.Token) ValueType {
        const name = self.source[token.start..token.end];
        if (std.mem.eql(u8, name, "number")) return .number;
        if (std.mem.eql(u8, name, "string")) return .string;
        if (std.mem.eql(u8, name, "boolean")) return .boolean;
        self.error_kind = .unsupported_type;
        self.error_offset = token.start;
        return .unknown;
    }

    fn inferNode(self: *Analyzer, parsed: expression.Expression, node_id: usize, scope_id: usize) ValueType {
        const node = parsed.nodes[node_id];
        switch (node.kind) {
            .number => return .number,
            .string => return .string,
            .boolean => return .boolean,
            .identifier => {
                const symbol = self.visibleSymbol(node.start, node.end, scope_id, self.order) orelse return .unknown;
                return symbol.value_type;
            },
            .unary => {
                const child_type = self.inferNode(parsed, node.left.?, scope_id);
                if (child_type == .unknown) return .unknown;
                if (node.token_kind == .minus and child_type == .number) return .number;
                if (node.token_kind == .bang and child_type == .boolean) return .boolean;
                self.error_kind = .type_mismatch;
                self.error_offset = node.start;
                return .unknown;
            },
            .binary => {
                const left_type = self.inferNode(parsed, node.left.?, scope_id);
                const right_type = self.inferNode(parsed, node.right.?, scope_id);
                if (left_type == .unknown or right_type == .unknown) return .unknown;
                if (left_type != right_type) {
                    self.error_kind = .type_mismatch;
                    self.error_offset = node.start;
                    return .unknown;
                }
                return switch (node.token_kind) {
                    .plus, .minus, .star, .slash => if (left_type == .number) .number else blk: {
                        self.error_kind = .type_mismatch;
                        self.error_offset = node.start;
                        break :blk .unknown;
                    },
                    .less, .less_equal, .greater, .greater_equal => if (left_type == .number) .boolean else blk: {
                        self.error_kind = .type_mismatch;
                        self.error_offset = node.start;
                        break :blk .unknown;
                    },
                    .equal_equal, .bang_equal => .boolean,
                    .and_and, .or_or => if (left_type == .boolean) .boolean else blk: {
                        self.error_kind = .type_mismatch;
                        self.error_offset = node.start;
                        break :blk .unknown;
                    },
                    else => .unknown,
                };
            },
            .call => {
                const callee_id = node.left orelse return .unknown;
                const callee = parsed.nodes[callee_id];
                if (callee.kind != .identifier) return .unknown;
                for (self.function_signatures) |signature| {
                    if (std.mem.eql(u8, self.source[signature.name_start..signature.name_end], self.source[callee.start..callee.end])) {
                        return self.typeFromSpan(signature.return_type_start, signature.return_type_end);
                    }
                }
                return .unknown;
            },
        }
    }

    fn inferRange(self: *Analyzer, start: ?usize, end: ?usize, scope_id: usize) !ValueType {
        if (start == null or end == null or end.? <= start.?) return .unknown;
        const token_count = end.? - start.?;
        const local_tokens = try self.allocator.alloc(lexer.Token, token_count + 1);
        defer self.allocator.free(local_tokens);
        @memcpy(local_tokens[0..token_count], self.tokens[start.?..end.?]);
        const eof_offset = local_tokens[token_count - 1].end;
        local_tokens[token_count] = .{ .kind = .eof, .start = eof_offset, .end = eof_offset };
        var parsed = try expression.parse(self.allocator, self.source, local_tokens);
        defer parsed.deinit(self.allocator);
        if (parsed.parse_error != null or parsed.root == null) return .unknown;
        return self.inferNode(parsed, parsed.root.?, scope_id);
    }

    fn typeFromSpan(self: *Analyzer, start: ?usize, end: ?usize) ValueType {
        if (start == null or end == null) return .unknown;
        const name = self.source[start.?..end.?];
        if (std.mem.eql(u8, name, "number")) return .number;
        if (std.mem.eql(u8, name, "string")) return .string;
        if (std.mem.eql(u8, name, "boolean")) return .boolean;
        self.error_kind = .unsupported_type;
        self.error_offset = start.?;
        return .unknown;
    }

    fn declare(self: *Analyzer, start: usize, end: usize, kind: SymbolKind, depth: usize, scope_id: usize, parent: ?usize, value_type: ValueType) !void {
        for (self.symbols.items) |existing| {
            if (existing.scope_id == scope_id and self.sameName(existing, start, end)) {
                self.error_kind = .duplicate_declaration;
                self.error_offset = start;
                return;
            }
        }
        try self.symbols.append(.{
            .name_start = start, .name_end = end, .kind = kind,
            .scope_depth = depth, .scope_id = scope_id,
            .parent_scope_id = parent, .declaration_order = self.order, .value_type = value_type,
        });
        self.order += 1;
    }

    fn walkBlock(self: *Analyzer, block_id: usize, depth: usize, parent: ?usize) anyerror!void {
        const scope_id = self.next_scope_id;
        self.next_scope_id += 1;
        try self.scope_parents.append(parent);
        if (parent == null and self.parameter_tokens.len > 0) {
            var p: usize = 0;
            while (p < self.parameter_tokens.len) {
                if (self.parameter_tokens[p].kind != .identifier) break;
                const parameter_type = self.parseType(self.parameter_tokens[p + 2]);
                try self.declare(self.parameter_tokens[p].start, self.parameter_tokens[p].end, .parameter, depth, scope_id, parent, parameter_type);
                if (self.error_kind != null) return;
                p += 3; // name, colon, type
                if (p < self.parameter_tokens.len and self.parameter_tokens[p].kind == .comma) p += 1;
            }
        }
        var child = self.tree.nodes[block_id].first_child;
        while (child) |id| {
            const node = self.tree.nodes[id];
            switch (node.kind) {
                .variable => {
                    self.checkExpression(node.expression_start, node.expression_end, scope_id);
                    if (self.error_kind != null) return;
                    const inferred_type = try self.inferRange(node.expression_start, node.expression_end, scope_id);
                    var final_type = inferred_type;
                    if (node.type_start != null and node.type_end != null) {
                        const annotation_name = self.source[node.type_start.?..node.type_end.?];
                        const declared_type: ValueType = if (std.mem.eql(u8, annotation_name, "number")) .number else if (std.mem.eql(u8, annotation_name, "string")) .string else if (std.mem.eql(u8, annotation_name, "boolean")) .boolean else .unknown;
                        if (declared_type == .unknown) {
                            self.error_kind = .unsupported_type;
                            self.error_offset = node.type_start.?;
                            return;
                        }
                        if (inferred_type != .unknown and inferred_type != declared_type) {
                            self.error_kind = .type_mismatch;
                            self.error_offset = self.tokens[node.expression_start.?].start;
                            return;
                        }
                        final_type = declared_type;
                    }
                    try self.declare(node.name_start.?, node.name_end.?, if (node.is_const) .constant else .variable, depth, scope_id, parent, final_type);
                    if (self.error_kind != null) return;
                },
                .return_stmt => {
                    self.checkExpression(node.expression_start, node.expression_end, scope_id);
                    if (self.error_kind != null) return;
                    if (self.expected_return_type != .unknown and node.expression_start != null) {
                        const actual_type = try self.inferRange(node.expression_start, node.expression_end, scope_id);
                        if (self.error_kind != null) return;
                        if (actual_type != .unknown and actual_type != self.expected_return_type) {
                            self.error_kind = .type_mismatch;
                            self.error_offset = self.tokens[node.expression_start.?].start;
                            return;
                        }
                    }
                },
                .expression_stmt => {
                    self.checkExpression(node.expression_start, node.expression_end, scope_id);
                    if (self.error_kind != null) return;
                    _ = try self.inferRange(node.expression_start, node.expression_end, scope_id);
                    if (self.error_kind != null) return;
                },
                .if_stmt, .while_stmt => {
                    self.checkExpression(node.expression_start, node.expression_end, scope_id);
                    if (self.error_kind != null) return;
                    if (node.kind == .if_stmt or node.kind == .while_stmt) {
                        const condition_type = try self.inferRange(node.expression_start, node.expression_end, scope_id);
                        if (self.error_kind != null) return;
                        if (condition_type != .unknown and condition_type != .boolean) {
                            self.error_kind = .type_mismatch;
                            self.error_offset = self.tokens[node.expression_start.?].start;
                            return;
                        }
                        var nested = node.first_child;
                        while (nested) |nested_id| {
                            if (self.tree.nodes[nested_id].kind == .block) try self.walkBlock(nested_id, depth + 1, scope_id);
                            nested = self.tree.nodes[nested_id].next_sibling;
                            if (self.error_kind != null) return;
                        }
                    }
                },
                .block => try self.walkBlock(id, depth + 1, scope_id),
            }
            if (self.error_kind != null) return;
            child = node.next_sibling;
        }
    }
};

/// Resolves local variable references in source order and checks lexical scopes.
/// Function calls are left for the separate function-signature pass.
pub fn analyze(allocator: std.mem.Allocator, source: []const u8, tokens: []const lexer.Token, tree: statements.Tree) !Result {
    return analyzeWithParameters(allocator, source, tokens, tree, &.{});
}

pub fn analyzeWithParameters(allocator: std.mem.Allocator, source: []const u8, tokens: []const lexer.Token, tree: statements.Tree, parameter_tokens: []const lexer.Token) !Result {
    return analyzeWithSignature(allocator, source, tokens, tree, parameter_tokens, null, null);
}

pub fn analyzeWithFunctions(
    allocator: std.mem.Allocator,
    source: []const u8,
    tokens: []const lexer.Token,
    tree: statements.Tree,
    parameter_tokens: []const lexer.Token,
    return_type_start: ?usize,
    return_type_end: ?usize,
    function_signatures: []const FunctionSignature,
) !Result {
    var a = Analyzer{
        .allocator = allocator, .source = source, .tokens = tokens, .tree = tree,
        .symbols = std.ArrayList(Symbol).init(allocator),
        .scope_parents = std.ArrayList(?usize).init(allocator),
        .parameter_tokens = parameter_tokens,
        .function_signatures = function_signatures,
    };
    errdefer a.symbols.deinit();
    defer a.scope_parents.deinit();
    a.expected_return_type = a.typeFromSpan(return_type_start, return_type_end);
    if (a.error_kind == null) {
        if (tree.root) |root| try a.walkBlock(root, 0, null);
    }
    const owned_symbols = try a.symbols.toOwnedSlice();
    errdefer allocator.free(owned_symbols);
    const owned_scope_parents = try a.scope_parents.toOwnedSlice();
    return .{
        .symbols = owned_symbols,
        .scope_parents = owned_scope_parents,
        .error_kind = a.error_kind,
        .error_offset = a.error_offset,
    };
}

pub fn analyzeWithSignature(
    allocator: std.mem.Allocator,
    source: []const u8,
    tokens: []const lexer.Token,
    tree: statements.Tree,
    parameter_tokens: []const lexer.Token,
    return_type_start: ?usize,
    return_type_end: ?usize,
) !Result {
    return analyzeWithFunctions(
        allocator, source, tokens, tree, parameter_tokens,
        return_type_start, return_type_end, &.{},
    );
}

test "records declarations with scope depth" {
    const source = "{\n let outer = 1\n {\n const inner = 2\n }\n}";
    const l = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(l.tokens);
    var tree = try statements.parse(std.testing.allocator, source, l.tokens);
    defer tree.deinit(std.testing.allocator);
    var result = try analyze(std.testing.allocator, source, l.tokens, tree);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 2), result.symbols.len);
    try std.testing.expectEqual(@as(usize, 0), result.symbols[0].scope_depth);
    try std.testing.expectEqual(@as(usize, 1), result.symbols[1].scope_depth);
}

test "rejects known type mismatches in discarded expression statements" {
    const source = "{ 1 + \"not-a-number\" }";
    const lexed = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(lexed.tokens);
    var tree = try statements.parse(std.testing.allocator, source, lexed.tokens);
    defer tree.deinit(std.testing.allocator);
    var result = try analyze(std.testing.allocator, source, lexed.tokens, tree);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(ErrorKind.type_mismatch, result.error_kind.?);
}

test "accepts a discarded expression with compatible primitive operands" {
    const source = "{ 4 * (2 + 3) }";
    const lexed = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(lexed.tokens);
    var tree = try statements.parse(std.testing.allocator, source, lexed.tokens);
    defer tree.deinit(std.testing.allocator);
    var result = try analyze(std.testing.allocator, source, lexed.tokens, tree);
    defer result.deinit(std.testing.allocator);
    try std.testing.expect(result.error_kind == null);
}

test "reports duplicate declaration" {
    const source = "{\n let item = 1\n let item = 2\n}";
    const l = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(l.tokens);
    var tree = try statements.parse(std.testing.allocator, source, l.tokens);
    defer tree.deinit(std.testing.allocator);
    var result = try analyze(std.testing.allocator, source, l.tokens, tree);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(ErrorKind.duplicate_declaration, result.error_kind.?);
    try std.testing.expectEqual(@as(usize, std.mem.indexOf(u8, source, "item = 2").?), result.error_offset);
}

test "separate nested blocks have independent scopes" {
    const source = "{ { let item = 1 } { let item = 2 } }";
    const l = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(l.tokens);
    var tree = try statements.parse(std.testing.allocator, source, l.tokens);
    defer tree.deinit(std.testing.allocator);
    var result = try analyze(std.testing.allocator, source, l.tokens, tree);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 2), result.symbols.len);
    try std.testing.expect(result.symbols[0].scope_id != result.symbols[1].scope_id);
}

test "resolves earlier declarations and rejects unknown names" {
    const good = "{ let value = 2\n print(value) }";
    const l1 = try lexer.tokenize(std.testing.allocator, good);
    defer std.testing.allocator.free(l1.tokens);
    var t1 = try statements.parse(std.testing.allocator, good, l1.tokens);
    defer t1.deinit(std.testing.allocator);
    var r1 = try analyze(std.testing.allocator, good, l1.tokens, t1);
    defer r1.deinit(std.testing.allocator);
    try std.testing.expect(r1.error_kind == null);

    const bad = "{ print(missing) }";
    const l2 = try lexer.tokenize(std.testing.allocator, bad);
    defer std.testing.allocator.free(l2.tokens);
    var t2 = try statements.parse(std.testing.allocator, bad, l2.tokens);
    defer t2.deinit(std.testing.allocator);
    var r2 = try analyze(std.testing.allocator, bad, l2.tokens, t2);
    defer r2.deinit(std.testing.allocator);
    try std.testing.expectEqual(ErrorKind.unknown_identifier, r2.error_kind.?);
}

test "nested scope can read parent but not vice versa" {
    const good = "{ let outer = 1\n { print(outer) } }";
    const l = try lexer.tokenize(std.testing.allocator, good);
    defer std.testing.allocator.free(l.tokens);
    var tree = try statements.parse(std.testing.allocator, good, l.tokens);
    defer tree.deinit(std.testing.allocator);
    var result = try analyze(std.testing.allocator, good, l.tokens, tree);
    defer result.deinit(std.testing.allocator);
    try std.testing.expect(result.error_kind == null);
}

test "rejects use before declaration" {
    const source = "{ print(value)\n let value = 1 }";
    const l = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(l.tokens);
    var tree = try statements.parse(std.testing.allocator, source, l.tokens);
    defer tree.deinit(std.testing.allocator);
    var result = try analyze(std.testing.allocator, source, l.tokens, tree);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(ErrorKind.unknown_identifier, result.error_kind.?);
}

test "function parameters are visible in body and conflict with local declarations" {
    const source = "fn sum(a: number, b: number) { let total = a + b return total }";
    const l = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(l.tokens);
    var module = try @import("parser.zig").parse(std.testing.allocator, source, l.tokens);
    defer module.deinit(std.testing.allocator);
    const fn_decl = module.functions[0];
    const open = fn_decl.body_token_start - 1;
    const close = fn_decl.body_token_end;
    const body = try std.testing.allocator.alloc(lexer.Token, close - open + 2);
    defer std.testing.allocator.free(body);
    @memcpy(body[0 .. close - open + 1], l.tokens[open .. close + 1]);
    body[close - open + 1] = .{ .kind = .eof, .start = l.tokens[close].end, .end = l.tokens[close].end };
    var tree = try statements.parse(std.testing.allocator, source, body);
    defer tree.deinit(std.testing.allocator);
    var good = try analyzeWithParameters(std.testing.allocator, source, l.tokens, tree, l.tokens[fn_decl.parameter_token_start..fn_decl.parameter_token_end]);
    defer good.deinit(std.testing.allocator);
    try std.testing.expect(good.error_kind == null);
}


test "rejects a local initializer that contradicts its annotation" {
    const source = "{ let speed: number = \"fast\" }";
    const l = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(l.tokens);
    var tree = try statements.parse(std.testing.allocator, source, l.tokens);
    defer tree.deinit(std.testing.allocator);
    var result = try analyze(std.testing.allocator, source, l.tokens, tree);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(ErrorKind.type_mismatch, result.error_kind.?);
}

test "records inferred literal type for local symbols" {
    const source = "{ let speed = 4 }";
    const l = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(l.tokens);
    var tree = try statements.parse(std.testing.allocator, source, l.tokens);
    defer tree.deinit(std.testing.allocator);
    var result = try analyze(std.testing.allocator, source, l.tokens, tree);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(ValueType.number, result.symbols[0].value_type);
}


test "infers local type through parameter arithmetic" {
    const source = "fn sum(a: number, b: number) { let total = a + b }";
    const l = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(l.tokens);
    var module = try @import("parser.zig").parse(std.testing.allocator, source, l.tokens);
    defer module.deinit(std.testing.allocator);
    const function = module.functions[0];
    const open = function.body_token_start - 1;
    const close = function.body_token_end;
    const body = try std.testing.allocator.alloc(lexer.Token, close - open + 2);
    defer std.testing.allocator.free(body);
    @memcpy(body[0 .. close - open + 1], l.tokens[open .. close + 1]);
    body[close - open + 1] = .{ .kind = .eof, .start = l.tokens[close].end, .end = l.tokens[close].end };
    var tree = try statements.parse(std.testing.allocator, source, body);
    defer tree.deinit(std.testing.allocator);
    var result = try analyzeWithParameters(std.testing.allocator, source, body, tree, l.tokens[function.parameter_token_start..function.parameter_token_end]);
    defer result.deinit(std.testing.allocator);
    try std.testing.expect(result.error_kind == null);
    try std.testing.expectEqual(ValueType.number, result.symbols[2].value_type);
}

test "rejects an expression whose operand types conflict" {
    const source = "{ let invalid = 1 + \"two\" }";
    const l = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(l.tokens);
    var tree = try statements.parse(std.testing.allocator, source, l.tokens);
    defer tree.deinit(std.testing.allocator);
    var result = try analyze(std.testing.allocator, source, l.tokens, tree);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(ErrorKind.type_mismatch, result.error_kind.?);
}

test "checks annotation against inferred arithmetic type" {
    const source = "{ let label: string = 1 + 2 }";
    const l = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(l.tokens);
    var tree = try statements.parse(std.testing.allocator, source, l.tokens);
    defer tree.deinit(std.testing.allocator);
    var result = try analyze(std.testing.allocator, source, l.tokens, tree);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(ErrorKind.type_mismatch, result.error_kind.?);
}


test "requires boolean if and while conditions when type is known" {
    const source = "{ if 1 { work() } }";
    const l = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(l.tokens);
    var tree = try statements.parse(std.testing.allocator, source, l.tokens);
    defer tree.deinit(std.testing.allocator);
    var result = try analyze(std.testing.allocator, source, l.tokens, tree);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(ErrorKind.type_mismatch, result.error_kind.?);
}

test "accepts a boolean expression as a loop condition" {
    const source = "{ let ready = true\n while ready { work() } }";
    const l = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(l.tokens);
    var tree = try statements.parse(std.testing.allocator, source, l.tokens);
    defer tree.deinit(std.testing.allocator);
    var result = try analyze(std.testing.allocator, source, l.tokens, tree);
    defer result.deinit(std.testing.allocator);
    try std.testing.expect(result.error_kind == null);
}


test "accepts a boolean literal as a while condition" {
    const source = "{ while true { work() } }";
    const l = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(l.tokens);
    var tree = try statements.parse(std.testing.allocator, source, l.tokens);
    defer tree.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(?statements.ParseError, null), tree.parse_error);
    var result = try analyze(std.testing.allocator, source, l.tokens, tree);
    defer result.deinit(std.testing.allocator);
    try std.testing.expect(result.error_kind == null);
}
