const std = @import("std");
const ir = @import("ir.zig");

fn localSlot(payload: ir.Payload) ?u32 {
    return switch (payload) {
        .local => |slot| slot,
        else => null,
    };
}

fn maxLocalSlot(function: ir.Function) usize {
    var count: usize = 0;
    for (function.instructions) |instruction| {
        if (instruction.opcode != .parameter and instruction.opcode != .local_load and instruction.opcode != .local_store) continue;
        if (localSlot(instruction.payload)) |slot| count = @max(count, @as(usize, slot) + 1);
    }
    return count;
}

fn parameterCount(function: ir.Function) usize {
    var count: usize = 0;
    for (function.instructions) |instruction| {
        if (instruction.opcode == .parameter) count += 1;
    }
    return count;
}

fn linearReturn(function: ir.Function) bool {
    if (function.blocks.len == 0) return false;
    for (function.blocks, 0..) |block, index| {
        if (index + 1 == function.blocks.len) {
            return std.meta.activeTag(block.terminator) == .ret;
        }
        switch (block.terminator) {
            .branch => |target| if (target != index + 1) return false,
            else => return false,
        }
    }
    return false;
}

fn inlineable(function: ir.Function, argument_count: usize, result_type: ir.Type) bool {
    if (!linearReturn(function)) return false;
    if (parameterCount(function) != argument_count or function.return_type != result_type) return false;
    switch (function.blocks[function.blocks.len - 1].terminator) {
        .ret => |value| {
            if ((result_type == .void) != (value == null)) return false;
        },
        else => return false,
    }
    if (function.instructions.len == 0 or function.instructions.len > 16) return false;
    for (function.instructions) |instruction| {
        switch (instruction.opcode) {
            .parameter, .constant, .local_load, .local_store,
            .negate, .logical_not, .add, .subtract, .multiply, .divide,
            .less, .less_equal, .greater, .greater_equal, .equal,
            .not_equal, .logical_and, .logical_or, .discard => {},
            // First version deliberately excludes nested calls, Phi nodes,
            // and all control-flow-dependent instructions.
            else => return false,
        }
    }
    return true;
}

fn mapped(values: []const ?ir.ValueId, old: ir.ValueId) !ir.ValueId {
    if (@as(usize, old) >= values.len) return error.InvalidValueMapping;
    return values[old] orelse error.InvalidValueMapping;
}

fn remapPayload(payload: ir.Payload, local_base: usize) !ir.Payload {
    return switch (payload) {
        .local => |slot| blk: {
            const mapped_slot = local_base + @as(usize, slot);
            if (mapped_slot > std.math.maxInt(u32)) return error.LocalIndexOverflow;
            break :blk .{ .local = @intCast(mapped_slot) };
        },
        else => payload,
    };
}

fn appendInline(
    builder: *ir.Builder,
    caller_map: []?ir.ValueId,
    caller: ir.Function,
    call_instruction: ir.Instruction,
    callee: ir.Function,
    allocator: std.mem.Allocator,
    next_local: *usize,
) !void {
    const callee_map = try allocator.alloc(?ir.ValueId, callee.value_count);
    defer allocator.free(callee_map);
    @memset(callee_map, null);

    const local_base = next_local.*;
    next_local.* += maxLocalSlot(callee);
    if (next_local.* > std.math.maxInt(u32)) return error.LocalIndexOverflow;

    var parameter_index: usize = 0;
    for (callee.instructions) |instruction| {
        if (instruction.opcode == .parameter) {
            if (parameter_index >= call_instruction.operand_count or instruction.result == null)
                return error.InvalidInlineParameter;
            const old_argument = caller.operands[call_instruction.operand_start + parameter_index];
            const new_argument = try mapped(caller_map, old_argument);
            if (instruction.result_type != (try valueType(caller, old_argument))) return error.InlineTypeMismatch;
            callee_map[instruction.result.?] = new_argument;
            parameter_index += 1;
            continue;
        }

        const operands = try allocator.alloc(ir.ValueId, instruction.operand_count);
        defer allocator.free(operands);
        for (0..instruction.operand_count) |index| {
            const old_operand = callee.operands[instruction.operand_start + index];
            operands[index] = try mapped(callee_map, old_operand);
        }
        const payload = try remapPayload(instruction.payload, local_base);
        const new_result = try builder.emit(
            instruction.opcode,
            instruction.result_type,
            operands,
            payload,
            instruction.source,
        );
        if (instruction.result) |old_result| {
            callee_map[old_result] = new_result orelse return error.InvalidInlineResult;
        } else if (new_result != null) {
            return error.InvalidInlineResult;
        }
    }
    if (parameter_index != call_instruction.operand_count) return error.InvalidInlineParameter;

    const return_value = switch (callee.blocks[callee.blocks.len - 1].terminator) {
        .ret => |value| value,
        else => return error.InvalidInlineTerminator,
    };
    if (call_instruction.result) |old_call_result| {
        const old_return = return_value orelse return error.InvalidInlineReturn;
        caller_map[old_call_result] = try mapped(callee_map, old_return);
    } else if (return_value != null) {
        return error.InvalidInlineReturn;
    }
}

