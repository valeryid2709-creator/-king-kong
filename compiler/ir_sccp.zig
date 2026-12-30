const std = @import("std");
const ir = @import("ir.zig");
const verifier = @import("ir_verify.zig");
const cfg_opt = @import("ir_cfg_opt.zig");

/// SCCP lattice: unknown means not evaluated yet; overdefined means the
/// value cannot be represented as one compile-time scalar constant.
pub const Lattice = union(enum) {
    unknown,
    number: f64,
    boolean: bool,
    overdefined,

    pub fn eql(a: Lattice, b: Lattice) bool {
        if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
        return switch (a) {
            .unknown, .overdefined => true,
            .number => |v| v == b.number,
            .boolean => |v| v == b.boolean,
        };
    }
};

pub const Analysis = struct {
    allocator: std.mem.Allocator,
    values: []Lattice,
    executable_blocks: []bool,
    executable_edges: []bool,
    block_count: usize,

    pub fn deinit(self: *Analysis) void {
        self.allocator.free(self.values);
        self.allocator.free(self.executable_blocks);
        self.allocator.free(self.executable_edges);
        self.* = undefined;
    }

    pub fn edgeIsExecutable(self: Analysis, from: usize, to: usize) bool {
        return from < self.block_count and to < self.block_count and
            self.executable_edges[from * self.block_count + to];
    }
};

fn join(current: *Lattice, incoming: Lattice) bool {
    if (incoming == .unknown) return false;
    if (current.* == .unknown) {
        current.* = incoming;
        return true;
    }
    if (current.* == .overdefined) return false;
    if (incoming == .overdefined or !Lattice.eql(current.*, incoming)) {
        current.* = .overdefined;
        return true;
    }
    return false;
}

fn constantFor(values: []const Lattice, value: ir.ValueId) Lattice {
    if (value >= values.len) return .overdefined;
    return values[value];
}

fn evaluate(instruction: ir.Instruction, operands: []const Lattice) Lattice {
    const a = if (operands.len > 0) operands[0] else .unknown;
    const b = if (operands.len > 1) operands[1] else .unknown;
    if (instruction.opcode == .constant) {
        return switch (instruction.payload) {
            .number => |v| .{ .number = v },
            .boolean => |v| .{ .boolean = v },
            else => .overdefined,
        };
    }
    if (instruction.opcode == .parameter or instruction.opcode == .local_load or instruction.opcode == .call)
        return .overdefined;
    if (instruction.opcode == .phi) return .unknown;
    if (a == .overdefined or (operands.len > 1 and b == .overdefined)) return .overdefined;
    if (a == .unknown or (operands.len > 1 and b == .unknown)) return .unknown;

    return switch (instruction.opcode) {
        .negate => if (a == .number) .{ .number = -a.number } else .overdefined,
        .logical_not => if (a == .boolean) .{ .boolean = !a.boolean } else .overdefined,
        .add => if (a == .number and b == .number) .{ .number = a.number + b.number } else .overdefined,
        .subtract => if (a == .number and b == .number) .{ .number = a.number - b.number } else .overdefined,
        .multiply => if (a == .number and b == .number) .{ .number = a.number * b.number } else .overdefined,
        .divide => if (a == .number and b == .number and b.number != 0) .{ .number = a.number / b.number } else .overdefined,
        .less => if (a == .number and b == .number) .{ .boolean = a.number < b.number } else .overdefined,
        .less_equal => if (a == .number and b == .number) .{ .boolean = a.number <= b.number } else .overdefined,
        .greater => if (a == .number and b == .number) .{ .boolean = a.number > b.number } else .overdefined,
        .greater_equal => if (a == .number and b == .number) .{ .boolean = a.number >= b.number } else .overdefined,
        .equal => if (a == .number and b == .number) .{ .boolean = a.number == b.number } else if (a == .boolean and b == .boolean) .{ .boolean = a.boolean == b.boolean } else .overdefined,
        .not_equal => if (a == .number and b == .number) .{ .boolean = a.number != b.number } else if (a == .boolean and b == .boolean) .{ .boolean = a.boolean != b.boolean } else .overdefined,
        .logical_and => if (a == .boolean and b == .boolean) .{ .boolean = a.boolean and b.boolean } else .overdefined,
        .logical_or => if (a == .boolean and b == .boolean) .{ .boolean = a.boolean or b.boolean } else .overdefined,
        else => .overdefined,
    };
}

