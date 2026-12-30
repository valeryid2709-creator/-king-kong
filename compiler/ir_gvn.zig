const std = @import("std");
const ir = @import("ir.zig");
const verifier = @import("ir_verify.zig");

const Key = struct {
    opcode: ir.Opcode,
    result_type: ir.Type,
    first: ir.ValueId,
    second: ir.ValueId = 0,
    constant_bits: u64 = 0,
};

fn remap(values: []const ?ir.ValueId, old: ir.ValueId) !ir.ValueId {
    if (@as(usize, old) >= values.len) return error.InvalidValueMapping;
    return values[old] orelse error.InvalidValueMapping;
}

fn eligible(opcode: ir.Opcode) bool {
    return switch (opcode) {
        .negate, .logical_not, .add, .subtract, .multiply, .divide,
        .less, .less_equal, .greater, .greater_equal, .equal,
        .not_equal, .logical_and, .logical_or => true,
        else => false,
    };
}

fn makeKey(instruction: ir.Instruction, operands: []const ir.ValueId) Key {
    var first = operands[0];
    var second: ir.ValueId = 0;
    if (operands.len == 2) {
        second = operands[1];
        const commutative = switch (instruction.opcode) {
            .add, .multiply, .equal, .not_equal, .logical_and, .logical_or => true,
            else => false,
        };
        if (commutative and second < first) std.mem.swap(ir.ValueId, &first, &second);
    }
    return .{ .opcode = instruction.opcode, .result_type = instruction.result_type, .first = first, .second = second };
}

/// Eliminates repeated pure expressions inside each basic block. The value
/// table is reset at every CFG boundary; calls and stores are retained, and
/// Phi-bearing functions are skipped until edge-aware value rewriting exists.
pub fn eliminateCommonExpressions(function: *ir.Function, allocator: std.mem.Allocator) !usize {
    if (ir.verify(function.*) != null) return error.InvalidIr;
    if (try verifier.verifyControlFlow(function.*, allocator) != null) return error.InvalidIr;
    for (function.instructions) |instruction| if (instruction.opcode == .phi) return 0;

    const value_map = try allocator.alloc(?ir.ValueId, function.value_count);
    defer allocator.free(value_map);
    @memset(value_map, null);

    const new_instructions = try allocator.alloc(ir.Instruction, function.instructions.len);
    errdefer allocator.free(new_instructions);
    const new_operands = try allocator.alloc(ir.ValueId, function.operands.len);
    errdefer allocator.free(new_operands);
    const new_blocks = try allocator.dupe(ir.BasicBlock, function.blocks);
    const mapped_operands = try allocator.alloc(ir.ValueId, function.operands.len);
    defer allocator.free(mapped_operands);
    errdefer allocator.free(new_blocks);

    var table = std.AutoHashMap(Key, ir.ValueId).init(allocator);
    defer table.deinit();

    var instruction_count: usize = 0;
    var operand_count: usize = 0;
    var next_value: ir.ValueId = 0;
    var eliminated: usize = 0;

    for (new_blocks, 0..) |*block, block_id| {
        table.clearRetainingCapacity();
        const original = function.blocks[block_id];
        block.first_instruction = instruction_count;
        block.instruction_count = 0;
        const end = original.first_instruction + original.instruction_count;
        var index = original.first_instruction;
        while (index < end) : (index += 1) {
            const old = function.instructions[index];
            const instruction_operands = mapped_operands[0..old.operand_count];
            for (0..old.operand_count) |operand_index| {
                instruction_operands[operand_index] = try remap(value_map, function.operands[old.operand_start + operand_index]);
            }

            const constant_key: ?Key = if (old.opcode == .constant and old.result != null and old.operand_count == 0)
                switch (old.payload) {
                    .number => |value| .{ .opcode = .constant, .result_type = old.result_type, .first = 0, .constant_bits = @bitCast(value) },
                    .boolean => |value| .{ .opcode = .constant, .result_type = old.result_type, .first = 0, .constant_bits = @intFromBool(value) },
                    else => null,
                }
            else
                null;
            if (constant_key) |key| {
                if (table.get(key)) |existing| {
                    value_map[old.result.?] = existing;
                    // Constant canonicalization is an enabling rewrite; keep
                    // the metric focused on eliminated computed expressions.
                    continue;
                }
                try table.put(key, next_value);
            } else if (eligible(old.opcode) and old.result != null and
                (old.operand_count == 1 or old.operand_count == 2))
            {
                const key = makeKey(old, instruction_operands);
                if (table.get(key)) |existing| {
                    value_map[old.result.?] = existing;
                    eliminated += 1;
                    continue;
                }
                const result = next_value;
                try table.put(key, result);
            }

            var instruction = old;
            instruction.operand_start = operand_count;
            for (instruction_operands) |operand| {
                new_operands[operand_count] = operand;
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
        }

        switch (block.terminator) {
            .conditional => |*branch| branch.condition = try remap(value_map, branch.condition),
            .ret => |*result| {
                if (result.*) |old_value| result.* = try remap(value_map, old_value);
            },
            else => {},
        }
    }

    if (eliminated == 0) {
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

    if (ir.verify(function.*) != null) return error.InvalidIrAfterCse;
    if (try verifier.verifyControlFlow(function.*, allocator) != null) return error.InvalidIrAfterCse;
    return eliminated;
}

test "eliminates repeated expressions in one basic block" {
    var builder = try ir.Builder.init(std.testing.allocator, 8, 8, 1);
    defer builder.deinit();
    _ = try builder.addBlock();
    const a = (try builder.emit(.constant, .number, &.{}, .{ .number = 4 }, .{ .start = 0, .end = 1 })).?;
    const b = (try builder.emit(.constant, .number, &.{}, .{ .number = 5 }, .{ .start = 2, .end = 3 })).?;
    const first = (try builder.emit(.add, .number, &.{ a, b }, .none, .{ .start = 0, .end = 3 })).?;
    const second = (try builder.emit(.add, .number, &.{ b, a }, .none, .{ .start = 4, .end = 7 })).?;
    const result = (try builder.emit(.multiply, .number, &.{ first, second }, .none, .{ .start = 0, .end = 7 })).?;
    try builder.terminate(.{ .ret = result });
    var function = try builder.finish(.{ .start = 0, .end = 7 }, .number);
    defer function.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 1), try eliminateCommonExpressions(&function, std.testing.allocator));
    try std.testing.expectEqual(@as(usize, 4), function.instructions.len);
    try std.testing.expectEqual(@as(?ir.VerifyError, null), ir.verify(function));
    const multiply = function.instructions[3];
    try std.testing.expectEqual(function.operands[multiply.operand_start], function.operands[multiply.operand_start + 1]);
}

