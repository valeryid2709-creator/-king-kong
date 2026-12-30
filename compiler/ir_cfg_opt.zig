const std = @import("std");
const ir = @import("ir.zig");
const verifier = @import("ir_verify.zig");

fn constantBoolean(function: ir.Function, value: ir.ValueId) ?bool {
    for (function.instructions) |instruction| {
        if (instruction.result) |result| {
            if (result != value or instruction.opcode != .constant) continue;
            return switch (instruction.payload) {
                .boolean => |boolean| boolean,
                else => null,
            };
        }
    }
    return null;
}

fn push(target: usize, visited: []bool, stack: []usize, stack_len: *usize) void {
    if (target >= visited.len or visited[target]) return;
    visited[target] = true;
    stack[stack_len.*] = target;
    stack_len.* += 1;
}

fn hasEdge(function: ir.Function, predecessor: usize, target: usize) bool {
    if (predecessor >= function.blocks.len) return false;
    return switch (function.blocks[predecessor].terminator) {
        .branch => |next| next == target,
        .conditional => |branch| branch.then_block == target or branch.else_block == target,
        else => false,
    };
}

fn resolveValue(value: ir.ValueId, replacements: []const ?ir.ValueId, value_map: []const ir.ValueId) !ir.ValueId {
    var current = value;
    var steps: usize = 0;
    while (current < replacements.len) : (steps += 1) {
        if (steps > replacements.len) return error.InvalidPhiReplacementCycle;
        if (replacements[current]) |replacement| {
            current = replacement;
        } else {
            if (current >= value_map.len or value_map[current] == std.math.maxInt(ir.ValueId))
                return error.InvalidIr;
            return value_map[current];
        }
    }
    return error.InvalidIr;
}