fn valueType(function: ir.Function, value: ir.ValueId) !ir.Type {
    for (function.instructions) |instruction| {
        if (instruction.result) |result| {
            if (result == value) return instruction.result_type;
        }
    }
    return error.InvalidValueMapping;
}

/// Inlines small, pure callees with a linear CFG into single-block callers.
/// Unconditional block-to-next-block chains are flattened; conditional control
/// flow, effects, recursion, Phi nodes, and nested calls remain intact. Each
/// instance receives disjoint local slots. Callees are capped at 16 instructions;
/// caller growth is capped at max(8, twice its original instruction count).
pub fn inlineSmallFunctions(
    functions: []ir.Function,
    removable_functions: []const bool,
    allocator: std.mem.Allocator,
) !usize {
    var total_inlined: usize = 0;
    for (functions, 0..) |*caller_ptr, caller_index| {
        const caller = caller_ptr.*;
        if (caller.blocks.len != 1 or caller.blocks[0].first_instruction != 0 or
            caller.blocks[0].instruction_count != caller.instructions.len) continue;
        if (std.meta.activeTag(caller.blocks[0].terminator) != .ret) continue;

        var instruction_capacity = caller.instructions.len;
        var operand_capacity = caller.operands.len;
        const growth_budget = @max(@as(usize, 8), caller.instructions.len * 2);
        var planned_growth: usize = 0;
        var has_candidate = false;
        for (caller.instructions) |instruction| {
            if (instruction.opcode != .call) continue;
            const target = switch (instruction.payload) { .function => |id| id, else => continue };
            if (@as(usize, target) >= functions.len or @as(usize, target) >= removable_functions.len or
                @as(usize, target) == caller_index or !removable_functions[target]) continue;
            const callee = functions[target];
            if (!inlineable(callee, instruction.operand_count, instruction.result_type)) continue;
            const added = callee.instructions.len - parameterCount(callee);
            if (planned_growth + added > growth_budget) continue;
            planned_growth += added;
            instruction_capacity += added;
            operand_capacity += callee.operands.len;
            has_candidate = true;
        }
        if (!has_candidate) continue;

        var builder = try ir.Builder.init(
            allocator,
            @max(instruction_capacity, 1),
            @max(operand_capacity, 1),
            1,
        );
        defer builder.deinit();
        _ = try builder.addBlock();
        const caller_map = try allocator.alloc(?ir.ValueId, caller.value_count);
        defer allocator.free(caller_map);
        @memset(caller_map, null);
        var next_local = maxLocalSlot(caller);

        var actual_growth: usize = 0;
        for (caller.instructions) |instruction| {
            if (instruction.opcode == .call) {
                const target = switch (instruction.payload) { .function => |id| id, else => std.math.maxInt(u32) };
                if (@as(usize, target) < functions.len and @as(usize, target) < removable_functions.len and
                    @as(usize, target) != caller_index and removable_functions[target] and
                    inlineable(functions[target], instruction.operand_count, instruction.result_type))
                {
                    const added = functions[target].instructions.len - parameterCount(functions[target]);
                    if (actual_growth + added <= growth_budget) {
                        try appendInline(&builder, caller_map, caller, instruction, functions[target], allocator, &next_local);
                        actual_growth += added;
                        total_inlined += 1;
                        continue;
                    }
                }
            }

            const operands = try allocator.alloc(ir.ValueId, instruction.operand_count);
            defer allocator.free(operands);
            for (0..instruction.operand_count) |index| {
                operands[index] = try mapped(caller_map, caller.operands[instruction.operand_start + index]);
            }
            const result = try builder.emit(instruction.opcode, instruction.result_type, operands, instruction.payload, instruction.source);
            if (instruction.result) |old_result| {
                caller_map[old_result] = result orelse return error.InvalidValueMapping;
            } else if (result != null) {
                return error.InvalidValueMapping;
            }
        }

        const mapped_return = switch (caller.blocks[0].terminator) {
            .ret => |value| if (value) |id| try mapped(caller_map, id) else null,
            else => unreachable,
        };
        try builder.terminate(.{ .ret = mapped_return });
        var replacement = try builder.finish(caller.name, caller.return_type);
        if (ir.verify(replacement) != null) {
            replacement.deinit(allocator);
            return error.InvalidInlinedIr;
        }
        caller_ptr.deinit(allocator);
        caller_ptr.* = replacement;
    }
    return total_inlined;
}

