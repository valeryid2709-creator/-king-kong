const std = @import("std");
const ir = @import("ir.zig");

const Constant = union(enum) {
    number: f64,
    boolean: bool,
};

fn constantFor(constants: []const ?Constant, value: ir.ValueId) ?Constant {
    if (value >= constants.len) return null;
    return constants[value];
}

fn numericBinary(opcode: ir.Opcode, left: f64, right: f64) ?f64 {
    return switch (opcode) {
        .add => left + right,
        .subtract => left - right,
        .multiply => left * right,
        .divide => if (right == 0) null else left / right,
        else => null,
    };
}

/// Performs deterministic local constant folding over verified typed IR.
/// It mutates instructions in place and preserves ValueIds and source spans.
/// Division by zero and operations with non-literal constants are left intact.
pub fn foldConstants(function: *ir.Function, allocator: std.mem.Allocator) !usize {
    const constants = try allocator.alloc(?Constant, function.value_count);
    defer allocator.free(constants);
    @memset(constants, null);

    var folded: usize = 0;
    for (function.instructions, 0..) |*instruction, instruction_index| {
        const result_id = instruction.result orelse continue;
        if (result_id >= constants.len) return error.InvalidIrValue;

        if (instruction.opcode == .constant) {
            switch (instruction.payload) {
                .number => |value| constants[result_id] = .{ .number = value },
                .boolean => |value| constants[result_id] = .{ .boolean = value },
                else => {},
            }
            continue;
        }

        if (instruction.operand_start > function.operands.len or
            instruction.operand_count > function.operands.len - instruction.operand_start)
            return error.InvalidIrOperandRange;

        var folded_constant: ?Constant = null;
        if (instruction.operand_count == 1) {
            const operand_id = function.operands[instruction.operand_start];
            const operand = constantFor(constants, operand_id);
            if (operand) |value| {
                switch (instruction.opcode) {
                    .negate => switch (value) {
                        .number => |number| folded_constant = .{ .number = -number },
                        else => {},
                    },
                    .logical_not => switch (value) {
                        .boolean => |boolean| folded_constant = .{ .boolean = !boolean },
                        else => {},
                    },
                    else => {},
                }
            }
        } else if (instruction.operand_count == 2) {
            const left_id = function.operands[instruction.operand_start];
            const right_id = function.operands[instruction.operand_start + 1];
            const left = constantFor(constants, left_id);
            const right = constantFor(constants, right_id);
            if (left != null and right != null) {
                switch (instruction.opcode) {
                    .add, .subtract, .multiply, .divide => {
                        if (left.? == .number and right.? == .number) {
                            if (numericBinary(instruction.opcode, left.?.number, right.?.number)) |value|
                                folded_constant = .{ .number = value };
                        }
                    },
                    .less, .less_equal, .greater, .greater_equal => {
                        if (left.? == .number and right.? == .number) {
                            const a = left.?.number;
                            const b = right.?.number;
                            const value = switch (instruction.opcode) {
                                .less => a < b,
                                .less_equal => a <= b,
                                .greater => a > b,
                                .greater_equal => a >= b,
                                else => unreachable,
                            };
                            folded_constant = .{ .boolean = value };
                        }
                    },
                    .equal, .not_equal => {
                        if (left.? == .number and right.? == .number) {
                            const equal = left.?.number == right.?.number;
                            folded_constant = .{ .boolean = if (instruction.opcode == .equal) equal else !equal };
                        } else if (left.? == .boolean and right.? == .boolean) {
                            const equal = left.?.boolean == right.?.boolean;
                            folded_constant = .{ .boolean = if (instruction.opcode == .equal) equal else !equal };
                        }
                    },
                    .logical_and, .logical_or => {
                        if (left.? == .boolean and right.? == .boolean) {
                            const value = if (instruction.opcode == .logical_and)
                                left.?.boolean and right.?.boolean
                            else
                                left.?.boolean or right.?.boolean;
                            folded_constant = .{ .boolean = value };
                        }
                    },
                    else => {},
                }
            }
        }

        if (folded_constant) |value| {
            instruction.opcode = .constant;
            instruction.operand_count = 0;
            switch (value) {
                .number => |number| {
                    instruction.result_type = .number;
                    instruction.payload = .{ .number = number };
                },
                .boolean => |boolean| {
                    instruction.result_type = .boolean;
                    instruction.payload = .{ .boolean = boolean };
                },
            }
            constants[result_id] = value;
            folded += 1;
        } else {
            _ = instruction_index;
        }
    }
    return folded;
}

