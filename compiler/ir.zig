const std = @import("std");

pub const ValueId = u32;
pub const BlockId = u32;

pub const Type = enum { void, number, string, boolean };

pub const Span = struct {
    start: usize,
    end: usize,
};

pub const Opcode = enum {
    constant,
    parameter,
    local_load,
    local_store,
    negate,
    logical_not,
    add,
    subtract,
    multiply,
    divide,
    less,
    less_equal,
    greater,
    greater_equal,
    equal,
    not_equal,
    logical_and,
    logical_or,
    call,
    phi,
    discard,
};

pub const PhiIncoming = struct { first_block: BlockId, second_block: BlockId };

pub const Payload = union(enum) {
    none,
    number: f64,
    boolean: bool,
    source_span: Span,
    local: u32,
    function: u32,
    phi: PhiIncoming,
};

pub const Instruction = struct {
    opcode: Opcode,
    result: ?ValueId,
    result_type: Type,
    operand_start: usize,
    operand_count: usize,
    payload: Payload = .none,
    source: Span,
};

pub const Conditional = struct {
    condition: ValueId,
    then_block: BlockId,
    else_block: BlockId,
};

pub const Terminator = union(enum) {
    unset,
    branch: BlockId,
    conditional: Conditional,
    ret: ?ValueId,
    trap,
};

pub const BasicBlock = struct {
    first_instruction: usize,
    instruction_count: usize = 0,
    terminator: Terminator = .unset,
};

pub const Function = struct {
    name: Span,
    return_type: Type,
    instructions: []Instruction,
    operands: []ValueId,
    blocks: []BasicBlock,
    value_count: ValueId,

    pub fn deinit(self: *Function, allocator: std.mem.Allocator) void {
        allocator.free(self.instructions);
        allocator.free(self.operands);
        allocator.free(self.blocks);
        self.* = .{
            .name = .{ .start = 0, .end = 0 },
            .return_type = .void,
            .instructions = &.{},
            .operands = &.{},
            .blocks = &.{},
            .value_count = 0,
        };
    }
};

pub const VerifyError = enum {
    no_blocks,
    unterminated_block,
    invalid_instruction_range,
    invalid_operand_range,
    use_before_definition,
    invalid_result_id,
    invalid_result_shape,
    invalid_operand_count,
    type_mismatch,
    invalid_branch_target,
    invalid_return,
    invalid_condition,
    invalid_source_span,
    invalid_phi,
};

fn valueTypeBefore(function: Function, value: ValueId, before_instruction: usize) ?Type {
    var i: usize = 0;
    while (i < before_instruction) : (i += 1) {
        const instruction = function.instructions[i];
        if (instruction.result) |result| {
            if (result == value) return instruction.result_type;
        }
    }
    return null;
}

fn valueTypeAny(function: Function, value: ValueId) ?Type {
    for (function.instructions) |instruction| {
        if (instruction.result) |result| {
            if (result == value) return instruction.result_type;
        }
    }
    return null;
}

fn operandType(function: Function, instruction: Instruction, operand_index: usize, instruction_index: usize) ?Type {
    if (operand_index >= instruction.operand_count) return null;
    const value = function.operands[instruction.operand_start + operand_index];
    return valueTypeBefore(function, value, instruction_index);
}