test "inlines a pure function with a runtime argument and remaps locals" {
    var callee_builder = try ir.Builder.init(std.testing.allocator, 8, 8, 1);
    defer callee_builder.deinit();
    _ = try callee_builder.addBlock();
    const parameter = (try callee_builder.emit(.parameter, .number, &.{}, .{ .local = 0 }, .{ .start = 0, .end = 1 })).?;
    _ = try callee_builder.emit(.local_store, .number, &.{parameter}, .{ .local = 0 }, .{ .start = 0, .end = 1 });
    const loaded = (try callee_builder.emit(.local_load, .number, &.{}, .{ .local = 0 }, .{ .start = 0, .end = 1 })).?;
    const two = (try callee_builder.emit(.constant, .number, &.{}, .{ .number = 2 }, .{ .start = 2, .end = 3 })).?;
    const doubled = (try callee_builder.emit(.multiply, .number, &.{ loaded, two }, .none, .{ .start = 0, .end = 3 })).?;
    try callee_builder.terminate(.{ .ret = doubled });
    var callee = try callee_builder.finish(.{ .start = 0, .end = 4 }, .number);
    defer callee.deinit(std.testing.allocator);

    var caller_builder = try ir.Builder.init(std.testing.allocator, 8, 8, 1);
    defer caller_builder.deinit();
    _ = try caller_builder.addBlock();
    const input = (try caller_builder.emit(.parameter, .number, &.{}, .{ .local = 0 }, .{ .start = 0, .end = 1 })).?;
    const call = (try caller_builder.emit(.call, .number, &.{input}, .{ .function = 0 }, .{ .start = 0, .end = 4 })).?;
    try caller_builder.terminate(.{ .ret = call });
    const caller = try caller_builder.finish(.{ .start = 0, .end = 4 }, .number);
    var module = [_]ir.Function{callee, caller};
    const removable = [_]bool{ true, false };
    try std.testing.expectEqual(@as(usize, 1), try inlineSmallFunctions(&module, &removable, std.testing.allocator));
    try std.testing.expectEqual(@as(?ir.VerifyError, null), ir.verify(module[1]));
    for (module[1].instructions) |instruction| try std.testing.expect(instruction.opcode != .call);
    try std.testing.expectEqual(@as(usize, 1), maxLocalSlot(module[1]) - 1);
    module[1].deinit(std.testing.allocator);
}

