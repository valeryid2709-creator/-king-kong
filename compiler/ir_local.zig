const std = @import("std");
const ir = @import("ir.zig");
const verifier = @import("ir_verify.zig");

fn mapped(values: []const ?ir.ValueId, old: ir.ValueId) !ir.ValueId {
    if (@as(usize, old) >= values.len) return error.InvalidValueMapping;
    return values[old] orelse error.InvalidValueMapping;
}

/// Forwards a local_store value to later local_load instructions in the same
/// basic block. The pass deliberately does not carry facts across CFG edges or
/// through calls, and skips Phi-bearing functions until edge-aware rewriting
/// is available. It rebuilds SSA IDs and verifies the result.
pub fn forwardLocalLoads(function: *ir.Function, allocator: std.mem.Allocator) !usize {
    if (ir.verify(function.*) != null) return error.InvalidIr;
    if (try verifier.verifyControlFlow(function.*, allocator) != null) return error.InvalidIr;
    for (function.instructions) |instruction| {
        if (instruction.opcode == .phi) return 0;
    }

    const value_map = try allocator.alloc(?ir.ValueId, function.value_count);
    defer allocator.free(value_map);
    @memset(value_map, null);

    const capacity = function.instructions.len;
    const new_instructions = try allocator.alloc(ir.Instruction, capacity);
    errdefer allocator.free(new_instructions);
    const new_operands = try allocator.alloc(ir.ValueId, function.operands.len);
    errdefer allocator.free(new_operands);
    const new_blocks = try allocator.dupe(ir.BasicBlock, function.blocks);
    errdefer allocator.free(new_blocks);

    var instruction_count: usize = 0;
    var operand_count: usize = 0;
    var next_value: ir.ValueId = 0;
    var forwarded: usize = 0;
    const slot_count = blk: {
        var count: usize = 0;
        for (function.instructions) |instruction| {
            if (instruction.opcode != .local_load and instruction.opcode != .local_store) continue;
            const slot = switch (instruction.payload) { .local => |id| id, else => return error.InvalidLocalSlot };
            count = @max(count, @as(usize, slot) + 1);
        }
        break :blk count;
    };
    const available = try allocator.alloc(?ir.ValueId, slot_count);
    defer allocator.free(available);

    for (new_blocks, 0..) |*block, block_id| {
        @memset(available, null);
        const original = function.blocks[block_id];
        block.first_instruction = instruction_count;
        block.instruction_count = 0;
        const end = original.first_instruction + original.instruction_count;
        var index = original.first_instruction;
        while (index < end) : (index += 1) {
            const old = function.instructions[index];
            if (old.opcode == .local_load) {
                const slot = switch (old.payload) { .local => |id| id, else => return error.InvalidLocalSlot };
                if (available[slot]) |replacement| {
                    value_map[old.result orelse return error.InvalidIr] = replacement;
                    forwarded += 1;
                    continue;
                }
            }

            var instruction = old;
            instruction.operand_start = operand_count;
            for (0..old.operand_count) |operand_index| {
                const old_value = function.operands[old.operand_start + operand_index];
                new_operands[operand_count] = try mapped(value_map, old_value);
                operand_count += 1;
            }
            if (old.result) |old_result| {
                value_map[old_result] = next_value;
                instruction.result = next_value;
                next_value += 1;
            }
            new_instructions[instruction_count] = instruction;
            instruction_count += 1;
            block.instruction_count += 1;

            if (old.opcode == .local_store) {
                const slot = switch (old.payload) { .local => |id| id, else => return error.InvalidLocalSlot };
                available[slot] = new_operands[instruction.operand_start];
            } else if (old.opcode == .call) {
                @memset(available, null);
            }
        }

        switch (block.terminator) {
            .conditional => |*branch| branch.condition = try mapped(value_map, branch.condition),
            .ret => |*result| {
                if (result.*) |old_value| result.* = try mapped(value_map, old_value);
            },
            else => {},
        }
    }

    if (forwarded == 0) {
        allocator.free(new_instructions);
        allocator.free(new_operands);
        allocator.free(new_blocks);
        return 0;
    }

    const compact_instructions = try allocator.realloc(new_instructions, instruction_count);
    const compact_operands = try allocator.realloc(new_operands, operand_count);
    allocator.free(function.instructions);
    allocator.free(function.operands);
    allocator.free(function.blocks);
    function.instructions = compact_instructions;
    function.operands = compact_operands;
    function.blocks = new_blocks;
    function.value_count = next_value;

    if (ir.verify(function.*) != null) return error.InvalidIrAfterLocalForwarding;
    if (try verifier.verifyControlFlow(function.*, allocator) != null) return error.InvalidIrAfterLocalForwarding;
    return forwarded;
}

test "forwards a local load from a preceding store" {
    var builder = try ir.Builder.init(std.testing.allocator, 8, 8, 1);
    defer builder.deinit();
    _ = try builder.addBlock();
    const value = (try builder.emit(.constant, .number, &.{}, .{ .number = 17 }, .{ .start = 0, .end = 2 })).?;
    _ = try builder.emit(.local_store, .number, &.{value}, .{ .local = 0 }, .{ .start = 0, .end = 2 });
    const loaded = (try builder.emit(.local_load, .number, &.{}, .{ .local = 0 }, .{ .start = 3, .end = 4 })).?;
    const three = (try builder.emit(.constant, .number, &.{}, .{ .number = 3 }, .{ .start = 5, .end = 6 })).?;
    const sum = (try builder.emit(.add, .number, &.{ loaded, three }, .none, .{ .start = 3, .end = 6 })).?;
    try builder.terminate(.{ .ret = sum });
    var function = try builder.finish(.{ .start = 0, .end = 6 }, .number);
    defer function.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 1), try forwardLocalLoads(&function, std.testing.allocator));
    try std.testing.expectEqual(@as(usize, 4), function.instructions.len);
    try std.testing.expectEqual(@as(?ir.VerifyError, null), ir.verify(function));
    const add = function.instructions[3];
    try std.testing.expectEqual(ir.Opcode.add, add.opcode);
    try std.testing.expectEqual(@as(ir.ValueId, 0), function.operands[add.operand_start]);
}

test "does not forward a value across a basic block boundary" {
    var builder = try ir.Builder.init(std.testing.allocator, 4, 2, 2);
    defer builder.deinit();
    const entry = try builder.addBlock();
    const value = (try builder.emit(.constant, .number, &.{}, .{ .number = 5 }, .{ .start = 0, .end = 1 })).?;
    _ = try builder.emit(.local_store, .number, &.{value}, .{ .local = 0 }, .{ .start = 0, .end = 1 });
    const next = try builder.addBlock();
    const loaded = (try builder.emit(.local_load, .number, &.{}, .{ .local = 0 }, .{ .start = 2, .end = 3 })).?;
    try builder.terminate(.{ .ret = loaded });
    builder.blocks[entry].terminator = .{ .branch = next };
    var function = try builder.finish(.{ .start = 0, .end = 3 }, .number);
    defer function.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 0), try forwardLocalLoads(&function, std.testing.allocator));
    try std.testing.expectEqual(@as(?ir.VerifyError, null), ir.verify(function));
}