test "canonicalizes identical numeric constants before expression matching" {
    var builder = try ir.Builder.init(std.testing.allocator, 8, 8, 1);
    defer builder.deinit();
    _ = try builder.addBlock();
    const a = (try builder.emit(.constant, .number, &.{}, .{ .number = 7 }, .{ .start = 0, .end = 1 })).?;
    const b = (try builder.emit(.constant, .number, &.{}, .{ .number = 7 }, .{ .start = 2, .end = 3 })).?;
    const first = (try builder.emit(.add, .number, &.{ a, a }, .none, .{ .start = 0, .end = 1 })).?;
    const second = (try builder.emit(.add, .number, &.{ b, b }, .none, .{ .start = 2, .end = 3 })).?;
    try builder.terminate(.{ .ret = second });
    _ = first;
    var function = try builder.finish(.{ .start = 0, .end = 3 }, .number);
    defer function.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 1), try eliminateCommonExpressions(&function, std.testing.allocator));
    try std.testing.expectEqual(@as(usize, 2), function.instructions.len);
    try std.testing.expectEqual(@as(?ir.VerifyError, null), ir.verify(function));
}

test "does not reuse expressions across basic blocks" {
    var builder = try ir.Builder.init(std.testing.allocator, 8, 8, 2);
    defer builder.deinit();
    const entry = try builder.addBlock();
    const a = (try builder.emit(.constant, .number, &.{}, .{ .number = 4 }, .{ .start = 0, .end = 1 })).?;
    const b = (try builder.emit(.constant, .number, &.{}, .{ .number = 5 }, .{ .start = 2, .end = 3 })).?;
    _ = try builder.emit(.add, .number, &.{ a, b }, .none, .{ .start = 0, .end = 3 });
    const next = try builder.addBlock();
    const second = (try builder.emit(.add, .number, &.{ a, b }, .none, .{ .start = 4, .end = 7 })).?;
    try builder.terminate(.{ .ret = second });
    builder.blocks[entry].terminator = .{ .branch = next };
    var function = try builder.finish(.{ .start = 0, .end = 7 }, .number);
    defer function.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 0), try eliminateCommonExpressions(&function, std.testing.allocator));
    try std.testing.expectEqual(@as(usize, 4), function.instructions.len);
    try std.testing.expectEqual(@as(?ir.VerifyError, null), ir.verify(function));
}