test "keeps effectful and control-flow callees intact" {
    var effect_builder = try ir.Builder.init(std.testing.allocator, 2, 1, 1);
    defer effect_builder.deinit();
    _ = try effect_builder.addBlock();
    _ = try effect_builder.emit(.call, .void, &.{}, .{ .function = std.math.maxInt(u32) }, .{ .start = 0, .end = 1 });
    try effect_builder.terminate(.{ .ret = null });
    var effectful = try effect_builder.finish(.{ .start = 0, .end = 1 }, .void);
    defer effectful.deinit(std.testing.allocator);

    var cfg_builder = try ir.Builder.init(std.testing.allocator, 2, 1, 3);
    defer cfg_builder.deinit();
    const entry = try cfg_builder.addBlock();
    const condition = (try cfg_builder.emit(.constant, .boolean, &.{}, .{ .boolean = true }, .{ .start = 0, .end = 1 })).?;
    const yes = try cfg_builder.addBlock();
    try cfg_builder.terminate(.{ .ret = null });
    const no = try cfg_builder.addBlock();
    try cfg_builder.terminate(.{ .ret = null });
    cfg_builder.blocks[entry].terminator = .{ .conditional = .{ .condition = condition, .then_block = yes, .else_block = no } };
    var control_flow = try cfg_builder.finish(.{ .start = 0, .end = 1 }, .void);
    defer control_flow.deinit(std.testing.allocator);

    var caller_builder = try ir.Builder.init(std.testing.allocator, 4, 0, 1);
    defer caller_builder.deinit();
    _ = try caller_builder.addBlock();
    _ = try caller_builder.emit(.call, .void, &.{}, .{ .function = 0 }, .{ .start = 0, .end = 1 });
    _ = try caller_builder.emit(.call, .void, &.{}, .{ .function = 1 }, .{ .start = 0, .end = 1 });
    try caller_builder.terminate(.{ .ret = null });
    var caller = try caller_builder.finish(.{ .start = 0, .end = 1 }, .void);
    defer caller.deinit(std.testing.allocator);

    var module = [_]ir.Function{ effectful, control_flow, caller };
    const removable = [_]bool{ false, true, false };
    try std.testing.expectEqual(@as(usize, 0), try inlineSmallFunctions(&module, &removable, std.testing.allocator));
    try std.testing.expectEqual(ir.Opcode.call, module[2].instructions[0].opcode);
    try std.testing.expectEqual(ir.Opcode.call, module[2].instructions[1].opcode);
}


test "inlines a pure callee split across a linear two-block CFG" {
    var callee_builder = try ir.Builder.init(std.testing.allocator, 4, 4, 2);
    defer callee_builder.deinit();
    const entry = try callee_builder.addBlock();
    const parameter = (try callee_builder.emit(.parameter, .number, &.{}, .{ .local = 0 }, .{ .start = 0, .end = 1 })).?;
    const two = (try callee_builder.emit(.constant, .number, &.{}, .{ .number = 2 }, .{ .start = 2, .end = 3 })).?;
    const doubled = (try callee_builder.emit(.multiply, .number, &.{ parameter, two }, .none, .{ .start = 0, .end = 3 })).?;
    const exit = try callee_builder.addBlock();
    try callee_builder.terminate(.{ .ret = doubled });
    callee_builder.blocks[entry].terminator = .{ .branch = exit };
    var callee = try callee_builder.finish(.{ .start = 0, .end = 4 }, .number);
    defer callee.deinit(std.testing.allocator);

    var caller_builder = try ir.Builder.init(std.testing.allocator, 4, 2, 1);
    defer caller_builder.deinit();
    _ = try caller_builder.addBlock();
    const input = (try caller_builder.emit(.parameter, .number, &.{}, .{ .local = 0 }, .{ .start = 0, .end = 1 })).?;
    const call = (try caller_builder.emit(.call, .number, &.{input}, .{ .function = 0 }, .{ .start = 0, .end = 4 })).?;
    try caller_builder.terminate(.{ .ret = call });
    var caller = try caller_builder.finish(.{ .start = 0, .end = 4 }, .number);
    defer caller.deinit(std.testing.allocator);

    var module = [_]ir.Function{ callee, caller };
    const removable = [_]bool{ true, false };
    try std.testing.expectEqual(@as(usize, 1), try inlineSmallFunctions(&module, &removable, std.testing.allocator));
    try std.testing.expectEqual(@as(?ir.VerifyError, null), ir.verify(module[1]));
    for (module[1].instructions) |instruction| try std.testing.expect(instruction.opcode != .call);
}
