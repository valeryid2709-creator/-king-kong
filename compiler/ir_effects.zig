const std = @import("std");
const ir = @import("ir.zig");

pub const builtin_print_id = std.math.maxInt(u32);

pub const Summary = struct {
    pure: bool,
    removable: bool,
    may_diverge: bool,
    direct_print: bool,
    user_calls: usize,
};

/// Computes conservative, transitive function effects over the module call graph.
/// Local stores are function-local IR storage and do not escape the function.
/// The only currently observable builtin is print. Unknown call targets are impure.
fn hasBackwardEdge(function: ir.Function) bool {
    for (function.blocks, 0..) |block, block_id| {
        switch (block.terminator) {
            .branch => |target| {
                if (@as(usize, target) <= block_id) return true;
            },
            .conditional => |branch| {
                if (@as(usize, branch.then_block) <= block_id or @as(usize, branch.else_block) <= block_id) return true;
            },
            else => {},
        }
    }
    return false;
}

fn callsTarget(function: ir.Function, target: usize) bool {
    for (function.instructions) |instruction| {
        if (instruction.opcode != .call) continue;
        if (switch (instruction.payload) { .function => |value| value == @as(u32, @intCast(target)), else => false }) return true;
    }
    return false;
}

fn isRecursive(functions: []const ir.Function, start: usize, allocator: std.mem.Allocator) !bool {
    if (functions.len == 0) return false;
    const visited = try allocator.alloc(bool, functions.len);
    defer allocator.free(visited);
    const stack = try allocator.alloc(usize, functions.len);
    defer allocator.free(stack);
    @memset(visited, false);
    var stack_len: usize = 0;
    for (functions, 0..) |_, target| {
        if (callsTarget(functions[start], target) and !visited[target]) {
            visited[target] = true;
            stack[stack_len] = target;
            stack_len += 1;
        }
    }
    while (stack_len > 0) {
        stack_len -= 1;
        const current = stack[stack_len];
        if (current == start) return true;
        for (functions, 0..) |_, target| {
            if (callsTarget(functions[current], target) and !visited[target]) {
                visited[target] = true;
                stack[stack_len] = target;
                stack_len += 1;
            }
        }
    }
    return false;
}
pub fn analyze(functions: []const ir.Function, allocator: std.mem.Allocator) ![]Summary {
    const summaries = try allocator.alloc(Summary, functions.len);
    errdefer allocator.free(summaries);

    for (functions, 0..) |function, index| {
        summaries[index] = .{ .pure = true, .removable = false, .may_diverge = hasBackwardEdge(function), .direct_print = false, .user_calls = 0 };
        for (function.instructions) |instruction| {
            if (instruction.opcode != .call) continue;
            const target = switch (instruction.payload) {
                .function => |value| value,
                else => builtin_print_id,
            };
            if (target == builtin_print_id) {
                summaries[index].direct_print = true;
                summaries[index].pure = false;
            } else {
                summaries[index].user_calls += 1;
                if (@as(usize, target) >= functions.len) summaries[index].pure = false;
            }
        }
    }

    // Purity is a greatest fixed point: recursive call cycles remain pure unless
    // an observable effect is reachable through at least one call edge.
    var changed = true;
    while (changed) {
        changed = false;
        for (functions, 0..) |function, index| {
            if (!summaries[index].pure) continue;
            for (function.instructions) |instruction| {
                if (instruction.opcode != .call) continue;
                const target = switch (instruction.payload) {
                    .function => |value| value,
                    else => builtin_print_id,
                };
                if (target == builtin_print_id or @as(usize, target) >= summaries.len or !summaries[@as(usize, target)].pure) {
                    summaries[index].pure = false;
                    changed = true;
                    break;
                }
            }
        }
    }
    for (functions, 0..) |_, index| {
        summaries[index].may_diverge = summaries[index].may_diverge or try isRecursive(functions, index, allocator);
    }
    var removable_changed = true;
    while (removable_changed) {
        removable_changed = false;
        for (functions, 0..) |function, index| {
            if (!summaries[index].pure or summaries[index].may_diverge or summaries[index].removable) continue;
            var safe = true;
            for (function.instructions) |instruction| {
                if (instruction.opcode != .call) continue;
                const target = switch (instruction.payload) { .function => |value| value, else => builtin_print_id };
                if (target == builtin_print_id or @as(usize, target) >= summaries.len or !summaries[@as(usize, target)].removable) {
                    safe = false;
                    break;
                }
            }
            if (safe) { summaries[index].removable = true; removable_changed = true; }
        }
    }
    return summaries;
}