fn verifyInstruction(function: Function, instruction: Instruction, index: usize) ?VerifyError {
    if (instruction.source.start > instruction.source.end) return .invalid_source_span;
    if (instruction.operand_start > function.operands.len or
        instruction.operand_count > function.operands.len - instruction.operand_start)
        return .invalid_operand_range;

    const wants_result = switch (instruction.opcode) {
        .local_store, .discard => false,
        else => instruction.result_type != .void,
    };
    if (wants_result != (instruction.result != null)) return .invalid_result_shape;
    if (instruction.result) |result| {
        if (result >= function.value_count) return .invalid_result_id;
    }

    for (0..instruction.operand_count) |operand_index| {
        const value = function.operands[instruction.operand_start + operand_index];
        const found = if (instruction.opcode == .phi)
            valueTypeAny(function, value) != null
        else
            valueTypeBefore(function, value, index) != null;
        if (!found) return .use_before_definition;
    }

    const a = operandType(function, instruction, 0, index);
    const b = operandType(function, instruction, 1, index);
    switch (instruction.opcode) {
        .constant => {
            if (instruction.operand_count != 0) return .invalid_operand_count;
            const valid = switch (instruction.result_type) {
                .number => std.meta.activeTag(instruction.payload) == .number or (std.meta.activeTag(instruction.payload) == .source_span and instruction.payload.source_span.start <= instruction.payload.source_span.end),
                .string => std.meta.activeTag(instruction.payload) == .source_span and instruction.payload.source_span.start <= instruction.payload.source_span.end,
                .boolean => std.meta.activeTag(instruction.payload) == .boolean,
                .void => false,
            };
            if (!valid) return .type_mismatch;
        },
        .parameter => {
            if (instruction.operand_count != 0 or instruction.result_type == .void or std.meta.activeTag(instruction.payload) != .local)
                return .invalid_result_shape;
        },
        .local_load => {
            if (instruction.operand_count != 0 or instruction.result_type == .void or std.meta.activeTag(instruction.payload) != .local)
                return .invalid_result_shape;
        },
        .local_store => {
            if (instruction.operand_count != 1 or instruction.result != null or std.meta.activeTag(instruction.payload) != .local)
                return .invalid_operand_count;
            if (a.? != instruction.result_type or instruction.result_type == .void) return .type_mismatch;
        },
        .negate => {
            if (instruction.operand_count != 1 or a.? != .number or instruction.result_type != .number)
                return .type_mismatch;
        },
        .logical_not => {
            if (instruction.operand_count != 1 or a.? != .boolean or instruction.result_type != .boolean)
                return .type_mismatch;
        },
        .add, .subtract, .multiply, .divide => {
            if (instruction.operand_count != 2 or a.? != .number or b.? != .number or instruction.result_type != .number)
                return .type_mismatch;
        },
        .less, .less_equal, .greater, .greater_equal => {
            if (instruction.operand_count != 2 or a.? != .number or b.? != .number or instruction.result_type != .boolean)
                return .type_mismatch;
        },
        .equal, .not_equal => {
            if (instruction.operand_count != 2 or a.? != b.? or instruction.result_type != .boolean)
                return .type_mismatch;
        },
        .logical_and, .logical_or => {
            if (instruction.operand_count != 2 or a.? != .boolean or b.? != .boolean or instruction.result_type != .boolean)
                return .type_mismatch;
        },
        .call => {
            if (std.meta.activeTag(instruction.payload) != .function or instruction.result_type == .void and instruction.result != null)
                return .invalid_result_shape;
        },
        .phi => {
            if (instruction.operand_count != 2 or instruction.result == null or instruction.result_type == .void or
                std.meta.activeTag(instruction.payload) != .phi) return .invalid_phi;
            const incoming = instruction.payload.phi;
            if (incoming.first_block == incoming.second_block) return .invalid_phi;
            const first_type = valueTypeAny(function, function.operands[instruction.operand_start]) orelse return .invalid_phi;
            const second_type = valueTypeAny(function, function.operands[instruction.operand_start + 1]) orelse return .invalid_phi;
            if (first_type != instruction.result_type or second_type != instruction.result_type) return .type_mismatch;
        },
        .discard => {
            if (instruction.operand_count != 1 or instruction.result != null or instruction.result_type != .void)
                return .invalid_operand_count;
        },
    }
    return null;
}