/// Rewrites constant branches, prunes unreachable blocks, and collapses Phi
/// nodes whose predecessor set shrinks to one edge. All surviving SSA values
/// and block IDs are compacted, including forward references from Phi inputs.
pub fn simplifyControlFlow(function: *ir.Function, allocator: std.mem.Allocator) !usize {
    if (ir.verify(function.*) != null) return error.InvalidIr;
    if (try verifier.verifyControlFlow(function.*, allocator) != null) return error.InvalidIr;

    for (function.blocks) |*block| {
        switch (block.terminator) {
            .conditional => |branch| {
                if (constantBoolean(function.*, branch.condition)) |condition| {
                    block.terminator = .{ .branch = if (condition) branch.then_block else branch.else_block };
                }
            },
            else => {},
        }
    }

    const old_block_count = function.blocks.len;
    const reachable = try allocator.alloc(bool, old_block_count);
    defer allocator.free(reachable);
    @memset(reachable, false);
    const stack = try allocator.alloc(usize, old_block_count);
    defer allocator.free(stack);
    var stack_len: usize = 0;
    push(0, reachable, stack, &stack_len);
    while (stack_len > 0) {
        stack_len -= 1;
        const block_id = stack[stack_len];
        switch (function.blocks[block_id].terminator) {
            .branch => |target| push(target, reachable, stack, &stack_len),
            .conditional => |branch| {
                push(branch.then_block, reachable, stack, &stack_len);
                push(branch.else_block, reachable, stack, &stack_len);
            },
            else => {},
        }
    }

    const collapsed = try allocator.alloc(bool, function.instructions.len);
    defer allocator.free(collapsed);
    @memset(collapsed, false);
    const replacements = try allocator.alloc(?ir.ValueId, function.value_count);
    defer allocator.free(replacements);
    @memset(replacements, null);

    // Remove dead incoming edges from each reachable Phi. A one-edge Phi is
    // replaced by its sole incoming value; two-edge Phis remain explicit.
    for (function.blocks, 0..) |block, block_id| {
        if (!reachable[block_id]) continue;
        const end = block.first_instruction + block.instruction_count;
        var index = block.first_instruction;
        while (index < end and function.instructions[index].opcode == .phi) : (index += 1) {
            const instruction = function.instructions[index];
            if (instruction.operand_count != 2) return error.InvalidIr;
            const incoming = switch (instruction.payload) {
                .phi => |value| value,
                else => return error.InvalidIr,
            };
            const first_live = reachable[incoming.first_block] and hasEdge(function.*, incoming.first_block, block_id);
            const second_live = reachable[incoming.second_block] and hasEdge(function.*, incoming.second_block, block_id);
            if (!first_live and !second_live) return error.InvalidPhiPredecessors;
            if (first_live != second_live) {
                const result = instruction.result orelse return error.InvalidIr;
                const operand_index: usize = if (first_live) 0 else 1;
                replacements[result] = function.operands[instruction.operand_start + operand_index];
                collapsed[index] = true;
            }
        }
    }

    var new_block_count: usize = 0;
    var new_instruction_count: usize = 0;
    var new_operand_count: usize = 0;
    for (function.blocks, 0..) |block, block_id| {
        if (!reachable[block_id]) continue;
        new_block_count += 1;
        const end = block.first_instruction + block.instruction_count;
        for (block.first_instruction..end) |index| {
            if (collapsed[index]) continue;
            new_instruction_count += 1;
            new_operand_count += function.instructions[index].operand_count;
        }
    }

    const new_blocks = try allocator.alloc(ir.BasicBlock, new_block_count);
    errdefer allocator.free(new_blocks);
    const new_instructions = try allocator.alloc(ir.Instruction, new_instruction_count);
    errdefer allocator.free(new_instructions);
    const new_operands = try allocator.alloc(ir.ValueId, new_operand_count);
    errdefer allocator.free(new_operands);
    const block_map = try allocator.alloc(usize, old_block_count);
    errdefer allocator.free(block_map);
    @memset(block_map, std.math.maxInt(usize));
    const value_map = try allocator.alloc(ir.ValueId, function.value_count);
    errdefer allocator.free(value_map);
    @memset(value_map, std.math.maxInt(ir.ValueId));

    var next_block: usize = 0;
    for (reachable, 0..) |seen, old_id| {
        if (!seen) continue;
        block_map[old_id] = next_block;
        next_block += 1;
    }

    // Precompute every surviving value ID before rewriting operands because
    // Phi inputs may legally refer to values defined in later CFG blocks.
    var next_value: ir.ValueId = 0;
    for (function.blocks, 0..) |block, block_id| {
        if (!reachable[block_id]) continue;
        const end = block.first_instruction + block.instruction_count;
        for (block.first_instruction..end) |index| {
            if (collapsed[index]) continue;
            if (function.instructions[index].result) |old_result| {
                value_map[old_result] = next_value;
                next_value += 1;
            }
        }
    }

    var instruction_cursor: usize = 0;
    var operand_cursor: usize = 0;
    for (function.blocks, 0..) |old_block, old_block_id| {
        if (!reachable[old_block_id]) continue;
        var block = old_block;
        block.first_instruction = instruction_cursor;
        block.instruction_count = 0;
        const end = old_block.first_instruction + old_block.instruction_count;
        var index = old_block.first_instruction;
        while (index < end) : (index += 1) {
            if (collapsed[index]) continue;
            var instruction = function.instructions[index];
            instruction.operand_start = operand_cursor;
            for (0..instruction.operand_count) |operand_index| {
                const old_value = function.operands[function.instructions[index].operand_start + operand_index];
                new_operands[operand_cursor] = try resolveValue(old_value, replacements, value_map);
                operand_cursor += 1;
            }
            if (instruction.result) |old_result| instruction.result = value_map[old_result];
            if (instruction.opcode == .phi) {
                const incoming = switch (instruction.payload) {
                    .phi => |value| value,
                    else => return error.InvalidIr,
                };
                if (incoming.first_block >= block_map.len or incoming.second_block >= block_map.len or
                    block_map[incoming.first_block] == std.math.maxInt(usize) or
                    block_map[incoming.second_block] == std.math.maxInt(usize)) return error.InvalidIr;
                instruction.payload = .{ .phi = .{
                    .first_block = @intCast(block_map[incoming.first_block]),
                    .second_block = @intCast(block_map[incoming.second_block]),
                } };
            }
            new_instructions[instruction_cursor] = instruction;
            instruction_cursor += 1;
            block.instruction_count += 1;
        }

        switch (block.terminator) {
            .branch => |target| {
                if (target >= block_map.len or block_map[target] == std.math.maxInt(usize)) return error.InvalidIr;
                block.terminator = .{ .branch = @intCast(block_map[target]) };
            },
            .conditional => |branch| {
                if (branch.then_block >= block_map.len or branch.else_block >= block_map.len or
                    block_map[branch.then_block] == std.math.maxInt(usize) or
                    block_map[branch.else_block] == std.math.maxInt(usize)) return error.InvalidIr;
                block.terminator = .{ .conditional = .{
                    .condition = try resolveValue(branch.condition, replacements, value_map),
                    .then_block = @intCast(block_map[branch.then_block]),
                    .else_block = @intCast(block_map[branch.else_block]),
                } };
            },
            .ret => |value| {
                if (value) |old_value| block.terminator = .{ .ret = try resolveValue(old_value, replacements, value_map) };
            },
            else => {},
        }
        new_blocks[block_map[old_block_id]] = block;
    }

    allocator.free(function.blocks);
    allocator.free(function.instructions);
    allocator.free(function.operands);
    allocator.free(block_map);
    allocator.free(value_map);
    function.blocks = new_blocks;
    function.instructions = new_instructions;
    function.operands = new_operands;
    function.value_count = next_value;

    if (ir.verify(function.*) != null) return error.InvalidIrAfterOptimization;
    if (try verifier.verifyControlFlow(function.*, allocator) != null) return error.InvalidIrAfterOptimization;
    return old_block_count - new_block_count;
}