fn markEdge(edges: []bool, count: usize, from: usize, to: usize) bool {
    if (from >= count or to >= count) return false;
    const index = from * count + to;
    if (edges[index]) return false;
    edges[index] = true;
    return true;
}

/// Sparse conditional constant propagation over the current two-input Phi IR.
/// It computes executable CFG edges and a scalar constant lattice for every
/// SSA value. It is analysis-only: rewriting is deliberately a separate pass.
pub fn analyze(function: ir.Function, allocator: std.mem.Allocator) !Analysis {
    if (ir.verify(function) != null) return error.InvalidIr;
    if (try verifier.verifyControlFlow(function, allocator) != null) return error.InvalidControlFlow;
    const count = function.blocks.len;
    const edge_count = try std.math.mul(usize, count, count);
    const values = try allocator.alloc(Lattice, function.value_count);
    errdefer allocator.free(values);
    @memset(values, .unknown);
    const blocks = try allocator.alloc(bool, count);
    errdefer allocator.free(blocks);
    @memset(blocks, false);
    const edges = try allocator.alloc(bool, edge_count);
    errdefer allocator.free(edges);
    @memset(edges, false);
    blocks[0] = true;

    var changed = true;
    var iterations: usize = 0;
    const iteration_limit = function.value_count + count * count + 8;
    while (changed and iterations < iteration_limit) : (iterations += 1) {
        changed = false;
        for (function.blocks, 0..) |block, block_id| {
            if (!blocks[block_id]) continue;
            const end = block.first_instruction + block.instruction_count;
            var index = block.first_instruction;
            while (index < end) : (index += 1) {
                const instruction = function.instructions[index];
                const result = instruction.result orelse continue;
                var next: Lattice = .overdefined;
                if (instruction.opcode == .phi) {
                    const incoming = instruction.payload.phi;
                    const incoming_blocks = [_]usize{ incoming.first_block, incoming.second_block };
                    next = .unknown;
                    for (0..2) |operand_index| {
                        const predecessor = incoming_blocks[operand_index];
                        if (!edges[predecessor * count + block_id]) continue;
                        const operand = function.operands[instruction.operand_start + operand_index];
                        const candidate = constantFor(values, operand);
                        if (join(&next, candidate) and candidate == .overdefined) break;
                    }
                } else {
                    var operands: [2]Lattice = .{ .unknown, .unknown };
                    const operand_count = @min(instruction.operand_count, 2);
                    for (0..operand_count) |operand_index| {
                        operands[operand_index] = constantFor(
                            values,
                            function.operands[instruction.operand_start + operand_index],
                        );
                    }
                    next = evaluate(instruction, operands[0..operand_count]);
                }
                if (join(&values[result], next)) changed = true;
            }

            switch (block.terminator) {
                .branch => |target| {
                    if (markEdge(edges, count, block_id, target)) changed = true;
                    if (!blocks[target]) {
                        blocks[target] = true;
                        changed = true;
                    }
                },
                .conditional => |branch| {
                    const condition = constantFor(values, branch.condition);
                    var targets: [2]usize = undefined;
                    var target_count: usize = 0;
                    if (condition == .boolean) {
                        targets[0] = if (condition.boolean) branch.then_block else branch.else_block;
                        target_count = 1;
                    } else if (condition != .unknown) {
                        targets = .{ branch.then_block, branch.else_block };
                        target_count = 2;
                    }
                    for (targets[0..target_count]) |target| {
                        if (markEdge(edges, count, block_id, target)) changed = true;
                        if (!blocks[target]) {
                            blocks[target] = true;
                            changed = true;
                        }
                    }
                },
                else => {},
            }
        }
    }
    if (changed) return error.AnalysisDidNotConverge;
    return .{
        .allocator = allocator,
        .values = values,
        .executable_blocks = blocks,
        .executable_edges = edges,
        .block_count = count,
    };
}