test "folds arithmetic constants and preserves a verifiable IR function" {
    var builder = try ir.Builder.init(std.testing.allocator, 8, 8, 1);
    defer builder.deinit();
    _ = try builder.addBlock();
    const left = (try builder.emit(.constant, .number, &.{}, .{ .number = 4 }, .{ .start = 0, .end = 1 })).?;
    const right = (try builder.emit(.constant, .number, &.{}, .{ .number = 5 }, .{ .start = 4, .end = 5 })).?;
    const sum = (try builder.emit(.add, .number, &.{ left, right }, .none, .{ .start = 0, .end = 5 })).?;
    try builder.terminate(.{ .ret = sum });
    var function = try builder.finish(.{ .start = 0, .end = 2 }, .number);
    defer function.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(?ir.VerifyError, null), ir.verify(function));
    try std.testing.expectEqual(@as(usize, 1), try foldConstants(&function, std.testing.allocator));
    try std.testing.expectEqual(ir.Opcode.constant, function.instructions[2].opcode);
    try std.testing.expectEqual(@as(f64, 9), function.instructions[2].payload.number);
    try std.testing.expectEqual(@as(?ir.VerifyError, null), ir.verify(function));
}

test "does not fold division by zero" {
    var builder = try ir.Builder.init(std.testing.allocator, 8, 8, 1);
    defer builder.deinit();
    _ = try builder.addBlock();
    const left = (try builder.emit(.constant, .number, &.{}, .{ .number = 4 }, .{ .start = 0, .end = 1 })).?;
    const zero = (try builder.emit(.constant, .number, &.{}, .{ .number = 0 }, .{ .start = 4, .end = 5 })).?;
    const quotient = (try builder.emit(.divide, .number, &.{ left, zero }, .none, .{ .start = 0, .end = 5 })).?;
    try builder.terminate(.{ .ret = quotient });
    var function = try builder.finish(.{ .start = 0, .end = 2 }, .number);
    defer function.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 0), try foldConstants(&function, std.testing.allocator));
    try std.testing.expectEqual(ir.Opcode.divide, function.instructions[2].opcode);
    try std.testing.expectEqual(@as(?ir.VerifyError, null), ir.verify(function));
}

test "folds boolean comparisons and logical operations" {
    var builder = try ir.Builder.init(std.testing.allocator, 8, 8, 1);
    defer builder.deinit();
    _ = try builder.addBlock();
    const left = (try builder.emit(.constant, .number, &.{}, .{ .number = 2 }, .{ .start = 0, .end = 1 })).?;
    const right = (try builder.emit(.constant, .number, &.{}, .{ .number = 7 }, .{ .start = 4, .end = 5 })).?;
    const comparison = (try builder.emit(.less, .boolean, &.{ left, right }, .none, .{ .start = 0, .end = 5 })).?;
    const truth = (try builder.emit(.constant, .boolean, &.{}, .{ .boolean = true }, .{ .start = 8, .end = 12 })).?;
    const combined = (try builder.emit(.logical_and, .boolean, &.{ comparison, truth }, .none, .{ .start = 0, .end = 12 })).?;
    try builder.terminate(.{ .ret = combined });
    var function = try builder.finish(.{ .start = 0, .end = 2 }, .boolean);
    defer function.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 2), try foldConstants(&function, std.testing.allocator));
    try std.testing.expectEqual(ir.Opcode.constant, function.instructions[2].opcode);
    try std.testing.expectEqual(ir.Opcode.constant, function.instructions[4].opcode);
    try std.testing.expect(function.instructions[4].payload.boolean);
    try std.testing.expectEqual(@as(?ir.VerifyError, null), ir.verify(function));
}
