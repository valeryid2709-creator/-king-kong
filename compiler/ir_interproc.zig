const std = @import("std");
const ir = @import("ir.zig");

const Constant = union(enum) {
    number: f64,
    boolean: bool,
};

fn constantAt(values: []const ?Constant, id: ir.ValueId) ?Constant {
    if (@as(usize, id) >= values.len) return null;
    return values[id];
}

fn numberBinary(op: ir.Opcode, a: f64, b: f64) ?f64 {
    return switch (op) {
        .add => a + b,
        .subtract => a - b,
        .multiply => a * b,
        .divide => if (b == 0) null else a / b,
        else => null,
    };
}

fn evaluate(
    function: ir.Function,
    arguments: []const Constant,
    allocator: std.mem.Allocator,
) !?Constant {
    if (function.blocks.len != 1) return null;
    if (function.blocks[0].first_instruction != 0 or
        function.blocks[0].instruction_count != function.instructions.len) return null;

    var local_count: usize = 0;
    for (function.instructions) |instruction| {
        if (instruction.opcode == .local_load or instruction.opcode == .local_store or instruction.opcode == .parameter) {
            const local = switch (instruction.payload) {
                .local => |id| id,
                else => return null,
            };
            local_count = @max(local_count, @as(usize, local) + 1);
        }
    }
    const locals = try allocator.alloc(?Constant, local_count);
    defer allocator.free(locals);
    @memset(locals, null);
    const values = try allocator.alloc(?Constant, function.value_count);
    defer allocator.free(values);
    @memset(values, null);

    var parameter_index: usize = 0;
    for (function.instructions) |instruction| {
        const result_id = instruction.result;
        switch (instruction.opcode) {
            .constant => {
                if (result_id == null) return null;
                switch (instruction.payload) {
                    .number => |v| values[result_id.?] = .{ .number = v },
                    .boolean => |v| values[result_id.?] = .{ .boolean = v },
                    else => return null,
                }
            },
            .parameter => {
                if (result_id == null or parameter_index >= arguments.len) return null;
                const local = switch (instruction.payload) { .local => |id| id, else => return null };
                if (@as(usize, local) >= locals.len) return null;
                const arg = arguments[parameter_index];
                if ((instruction.result_type == .number and arg != .number) or
                    (instruction.result_type == .boolean and arg != .boolean)) return null;
                locals[local] = arg;
                values[result_id.?] = arg;
                parameter_index += 1;
            },
            .local_store => {
                const local = switch (instruction.payload) { .local => |id| id, else => return null };
                if (@as(usize, local) >= locals.len or instruction.operand_count != 1) return null;
                locals[local] = constantAt(values, function.operands[instruction.operand_start]) orelse return null;
            },
            .local_load => {
                if (result_id == null) return null;
                const local = switch (instruction.payload) { .local => |id| id, else => return null };
                if (local >= locals.len) return null;
                values[result_id.?] = locals[local] orelse return null;
            },
            .negate, .logical_not => {
                if (result_id == null or instruction.operand_count != 1) return null;
                const operand = constantAt(values, function.operands[instruction.operand_start]) orelse return null;
                values[result_id.?] = switch (instruction.opcode) {
                    .negate => switch (operand) {
                        .number => |v| .{ .number = -v },
                        else => return null,
                    },
                    .logical_not => switch (operand) {
                        .boolean => |v| .{ .boolean = !v },
                        else => return null,
                    },
                    else => unreachable,
                };
            },
            .add, .subtract, .multiply, .divide,
            .less, .less_equal, .greater, .greater_equal,
            .equal, .not_equal, .logical_and, .logical_or => {
                if (result_id == null or instruction.operand_count != 2) return null;
                const a = constantAt(values, function.operands[instruction.operand_start]) orelse return null;
                const b = constantAt(values, function.operands[instruction.operand_start + 1]) orelse return null;
                const result: Constant = switch (instruction.opcode) {
                    .add, .subtract, .multiply, .divide => blk: {
                        if (a != .number or b != .number) return null;
                        break :blk .{ .number = numberBinary(instruction.opcode, a.number, b.number) orelse return null };
                    },
                    .less, .less_equal, .greater, .greater_equal => blk: {
                        if (a != .number or b != .number) return null;
                        break :blk .{ .boolean = switch (instruction.opcode) {
                            .less => a.number < b.number,
                            .less_equal => a.number <= b.number,
                            .greater => a.number > b.number,
                            .greater_equal => a.number >= b.number,
                            else => unreachable,
                        } };
                    },
                    .equal, .not_equal => blk: {
                        const equal = if (a == .number and b == .number)
                            a.number == b.number
                        else if (a == .boolean and b == .boolean)
                            a.boolean == b.boolean
                        else
                            return null;
                        break :blk .{ .boolean = if (instruction.opcode == .equal) equal else !equal };
                    },
                    .logical_and, .logical_or => blk: {
                        if (a != .boolean or b != .boolean) return null;
                        break :blk .{ .boolean = if (instruction.opcode == .logical_and) a.boolean and b.boolean else a.boolean or b.boolean };
                    },
                    else => unreachable,
                };
                values[result_id.?] = result;
            },
            .discard => {},
            // Calls, phi nodes, and unknown instructions are outside this first
            // deliberately narrow evaluator. Never speculate across effects/CFG.
            else => return null,
        }
    }
    if (parameter_index != arguments.len) return null;
    return switch (function.blocks[0].terminator) {
        .ret => |value| if (value) |id| constantAt(values, id) else null,
        else => null,
    };
}

