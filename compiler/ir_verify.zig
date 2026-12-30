const std = @import("std");
const ir = @import("ir.zig");

pub const ControlFlowError = enum {
    unreachable_block,
    non_dominating_value,
    invalid_phi,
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

    // Packed dominator sets reduce storage from count*count bytes to
    // count*ceil(count/64) words for large generated control-flow graphs.
    const words = (count + 63) / 64;
    const matrix_len = std.math.mul(usize, count, words) catch return error.IrTooLarge;
    const dominators = try allocator.alloc(u64, matrix_len);
    defer allocator.free(dominators);
    const next_dominators = try allocator.alloc(u64, matrix_len);
    defer allocator.free(next_dominators);
    @memset(dominators, std.math.maxInt(u64));
    @memset(dominators[0..words], 0);
    dominators[0] = 1;

    var changed = true;
    while (changed) {
        @memcpy(next_dominators, dominators);
        for (1..count) |block_id| {
            const row = next_dominators[block_id * words ..][0..words];
            @memset(row, std.math.maxInt(u64));
            var has_predecessor = false;
            for (function.blocks, 0..) |predecessor, predecessor_id| {
                if (!hasEdge(predecessor.terminator, block_id)) continue;
                has_predecessor = true;
                const predecessor_row = dominators[predecessor_id * words ..][0..words];
                for (row, predecessor_row) |*current, incoming| current.* &= incoming;
            }
            if (!has_predecessor) @memset(row, 0);
            row[block_id / 64] |= @as(u64, 1) << @intCast(block_id % 64);
            const remainder = count % 64;
            if (remainder != 0) row[words - 1] &= (@as(u64, 1) << @intCast(remainder)) - 1;
        }
        changed = !std.mem.eql(u64, dominators, next_dominators);
        @memcpy(dominators, next_dominators);
    }

    for (function.blocks, 0..) |block, block_id| {
        const end = block.first_instruction + block.instruction_count;
        var instruction_index = block.first_instruction;
        while (instruction_index < end) : (instruction_index += 1) {
            const instruction = function.instructions[instruction_index];
            if (instruction.opcode == .phi) {
                if (std.meta.activeTag(instruction.payload) != .phi or instruction.operand_count != 2)
                    return .invalid_phi;
                const incoming = instruction.payload.phi;
                if (incoming.first_block >= count or incoming.second_block >= count or
                    incoming.first_block == incoming.second_block or
                    !hasEdge(function.blocks[incoming.first_block].terminator, block_id) or
                    !hasEdge(function.blocks[incoming.second_block].terminator, block_id))
                    return .invalid_phi;
                var predecessor_count: usize = 0;
                for (function.blocks) |predecessor| {
                    if (hasEdge(predecessor.terminator, block_id)) predecessor_count += 1;
                }
                if (predecessor_count != 2) return .invalid_phi;
                const incoming_blocks = [_]usize{ incoming.first_block, incoming.second_block };
                for (0..2) |operand_index| {
                    const value = function.operands[instruction.operand_start + operand_index];
                    const definition = definitionOf(function, value) orelse return .non_dominating_value;
                    const predecessor_id = incoming_blocks[operand_index];
                    if (definition.block != predecessor_id and
                        ((dominators[predecessor_id * words + definition.block / 64] >> @intCast(definition.block % 64)) & 1) == 0)
                        return .non_dominating_value;
                }
            } else {
                for (0..instruction.operand_count) |operand_index| {
                    const value = function.operands[instruction.operand_start + operand_index];
                    const definition = definitionOf(function, value) orelse return .non_dominating_value;
                    if (definition.block == block_id) {
                        if (definition.instruction >= instruction_index) return .non_dominating_value;
                    } else if (((dominators[block_id * words + definition.block / 64] >> @intCast(definition.block % 64)) & 1) == 0) {
                        return .non_dominating_value;
                    }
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
            if (definition.block != block_id and ((dominators[block_id * words + definition.block / 64] >> @intCast(definition.block % 64)) & 1) == 0)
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

test "accepts a phi whose inputs are defined on their incoming edges" {
    var builder = try ir.Builder.init(std.testing.allocator, 8, 4, 4);
    defer builder.deinit();
    const entry = try builder.addBlock();
    const condition = (try builder.emit(.constant, .boolean, &.{}, .{ .boolean = false }, .{ .start = 0, .end = 5 })).?;
    const left_block = try builder.addBlock();
    const left = (try builder.emit(.constant, .number, &.{}, .{ .number = 3 }, .{ .start = 6, .end = 7 })).?;
    const right_block = try builder.addBlock();
    const right = (try builder.emit(.constant, .number, &.{}, .{ .number = 4 }, .{ .start = 8, .end = 9 })).?;
    const merge = try builder.addBlock();
    const phi = (try builder.emit(.phi, .number, &.{ left, right }, .{ .phi = .{ .first_block = left_block, .second_block = right_block } }, .{ .start = 6, .end = 9 })).?;
    try builder.terminate(.{ .ret = phi });
    builder.blocks[entry].terminator = .{ .conditional = .{ .condition = condition, .then_block = left_block, .else_block = right_block } };
    builder.blocks[left_block].terminator = .{ .branch = merge };
    builder.blocks[right_block].terminator = .{ .branch = merge };
    var function = try builder.finish(.{ .start = 0, .end = 2 }, .number);
    defer function.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(?ControlFlowError, null), try verifyControlFlow(function, std.testing.allocator));
}

test "rejects a phi with a non-predecessor input" {
    var builder = try ir.Builder.init(std.testing.allocator, 8, 4, 4);
    defer builder.deinit();
    const entry = try builder.addBlock();
    const condition = (try builder.emit(.constant, .boolean, &.{}, .{ .boolean = true }, .{ .start = 0, .end = 4 })).?;
    const left_block = try builder.addBlock();
    const left = (try builder.emit(.constant, .number, &.{}, .{ .number = 1 }, .{ .start = 5, .end = 6 })).?;
    const right_block = try builder.addBlock();
    const right = (try builder.emit(.constant, .number, &.{}, .{ .number = 2 }, .{ .start = 7, .end = 8 })).?;
    const merge = try builder.addBlock();
    const phi = (try builder.emit(.phi, .number, &.{ left, right }, .{ .phi = .{ .first_block = entry, .second_block = right_block } }, .{ .start = 5, .end = 8 })).?;
    try builder.terminate(.{ .ret = phi });
    builder.blocks[entry].terminator = .{ .conditional = .{ .condition = condition, .then_block = left_block, .else_block = right_block } };
    builder.blocks[left_block].terminator = .{ .branch = merge };
    builder.blocks[right_block].terminator = .{ .branch = merge };
    var function = try builder.finish(.{ .start = 0, .end = 2 }, .number);
    defer function.deinit(std.testing.allocator);
    try std.testing.expectEqual(ControlFlowError.invalid_phi, (try verifyControlFlow(function, std.testing.allocator)).?);
}



test "packed dominators handle control-flow graphs wider than one machine word" {
    const block_count = 130;
    var builder = try ir.Builder.init(std.testing.allocator, 2, 1, block_count);
    defer builder.deinit();
    _ = try builder.addBlock();
    const shared = (try builder.emit(.constant, .number, &.{}, .{ .number = 42 }, .{ .start = 0, .end = 2 })).?;
    var previous: ir.BlockId = 0;
    for (1..block_count) |index| {
        const current = try builder.addBlock();
        builder.blocks[previous].terminator = .{ .branch = current };
        previous = current;
        if (index == block_count - 1) {
            _ = try builder.emit(.discard, .void, &.{shared}, .none, .{ .start = 3, .end = 8 });
            try builder.terminate(.{ .ret = null });
        }
    }
    var function = try builder.finish(.{ .start = 0, .end = 0 }, .void);
    defer function.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(?ControlFlowError, null), try verifyControlFlow(function, std.testing.allocator));
}
