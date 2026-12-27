const std = @import("std");
const ir = @import("ir.zig");
const verifier = @import("ir_verify.zig");

fn markValue(
    function: ir.Function,
    value: ir.ValueId,
    definitions: []const usize,
    live_values: []bool,
    live_instructions: []bool,
) bool {
    if (value >= live_values.len or live_values[value]) return false;
    live_values[value] = true;
    const definition = definitions[value];
    if (definition < function.instructions.len) live_instructions[definition] = true;
    return true;
}

/// Removes dead pure instructions while retaining stores and calls. The pass
/// computes transitive liveness from return/branch values and side effects,
/// then rebuilds compact instruction/operand arrays and renumbers SSA values.
/// CFG blocks and source spans remain stable.
pub fn eliminateDeadCode(function: *ir.Function, allocator: std.mem.Allocator) !usize {
    return eliminateDeadCodeWithEffects(function, allocator, &.{});
}

fn callIsPure(instruction: ir.Instruction, pure_functions: []const bool) bool {
    if (instruction.opcode != .call) return false;
    const target = switch (instruction.payload) {
        .function => |value| value,
        else => std.math.maxInt(u32),
    };
    return target != std.math.maxInt(u32) and @as(usize, target) < pure_functions.len and pure_functions[@as(usize, target)];
}

pub fn eliminateDeadCodeWithEffects(
    function: *ir.Function,
    allocator: std.mem.Allocator,
    pure_functions: []const bool,
) !usize {
    if (ir.verify(function.*) != null) return error.InvalidIr;
    if (try verifier.verifyControlFlow(function.*, allocator) != null) return error.InvalidIr;

    const value_count: usize = function.value_count;
    const definitions = try allocator.alloc(usize, value_count);
    defer allocator.free(definitions);
    @memset(definitions, std.math.maxInt(usize));
    for (function.instructions, 0..) |instruction, index| {
        if (instruction.result) |result| {
            if (result >= value_count) return error.InvalidIr;
            definitions[result] = index;
        }
    }

    const live_values = try allocator.alloc(bool, value_count);
    defer allocator.free(live_values);
    @memset(live_values, false);
    const live_instructions = try allocator.alloc(bool, function.instructions.len);
    defer allocator.free(live_instructions);
    @memset(live_instructions, false);

    // Observable operations are roots even when their return value is unused.
    for (function.instructions, 0..) |instruction, index| {
        if (instruction.opcode == .local_store or (instruction.opcode == .call and !callIsPure(instruction, pure_functions))) {
            live_instructions[index] = true;
            for (0..instruction.operand_count) |operand_index| {
                const value = function.operands[instruction.operand_start + operand_index];
                _ = markValue(function.*, value, definitions, live_values, live_instructions);
            }
        }
    }
    for (function.blocks) |block| {
        const value: ?ir.ValueId = switch (block.terminator) {
            .conditional => |branch| branch.condition,
            .ret => |result| result,
            else => null,
        };
        if (value) |id| _ = markValue(function.*, id, definitions, live_values, live_instructions);
    }

    // Propagate liveness backwards through pure instruction dependencies.
    var changed = true;
    while (changed) {
        changed = false;
        for (function.instructions, 0..) |instruction, index| {
            if (!live_instructions[index]) continue;
            for (0..instruction.operand_count) |operand_index| {
                const value = function.operands[instruction.operand_start + operand_index];
                if (markValue(function.*, value, definitions, live_values, live_instructions)) changed = true;
            }
        }
    }

    var removed: usize = 0;
    for (live_instructions) |live| {
        if (!live) removed += 1;
    }
    if (removed == 0) return 0;

    const new_instructions = try allocator.alloc(ir.Instruction, function.instructions.len - removed);
    errdefer allocator.free(new_instructions);
    var kept_operand_count: usize = 0;
    for (function.instructions, 0..) |instruction, index| {
        if (live_instructions[index]) kept_operand_count += instruction.operand_count;
    }
    const new_operands = try allocator.alloc(ir.ValueId, kept_operand_count);
    errdefer allocator.free(new_operands);
    const new_blocks = try allocator.dupe(ir.BasicBlock, function.blocks);
    errdefer allocator.free(new_blocks);
    const value_map = try allocator.alloc(ir.ValueId, value_count);
    errdefer allocator.free(value_map);
    @memset(value_map, std.math.maxInt(ir.ValueId));

    var instruction_count: usize = 0;
    var operand_count: usize = 0;
    var next_value: ir.ValueId = 0;
    for (new_blocks, 0..) |*block, block_id| {
        const original = function.blocks[block_id];
        block.first_instruction = instruction_count;
        block.instruction_count = 0;
        var index = original.first_instruction;
        const end = index + original.instruction_count;
        while (index < end) : (index += 1) {
            if (!live_instructions[index]) continue;
            var instruction = function.instructions[index];
            instruction.operand_start = operand_count;
            for (0..instruction.operand_count) |operand_index| {
                const old_value = function.operands[function.instructions[index].operand_start + operand_index];
                const mapped = value_map[old_value];
                if (mapped == std.math.maxInt(ir.ValueId)) return error.InvalidIr;
                new_operands[operand_count] = mapped;
                operand_count += 1;
            }
            if (instruction.result) |old_result| {
                value_map[old_result] = next_value;
                instruction.result = next_value;
                next_value += 1;
            }
            new_instructions[instruction_count] = instruction;
            instruction_count += 1;
            block.instruction_count += 1;
        }
    }

    for (new_blocks) |*block| {
        switch (block.terminator) {
            .conditional => |*branch| {
                const mapped = value_map[branch.condition];
                if (mapped == std.math.maxInt(ir.ValueId)) return error.InvalidIr;
                branch.condition = mapped;
            },
            .ret => |*result| {
                if (result.*) |old_value| {
                    const mapped = value_map[old_value];
                    if (mapped == std.math.maxInt(ir.ValueId)) return error.InvalidIr;
                    result.* = mapped;
                }
            },
            else => {},
        }
    }


    allocator.free(function.instructions);
    allocator.free(function.operands);
    allocator.free(function.blocks);
    allocator.free(value_map);
    function.instructions = new_instructions;
    function.operands = new_operands;
    function.blocks = new_blocks;
    function.value_count = next_value;

    if (ir.verify(function.*) != null) return error.InvalidIrAfterOptimization;
    if (try verifier.verifyControlFlow(function.*, allocator) != null) return error.InvalidIrAfterOptimization;
    return removed;
}

