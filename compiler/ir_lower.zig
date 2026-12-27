const std = @import("std");
const lexer = @import("lexer.zig");
const expression = @import("expression.zig");
const ir = @import("ir.zig");
const ir_verify = @import("ir_verify.zig");
const symbol_table = @import("symbols.zig");
const statements = @import("statements.zig");
const frontend = @import("frontend.zig");

pub const LowerError = error{
    InvalidExpression,
    UnsupportedExpression,
    UnsupportedStatement,
    TypeMismatch,
    ReturnTypeMismatch,
    InvalidIr,
};

const LoweredValue = struct { value: ir.ValueId, value_type: ir.Type };

pub const FunctionSignature = struct {
    name: ir.Span,
    return_type: ir.Type,
    parameter_types: []const ir.Type,
};
const BinaryOperation = struct { opcode: ir.Opcode, left: ir.Type, right: ir.Type, result: ir.Type };

const Lowerer = struct {
    allocator: std.mem.Allocator,
    source: []const u8,
    builder: ir.Builder,
    symbols: []const symbol_table.Symbol = &.{},
    scope_parents: []const ?usize = &.{},
    scope_id: usize = 0,
    function_signatures: []const FunctionSignature = &.{},

    fn emit(self: *Lowerer, opcode: ir.Opcode, result_type: ir.Type, operands: []const ir.ValueId, payload: ir.Payload, span: ir.Span) !ir.ValueId {
        return (try self.builder.emit(opcode, result_type, operands, payload, span)) orelse LowerError.InvalidIr;
    }

    fn lowerNode(self: *Lowerer, tree: expression.Expression, node_id: usize) !LoweredValue {
        if (node_id >= tree.nodes.len) return LowerError.InvalidExpression;
        const node = tree.nodes[node_id];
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
            .call => {
                const callee_id = node.left orelse return LowerError.InvalidExpression;
                const callee = tree.nodes[callee_id];
                if (callee.kind != .identifier) return LowerError.UnsupportedExpression;
                var target: ?usize = null;
                for (self.function_signatures, 0..) |signature, signature_index| {
                    if (signature.name.end <= self.source.len and
                        std.mem.eql(u8, self.source[signature.name.start..signature.name.end], self.source[callee.start..callee.end])) {
                        target = signature_index;
                        break;
                    }
                }
                const target_index = target orelse return LowerError.UnsupportedExpression;
                const signature = self.function_signatures[target_index];
                if (node.argument_count != signature.parameter_types.len or signature.return_type == .void)
                    return LowerError.TypeMismatch;
                const args = try self.allocator.alloc(ir.ValueId, node.argument_count);
                defer self.allocator.free(args);
                const first = node.first_argument orelse 0;
                for (0..node.argument_count) |argument_index| {
                    const argument = try self.lowerNode(tree, tree.arguments[first + argument_index]);
                    if (argument.value_type != signature.parameter_types[argument_index]) return LowerError.TypeMismatch;
                    args[argument_index] = argument.value;
                }
                const result = try self.emit(.call, signature.return_type, args, .{ .function = @intCast(target_index) }, span);
                return .{ .value = result, .value_type = signature.return_type };
            },
            .unary => {
                const child_id = node.left orelse return LowerError.InvalidExpression;
                const child = try self.lowerNode(tree, child_id);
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
                const left = try self.lowerNode(tree, left_id);
                const right = try self.lowerNode(tree, right_id);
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

fn lowerTokenRange(self: *Lowerer, tokens: []const lexer.Token, token_start: usize, token_end: usize) !LoweredValue {
    if (token_start >= token_end or token_end > tokens.len) return LowerError.InvalidExpression;
    const expression_len = token_end - token_start;
    const expression_tokens = try self.allocator.alloc(lexer.Token, expression_len + 1);
    defer self.allocator.free(expression_tokens);
    @memcpy(expression_tokens[0..expression_len], tokens[token_start..token_end]);
    const end_offset = expression_tokens[expression_len - 1].end;
    expression_tokens[expression_len] = .{ .kind = .eof, .start = end_offset, .end = end_offset };
    var tree = try expression.parse(self.allocator, self.source, expression_tokens);
    defer tree.deinit(self.allocator);
    if (tree.parse_error != null or tree.root == null) return LowerError.InvalidExpression;
    return self.lowerNode(tree, tree.root.?);
}

fn assignBlockScopes(tree: statements.Tree, block_id: usize, scope_ids: []usize, next_scope: *usize) void {
    scope_ids[block_id] = next_scope.*;
    next_scope.* += 1;
    var child = tree.nodes[block_id].first_child;
    while (child) |child_id| {
        const node = tree.nodes[child_id];
        switch (node.kind) {
            .block => assignBlockScopes(tree, child_id, scope_ids, next_scope),
            .if_stmt, .while_stmt => {
                var nested = node.first_child;
                while (nested) |nested_id| {
                    if (tree.nodes[nested_id].kind == .block)
                        assignBlockScopes(tree, nested_id, scope_ids, next_scope);
                    nested = tree.nodes[nested_id].next_sibling;
                }
            },
            else => {},
        }
        child = node.next_sibling;
    }
}

fn localIndexForDeclaration(symbols: []const symbol_table.Symbol, name_start: usize, scope_id: usize) ?usize {
    for (symbols, 0..) |symbol, index| {
        if (symbol.scope_id == scope_id and symbol.name_start == name_start) return index;
    }
    return null;
}

fn lowerExpressionStatement(
    lowerer: *Lowerer,
    tokens: []const lexer.Token,
    token_start: usize,
    token_end: usize,
    source_span: ir.Span,
) anyerror!void {
    if (token_start >= token_end or token_end > tokens.len) return LowerError.InvalidExpression;
    const token_count = token_end - token_start;
    const expression_tokens = try lowerer.allocator.alloc(lexer.Token, token_count + 1);
    defer lowerer.allocator.free(expression_tokens);
    @memcpy(expression_tokens[0..token_count], tokens[token_start..token_end]);
    const end_offset = expression_tokens[token_count - 1].end;
    expression_tokens[token_count] = .{ .kind = .eof, .start = end_offset, .end = end_offset };
    var tree = try expression.parse(lowerer.allocator, lowerer.source, expression_tokens);
    defer tree.deinit(lowerer.allocator);
    if (tree.parse_error != null or tree.root == null) return LowerError.InvalidExpression;
    const root = tree.nodes[tree.root.?];
    if (root.kind == .call) {
        const callee_id = root.left orelse return LowerError.InvalidExpression;
        const callee = tree.nodes[callee_id];
        if (callee.kind != .identifier) return LowerError.UnsupportedExpression;
        const name = lowerer.source[callee.start..callee.end];
        const first = root.first_argument orelse 0;
        var target_index: ?usize = null;
        var target_return: ir.Type = .void;
        var target_parameters: []const ir.Type = &.{};
        if (!std.mem.eql(u8, name, "print")) {
            for (lowerer.function_signatures, 0..) |signature, signature_index| {
                if (std.mem.eql(u8, lowerer.source[signature.name.start..signature.name.end], name)) {
                    target_index = signature_index;
                    target_return = signature.return_type;
                    target_parameters = signature.parameter_types;
                    break;
                }
            }
            if (target_index == null) return LowerError.UnsupportedExpression;
            if (root.argument_count != target_parameters.len) return LowerError.TypeMismatch;
        }
        const arguments = try lowerer.allocator.alloc(ir.ValueId, root.argument_count);
        defer lowerer.allocator.free(arguments);
        for (0..root.argument_count) |index| {
            const argument_node = tree.arguments[first + index];
            const value = try lowerer.lowerNode(tree, argument_node);
            if (target_index != null and value.value_type != target_parameters[index]) return LowerError.TypeMismatch;
            arguments[index] = value.value;
        }
        if (target_index) |function_id| {
            const result = try lowerer.builder.emit(.call, target_return, arguments, .{ .function = @intCast(function_id) }, source_span);
            if (result) |value| {
                _ = try lowerer.builder.emit(.discard, .void, &.{value}, .none, source_span);
            }
        } else {
            _ = try lowerer.builder.emit(.call, .void, arguments, .{ .function = std.math.maxInt(u32) }, source_span);
        }
        return;
    }
    const value = try lowerer.lowerNode(tree, tree.root.?);
    _ = try lowerer.builder.emit(.discard, .void, &.{value.value}, .none, source_span);
}

fn lowerBlockStatements(
    lowerer: *Lowerer,
    tokens: []const lexer.Token,
    tree: statements.Tree,
    block_id: usize,
    scope_ids: []const usize,
    expected_return_type: ?ir.Type,
    inferred_return_type: *?ir.Type,
    terminated: *bool,
) anyerror!void {
    const active_scope = scope_ids[block_id];
    if (active_scope == std.math.maxInt(usize)) return LowerError.InvalidIr;
    lowerer.scope_id = active_scope;
    var child = tree.nodes[block_id].first_child;
    while (child) |node_id| {
        if (terminated.*) return;
        lowerer.scope_id = active_scope;
        const node = tree.nodes[node_id];
        switch (node.kind) {
            .variable => {
                const value = try lowerTokenRange(lowerer, tokens, node.expression_start orelse return LowerError.InvalidExpression, node.expression_end orelse return LowerError.InvalidExpression);
                const local_index = localIndexForDeclaration(lowerer.symbols, node.name_start orelse return LowerError.InvalidExpression, active_scope) orelse return LowerError.InvalidIr;
                _ = try lowerer.builder.emit(.local_store, value.value_type, &.{value.value}, .{ .local = @intCast(local_index) }, .{ .start = node.start, .end = node.end });
            },
            .return_stmt => {
                if (node.expression_start) |start| {
                    const end = node.expression_end orelse return LowerError.InvalidExpression;
                    const value = try lowerTokenRange(lowerer, tokens, start, end);
                    if (expected_return_type) |expected| {
                        if (expected != value.value_type) return LowerError.ReturnTypeMismatch;
                    }
                    if (inferred_return_type.*) |previous| {
                        if (previous != value.value_type) return LowerError.ReturnTypeMismatch;
                    } else inferred_return_type.* = value.value_type;
                    try lowerer.builder.terminate(.{ .ret = value.value });
                } else {
                    if (expected_return_type != null and expected_return_type.? != .void) return LowerError.ReturnTypeMismatch;
                    if (inferred_return_type.* != null and inferred_return_type.*.? != .void) return LowerError.ReturnTypeMismatch;
                    inferred_return_type.* = .void;
                    try lowerer.builder.terminate(.{ .ret = null });
                }
                terminated.* = true;
            },
            .expression_stmt => try lowerExpressionStatement(
                lowerer,
                tokens,
                node.expression_start orelse return LowerError.InvalidExpression,
                node.expression_end orelse return LowerError.InvalidExpression,
                .{ .start = node.start, .end = node.end },
            ),
            .block => try lowerBlockStatements(lowerer, tokens, tree, node_id, scope_ids, expected_return_type, inferred_return_type, terminated),
            .if_stmt => try lowerIfStatement(lowerer, tokens, tree, node, scope_ids, expected_return_type, inferred_return_type, terminated),
            .while_stmt => try lowerWhileStatement(lowerer, tokens, tree, node, scope_ids, expected_return_type, inferred_return_type),
        }
        child = node.next_sibling;
    }
}

fn lowerIfStatement(
    lowerer: *Lowerer,
    tokens: []const lexer.Token,
    tree: statements.Tree,
    node: statements.Node,
    scope_ids: []const usize,
    expected_return_type: ?ir.Type,
    inferred_return_type: *?ir.Type,
    terminated: *bool,
) !void {
    const condition_start = node.expression_start orelse return LowerError.InvalidExpression;
    const condition_end = node.expression_end orelse return LowerError.InvalidExpression;
    const condition = try lowerTokenRange(lowerer, tokens, condition_start, condition_end);
    if (condition.value_type != .boolean) return LowerError.TypeMismatch;
    const entry_block = lowerer.builder.current_block orelse return LowerError.InvalidIr;

    const then_block_node = node.first_child orelse return LowerError.InvalidExpression;
    if (tree.nodes[then_block_node].kind != .block) return LowerError.UnsupportedStatement;
    const then_block = try lowerer.builder.addBlock();
    var then_terminated = false;
    try lowerBlockStatements(lowerer, tokens, tree, then_block_node, scope_ids, expected_return_type, inferred_return_type, &then_terminated);

    const else_block = try lowerer.builder.addBlock();
    var else_terminated = false;
    if (tree.nodes[then_block_node].next_sibling) |else_node| {
        if (tree.nodes[else_node].kind != .block) return LowerError.UnsupportedStatement;
        try lowerBlockStatements(lowerer, tokens, tree, else_node, scope_ids, expected_return_type, inferred_return_type, &else_terminated);
    }

    const merge_block = try lowerer.builder.addBlock();
    lowerer.builder.blocks[entry_block].terminator = .{ .conditional = .{
        .condition = condition.value,
        .then_block = then_block,
        .else_block = else_block,
    } };
    if (!then_terminated) lowerer.builder.blocks[then_block].terminator = .{ .branch = merge_block };
    if (!else_terminated) lowerer.builder.blocks[else_block].terminator = .{ .branch = merge_block };
    if (then_terminated and else_terminated) {
        lowerer.builder.block_count -= 1;
        terminated.* = true;
    }
}

fn lowerWhileStatement(
    lowerer: *Lowerer,
    tokens: []const lexer.Token,
    tree: statements.Tree,
    node: statements.Node,
    scope_ids: []const usize,
    expected_return_type: ?ir.Type,
    inferred_return_type: *?ir.Type,
) !void {
    const preheader = lowerer.builder.current_block orelse return LowerError.InvalidIr;
    const header = try lowerer.builder.addBlock();
    lowerer.builder.blocks[preheader].terminator = .{ .branch = header };

    const condition_start = node.expression_start orelse return LowerError.InvalidExpression;
    const condition_end = node.expression_end orelse return LowerError.InvalidExpression;
    const condition = try lowerTokenRange(lowerer, tokens, condition_start, condition_end);
    if (condition.value_type != .boolean) return LowerError.TypeMismatch;

    const body_node = node.first_child orelse return LowerError.InvalidExpression;
    if (tree.nodes[body_node].kind != .block) return LowerError.UnsupportedStatement;
    const body = try lowerer.builder.addBlock();
    var body_terminated = false;
    try lowerBlockStatements(lowerer, tokens, tree, body_node, scope_ids, expected_return_type, inferred_return_type, &body_terminated);

    const exit = try lowerer.builder.addBlock();
    lowerer.builder.blocks[header].terminator = .{ .conditional = .{
        .condition = condition.value,
        .then_block = body,
        .else_block = exit,
    } };
    if (!body_terminated) lowerer.builder.blocks[body].terminator = .{ .branch = header };
}

/// Lowers a complete function body into typed CFG IR. Parameters become
/// explicit inputs; local declarations become scoped local stores/loads.
pub fn lowerFunctionWithSignatures(
    allocator: std.mem.Allocator,
    source: []const u8,
    tokens: []const lexer.Token,
    tree: statements.Tree,
    resolved_symbols: []const symbol_table.Symbol,
    scope_parents: []const ?usize,
    function_name: ir.Span,
    expected_return_type: ?ir.Type,
    function_signatures: []const FunctionSignature,
) !ir.Function {
    const root = tree.root orelse return LowerError.InvalidExpression;
    const scope_ids = try allocator.alloc(usize, tree.nodes.len);
    defer allocator.free(scope_ids);
    @memset(scope_ids, std.math.maxInt(usize));
    var next_scope: usize = 0;
    assignBlockScopes(tree, root, scope_ids, &next_scope);
    if (next_scope != scope_parents.len) return LowerError.InvalidIr;

    const instruction_capacity = std.math.add(usize, try std.math.mul(usize, tokens.len, 6), 8) catch return error.IrTooLarge;
    const operand_capacity = std.math.add(usize, try std.math.mul(usize, tokens.len, 12), 8) catch return error.IrTooLarge;
    const block_capacity = std.math.add(usize, try std.math.mul(usize, tree.nodes.len, 2), 1) catch return error.IrTooLarge;
    const builder = try ir.Builder.init(allocator, instruction_capacity, operand_capacity, block_capacity);
    var lowerer = Lowerer{ .allocator = allocator, .source = source, .builder = builder, .symbols = resolved_symbols, .scope_parents = scope_parents, .function_signatures = function_signatures };
    defer lowerer.builder.deinit();
    _ = try lowerer.builder.addBlock();

    for (resolved_symbols, 0..) |symbol, local_index| {
        if (symbol.kind != .parameter) continue;
        const value_type: ir.Type = switch (symbol.value_type) {
            .number => .number,
            .string => .string,
            .boolean => .boolean,
            .unknown => return LowerError.UnsupportedExpression,
        };
        const value = try lowerer.emit(.parameter, value_type, &.{}, .{ .local = @intCast(local_index) }, .{ .start = symbol.name_start, .end = symbol.name_end });
        _ = try lowerer.builder.emit(.local_store, value_type, &.{value}, .{ .local = @intCast(local_index) }, .{ .start = symbol.name_start, .end = symbol.name_end });
    }

    var inferred_return_type: ?ir.Type = null;
    var terminated = false;
    try lowerBlockStatements(&lowerer, tokens, tree, root, scope_ids, expected_return_type, &inferred_return_type, &terminated);
    if (!terminated) {
        if (expected_return_type != null and expected_return_type.? != .void) return LowerError.ReturnTypeMismatch;
        if (inferred_return_type != null and inferred_return_type.? != .void) return LowerError.ReturnTypeMismatch;
        try lowerer.builder.terminate(.{ .ret = null });
        inferred_return_type = .void;
    }
    const final_return_type = expected_return_type orelse inferred_return_type orelse .void;
    var function = try lowerer.builder.finish(function_name, final_return_type);
    errdefer function.deinit(allocator);
    if (ir.verify(function) != null) return LowerError.InvalidIr;
    if (try ir_verify.verifyControlFlow(function, allocator) != null) return LowerError.InvalidIr;
    return function;
}


/// Compatibility entry point for lowering a function without module-level calls.
pub fn lowerFunction(
    allocator: std.mem.Allocator,
    source: []const u8,
    tokens: []const lexer.Token,
    tree: statements.Tree,
    resolved_symbols: []const symbol_table.Symbol,
    scope_parents: []const ?usize,
    function_name: ir.Span,
    expected_return_type: ?ir.Type,
) !ir.Function {
    return lowerFunctionWithSignatures(
        allocator, source, tokens, tree, resolved_symbols, scope_parents,
        function_name, expected_return_type, &.{},
    );
}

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
    var lowerer = Lowerer{ .allocator = allocator, .source = source, .builder = builder, .symbols = resolved_symbols, .scope_parents = scope_parents, .scope_id = scope_id };
    defer lowerer.builder.deinit();
    _ = try lowerer.builder.addBlock();
    const lowered = try lowerer.lowerNode(tree, tree.root.?);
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


test "lowers a typed function with parameter and local variable" {
    const source = "fn add(a: number) -> number { let b = a + 2\n return b }";
    var analyzed = try frontend.analyze(std.testing.allocator, source);
    defer analyzed.deinit(std.testing.allocator);
    try std.testing.expect(analyzed.semantic_error == null);
    const function_decl = analyzed.module.functions[0];
    const open = function_decl.body_token_start - 1;
    const close = function_decl.body_token_end;
    const body_len = close - open + 1;
    const body_tokens = try std.testing.allocator.alloc(lexer.Token, body_len + 1);
    defer std.testing.allocator.free(body_tokens);
    @memcpy(body_tokens[0..body_len], analyzed.lexed.tokens[open .. close + 1]);
    const end_offset = analyzed.lexed.tokens[close].end;
    body_tokens[body_len] = .{ .kind = .eof, .start = end_offset, .end = end_offset };

    var lowered = try lowerFunction(
        std.testing.allocator,
        source,
        body_tokens,
        analyzed.bodies[0].tree,
        analyzed.bodies[0].resolved_symbols,
        analyzed.bodies[0].scope_parents,
        .{ .start = function_decl.name_start, .end = function_decl.name_end },
        .number,
    );
    defer lowered.deinit(std.testing.allocator);
    try std.testing.expectEqual(ir.Type.number, lowered.return_type);
    try std.testing.expectEqual(@as(?ir.VerifyError, null), ir.verify(lowered));
    try std.testing.expectEqual(ir.Opcode.parameter, lowered.instructions[0].opcode);
    try std.testing.expectEqual(ir.Opcode.local_load, lowered.instructions[2].opcode);
}


test "resolves a shadowed local to the innermost lexical scope" {
    const source = "fn value() -> number { let item = 1\n { let item = 2\n return item } }";
    var analyzed = try frontend.analyze(std.testing.allocator, source);
    defer analyzed.deinit(std.testing.allocator);
    try std.testing.expect(analyzed.semantic_error == null);
    const decl = analyzed.module.functions[0];
    const open = decl.body_token_start - 1;
    const close = decl.body_token_end;
    const body_len = close - open + 1;
    const body_tokens = try std.testing.allocator.alloc(lexer.Token, body_len + 1);
    defer std.testing.allocator.free(body_tokens);
    @memcpy(body_tokens[0..body_len], analyzed.lexed.tokens[open .. close + 1]);
    const end_offset = analyzed.lexed.tokens[close].end;
    body_tokens[body_len] = .{ .kind = .eof, .start = end_offset, .end = end_offset };
    var lowered = try lowerFunction(std.testing.allocator, source, body_tokens, analyzed.bodies[0].tree, analyzed.bodies[0].resolved_symbols, analyzed.bodies[0].scope_parents, .{ .start = decl.name_start, .end = decl.name_end }, .number);
    defer lowered.deinit(std.testing.allocator);
    var found_inner_load = false;
    for (lowered.instructions) |instruction| {
        if (instruction.opcode == .local_load and instruction.payload.local == 1) found_inner_load = true;
    }
    try std.testing.expect(found_inner_load);
    try std.testing.expectEqual(@as(?ir.VerifyError, null), ir.verify(lowered));
}

test "resolves parent-scope locals from nested blocks" {
    const source = "fn value() -> number { let outer = 1\n { return outer } }";
    var analyzed = try frontend.analyze(std.testing.allocator, source);
    defer analyzed.deinit(std.testing.allocator);
    try std.testing.expect(analyzed.semantic_error == null);
    const decl = analyzed.module.functions[0];
    const open = decl.body_token_start - 1;
    const close = decl.body_token_end;
    const body_len = close - open + 1;
    const body_tokens = try std.testing.allocator.alloc(lexer.Token, body_len + 1);
    defer std.testing.allocator.free(body_tokens);
    @memcpy(body_tokens[0..body_len], analyzed.lexed.tokens[open .. close + 1]);
    const end_offset = analyzed.lexed.tokens[close].end;
    body_tokens[body_len] = .{ .kind = .eof, .start = end_offset, .end = end_offset };
    var lowered = try lowerFunction(std.testing.allocator, source, body_tokens, analyzed.bodies[0].tree, analyzed.bodies[0].resolved_symbols, analyzed.bodies[0].scope_parents, .{ .start = decl.name_start, .end = decl.name_end }, .number);
    defer lowered.deinit(std.testing.allocator);
    var found_parent_load = false;
    for (lowered.instructions) |instruction| {
        if (instruction.opcode == .local_load and instruction.payload.local == 0) found_parent_load = true;
    }
    try std.testing.expect(found_parent_load);
}


test "lowers if else returns into reachable conditional CFG blocks" {
    const source = "fn choose(flag: boolean) -> number { if flag { return 1 } else { return 2 } }";
    var analyzed = try frontend.analyze(std.testing.allocator, source);
    defer analyzed.deinit(std.testing.allocator);
    try std.testing.expect(analyzed.semantic_error == null);
    const decl = analyzed.module.functions[0];
    const open = decl.body_token_start - 1;
    const close = decl.body_token_end;
    const body_len = close - open + 1;
    const body_tokens = try std.testing.allocator.alloc(lexer.Token, body_len + 1);
    defer std.testing.allocator.free(body_tokens);
    @memcpy(body_tokens[0..body_len], analyzed.lexed.tokens[open .. close + 1]);
    const end_offset = analyzed.lexed.tokens[close].end;
    body_tokens[body_len] = .{ .kind = .eof, .start = end_offset, .end = end_offset };
    var lowered = try lowerFunction(std.testing.allocator, source, body_tokens, analyzed.bodies[0].tree, analyzed.bodies[0].resolved_symbols, analyzed.bodies[0].scope_parents, .{ .start = decl.name_start, .end = decl.name_end }, .number);
    defer lowered.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 3), lowered.blocks.len);
    try std.testing.expect(std.meta.activeTag(lowered.blocks[0].terminator) == .conditional);
    try std.testing.expectEqual(@as(?ir.VerifyError, null), ir.verify(lowered));
    try std.testing.expectEqual(@as(?ir_verify.ControlFlowError, null), try ir_verify.verifyControlFlow(lowered, std.testing.allocator));
}

test "lowers while loops with an explicit header backedge and exit" {
    const source = "fn repeat(flag: boolean) -> number { while flag { let x = 1 } return 2 }";
    var analyzed = try frontend.analyze(std.testing.allocator, source);
    defer analyzed.deinit(std.testing.allocator);
    try std.testing.expect(analyzed.semantic_error == null);
    const decl = analyzed.module.functions[0];
    const open = decl.body_token_start - 1;
    const close = decl.body_token_end;
    const body_len = close - open + 1;
    const body_tokens = try std.testing.allocator.alloc(lexer.Token, body_len + 1);
    defer std.testing.allocator.free(body_tokens);
    @memcpy(body_tokens[0..body_len], analyzed.lexed.tokens[open .. close + 1]);
    const end_offset = analyzed.lexed.tokens[close].end;
    body_tokens[body_len] = .{ .kind = .eof, .start = end_offset, .end = end_offset };
    var lowered = try lowerFunction(std.testing.allocator, source, body_tokens, analyzed.bodies[0].tree, analyzed.bodies[0].resolved_symbols, analyzed.bodies[0].scope_parents, .{ .start = decl.name_start, .end = decl.name_end }, .number);
    defer lowered.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 4), lowered.blocks.len);
    try std.testing.expect(std.meta.activeTag(lowered.blocks[1].terminator) == .conditional);
    try std.testing.expectEqual(@as(?ir.VerifyError, null), ir.verify(lowered));
    try std.testing.expectEqual(@as(?ir_verify.ControlFlowError, null), try ir_verify.verifyControlFlow(lowered, std.testing.allocator));
}
