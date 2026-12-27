const std = @import("std");
const ir = @import("ir.zig");

pub const ControlFlowError = enum {
    unreachable_block,
    non_dominating_value,
};

const Definition = struct { block: usize, instruction: usize };

fn definitionOf(function: ir.Function, value: ir.ValueId) ?Definition {
    for (function.blocks, 0..) |block, block_id| {
        var index = block.first_instruction;
        const end = index + block.instruction_count;
        while (index < end) : (index += 1) {
            if (function.instructions[index].result) |result| {
                if (result == value) return .{ .block = block_id, .instruction = index };
            }
        }
    }
    return null;
}

fn hasEdge(terminator: ir.Terminator, target: usize) bool {
    return switch (terminator) {
        .branch => |next| next == target,
        .conditional => |branch| branch.then_block == target or branch.else_block == target,
        else => false,
    };
}

fn visitSuccessors(function: ir.Function, from: usize, visited: []bool, stack: []usize, stack_len: *usize) void {
    const terminator = function.blocks[from].terminator;
    switch (terminator) {
        .branch => |target| push(target, visited, stack, stack_len),
        .conditional => |branch| {
            push(branch.then_block, visited, stack, stack_len);
            push(branch.else_block, visited, stack, stack_len);
        },
        else => {},
    }
}

fn push(target: usize, visited: []bool, stack: []usize, stack_len: *usize) void {
    if (target >= visited.len or visited[target]) return;
    visited[target] = true;
    stack[stack_len.*] = target;
    stack_len.* += 1;
}

/// Performs reachability and classical iterative dominator analysis. The
/// entry block is block zero. All blocks must be reachable; values used in a
/// block must be defined in that block earlier or in a dominating block.
pub fn verifyControlFlow(function: ir.Function, allocator: std.mem.Allocator) !?ControlFlowError {
    const count = function.blocks.len;
    if (count == 0) return .unreachable_block;

    const reachable = try allocator.alloc(bool, count);
    defer allocator.free(reachable);
    @memset(reachable, false);
    const stack = try allocator.alloc(usize, count);
    defer allocator.free(stack);
    var stack_len: usize = 0;
    push(0, reachable, stack, &stack_len);
    while (stack_len > 0) {
        stack_len -= 1;
        const current = stack[stack_len];
        visitSuccessors(function, current, reachable, stack, &stack_len);
    }
    for (reachable) |seen| {
        if (!seen) return .unreachable_block;
    }

    const matrix_len = std.math.mul(usize, count, count) catch return error.IrTooLarge;
    const dominators = try allocator.alloc(bool, matrix_len);
    defer allocator.free(dominators);
    @memset(dominators, true);

    // The entry block is dominated only by itself.
    for (0..count) |candidate| dominators[candidate] = candidate == 0;

    var changed = true;
    while (changed) {
        changed = false;
        for (1..count) |block_id| {
            for (0..count) |candidate| {
                var dominated_by_all_predecessors = true;
                var has_predecessor = false;
                for (function.blocks, 0..) |predecessor, predecessor_id| {
                    if (!hasEdge(predecessor.terminator, block_id)) continue;
                    has_predecessor = true;
                    if (!dominators[predecessor_id * count + candidate]) {
                        dominated_by_all_predecessors = false;
                        break;
                    }
                }
                const next = candidate == block_id or (has_predecessor and dominated_by_all_predecessors);
                const offset = block_id * count + candidate;
                if (dominators[offset] != next) {
                    dominators[offset] = next;
                    changed = true;
                }
            }
        }
    }

    for (function.blocks, 0..) |block, block_id| {
        const end = block.first_instruction + block.instruction_count;
        var instruction_index = block.first_instruction;
        while (instruction_index < end) : (instruction_index += 1) {
            const instruction = function.instructions[instruction_index];
            for (0..instruction.operand_count) |operand_index| {
                const value = function.operands[instruction.operand_start + operand_index];
                const definition = definitionOf(function, value) orelse return .non_dominating_value;
                if (definition.block == block_id) {
                    if (definition.instruction >= instruction_index) return .non_dominating_value;
                } else if (!dominators[block_id * count + definition.block]) {
                    return .non_dominating_value;
                }
            }
        }

        const terminator_value: ?ir.ValueId = switch (block.terminator) {
            .conditional => |branch| branch.condition,
            .ret => |value| value,
            else => null,
        };
        if (terminator_value) |value| {
            const definition = definitionOf(function, value) orelse return .non_dominating_value;
            if (definition.block != block_id and !dominators[block_id * count + definition.block])
                return .non_dominating_value;
        }
    }
    return null;
}

test "accepts values defined in the entry block and used in dominated blocks" {
    var builder = try ir.Builder.init(std.testing.allocator, 4, 1, 3);
    defer builder.deinit();
    const entry = try builder.addBlock();
    const condition = (try builder.emit(.constant, .boolean, &.{}, .{ .boolean = true }, .{ .start = 0, .end = 4 })).?;
    const yes = try builder.addBlock();
    _ = try builder.emit(.discard, .void, &.{condition}, .none, .{ .start = 0, .end = 4 });
    try builder.terminate(.{ .ret = null });
    const no = try builder.addBlock();
    try builder.terminate(.{ .ret = null });
    builder.blocks[entry].terminator = .{ .conditional = .{ .condition = condition, .then_block = yes, .else_block = no } };
    var function = try builder.finish(.{ .start = 0, .end = 2 }, .void);
    defer function.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(?ControlFlowError, null), try verifyControlFlow(function, std.testing.allocator));
}

test "rejects a value from one branch used after a merge" {
    var builder = try ir.Builder.init(std.testing.allocator, 4, 2, 4);
    defer builder.deinit();
    const entry = try builder.addBlock();
    const condition = (try builder.emit(.constant, .boolean, &.{}, .{ .boolean = true }, .{ .start = 0, .end = 4 })).?;
    const then_block = try builder.addBlock();
    const branch_value = (try builder.emit(.constant, .number, &.{}, .{ .number = 9 }, .{ .start = 5, .end = 6 })).?;
    const else_block = try builder.addBlock();
    const merge = try builder.addBlock();
    _ = try builder.emit(.discard, .void, &.{branch_value}, .none, .{ .start = 8, .end = 13 });
    builder.blocks[entry].terminator = .{ .conditional = .{ .condition = condition, .then_block = then_block, .else_block = else_block } };
    builder.blocks[then_block].terminator = .{ .branch = merge };
    builder.blocks[else_block].terminator = .{ .branch = merge };
    builder.blocks[merge].terminator = .{ .ret = null };
    var function = try builder.finish(.{ .start = 0, .end = 2 }, .void);
    defer function.deinit(std.testing.allocator);
    try std.testing.expectEqual(ControlFlowError.non_dominating_value, (try verifyControlFlow(function, std.testing.allocator)).?);
}

test "rejects unreachable blocks" {
    var builder = try ir.Builder.init(std.testing.allocator, 0, 0, 2);
    defer builder.deinit();
    _ = try builder.addBlock();
    _ = try builder.addBlock();
    try builder.terminate(.{ .ret = null });
    builder.blocks[1].terminator = .{ .ret = null };
    var function = try builder.finish(.{ .start = 0, .end = 0 }, .void);
    defer function.deinit(std.testing.allocator);
    try std.testing.expectEqual(ControlFlowError.unreachable_block, (try verifyControlFlow(function, std.testing.allocator)).?);
}
