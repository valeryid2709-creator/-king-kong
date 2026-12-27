const std = @import("std");
const lexer = @import("lexer.zig");
const expression = @import("expression.zig");
const ir = @import("ir.zig");
const ir_verify = @import("ir_verify.zig");
const symbol_table = @import("symbols.zig");

pub const LowerError = error{
    InvalidExpression,
    UnsupportedExpression,
    TypeMismatch,
    ReturnTypeMismatch,
    InvalidIr,
};

const LoweredValue = struct { value: ir.ValueId, value_type: ir.Type };
const BinaryOperation = struct { opcode: ir.Opcode, left: ir.Type, right: ir.Type, result: ir.Type };

const Lowerer = struct {
    allocator: std.mem.Allocator,
    source: []const u8,
    tree: expression.Expression,
    builder: ir.Builder,
    symbols: []const symbol_table.Symbol = &.{},
    scope_parents: []const ?usize = &.{},
    scope_id: usize = 0,

    fn emit(self: *Lowerer, opcode: ir.Opcode, result_type: ir.Type, operands: []const ir.ValueId, payload: ir.Payload, span: ir.Span) !ir.ValueId {
        return (try self.builder.emit(opcode, result_type, operands, payload, span)) orelse LowerError.InvalidIr;
    }

    fn lowerNode(self: *Lowerer, node_id: usize) !LoweredValue {
        if (node_id >= self.tree.nodes.len) return LowerError.InvalidExpression;
        const node = self.tree.nodes[node_id];
        const span = ir.Span{ .start = node.start, .end = node.end };
        switch (node.kind) {
            .number => {
                const value = std.fmt.parseFloat(f64, self.source[node.start..node.end]) catch return LowerError.InvalidExpression;
                const id = try self.emit(.constant, .number, &.{}, .{ .number = value }, span);
                return .{ .value = id, .value_type = .number };
            },
            .boolean => {
                const raw = self.source[node.start..node.end];
                const value = std.mem.eql(u8, raw, "true");
                const id = try self.emit(.constant, .boolean, &.{}, .{ .boolean = value }, span);
                return .{ .value = id, .value_type = .boolean };
            },
            .string => {
                const id = try self.emit(.constant, .string, &.{}, .{ .source_span = span }, span);
                return .{ .value = id, .value_type = .string };
            },
            .identifier => {
                var scope: ?usize = self.scope_id;
                while (scope) |active_scope| {
                    var selected: ?usize = null;
                    for (self.symbols, 0..) |symbol, symbol_index| {
                        if (symbol.scope_id != active_scope or symbol.name_start > node.start) continue;
                        if (!std.mem.eql(u8, self.source[symbol.name_start..symbol.name_end], self.source[node.start..node.end])) continue;
                        if (selected == null or symbol.name_start > self.symbols[selected.?].name_start) selected = symbol_index;
                    }
                    if (selected) |symbol_index| {
                        const value_type: ir.Type = switch (self.symbols[symbol_index].value_type) {
                            .number => .number,
                            .string => .string,
                            .boolean => .boolean,
                            .unknown => return LowerError.UnsupportedExpression,
                        };
                        const id = try self.emit(.local_load, value_type, &.{}, .{ .local = @intCast(symbol_index) }, span);
                        return .{ .value = id, .value_type = value_type };
                    }
                    scope = if (active_scope < self.scope_parents.len) self.scope_parents[active_scope] else null;
                }
                return LowerError.UnsupportedExpression;
            },
            .call => return LowerError.UnsupportedExpression,
            .unary => {
                const child_id = node.left orelse return LowerError.InvalidExpression;
                const child = try self.lowerNode(child_id);
                const opcode: ir.Opcode = switch (node.token_kind) {
                    .minus => .negate,
                    .bang => .logical_not,
                    else => return LowerError.UnsupportedExpression,
                };
                const expected: ir.Type = if (opcode == .negate) .number else .boolean;
                if (child.value_type != expected) return LowerError.TypeMismatch;
                const result = try self.emit(opcode, expected, &.{child.value}, .none, span);
                return .{ .value = result, .value_type = expected };
            },
            .binary => {
                const left_id = node.left orelse return LowerError.InvalidExpression;
                const right_id = node.right orelse return LowerError.InvalidExpression;
                const left = try self.lowerNode(left_id);
                const right = try self.lowerNode(right_id);
                const mapping: BinaryOperation = switch (node.token_kind) {
                    .plus => .{ .opcode = ir.Opcode.add, .left = ir.Type.number, .right = ir.Type.number, .result = ir.Type.number },
                    .minus => .{ .opcode = ir.Opcode.subtract, .left = ir.Type.number, .right = ir.Type.number, .result = ir.Type.number },
                    .star => .{ .opcode = ir.Opcode.multiply, .left = ir.Type.number, .right = ir.Type.number, .result = ir.Type.number },
                    .slash => .{ .opcode = ir.Opcode.divide, .left = ir.Type.number, .right = ir.Type.number, .result = ir.Type.number },
                    .less => .{ .opcode = ir.Opcode.less, .left = ir.Type.number, .right = ir.Type.number, .result = ir.Type.boolean },
                    .less_equal => .{ .opcode = ir.Opcode.less_equal, .left = ir.Type.number, .right = ir.Type.number, .result = ir.Type.boolean },
                    .greater => .{ .opcode = ir.Opcode.greater, .left = ir.Type.number, .right = ir.Type.number, .result = ir.Type.boolean },
                    .greater_equal => .{ .opcode = ir.Opcode.greater_equal, .left = ir.Type.number, .right = ir.Type.number, .result = ir.Type.boolean },
                    .equal_equal => .{ .opcode = ir.Opcode.equal, .left = left.value_type, .right = left.value_type, .result = ir.Type.boolean },
                    .bang_equal => .{ .opcode = ir.Opcode.not_equal, .left = left.value_type, .right = left.value_type, .result = ir.Type.boolean },
                    .and_and => .{ .opcode = ir.Opcode.logical_and, .left = ir.Type.boolean, .right = ir.Type.boolean, .result = ir.Type.boolean },
                    .or_or => .{ .opcode = ir.Opcode.logical_or, .left = ir.Type.boolean, .right = ir.Type.boolean, .result = ir.Type.boolean },
                    else => return LowerError.UnsupportedExpression,
                };
                if (left.value_type != mapping.left or right.value_type != mapping.right or left.value_type != right.value_type)
                    return LowerError.TypeMismatch;
                const result = try self.emit(mapping.opcode, mapping.result, &.{ left.value, right.value }, .none, span);
                return .{ .value = result, .value_type = mapping.result };
            },
        }
    }
};