/// Verifies instruction typing, SSA value ordering, block ranges, CFG targets,
/// boolean branch conditions, and function return types. Dominance analysis is
/// intentionally a later pass; this verifier rejects forward/undefined uses.
pub fn verify(function: Function) ?VerifyError {
    if (function.blocks.len == 0) return .no_blocks;

    var expected_first: usize = 0;
    for (function.blocks) |block| {
        if (block.first_instruction != expected_first or
            block.instruction_count > function.instructions.len - @min(block.first_instruction, function.instructions.len))
            return .invalid_instruction_range;
        var saw_non_phi = false;
        const end = block.first_instruction + block.instruction_count;
        var index = block.first_instruction;
        while (index < end) : (index += 1) {
            if (function.instructions[index].opcode == .phi) {
                if (saw_non_phi) return .invalid_phi;
            } else {
                saw_non_phi = true;
            }
        }
        expected_first += block.instruction_count;
        if (std.meta.activeTag(block.terminator) == .unset) return .unterminated_block;
    }
    if (expected_first != function.instructions.len) return .invalid_instruction_range;

    var expected_value: ValueId = 0;
    for (function.instructions, 0..) |instruction, index| {
        if (verifyInstruction(function, instruction, index)) |err| return err;
        if (instruction.result) |result| {
            if (result != expected_value) return .invalid_result_id;
            expected_value += 1;
        }
    }
    if (expected_value != function.value_count) return .invalid_result_id;

    for (function.blocks) |block| {
        switch (block.terminator) {
            .unset => return .unterminated_block,
            .branch => |target| {
                if (target >= function.blocks.len) return .invalid_branch_target;
            },
            .conditional => |branch| {
                if (branch.then_block >= function.blocks.len or branch.else_block >= function.blocks.len)
                    return .invalid_branch_target;
                const condition_type = valueTypeBefore(function, branch.condition, function.instructions.len) orelse return .invalid_condition;
                if (condition_type != .boolean) return .invalid_condition;
            },
            .ret => |value| {
                if (value) |id| {
                    const actual = valueTypeBefore(function, id, function.instructions.len) orelse return .invalid_return;
                    if (actual != function.return_type or function.return_type == .void) return .invalid_return;
                } else if (function.return_type != .void) return .invalid_return;
            },
            .trap => {},
        }
    }
    return null;
}

pub const Builder = struct {
    allocator: std.mem.Allocator,
    instructions: []Instruction,
    instruction_count: usize = 0,
    operands: []ValueId,
    operand_count: usize = 0,
    blocks: []BasicBlock,
    block_count: usize = 0,
    value_count: ValueId = 0,
    current_block: ?BlockId = null,
    finished: bool = false,

    pub fn init(
        allocator: std.mem.Allocator,
        max_instructions: usize,
        max_operands: usize,
        max_blocks: usize,
    ) !Builder {
        const instructions = try allocator.alloc(Instruction, max_instructions);
        errdefer allocator.free(instructions);
        const operands = try allocator.alloc(ValueId, max_operands);
        errdefer allocator.free(operands);
        const blocks = try allocator.alloc(BasicBlock, max_blocks);
        return .{
            .allocator = allocator,
            .instructions = instructions,
            .operands = operands,
            .blocks = blocks,
        };
    }

    pub fn deinit(self: *Builder) void {
        if (!self.finished) {
            self.allocator.free(self.instructions);
            self.allocator.free(self.operands);
            self.allocator.free(self.blocks);
        }
        self.* = undefined;
    }

    pub fn addBlock(self: *Builder) !BlockId {
        if (self.block_count >= self.blocks.len) return error.IrCapacityExceeded;
        const id: BlockId = @intCast(self.block_count);
        self.blocks[self.block_count] = .{ .first_instruction = self.instruction_count };
        self.block_count += 1;
        self.current_block = id;
        return id;
    }

    pub fn emit(
        self: *Builder,
        opcode: Opcode,
        result_type: Type,
        operand_ids: []const ValueId,
        payload: Payload,
        source: Span,
    ) !?ValueId {
        const block_id = self.current_block orelse return error.NoCurrentBlock;
        if (self.instruction_count >= self.instructions.len or
            operand_ids.len > self.operands.len - self.operand_count)
            return error.IrCapacityExceeded;

        const has_result = result_type != .void and opcode != .local_store and opcode != .discard;
        const result: ?ValueId = if (has_result) self.value_count else null;
        if (has_result) self.value_count += 1;

        const start = self.operand_count;
        @memcpy(self.operands[start .. start + operand_ids.len], operand_ids);
        self.operand_count += operand_ids.len;
        self.instructions[self.instruction_count] = .{
            .opcode = opcode,
            .result = result,
            .result_type = result_type,
            .operand_start = start,
            .operand_count = operand_ids.len,
            .payload = payload,
            .source = source,
        };
        self.instruction_count += 1;
        self.blocks[block_id].instruction_count += 1;
        return result;
    }

    pub fn terminate(self: *Builder, terminator: Terminator) !void {
        const block_id = self.current_block orelse return error.NoCurrentBlock;
        if (std.meta.activeTag(self.blocks[block_id].terminator) != .unset) return error.BlockAlreadyTerminated;
        self.blocks[block_id].terminator = terminator;
    }

    pub fn finish(self: *Builder, name: Span, return_type: Type) !Function {
        if (self.finished or self.block_count == 0) return error.InvalidBuilderState;
        const instructions = try self.allocator.realloc(self.instructions, self.instruction_count);
        errdefer self.instructions = instructions;
        const operands = try self.allocator.realloc(self.operands, self.operand_count);
        errdefer self.operands = operands;
        const blocks = try self.allocator.realloc(self.blocks, self.block_count);
        self.finished = true;
        return .{
            .name = name,
            .return_type = return_type,
            .instructions = instructions,
            .operands = operands,
            .blocks = blocks,
            .value_count = self.value_count,
        };
    }
};