/// Replaces direct calls with constants when every argument is known and the
/// target is proven pure, non-diverging, and reducible to a straight-line
/// primitive expression. The callee is never mutated; specialization is local
/// to the call site, so multiple callers remain independent.
pub fn propagateConstants(
    functions: []ir.Function,
    removable_functions: []const bool,
    allocator: std.mem.Allocator,
) !usize {
    var replacements: usize = 0;
    for (functions) |*caller| {
        const known = try allocator.alloc(?Constant, caller.value_count);
        defer allocator.free(known);
        @memset(known, null);

        for (caller.instructions) |*instruction| {
            const result = instruction.result;
            if (instruction.opcode == .constant) {
                if (result) |id| {
                    switch (instruction.payload) {
                        .number => |v| known[id] = .{ .number = v },
                        .boolean => |v| known[id] = .{ .boolean = v },
                        else => {},
                    }
                }
                continue;
            }
            if (instruction.opcode != .call or result == null) continue;
            const target = switch (instruction.payload) {
                .function => |id| id,
                else => continue,
            };
            if (@as(usize, target) >= functions.len or @as(usize, target) >= removable_functions.len or !removable_functions[target]) continue;
            const args = try allocator.alloc(Constant, instruction.operand_count);
            defer allocator.free(args);
            var all_known = true;
            for (0..instruction.operand_count) |index| {
                const value_id = caller.operands[instruction.operand_start + index];
                if (constantAt(known, value_id)) |value| {
                    args[index] = value;
                } else {
                    all_known = false;
                    break;
                }
            }
            if (!all_known) continue;
            const value = (try evaluate(functions[target], args, allocator)) orelse continue;
            instruction.opcode = .constant;
            instruction.operand_count = 0;
            switch (value) {
                .number => |v| {
                    instruction.result_type = .number;
                    instruction.payload = .{ .number = v };
                },
                .boolean => |v| {
                    instruction.result_type = .boolean;
                    instruction.payload = .{ .boolean = v };
                },
            }
            known[result.?] = value;
            replacements += 1;
        }
    }
    return replacements;
}

test "evaluates a pure parameterized function at a constant call site" {
    var callee_builder = try ir.Builder.init(std.testing.allocator, 8, 8, 1);
    defer callee_builder.deinit();
    _ = try callee_builder.addBlock();
    const parameter = (try callee_builder.emit(.parameter, .number, &.{}, .{ .local = 0 }, .{ .start = 0, .end = 1 })).?;
    _ = try callee_builder.emit(.local_store, .number, &.{parameter}, .{ .local = 0 }, .{ .start = 0, .end = 1 });
    const loaded = (try callee_builder.emit(.local_load, .number, &.{}, .{ .local = 0 }, .{ .start = 0, .end = 1 })).?;
    const two = (try callee_builder.emit(.constant, .number, &.{}, .{ .number = 2 }, .{ .start = 4, .end = 5 })).?;
    const doubled = (try callee_builder.emit(.multiply, .number, &.{ loaded, two }, .none, .{ .start = 0, .end = 5 })).?;
    try callee_builder.terminate(.{ .ret = doubled });
    var callee = try callee_builder.finish(.{ .start = 0, .end = 4 }, .number);
    defer callee.deinit(std.testing.allocator);

    var caller_builder = try ir.Builder.init(std.testing.allocator, 4, 4, 1);
    defer caller_builder.deinit();
    _ = try caller_builder.addBlock();
    const input = (try caller_builder.emit(.constant, .number, &.{}, .{ .number = 21 }, .{ .start = 0, .end = 2 })).?;
    const call = (try caller_builder.emit(.call, .number, &.{input}, .{ .function = 0 }, .{ .start = 0, .end = 8 })).?;
    try caller_builder.terminate(.{ .ret = call });
    var caller = try caller_builder.finish(.{ .start = 0, .end = 4 }, .number);
    defer caller.deinit(std.testing.allocator);

    var module = [_]ir.Function{callee, caller};
    const removable = [_]bool{ true, false };
    try std.testing.expectEqual(@as(usize, 1), try propagateConstants(&module, &removable, std.testing.allocator));
    try std.testing.expectEqual(ir.Opcode.constant, module[1].instructions[1].opcode);
    try std.testing.expectEqual(@as(f64, 42), module[1].instructions[1].payload.number);
    try std.testing.expectEqual(@as(?ir.VerifyError, null), ir.verify(module[1]));
}

test "does not evaluate a function with control flow" {
    var builder = try ir.Builder.init(std.testing.allocator, 4, 2, 3);
    defer builder.deinit();
    const entry = try builder.addBlock();
    const condition = (try builder.emit(.constant, .boolean, &.{}, .{ .boolean = true }, .{ .start = 0, .end = 4 })).?;
    const yes = try builder.addBlock();
    try builder.terminate(.{ .ret = null });
    const no = try builder.addBlock();
    try builder.terminate(.{ .ret = null });
    builder.blocks[entry].terminator = .{ .conditional = .{ .condition = condition, .then_block = yes, .else_block = no } };
    var function = try builder.finish(.{ .start = 0, .end = 2 }, .void);
    defer function.deinit(std.testing.allocator);
    const args = [_]Constant{};
    try std.testing.expectEqual(@as(?Constant, null), try evaluate(function, &args, std.testing.allocator));
}