test "removes unused constants and arithmetic while retaining return value" {
    var builder = try ir.Builder.init(std.testing.allocator, 8, 8, 1);
    defer builder.deinit();
    _ = try builder.addBlock();
    const dead_a = (try builder.emit(.constant, .number, &.{}, .{ .number = 1 }, .{ .start = 0, .end = 1 })).?;
    const dead_b = (try builder.emit(.constant, .number, &.{}, .{ .number = 2 }, .{ .start = 2, .end = 3 })).?;
    _ = try builder.emit(.add, .number, &.{ dead_a, dead_b }, .none, .{ .start = 0, .end = 3 });
    const live = (try builder.emit(.constant, .number, &.{}, .{ .number = 9 }, .{ .start = 4, .end = 5 })).?;
    try builder.terminate(.{ .ret = live });
    var function = try builder.finish(.{ .start = 0, .end = 2 }, .number);
    defer function.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 3), try eliminateDeadCode(&function, std.testing.allocator));
    try std.testing.expectEqual(@as(usize, 1), function.instructions.len);
    try std.testing.expectEqual(@as(ir.ValueId, 1), function.value_count);
    try std.testing.expectEqual(@as(?ir.VerifyError, null), ir.verify(function));
}

test "retains stores and the values they consume" {
    var builder = try ir.Builder.init(std.testing.allocator, 4, 2, 1);
    defer builder.deinit();
    _ = try builder.addBlock();
    const value = (try builder.emit(.constant, .number, &.{}, .{ .number = 3 }, .{ .start = 0, .end = 1 })).?;
    _ = try builder.emit(.local_store, .number, &.{value}, .{ .local = 0 }, .{ .start = 0, .end = 1 });
    try builder.terminate(.{ .ret = null });
    var function = try builder.finish(.{ .start = 0, .end = 2 }, .void);
    defer function.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 0), try eliminateDeadCode(&function, std.testing.allocator));
    try std.testing.expectEqual(@as(usize, 2), function.instructions.len);
}

test "retains calls even when their result is unused" {
    var builder = try ir.Builder.init(std.testing.allocator, 2, 0, 1);
    defer builder.deinit();
    _ = try builder.addBlock();
    _ = try builder.emit(.call, .void, &.{}, .{ .function = 3 }, .{ .start = 0, .end = 6 });
    try builder.terminate(.{ .ret = null });
    var function = try builder.finish(.{ .start = 0, .end = 2 }, .void);
    defer function.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 0), try eliminateDeadCode(&function, std.testing.allocator));
    try std.testing.expectEqual(@as(usize, 1), function.instructions.len);
}

test "removes unused pure calls but retains effectful calls" {
    var builder = try ir.Builder.init(std.testing.allocator, 8, 8, 1);
    defer builder.deinit();
    _ = try builder.addBlock();
    const unused_arg = (try builder.emit(.constant, .number, &.{}, .{ .number = 7 }, .{ .start = 0, .end = 1 })).?;
    _ = try builder.emit(.call, .number, &.{unused_arg}, .{ .function = 0 }, .{ .start = 0, .end = 4 });
    _ = try builder.emit(.call, .void, &.{}, .{ .function = std.math.maxInt(u32) }, .{ .start = 5, .end = 10 });
    try builder.terminate(.{ .ret = null });
    var function = try builder.finish(.{ .start = 0, .end = 4 }, .void);
    defer function.deinit(std.testing.allocator);
    const pure_functions = [_]bool{true};
    try std.testing.expectEqual(@as(usize, 2), try eliminateDeadCodeWithEffects(&function, std.testing.allocator, &pure_functions));
    try std.testing.expectEqual(@as(usize, 1), function.instructions.len);
    try std.testing.expectEqual(ir.Opcode.call, function.instructions[0].opcode);
    try std.testing.expectEqual(std.math.maxInt(u32), function.instructions[0].payload.function);
}