test "builds and verifies a typed conditional control-flow graph" {
    var builder = try Builder.init(std.testing.allocator, 8, 8, 3);
    defer builder.deinit();

    const entry = try builder.addBlock();
    const condition = (try builder.emit(.constant, .boolean, &.{}, .{ .boolean = true }, .{ .start = 10, .end = 14 })).?;
    const yes = try builder.addBlock();
    try builder.terminate(.{ .ret = null });
    const no = try builder.addBlock();
    try builder.terminate(.{ .ret = null });

    // Entry is terminated after all blocks are allocated; its terminator is explicit.
    builder.blocks[entry].terminator = .{ .conditional = .{
        .condition = condition,
        .then_block = yes,
        .else_block = no,
    } };

    var function = try builder.finish(.{ .start = 3, .end = 7 }, .void);
    defer function.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(?VerifyError, null), verify(function));
}

test "rejects a branch condition that is not boolean" {
    var builder = try Builder.init(std.testing.allocator, 4, 2, 3);
    defer builder.deinit();
    const entry = try builder.addBlock();
    const condition = (try builder.emit(.constant, .number, &.{}, .{ .number = 1 }, .{ .start = 0, .end = 1 })).?;
    const yes = try builder.addBlock();
    try builder.terminate(.{ .ret = null });
    const no = try builder.addBlock();
    try builder.terminate(.{ .ret = null });
    builder.blocks[entry].terminator = .{ .conditional = .{ .condition = condition, .then_block = yes, .else_block = no } };
    var function = try builder.finish(.{ .start = 0, .end = 0 }, .void);
    defer function.deinit(std.testing.allocator);
    try std.testing.expectEqual(VerifyError.invalid_condition, verify(function).?);
}

test "rejects a return value with a mismatched function type" {
    var builder = try Builder.init(std.testing.allocator, 2, 1, 1);
    defer builder.deinit();
    _ = try builder.addBlock();
    const value = (try builder.emit(.constant, .string, &.{}, .{ .source_span = .{ .start = 0, .end = 4 } }, .{ .start = 0, .end = 4 })).?;
    try builder.terminate(.{ .ret = value });
    var function = try builder.finish(.{ .start = 0, .end = 2 }, .number);
    defer function.deinit(std.testing.allocator);
    try std.testing.expectEqual(VerifyError.invalid_return, verify(function).?);
}