test "propagates observable effects transitively through calls" {
    var leaf_builder = try ir.Builder.init(std.testing.allocator, 4, 2, 1);
    defer leaf_builder.deinit();
    _ = try leaf_builder.addBlock();
    _ = try leaf_builder.emit(.call, .void, &.{}, .{ .function = builtin_print_id }, .{ .start = 0, .end = 5 });
    try leaf_builder.terminate(.{ .ret = null });
    var leaf = try leaf_builder.finish(.{ .start = 0, .end = 4 }, .void);
    defer leaf.deinit(std.testing.allocator);

    var middle_builder = try ir.Builder.init(std.testing.allocator, 4, 2, 1);
    defer middle_builder.deinit();
    _ = try middle_builder.addBlock();
    _ = try middle_builder.emit(.call, .void, &.{}, .{ .function = 0 }, .{ .start = 0, .end = 4 });
    try middle_builder.terminate(.{ .ret = null });
    var middle = try middle_builder.finish(.{ .start = 0, .end = 6 }, .void);
    defer middle.deinit(std.testing.allocator);

    var root_builder = try ir.Builder.init(std.testing.allocator, 4, 2, 1);
    defer root_builder.deinit();
    _ = try root_builder.addBlock();
    _ = try root_builder.emit(.call, .void, &.{}, .{ .function = 1 }, .{ .start = 0, .end = 4 });
    try root_builder.terminate(.{ .ret = null });
    var root = try root_builder.finish(.{ .start = 0, .end = 4 }, .void);
    defer root.deinit(std.testing.allocator);

    const functions = [_]ir.Function{ leaf, middle, root };
    const summaries = try analyze(&functions, std.testing.allocator);
    defer std.testing.allocator.free(summaries);
    try std.testing.expect(!summaries[0].pure);
    try std.testing.expect(!summaries[1].pure);
    try std.testing.expect(!summaries[2].pure);
    try std.testing.expect(summaries[0].direct_print);
    try std.testing.expect(!summaries[2].direct_print);
}

test "marks recursive pure call cycles as non-removable" {
    var first_builder = try ir.Builder.init(std.testing.allocator, 4, 2, 1);
    defer first_builder.deinit();
    _ = try first_builder.addBlock();
    _ = try first_builder.emit(.call, .void, &.{}, .{ .function = 1 }, .{ .start = 0, .end = 3 });
    try first_builder.terminate(.{ .ret = null });
    var first = try first_builder.finish(.{ .start = 0, .end = 3 }, .void);
    defer first.deinit(std.testing.allocator);

    var second_builder = try ir.Builder.init(std.testing.allocator, 4, 2, 1);
    defer second_builder.deinit();
    _ = try second_builder.addBlock();
    _ = try second_builder.emit(.call, .void, &.{}, .{ .function = 0 }, .{ .start = 0, .end = 3 });
    try second_builder.terminate(.{ .ret = null });
    var second = try second_builder.finish(.{ .start = 0, .end = 3 }, .void);
    defer second.deinit(std.testing.allocator);

    const functions = [_]ir.Function{ first, second };
    const summaries = try analyze(&functions, std.testing.allocator);
    defer std.testing.allocator.free(summaries);
    try std.testing.expect(summaries[0].pure);
    try std.testing.expect(summaries[1].pure);
    try std.testing.expect(summaries[0].may_diverge);
    try std.testing.expect(summaries[1].may_diverge);
    try std.testing.expect(!summaries[0].removable);
    try std.testing.expect(!summaries[1].removable);
}