test "folded true branch removes the dead else block" {
    var builder = try ir.Builder.init(std.testing.allocator, 4, 0, 3);
    defer builder.deinit();
    const entry = try builder.addBlock();
    const condition = (try builder.emit(.constant, .boolean, &.{}, .{ .boolean = true }, .{ .start = 0, .end = 4 })).?;
    const yes = try builder.addBlock();
    const value = (try builder.emit(.constant, .number, &.{}, .{ .number = 1 }, .{ .start = 5, .end = 6 })).?;
    try builder.terminate(.{ .ret = value });
    const no = try builder.addBlock();
    const other = (try builder.emit(.constant, .number, &.{}, .{ .number = 2 }, .{ .start = 7, .end = 8 })).?;
    try builder.terminate(.{ .ret = other });
    builder.blocks[entry].terminator = .{ .conditional = .{ .condition = condition, .then_block = yes, .else_block = no } };
    var function = try builder.finish(.{ .start = 0, .end = 2 }, .number);
    defer function.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 1), try simplifyControlFlow(&function, std.testing.allocator));
    try std.testing.expectEqual(@as(usize, 2), function.blocks.len);
    try std.testing.expectEqual(@as(usize, 2), function.instructions.len);
    try std.testing.expectEqual(@as(?ir.VerifyError, null), ir.verify(function));
    try std.testing.expectEqual(@as(?verifier.ControlFlowError, null), try verifier.verifyControlFlow(function, std.testing.allocator));
}

test "constant false loop removes its body and preserves exit block" {
    var builder = try ir.Builder.init(std.testing.allocator, 3, 0, 4);
    defer builder.deinit();
    const entry = try builder.addBlock();
    const header = try builder.addBlock();
    const condition = (try builder.emit(.constant, .boolean, &.{}, .{ .boolean = false }, .{ .start = 0, .end = 5 })).?;
    const body = try builder.addBlock();
    try builder.terminate(.{ .ret = null });
    const exit = try builder.addBlock();
    try builder.terminate(.{ .ret = null });
    builder.blocks[entry].terminator = .{ .branch = header };
    builder.blocks[header].terminator = .{ .conditional = .{ .condition = condition, .then_block = body, .else_block = exit } };
    var function = try builder.finish(.{ .start = 0, .end = 2 }, .void);
    defer function.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 1), try simplifyControlFlow(&function, std.testing.allocator));
    try std.testing.expectEqual(@as(usize, 3), function.blocks.len);
    try std.testing.expectEqual(@as(?ir.VerifyError, null), ir.verify(function));
}

test "constant branch pruning collapses a phi to its surviving incoming value" {
    var builder = try ir.Builder.init(std.testing.allocator, 8, 4, 4);
    defer builder.deinit();
    const entry = try builder.addBlock();
    const condition = (try builder.emit(.constant, .boolean, &.{}, .{ .boolean = true }, .{ .start = 0, .end = 4 })).?;
    const left = try builder.addBlock();
    const left_value = (try builder.emit(.constant, .number, &.{}, .{ .number = 11 }, .{ .start = 5, .end = 7 })).?;
    try builder.terminate(.{ .branch = 3 });
    const right = try builder.addBlock();
    const right_value = (try builder.emit(.constant, .number, &.{}, .{ .number = 22 }, .{ .start = 8, .end = 10 })).?;
    try builder.terminate(.{ .branch = 3 });
    const merge = try builder.addBlock();
    const merged = (try builder.emit(.phi, .number, &.{ left_value, right_value }, .{ .phi = .{ .first_block = left, .second_block = right } }, .{ .start = 5, .end = 10 })).?;
    try builder.terminate(.{ .ret = merged });
    builder.blocks[entry].terminator = .{ .conditional = .{ .condition = condition, .then_block = left, .else_block = right } };
    var function = try builder.finish(.{ .start = 0, .end = 2 }, .number);
    defer function.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 1), try simplifyControlFlow(&function, std.testing.allocator));
    try std.testing.expectEqual(@as(usize, 3), function.blocks.len);
    try std.testing.expectEqual(@as(usize, 3), function.instructions.len);
    try std.testing.expectEqual(@as(ir.ValueId, 1), function.blocks[2].terminator.ret.?);
    try std.testing.expectEqual(@as(?ir.VerifyError, null), ir.verify(function));
    try std.testing.expectEqual(@as(?verifier.ControlFlowError, null), try verifier.verifyControlFlow(function, std.testing.allocator));
}