/// Materializes SCCP-proven scalar constants without changing SSA value IDs.
/// Constant Phi nodes become ordinary constants and can unlock CFG pruning.
fn provenConstant(instruction: ir.Instruction, analysis: Analysis) ?ir.Payload {
    const result = instruction.result orelse return null;
    if (instruction.opcode == .constant or result >= analysis.values.len) return null;
    return switch (analysis.values[result]) {
        .number => |value| if (instruction.result_type == .number) .{ .number = value } else null,
        .boolean => |value| if (instruction.result_type == .boolean) .{ .boolean = value } else null,
        else => null,
    };
}

/// Materializes SCCP-proven scalar constants without changing SSA value IDs.
/// Constant Phi nodes become ordinary constants and can unlock CFG pruning.
pub fn rewriteConstants(function: *ir.Function, analysis: Analysis, allocator: std.mem.Allocator) !usize {
    if (analysis.values.len != function.value_count or analysis.block_count != function.blocks.len) return error.AnalysisDoesNotMatchFunction;
    if (ir.verify(function.*) != null) return error.InvalidIr;

    var rewritten: usize = 0;
    var operand_count: usize = 0;
    for (function.instructions) |instruction| {
        if (provenConstant(instruction, analysis) != null) {
            rewritten += 1;
        } else {
            operand_count += instruction.operand_count;
        }
    }
    if (rewritten == 0) return 0;

    const instructions = try allocator.alloc(ir.Instruction, function.instructions.len);
    errdefer allocator.free(instructions);
    const operands = try allocator.alloc(ir.ValueId, operand_count);
    errdefer allocator.free(operands);

    var operand_cursor: usize = 0;
    for (function.instructions, 0..) |old, index| {
        var instruction = old;
        instruction.operand_start = operand_cursor;
        if (provenConstant(old, analysis)) |payload| {
            instruction.opcode = .constant;
            instruction.payload = payload;
            instruction.operand_count = 0;
        } else {
            const end = old.operand_start + old.operand_count;
            @memcpy(operands[operand_cursor .. operand_cursor + old.operand_count], function.operands[old.operand_start..end]);
            operand_cursor += old.operand_count;
        }
        instructions[index] = instruction;
    }

    var candidate = function.*;
    candidate.instructions = instructions;
    candidate.operands = operands;
    if (ir.verify(candidate) != null) return error.InvalidIrAfterSccpRewrite;
    if (try verifier.verifyControlFlow(candidate, allocator) != null) return error.InvalidIrAfterSccpRewrite;
    const old_instructions = function.instructions;
    const old_operands = function.operands;
    function.instructions = instructions;
    function.operands = operands;
    allocator.free(old_instructions);
    allocator.free(old_operands);
    return rewritten;
}

test "rewrites a constant Phi and prunes the unselected predecessor" {
    var builder = try ir.Builder.init(std.testing.allocator, 8, 4, 4);
    defer builder.deinit();
    const entry = try builder.addBlock();
    const condition = (try builder.emit(.constant, .boolean, &.{}, .{ .boolean = true }, .{ .start = 0, .end = 4 })).?;
    const left_block = try builder.addBlock();
    const left = (try builder.emit(.constant, .number, &.{}, .{ .number = 7 }, .{ .start = 5, .end = 6 })).?;
    const right_block = try builder.addBlock();
    const right = (try builder.emit(.constant, .number, &.{}, .{ .number = 99 }, .{ .start = 7, .end = 9 })).?;
    const merge = try builder.addBlock();
    const phi = (try builder.emit(.phi, .number, &.{ left, right }, .{ .phi = .{ .first_block = left_block, .second_block = right_block } }, .{ .start = 5, .end = 9 })).?;
    try builder.terminate(.{ .ret = phi });
    builder.blocks[entry].terminator = .{ .conditional = .{ .condition = condition, .then_block = left_block, .else_block = right_block } };
    builder.blocks[left_block].terminator = .{ .branch = merge };
    builder.blocks[right_block].terminator = .{ .branch = merge };
    var function = try builder.finish(.{ .start = 0, .end = 2 }, .number);
    defer function.deinit(std.testing.allocator);
    var result = try analyze(function, std.testing.allocator);
    defer result.deinit();
    try std.testing.expectEqual(@as(usize, 1), try rewriteConstants(&function, result, std.testing.allocator));
    try std.testing.expectEqual(@as(usize, 1), try cfg_opt.simplifyControlFlow(&function, std.testing.allocator));
    try std.testing.expectEqual(@as(usize, 3), function.blocks.len);
    try std.testing.expectEqual(@as(?ir.VerifyError, null), ir.verify(function));
    var found_seven = false;
    for (function.instructions) |instruction| {
        try std.testing.expect(instruction.opcode != .phi);
        if (instruction.opcode == .constant and instruction.result_type == .number and instruction.payload.number == 7) found_seven = true;
    }
    try std.testing.expect(found_seven);
}
test "propagates constants through a branch and marks only the selected edge" {
    var builder = try ir.Builder.init(std.testing.allocator, 5, 2, 3);
    defer builder.deinit();
    const entry = try builder.addBlock();
    const condition = (try builder.emit(.constant, .boolean, &.{}, .{ .boolean = true }, .{ .start = 0, .end = 4 })).?;
    const left = try builder.addBlock();
    _ = try builder.emit(.constant, .number, &.{}, .{ .number = 11 }, .{ .start = 5, .end = 7 });
    try builder.terminate(.{ .ret = null });
    const right = try builder.addBlock();
    try builder.terminate(.{ .ret = null });
    builder.blocks[entry].terminator = .{ .conditional = .{ .condition = condition, .then_block = left, .else_block = right } };
    var function = try builder.finish(.{ .start = 0, .end = 2 }, .void);
    defer function.deinit(std.testing.allocator);

    var result = try analyze(function, std.testing.allocator);
    defer result.deinit();
    try std.testing.expect(result.executable_blocks[left]);
    try std.testing.expect(!result.executable_blocks[right]);
    try std.testing.expect(result.edgeIsExecutable(entry, left));
    try std.testing.expect(!result.edgeIsExecutable(entry, right));
    try std.testing.expectEqual(true, result.values[condition].boolean);
}