test "accepts typed arithmetic and local storage instructions" {
    var builder = try Builder.init(std.testing.allocator, 8, 8, 1);
    defer builder.deinit();
    _ = try builder.addBlock();
    const left = (try builder.emit(.constant, .number, &.{}, .{ .number = 4 }, .{ .start = 0, .end = 1 })).?;
    const right = (try builder.emit(.constant, .number, &.{}, .{ .number = 5 }, .{ .start = 4, .end = 5 })).?;
    const sum = (try builder.emit(.add, .number, &.{ left, right }, .none, .{ .start = 0, .end = 5 })).?;
    _ = try builder.emit(.local_store, .number, &.{sum}, .{ .local = 0 }, .{ .start = 0, .end = 5 });
    try builder.terminate(.{ .ret = null });
    var function = try builder.finish(.{ .start = 0, .end = 2 }, .void);
    defer function.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(?VerifyError, null), verify(function));
}

test "rejects arithmetic with a string operand" {
    var builder = try Builder.init(std.testing.allocator, 5, 4, 1);
    defer builder.deinit();
    _ = try builder.addBlock();
    const number = (try builder.emit(.constant, .number, &.{}, .{ .number = 1 }, .{ .start = 0, .end = 1 })).?;
    const string = (try builder.emit(.constant, .string, &.{}, .{ .source_span = .{ .start = 2, .end = 5 } }, .{ .start = 2, .end = 5 })).?;
    _ = try builder.emit(.add, .number, &.{ number, string }, .none, .{ .start = 0, .end = 5 });
    try builder.terminate(.{ .ret = null });
    var function = try builder.finish(.{ .start = 0, .end = 2 }, .void);
    defer function.deinit(std.testing.allocator);
    try std.testing.expectEqual(VerifyError.type_mismatch, verify(function).?);
}

test "rejects a branch to a nonexistent block" {
    var builder = try Builder.init(std.testing.allocator, 1, 0, 1);
    defer builder.deinit();
    _ = try builder.addBlock();
    try builder.terminate(.{ .branch = 7 });
    var function = try builder.finish(.{ .start = 0, .end = 0 }, .void);
    defer function.deinit(std.testing.allocator);
    try std.testing.expectEqual(VerifyError.invalid_branch_target, verify(function).?);
}

test "rejects a value used before its definition" {
    var builder = try Builder.init(std.testing.allocator, 2, 2, 1);
    defer builder.deinit();
    _ = try builder.addBlock();
    // Deliberately corrupt the operand table after emitting a valid constant.
    const value = (try builder.emit(.constant, .number, &.{}, .{ .number = 1 }, .{ .start = 0, .end = 1 })).?;
    _ = try builder.emit(.discard, .void, &.{value}, .none, .{ .start = 0, .end = 1 });
    try builder.terminate(.{ .ret = null });
    var function = try builder.finish(.{ .start = 0, .end = 2 }, .void);
    defer function.deinit(std.testing.allocator);
    function.operands[0] = 9;
    try std.testing.expectEqual(VerifyError.use_before_definition, verify(function).?);
}

test "verifies a two-predecessor phi value" {
    var builder = try Builder.init(std.testing.allocator, 8, 4, 4);
    defer builder.deinit();
    const entry = try builder.addBlock();
    const condition = (try builder.emit(.constant, .boolean, &.{}, .{ .boolean = true }, .{ .start = 0, .end = 4 })).?;
    const then_block = try builder.addBlock();
    const left = (try builder.emit(.constant, .number, &.{}, .{ .number = 11 }, .{ .start = 5, .end = 7 })).?;
    const else_block = try builder.addBlock();
    const right = (try builder.emit(.constant, .number, &.{}, .{ .number = 22 }, .{ .start = 8, .end = 10 })).?;
    const merge = try builder.addBlock();
    const merged = (try builder.emit(.phi, .number, &.{ left, right }, .{ .phi = .{ .first_block = then_block, .second_block = else_block } }, .{ .start = 5, .end = 10 })).?;
    try builder.terminate(.{ .ret = merged });
    builder.blocks[entry].terminator = .{ .conditional = .{ .condition = condition, .then_block = then_block, .else_block = else_block } };
    builder.blocks[then_block].terminator = .{ .branch = merge };
    builder.blocks[else_block].terminator = .{ .branch = merge };
    var function = try builder.finish(.{ .start = 0, .end = 2 }, .number);
    defer function.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(?VerifyError, null), verify(function));
}

