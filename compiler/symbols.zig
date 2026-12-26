const std = @import("std");
const statements = @import("statements.zig");
const lexer = @import("lexer.zig");

pub const SymbolKind = enum { variable, constant };
pub const ErrorKind = enum { duplicate_declaration, unknown_identifier, assignment_to_constant, use_before_declaration };
pub const Symbol = struct {
    name_start: usize,
    name_end: usize,
    kind: SymbolKind,
    scope_depth: usize,
    scope_id: usize,
};

pub const Result = struct {
    symbols: []Symbol,
    error_kind: ?ErrorKind,
    error_offset: usize,
    pub fn deinit(self: *Result, allocator: std.mem.Allocator) void {
        allocator.free(self.symbols);
        self.* = .{ .symbols = &.{}, .error_kind = null, .error_offset = 0 };
    }
};

/// A first semantic pass for block-local declarations. It deliberately works
/// on source/token ranges, avoiding duplicated identifier strings.
pub fn analyze(allocator: std.mem.Allocator, source: []const u8, _tokens: []const lexer.Token, tree: statements.Tree) !Result {
    var symbols = std.ArrayList(Symbol).empty;
    errdefer symbols.deinit(allocator);
    const root = tree.root orelse return .{ .symbols = try allocator.alloc(Symbol, 0), .error_kind = null, .error_offset = 0 };
    var next_scope_id: usize = 0;
    try walkBlock(allocator, &symbols, source, tree, root, 0, &next_scope_id);
    return .{ .symbols = try symbols.toOwnedSlice(allocator), .error_kind = null, .error_offset = 0 };
}

fn sameName(source: []const u8, a: Symbol, start: usize, end: usize) bool {
    return std.mem.eql(u8, source[a.name_start..a.name_end], source[start..end]);
}

fn walkBlock(allocator: std.mem.Allocator, symbols: *std.ArrayList(Symbol), source: []const u8, tree: statements.Tree, block_id: usize, depth: usize, next_scope_id: *usize) anyerror!void {
    const scope_id = next_scope_id.*;
    next_scope_id.* += 1;
    var child = tree.nodes[block_id].first_child;
    while (child) |id| {
        const node = tree.nodes[id];
        switch (node.kind) {
            .variable => {
                const ns = node.name_start.?;
                const ne = node.name_end.?;
                for (symbols.items) |existing| {
                    if (existing.scope_id == scope_id and sameName(source, existing, ns, ne)) return error.DuplicateDeclaration;
                }
                try symbols.append(allocator, .{
                    .name_start = ns, .name_end = ne,
                    .kind = if (node.is_const) .constant else .variable,
                    .scope_depth = depth, .scope_id = scope_id,
                });
            },
            .block => try walkBlock(allocator, symbols, source, tree, id, depth + 1, next_scope_id),
            .if_stmt, .while_stmt => {
                var nested = node.first_child;
                while (nested) |nested_id| {
                    if (tree.nodes[nested_id].kind == .block)
                        try walkBlock(allocator, symbols, source, tree, nested_id, depth + 1, next_scope_id);
                    nested = tree.nodes[nested_id].next_sibling;
                }
            },
            else => {},
        }
        child = node.next_sibling;
    }
}

test "records declarations with scope depth" {
    const source = "{\n let outer = 1\n {\n const inner = 2\n }\n}";
    const l = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(l.tokens);
    var tree = try statements.parse(std.testing.allocator, source, l.tokens);
    defer tree.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(?statements.ParseError, null), tree.parse_error);
    var result = try analyze(std.testing.allocator, source, l.tokens, tree);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 2), result.symbols.len);
    try std.testing.expectEqual(@as(usize, 0), result.symbols[0].scope_depth);
    try std.testing.expectEqual(@as(usize, 1), result.symbols[1].scope_depth);
}

test "rejects duplicate declaration in one scope" {
    const source = "{\n let item = 1\n let item = 2\n}";
    const l = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(l.tokens);
    var tree = try statements.parse(std.testing.allocator, source, l.tokens);
    defer tree.deinit(std.testing.allocator);
    const result = analyze(std.testing.allocator, source, l.tokens, tree);
    try std.testing.expectError(error.DuplicateDeclaration, result);
}

test "separate nested blocks have independent scopes" {
    const source = "{ { let item = 1 } { let item = 2 } }";
    const l = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(l.tokens);
    var tree = try statements.parse(std.testing.allocator, source, l.tokens);
    defer tree.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(?statements.ParseError, null), tree.parse_error);
    var result = try analyze(std.testing.allocator, source, l.tokens, tree);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 2), result.symbols.len);
    try std.testing.expect(result.symbols[0].scope_id != result.symbols[1].scope_id);
}