test "merges Phi inputs only from executable predecessor edges" {
    var builder = try ir.Builder.init(std.testing.allocator, 8, 4, 4);
    defer builder.deinit();
    const entry = try builder.addBlock();
    const condition = (try builder.emit(.constant, .boolean, &.{}, .{ .boolean = true }, .{ .start = 0, .end = 4 })).?;
    const left_block = try builder.addBlock();
    const left = (try builder.emit(.constant, .number, &.{}, .{ .number = 7 }, .{ .start = 5, .end = 6 })).?;
    const right_block = try builder.addBlock();
    const right = (try builder.emit(.constant, .number, &.{}, .{ .number = 99 }, .{ .start = 7, .end = 9 })).?;
    const merge = try builder.addBlock();
    const phi = (try builder.emit(.phi, .number, &.{ left, right }, .{ .phi = .{ .first_block = left_block, .second_block = right_block } }, .{ .start = 5, .end = 9 })).?;
    try builder.terminate(.{ .ret = phi });
    builder.blocks[entry].terminator = .{ .conditional = .{ .condition = condition, .then_block = left_block, .else_block = right_block } };
    builder.blocks[left_block].terminator = .{ .branch = merge };
    builder.blocks[right_block].terminator = .{ .branch = merge };
    var function = try builder.finish(.{ .start = 0, .end = 2 }, .number);
    defer function.deinit(std.testing.allocator);

    var result = try analyze(function, std.testing.allocator);
    defer result.deinit();
    try std.testing.expectEqual(@as(f64, 7), result.values[phi].number);
    try std.testing.expect(!result.executable_blocks[right_block]);
}

test "unknown conditional remains unresolved until its condition is known" {
    var builder = try ir.Builder.init(std.testing.allocator, 3, 0, 3);
    defer builder.deinit();
    const entry = try builder.addBlock();
    const condition = (try builder.emit(.parameter, .boolean, &.{}, .{ .local = 0 }, .{ .start = 0, .end = 1 })).?;
    const yes = try builder.addBlock();
    try builder.terminate(.{ .ret = null });
    const no = try builder.addBlock();
    try builder.terminate(.{ .ret = null });
    builder.blocks[entry].terminator = .{ .conditional = .{ .condition = condition, .then_block = yes, .else_block = no } };
    var function = try builder.finish(.{ .start = 0, .end = 2 }, .void);
    defer function.deinit(std.testing.allocator);

    var result = try analyze(function, std.testing.allocator);
    defer result.deinit();
    try std.testing.expect(result.executable_blocks[yes]);
    try std.testing.expect(result.executable_blocks[no]);
}
