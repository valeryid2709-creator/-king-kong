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

fn hasSuccessor(terminator: ir.Terminator, target: usize) bool {
    return switch (terminator) {
        .branch => |next| next == target,
        .conditional => |branch| branch.then_block == target or branch.else_block == target,
        else => false,
    };
}

fn push(target: usize, visited: []bool, stack: []usize, stack_len: *usize) void {
    if (target >= visited.len or visited[target]) return;
    visited[target] = true;
    stack[stack_len.*] = target;
    stack_len.* += 1;
}

/// Replaces conditional branches on known boolean constants, removes blocks
/// made unreachable by those rewrites, and renumbers block/value IDs. The
/// pass preserves source spans and re-runs both IR and dominance verification.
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

    var new_block_count: usize = 0;
    var new_instruction_count: usize = 0;
    var new_operand_count: usize = 0;
    for (function.blocks, 0..) |block, block_id| {
        if (!reachable[block_id]) continue;
        new_block_count += 1;
        new_instruction_count += block.instruction_count;
        const end = block.first_instruction + block.instruction_count;
        for (function.instructions[block.first_instruction..end]) |instruction|
            new_operand_count += instruction.operand_count;
    }
    if (new_block_count == old_block_count) return 0;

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

    var instruction_cursor: usize = 0;
    var operand_cursor: usize = 0;
    var next_value: ir.ValueId = 0;
    for (function.blocks, 0..) |old_block, old_block_id| {
        if (!reachable[old_block_id]) continue;
        var block = old_block;
        block.first_instruction = instruction_cursor;
        const end = old_block.first_instruction + old_block.instruction_count;
        var index = old_block.first_instruction;
        while (index < end) : (index += 1) {
            var instruction = function.instructions[index];
            instruction.operand_start = operand_cursor;
            for (0..instruction.operand_count) |operand_index| {
                const old_value = function.operands[function.instructions[index].operand_start + operand_index];
                const mapped = value_map[old_value];
                if (mapped == std.math.maxInt(ir.ValueId)) return error.InvalidIr;
                new_operands[operand_cursor] = mapped;
                operand_cursor += 1;
            }
            if (instruction.result) |old_result| {
                value_map[old_result] = next_value;
                instruction.result = next_value;
                next_value += 1;
            }
            new_instructions[instruction_cursor] = instruction;
            instruction_cursor += 1;
        }

        switch (block.terminator) {
            .branch => |target| {
                if (target >= block_map.len or block_map[target] == std.math.maxInt(usize)) return error.InvalidIr;
                block.terminator = .{ .branch = @intCast(block_map[target]) };
            },
            .conditional => |branch| {
                if (branch.condition >= value_map.len) return error.InvalidIr;
                const condition = value_map[branch.condition];
                if (condition == std.math.maxInt(ir.ValueId)) return error.InvalidIr;
                if (branch.then_block >= block_map.len or branch.else_block >= block_map.len) return error.InvalidIr;
                block.terminator = .{ .conditional = .{
                    .condition = condition,
                    .then_block = @intCast(block_map[branch.then_block]),
                    .else_block = @intCast(block_map[branch.else_block]),
                } };
            },
            .ret => |value| {
                if (value) |old_value| {
                    if (old_value >= value_map.len) return error.InvalidIr;
                    const mapped = value_map[old_value];
                    if (mapped == std.math.maxInt(ir.ValueId)) return error.InvalidIr;
                    block.terminator = .{ .ret = mapped };
                }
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
    var builder = try ir.Builder.init(std.testing.allocator, 3, 0, 3);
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