/// Lowers one token-delimited expression into a verified single-block IR
/// function. token_start is inclusive and token_end is exclusive; the source
/// token slice may be a function-local slice. Identifiers and calls are
/// rejected until symbol/function references are wired into the IR lowering.
pub fn lowerExpression(
    allocator: std.mem.Allocator,
    source: []const u8,
    tokens: []const lexer.Token,
    token_start: usize,
    token_end: usize,
    function_name: ir.Span,
    expected_return_type: ?ir.Type,
) !ir.Function {
    return lowerExpressionWithSymbols(allocator, source, tokens, token_start, token_end, function_name, expected_return_type, &.{}, &.{}, 0);
}

pub fn lowerExpressionWithSymbols(
    allocator: std.mem.Allocator,
    source: []const u8,
    tokens: []const lexer.Token,
    token_start: usize,
    token_end: usize,
    function_name: ir.Span,
    expected_return_type: ?ir.Type,
    resolved_symbols: []const symbol_table.Symbol,
    scope_parents: []const ?usize,
    scope_id: usize,
) !ir.Function {
    if (token_start >= token_end or token_end > tokens.len) return LowerError.InvalidExpression;
    const expression_len = token_end - token_start;
    const expression_tokens = try allocator.alloc(lexer.Token, expression_len + 1);
    defer allocator.free(expression_tokens);
    @memcpy(expression_tokens[0..expression_len], tokens[token_start..token_end]);
    const end_offset = expression_tokens[expression_len - 1].end;
    expression_tokens[expression_len] = .{ .kind = .eof, .start = end_offset, .end = end_offset };

    var tree = try expression.parse(allocator, source, expression_tokens);
    defer tree.deinit(allocator);
    if (tree.parse_error != null or tree.root == null) return LowerError.InvalidExpression;

    const capacity = @max(tree.nodes.len, 1);
    const builder = try ir.Builder.init(allocator, capacity, capacity * 2, 1);
    var lowerer = Lowerer{ .allocator = allocator, .source = source, .tree = tree, .builder = builder, .symbols = resolved_symbols, .scope_parents = scope_parents, .scope_id = scope_id };
    defer lowerer.builder.deinit();
    _ = try lowerer.builder.addBlock();
    const lowered = try lowerer.lowerNode(tree.root.?);
    if (expected_return_type) |expected| {
        if (expected != lowered.value_type) return LowerError.ReturnTypeMismatch;
    }
    try lowerer.builder.terminate(.{ .ret = lowered.value });
    var function = try lowerer.builder.finish(function_name, lowered.value_type);
    errdefer function.deinit(allocator);
    if (ir.verify(function) != null) return LowerError.InvalidIr;
    if (try ir_verify.verifyControlFlow(function, allocator) != null) return LowerError.InvalidIr;
    return function;
}

