const std = @import("std");
const lexer = @import("lexer.zig");
const parser = @import("parser.zig");
const expression = @import("expression.zig");
const statements = @import("statements.zig");
const symbols = @import("symbols.zig");

pub const ErrorKind = enum {
    unknown_function,
    wrong_argument_count,
    wrong_argument_type,
    wrong_return_type,
    missing_return_value,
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

const ValueType = enum { number, string, boolean, unknown };

fn namedType(source: []const u8, start: ?usize, end: ?usize) ValueType {
    if (start == null or end == null) return .unknown;
    const name = source[start.?..end.?];
    if (std.mem.eql(u8, name, "number")) return .number;
    if (std.mem.eql(u8, name, "string")) return .string;
    if (std.mem.eql(u8, name, "boolean")) return .boolean;
    return .unknown;
}

fn parameterType(source: []const u8, tokens: []const lexer.Token, declaration: parser.FunctionDecl, wanted: usize) ValueType {
    var i = declaration.parameter_token_start;
    var index: usize = 0;
    while (i + 2 < declaration.parameter_token_end) {
        const type_token = tokens[i + 2];
        if (index == wanted) return namedType(source, type_token.start, type_token.end);
        i += 3;
        if (i < declaration.parameter_token_end and tokens[i].kind == .comma) i += 1;
        index += 1;
    }
    return .unknown;
}

fn assignBlockScopes(tree: statements.Tree, block_id: usize, next_scope: *usize, scope_ids: []usize) void {
    scope_ids[block_id] = next_scope.*;
    next_scope.* += 1;
    var child = tree.nodes[block_id].first_child;
    while (child) |child_id| {
        const node = tree.nodes[child_id];
        switch (node.kind) {
            .block => assignBlockScopes(tree, child_id, next_scope, scope_ids),
            .if_stmt, .while_stmt => {
                var nested = node.first_child;
                while (nested) |nested_id| {
                    if (tree.nodes[nested_id].kind == .block)
                        assignBlockScopes(tree, nested_id, next_scope, scope_ids);
                    nested = tree.nodes[nested_id].next_sibling;
                }
            },
            else => {},
        }
        child = node.next_sibling;
    }
}

fn scopeAtOffset(tree: statements.Tree, scope_ids: []const usize, offset: usize) ?usize {
    var selected: ?usize = null;
    var selected_width: usize = std.math.maxInt(usize);
    for (tree.nodes, 0..) |node, node_id| {
        if (node.kind != .block or scope_ids[node_id] == std.math.maxInt(usize)) continue;
        if (offset < node.start or offset > node.end) continue;
        const width = node.end - node.start;
        if (width <= selected_width) {
            selected = scope_ids[node_id];
            selected_width = width;
        }
    }
    return selected;
}

fn inferNode(
    source: []const u8,
    parsed: expression.Expression,
    node_id: usize,
    module: parser.Module,
    resolved_symbols: []const symbols.Symbol,
    scope_id: ?usize,
    scope_parents: []const ?usize,
) ValueType {
    const node = parsed.nodes[node_id];
    switch (node.kind) {
        .number => return .number,
        .string => return .string,
        .boolean => return .boolean,
        .identifier => {
            if (scope_id) |initial_scope| {
                var active_scope: ?usize = initial_scope;
                while (active_scope) |current_scope| {
                    var selected: ?symbols.Symbol = null;
                    for (resolved_symbols) |symbol| {
                        if (symbol.scope_id != current_scope or symbol.name_start > node.start) continue;
                        if (!std.mem.eql(u8, source[symbol.name_start..symbol.name_end], source[node.start..node.end])) continue;
                        if (selected == null or symbol.name_start > selected.?.name_start) selected = symbol;
                    }
                    if (selected) |symbol| {
                        return switch (symbol.value_type) {
                            .number => .number,
                            .string => .string,
                            .boolean => .boolean,
                            .unknown => .unknown,
                        };
                    }
                    active_scope = if (current_scope < scope_parents.len) scope_parents[current_scope] else null;
                }
                return .unknown;
            }
            var selected: ?symbols.Symbol = null;
            for (resolved_symbols) |symbol| {
                if (symbol.name_start > node.start) continue;
                if (!std.mem.eql(u8, source[symbol.name_start..symbol.name_end], source[node.start..node.end])) continue;
                if (selected == null or symbol.name_start > selected.?.name_start) selected = symbol;
            }
            const symbol = selected orelse return .unknown;
            return switch (symbol.value_type) {
                .number => .number,
                .string => .string,
                .boolean => .boolean,
                .unknown => .unknown,
            };
        },
        .unary => {
            const child = inferNode(source, parsed, node.left.?, module, resolved_symbols, scope_id, scope_parents);
            if (node.token_kind == .minus and child == .number) return .number;
            if (node.token_kind == .bang and child == .boolean) return .boolean;
            return .unknown;
        },
        .binary => {
            const left = inferNode(source, parsed, node.left.?, module, resolved_symbols, scope_id, scope_parents);
            const right = inferNode(source, parsed, node.right.?, module, resolved_symbols, scope_id, scope_parents);
            if (left != right or left == .unknown) return .unknown;
            return switch (node.token_kind) {
                .plus, .minus, .star, .slash => if (left == .number) .number else .unknown,
                .less, .less_equal, .greater, .greater_equal, .equal_equal, .bang_equal => .boolean,
                .and_and, .or_or => if (left == .boolean) .boolean else .unknown,
                else => .unknown,
            };
        },
        .call => {
            const target_id = node.left orelse return .unknown;
            const target = parsed.nodes[target_id];
            if (target.kind != .identifier) return .unknown;
            const target_index = functionIndex(source, module, target.start, target.end) orelse return .unknown;
            const declaration = module.functions[target_index];
            return namedType(source, declaration.return_type_start, declaration.return_type_end);
        },
    }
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
        const scope_ids = try allocator.alloc(usize, body.tree.nodes.len);
        defer allocator.free(scope_ids);
        @memset(scope_ids, std.math.maxInt(usize));
        if (body.tree.root) |root| {
            var next_scope: usize = 0;
            assignBlockScopes(body.tree, root, &next_scope, scope_ids);
        }
        const scope_parents: []const ?usize = if (@hasField(Body, "scope_parents")) body.scope_parents else &.{};

        for (body.tree.nodes) |statement| {
            const current_scope = scopeAtOffset(body.tree, scope_ids, statement.start);
            if (statement.kind == .return_stmt and function.return_type_start != null and statement.expression_start == null) {
                return .{ .error_kind = .missing_return_value, .error_function = body.function_index, .error_offset = statement.start };
            }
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

            if (statement.kind == .return_stmt) {
                const expected_return = namedType(source, function.return_type_start, function.return_type_end);
                const actual_return = if (parsed.root) |root| inferNode(source, parsed, root, module, body.resolved_symbols, current_scope, scope_parents) else .unknown;
                if (expected_return != .unknown and actual_return != .unknown and expected_return != actual_return) {
                    return .{ .error_kind = .wrong_return_type, .error_function = body.function_index, .error_offset = parsed.nodes[parsed.root.?].start };
                }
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
                if (node.first_argument) |first_argument| {
                    for (0..node.argument_count) |argument_index| {
                        const expected_type = parameterType(source, tokens, declaration, argument_index);
                        const actual_root = parsed.arguments[first_argument + argument_index];
                        const actual_type = inferNode(source, parsed, actual_root, module, body.resolved_symbols, current_scope, scope_parents);
                        if (expected_type != .unknown and actual_type != .unknown and expected_type != actual_type) {
                            return .{ .error_kind = .wrong_argument_type, .error_function = body.function_index, .error_offset = parsed.nodes[actual_root].start };
                        }
                    }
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

    const Body = struct { function_index: usize, tree: statements.Tree, resolved_symbols: []symbols.Symbol = &.{} };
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
    const Body = struct { function_index: usize, tree: statements.Tree, resolved_symbols: []symbols.Symbol = &.{} };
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
    const Body = struct { function_index: usize, tree: statements.Tree, resolved_symbols: []symbols.Symbol = &.{} };
    const bodies = [_]Body{.{ .function_index = 1, .tree = tree }};
    const result = try validate(Body, std.testing.allocator, source, lexed.tokens, module, &bodies);
    try std.testing.expectEqual(ErrorKind.wrong_argument_count, result.error_kind.?);
}


test "rejects a known argument type mismatch" {
    const source = "fn take(value: number) {}\nfn main() { take(\"wrong\") }";
    const lexed = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(lexed.tokens);
    var module = try parser.parse(std.testing.allocator, source, lexed.tokens);
    defer module.deinit(std.testing.allocator);
    const Body = struct { function_index: usize, tree: statements.Tree, resolved_symbols: []symbols.Symbol = &.{} };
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
    try std.testing.expectEqual(ErrorKind.wrong_argument_type, result.error_kind.?);
    try std.testing.expectEqual(@as(usize, std.mem.indexOf(u8, source, "\"wrong\"").?), result.error_offset);
}

test "accepts matching literal and arithmetic argument types" {
    const source = "fn take(value: number) {}\nfn main() { take(1 + 2) }";
    const lexed = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(lexed.tokens);
    var module = try parser.parse(std.testing.allocator, source, lexed.tokens);
    defer module.deinit(std.testing.allocator);
    const Body = struct { function_index: usize, tree: statements.Tree, resolved_symbols: []symbols.Symbol = &.{} };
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