test "lowers arithmetic expression AST into typed IR" {
    const source = "1 + 2 * 3";
    const lexed = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(lexed.tokens);
    var function = try lowerExpression(std.testing.allocator, source, lexed.tokens, 0, lexed.tokens.len - 1, .{ .start = 0, .end = 4 }, .number);
    defer function.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(?ir.VerifyError, null), ir.verify(function));
    try std.testing.expectEqual(@as(usize, 5), function.instructions.len);
    try std.testing.expectEqual(ir.Opcode.multiply, function.instructions[3].opcode);
    try std.testing.expectEqual(ir.Opcode.add, function.instructions[4].opcode);
}

test "lowers boolean expressions and preserves inferred return type" {
    const source = "!(2 < 5) || false";
    const lexed = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(lexed.tokens);
    var function = try lowerExpression(std.testing.allocator, source, lexed.tokens, 0, lexed.tokens.len - 1, .{ .start = 0, .end = 4 }, .boolean);
    defer function.deinit(std.testing.allocator);
    try std.testing.expectEqual(ir.Type.boolean, function.return_type);
    try std.testing.expectEqual(@as(?ir.VerifyError, null), ir.verify(function));
}

test "rejects a return annotation that conflicts with inferred expression type" {
    const source = "1 + 2";
    const lexed = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(lexed.tokens);
    try std.testing.expectError(LowerError.ReturnTypeMismatch, lowerExpression(std.testing.allocator, source, lexed.tokens, 0, lexed.tokens.len - 1, .{ .start = 0, .end = 4 }, .string));
}

test "rejects identifiers until symbol IDs are connected to lowering" {
    const source = "amount + 1";
    const lexed = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(lexed.tokens);
    try std.testing.expectError(LowerError.UnsupportedExpression, lowerExpression(std.testing.allocator, source, lexed.tokens, 0, lexed.tokens.len - 1, .{ .start = 0, .end = 4 }, .number));
}


test "lowers a resolved local identifier into a typed local load" {
    const source = "amount + 1";
    const lexed = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(lexed.tokens);
    const resolved = [_]symbol_table.Symbol{.{
        .name_start = 0,
        .name_end = 6,
        .kind = .variable,
        .scope_depth = 0,
        .scope_id = 0,
        .parent_scope_id = null,
        .declaration_order = 0,
        .value_type = .number,
    }};
    const parents = [_]?usize{null};
    var function = try lowerExpressionWithSymbols(std.testing.allocator, source, lexed.tokens, 0, lexed.tokens.len - 1, .{ .start = 0, .end = 4 }, .number, &resolved, &parents, 0);
    defer function.deinit(std.testing.allocator);
    try std.testing.expectEqual(ir.Opcode.local_load, function.instructions[0].opcode);
    try std.testing.expectEqual(@as(u32, 0), function.instructions[0].payload.local);
    try std.testing.expectEqual(@as(?ir.VerifyError, null), ir.verify(function));
}
