const std = @import("std");
const ir = @import("ir.zig");
const ir_verify = @import("ir_verify.zig");

const Buffer = std.ArrayList(u8);
const builtin_print_id = std.math.maxInt(u32);

fn append(buffer: *Buffer, value: []const u8) !void {
    try buffer.appendSlice(value);
}

fn appendFmt(buffer: *Buffer, allocator: std.mem.Allocator, comptime format: []const u8, args: anytype) !void {
    const value = try std.fmt.allocPrint(allocator, format, args);
    defer allocator.free(value);
    try append(buffer, value);
}

fn cType(value_type: ir.Type) []const u8 {
    return switch (value_type) {
        .void => "void",
        .number => "double",
        .string => "const char *",
        .boolean => "bool",
    };
}

fn valueType(function: ir.Function, value: ir.ValueId) ?ir.Type {
    for (function.instructions) |instruction| {
        if (instruction.result) |result| {
            if (result == value) return instruction.result_type;
        }
    }
    return null;
}

fn validIdentifier(name: []const u8) bool {
    if (name.len == 0 or !(std.ascii.isAlphabetic(name[0]) or name[0] == '_')) return false;
    for (name[1..]) |character| {
        if (!(std.ascii.isAlphanumeric(character) or character == '_')) return false;
    }
    return true;
}

fn localId(payload: ir.Payload) ?u32 {
    return switch (payload) {
        .local => |id| id,
        else => null,
    };
}

fn countPhiAssignments(function: ir.Function, target: ir.BlockId, predecessor: ir.BlockId) usize {
    if (target >= function.blocks.len) return 0;
    const block = function.blocks[target];
    const end = block.first_instruction + block.instruction_count;
    var count: usize = 0;
    var index = block.first_instruction;
    while (index < end) : (index += 1) {
        const instruction = function.instructions[index];
        if (instruction.opcode != .phi) continue;
        const incoming = switch (instruction.payload) {
            .phi => |value| value,
            else => continue,
        };
        if (incoming.first_block == predecessor or incoming.second_block == predecessor) count += 1;
    }
    return count;
}

fn emitPhiAssignments(
    buffer: *Buffer,
    allocator: std.mem.Allocator,
    function: ir.Function,
    target: ir.BlockId,
    predecessor: ir.BlockId,
) !void {
    if (target >= function.blocks.len) return error.InvalidPhiTarget;
    const block = function.blocks[target];
    const end = block.first_instruction + block.instruction_count;
    var index = block.first_instruction;
    while (index < end) : (index += 1) {
        const instruction = function.instructions[index];
        if (instruction.opcode != .phi) continue;
        const incoming = switch (instruction.payload) {
            .phi => |value| value,
            else => return error.InvalidPhiPayload,
        };
        const operand_index: usize = if (incoming.first_block == predecessor) 0 else if (incoming.second_block == predecessor) 1 else continue;
        const result = instruction.result orelse return error.InvalidPhiResult;
        const value = function.operands[instruction.operand_start + operand_index];
        try appendFmt(buffer, allocator, "        v{d} = v{d};\n", .{ result, value });
    }
}

fn appendCString(buffer: *Buffer, raw: []const u8) !void {
    if (raw.len < 2 or raw[0] != '"' or raw[raw.len - 1] != '"') return error.InvalidStringLiteral;
    try append(buffer, "\"");

    var index: usize = 1;
    while (index + 1 < raw.len) : (index += 1) {
        const c = raw[index];
        if (c == '\\' and index + 2 < raw.len) {
            index += 1;
            const escaped = raw[index];
            switch (escaped) {
                'n' => try append(buffer, "\\n"),
                'r' => try append(buffer, "\\r"),
                't' => try append(buffer, "\\t"),
                '"' => try append(buffer, "\\\""),
                '\\' => try append(buffer, "\\\\"),
                else => {
                    try append(buffer, "\\\\");
                    try buffer.append(escaped);
                },
            }
        } else switch (c) {
            '"' => try append(buffer, "\\\""),
            '\\' => try append(buffer, "\\\\"),
            '\n' => try append(buffer, "\\n"),
            '\r' => try append(buffer, "\\r"),
            '\t' => try append(buffer, "\\t"),
            else => try buffer.append(c),
        }
    }
    try append(buffer, "\"");
}

fn binaryOperator(opcode: ir.Opcode) ?[]const u8 {
    return switch (opcode) {
        .add => " + ",
        .subtract => " - ",
        .multiply => " * ",
        .divide => " / ",
        .less => " < ",
        .less_equal => " <= ",
        .greater => " > ",
        .greater_equal => " >= ",
        .equal => " == ",
        .not_equal => " != ",
        .logical_and => " && ",
        .logical_or => " || ",
        else => null,
    };
}

fn countParameters(function: ir.Function) usize {
    var count: usize = 0;
    for (function.instructions) |instruction| {
        if (instruction.opcode == .parameter) count += 1;
    }
    return count;
}

/// Emits one verified IR function as C99 source. The backend is intentionally
/// conservative: it supports primitive values, local slots, CFG branches,
/// returns, and the builtin print call. User-defined calls are rejected.
fn emitFunctionInternal(allocator: std.mem.Allocator, source: []const u8, function: ir.Function, module_functions: []const ir.Function) ![]u8 {
    if (ir.verify(function) != null) return error.InvalidIr;
    if (try ir_verify.verifyControlFlow(function, allocator) != null) return error.InvalidIr;
    if (function.name.start >= function.name.end or function.name.end > source.len) return error.InvalidSourceSpan;
    if (!validIdentifier(source[function.name.start..function.name.end])) return error.InvalidFunctionName;

    var max_local: ?u32 = null;
    var max_parameter: ?u32 = null;
    for (function.instructions) |instruction| {
        if (instruction.opcode == .local_load or instruction.opcode == .local_store or instruction.opcode == .parameter) {
            const id = localId(instruction.payload) orelse return error.InvalidLocalSlot;
            max_local = if (max_local) |previous| @max(previous, id) else id;
            if (instruction.opcode == .parameter)
                max_parameter = if (max_parameter) |previous| @max(previous, id) else id;
        }
    }

    const local_count: usize = if (max_local) |id| @as(usize, id) + 1 else 0;
    const parameter_count: usize = if (max_parameter) |id| @as(usize, id) + 1 else 0;
    if (local_count > 100_000 or parameter_count > local_count) return error.InvalidLocalSlot;

    const local_types = try allocator.alloc(?ir.Type, local_count);
    defer allocator.free(local_types);
    @memset(local_types, null);
    const parameter_types = try allocator.alloc(?ir.Type, parameter_count);
    defer allocator.free(parameter_types);
    @memset(parameter_types, null);

    for (function.instructions) |instruction| {
        if (instruction.opcode != .local_load and instruction.opcode != .local_store and instruction.opcode != .parameter) continue;
        const id = localId(instruction.payload) orelse return error.InvalidLocalSlot;
        if (id >= local_types.len) return error.InvalidLocalSlot;
        const existing = local_types[id];
        if (existing != null and existing.? != instruction.result_type) return error.LocalTypeConflict;
        local_types[id] = instruction.result_type;
        if (instruction.opcode == .parameter) {
            if (id >= parameter_types.len or parameter_types[id] != null) return error.InvalidParameterLayout;
            parameter_types[id] = instruction.result_type;
        }
    }
    for (parameter_types) |parameter_type| {
        if (parameter_type == null) return error.InvalidParameterLayout;
    }
    for (local_types) |local_type| {
        if (local_type == null) return error.InvalidLocalSlot;
    }

    var buffer = Buffer.init(allocator);
    errdefer buffer.deinit();
    try append(&buffer, "#include <stdbool.h>\n#include <stdio.h>\n#include <stdlib.h>\n#include <string.h>\n#include <math.h>\n\n");
    try appendFmt(&buffer, allocator, "{s} ail_fn_{s}(", .{ cType(function.return_type), source[function.name.start..function.name.end] });
    if (parameter_count == 0) {
        try append(&buffer, "void");
    } else {
        for (parameter_types, 0..) |parameter_type, index| {
            if (index != 0) try append(&buffer, ", ");
            try appendFmt(&buffer, allocator, "{s} arg{d}", .{ cType(parameter_type.?), index });
        }
    }
    try append(&buffer, ") {\n");

    for (local_types, 0..) |local_type, index| {
        const zero = switch (local_type.?) {
            .number => "0.0",
            .string => "\"\"",
            .boolean => "false",
            .void => return error.InvalidLocalType,
        };
        try appendFmt(&buffer, allocator, "    {s} local{d} = {s};\n", .{ cType(local_type.?), index, zero });
    }
    if (local_count != 0) try append(&buffer, "\n");
    for (function.instructions) |instruction| {
        if (instruction.opcode != .phi) continue;
        const result = instruction.result orelse return error.InvalidPhiResult;
        try appendFmt(&buffer, allocator, "    {s} v{d};\n", .{ cType(instruction.result_type), result });
    }

    for (function.blocks, 0..) |block, block_id| {
        try appendFmt(&buffer, allocator, "L{d}: ;\n", .{block_id});
        const end = block.first_instruction + block.instruction_count;
        var index = block.first_instruction;
        while (index < end) : (index += 1) {
            const instruction = function.instructions[index];
            const result = instruction.result;
            switch (instruction.opcode) {
                .phi => {},
                .constant => {
                    const id = result orelse return error.InvalidResult;
                    try appendFmt(&buffer, allocator, "    {s} v{d} = ", .{ cType(instruction.result_type), id });
                    switch (instruction.payload) {
                        .number => |number| {
                            if (std.math.isNan(number)) {
                                try append(&buffer, "NAN");
                            } else if (std.math.isInf(number)) {
                                try append(&buffer, if (number < 0) "-INFINITY" else "INFINITY");
                            } else {
                                try appendFmt(&buffer, allocator, "{d}", .{number});
                            }
                        },
                        .boolean => |boolean| try append(&buffer, if (boolean) "true" else "false"),
                        .source_span => |span| {
                            if (span.end > source.len) return error.InvalidSourceSpan;
                            try appendCString(&buffer, source[span.start..span.end]);
                        },
                        else => return error.InvalidConstant,
                    }
                    try append(&buffer, ";\n");
                },
                .parameter => {
                    const id = result orelse return error.InvalidResult;
                    const local = localId(instruction.payload) orelse return error.InvalidLocalSlot;
                    try appendFmt(&buffer, allocator, "    {s} v{d} = arg{d};\n", .{ cType(instruction.result_type), id, local });
                },
                .local_load => {
                    const id = result orelse return error.InvalidResult;
                    const local = localId(instruction.payload) orelse return error.InvalidLocalSlot;
                    try appendFmt(&buffer, allocator, "    {s} v{d} = local{d};\n", .{ cType(instruction.result_type), id, local });
                },
                .local_store => {
                    const local = localId(instruction.payload) orelse return error.InvalidLocalSlot;
                    try appendFmt(&buffer, allocator, "    local{d} = v{d};\n", .{ local, function.operands[instruction.operand_start] });
                },
                .negate, .logical_not => {
                    const id = result orelse return error.InvalidResult;
                    try appendFmt(&buffer, allocator, "    {s} v{d} = {s}v{d};\n", .{ cType(instruction.result_type), id, if (instruction.opcode == .negate) "-" else "!", function.operands[instruction.operand_start] });
                },
                .add, .subtract, .multiply, .divide, .less, .less_equal, .greater, .greater_equal, .logical_and, .logical_or => {
                    const id = result orelse return error.InvalidResult;
                    const op = binaryOperator(instruction.opcode) orelse return error.UnsupportedOpcode;
                    try appendFmt(&buffer, allocator, "    {s} v{d} = v{d}{s}v{d};\n", .{ cType(instruction.result_type), id, function.operands[instruction.operand_start], op, function.operands[instruction.operand_start + 1] });
                },
                .equal, .not_equal => {
                    const id = result orelse return error.InvalidResult;
                    const left = function.operands[instruction.operand_start];
                    const right = function.operands[instruction.operand_start + 1];
                    const operand_type = valueType(function, left) orelse return error.InvalidOperand;
                    const comparison = if (instruction.opcode == .equal) "==" else "!=";
                    if (operand_type == .string) {
                        try appendFmt(&buffer, allocator, "    bool v{d} = (strcmp(v{d}, v{d}) {s} 0);\n", .{ id, left, right, comparison });
                    } else {
                        try appendFmt(&buffer, allocator, "    bool v{d} = (v{d} {s} v{d});\n", .{ id, left, comparison, right });
                    }
                },
                .call => {
                    const function_id = switch (instruction.payload) {
                        .function => |id| id,
                        else => return error.InvalidCallTarget,
                    };
                    if (function_id == builtin_print_id) {
                        if (instruction.operand_count == 0) {
                            try append(&buffer, "    printf(\"\\n\");\n");
                        } else {
                            try append(&buffer, "    printf(\"");
                            for (0..instruction.operand_count) |argument_index| {
                                if (argument_index != 0) try append(&buffer, " ");
                                const argument = function.operands[instruction.operand_start + argument_index];
                                const argument_type = valueType(function, argument) orelse return error.InvalidOperand;
                                try append(&buffer, switch (argument_type) {
                                    .number => "%g", .string => "%s", .boolean => "%d", .void => return error.InvalidOperand,
                                });
                            }
                            try append(&buffer, "\\n\", ");
                            for (0..instruction.operand_count) |argument_index| {
                                if (argument_index != 0) try append(&buffer, ", ");
                                const argument = function.operands[instruction.operand_start + argument_index];
                                const argument_type = valueType(function, argument) orelse return error.InvalidOperand;
                                if (argument_type == .boolean) {
                                    try appendFmt(&buffer, allocator, "(int)v{d}", .{argument});
                                } else if (argument_type == .number) {
                                    try appendFmt(&buffer, allocator, "(double)v{d}", .{argument});
                                } else {
                                    try appendFmt(&buffer, allocator, "v{d}", .{argument});
                                }
                            }
                            try append(&buffer, ");\n");
                        }
                    } else {
                        if (function_id >= module_functions.len) return error.InvalidCallTarget;
                        const target = module_functions[function_id];
                        if (target.name.start >= target.name.end or target.name.end > source.len or
                            !validIdentifier(source[target.name.start..target.name.end]))
                            return error.InvalidCallTarget;
                        if (instruction.operand_count != countParameters(target) or instruction.result_type != target.return_type)
                            return error.InvalidCallSignature;
                        if (target.return_type != .void) {
                            const result_id = result orelse return error.InvalidResult;
                            try appendFmt(&buffer, allocator, "    {s} v{d} = ", .{ cType(instruction.result_type), result_id });
                        } else {
                            if (result != null) return error.InvalidResult;
                            try append(&buffer, "    ");
                        }
                        try appendFmt(&buffer, allocator, "ail_fn_{s}(", .{source[target.name.start..target.name.end]});
                        var parameter_index: usize = 0;
                        for (target.instructions) |parameter_instruction| {
                            if (parameter_instruction.opcode != .parameter) continue;
                            const argument = function.operands[instruction.operand_start + parameter_index];
                            const actual_type = valueType(function, argument) orelse return error.InvalidOperand;
                            if (actual_type != parameter_instruction.result_type) return error.InvalidCallSignature;
                            if (parameter_index != 0) try append(&buffer, ", ");
                            try appendFmt(&buffer, allocator, "v{d}", .{argument});
                            parameter_index += 1;
                        }
                        try append(&buffer, ");\n");
                    }
                },
                .discard => {
                    try appendFmt(&buffer, allocator, "    (void)v{d};\n", .{function.operands[instruction.operand_start]});
                },
            }
        }

        switch (block.terminator) {
            .unset => return error.UnterminatedBlock,
            .branch => |target| {
                if (countPhiAssignments(function, target, @intCast(block_id)) != 0) {
                    try emitPhiAssignments(&buffer, allocator, function, target, @intCast(block_id));
                }
                try appendFmt(&buffer, allocator, "    goto L{d};\n", .{target});
            },
            .conditional => |branch| {
                const then_count = countPhiAssignments(function, branch.then_block, @intCast(block_id));
                const else_count = countPhiAssignments(function, branch.else_block, @intCast(block_id));
                if (then_count == 0 and else_count == 0) {
                    try appendFmt(&buffer, allocator, "    if (v{d}) goto L{d}; else goto L{d};\n", .{ branch.condition, branch.then_block, branch.else_block });
                } else {
                    try appendFmt(&buffer, allocator, "    if (v{d}) {{\n", .{branch.condition});
                    try emitPhiAssignments(&buffer, allocator, function, branch.then_block, @intCast(block_id));
                    try appendFmt(&buffer, allocator, "        goto L{d};\n    }} else {{\n", .{branch.then_block});
                    try emitPhiAssignments(&buffer, allocator, function, branch.else_block, @intCast(block_id));
                    try appendFmt(&buffer, allocator, "        goto L{d};\n    }}\n", .{branch.else_block});
                }
            },
            .ret => |value| {
                if (value) |id| try appendFmt(&buffer, allocator, "    return v{d};\n", .{id}) else try append(&buffer, "    return;\n");
            },
            .trap => try append(&buffer, "    abort();\n"),
        }
    }

    try append(&buffer, "}\n");
    return buffer.toOwnedSlice();
}

/// Emits all functions with prototypes, enabling forward calls and recursion.
pub fn emitModule(allocator: std.mem.Allocator, source: []const u8, functions: []const ir.Function) ![]u8 {
    var buffer = Buffer.init(allocator);
    errdefer buffer.deinit();
    try append(&buffer, "#include <stdbool.h>\n#include <stdio.h>\n#include <stdlib.h>\n#include <string.h>\n#include <math.h>\n\n");
    for (functions) |function| {
        if (function.name.start >= function.name.end or function.name.end > source.len or
            !validIdentifier(source[function.name.start..function.name.end])) return error.InvalidFunctionName;
        try appendFmt(&buffer, allocator, "{s} ail_fn_{s}(", .{ cType(function.return_type), source[function.name.start..function.name.end] });
        const count = countParameters(function);
        if (count == 0) try append(&buffer, "void") else {
            var emitted: usize = 0;
            for (function.instructions) |instruction| {
                if (instruction.opcode != .parameter) continue;
                if (emitted != 0) try append(&buffer, ", ");
                try appendFmt(&buffer, allocator, "{s} arg{d}", .{ cType(instruction.result_type), emitted });
                emitted += 1;
            }
        }
        try append(&buffer, ");\n");
    }
    try append(&buffer, "\n");
    for (functions) |function| {
        const generated = try emitFunctionInternal(allocator, source, function, functions);
        defer allocator.free(generated);
        try append(&buffer, generated);
        try append(&buffer, "\n");
    }
    return buffer.toOwnedSlice();
}

pub fn emitFunction(allocator: std.mem.Allocator, source: []const u8, function: ir.Function) ![]u8 {
    return emitFunctionInternal(allocator, source, function, &.{});
}

test "emits a typed C function with a parameter and arithmetic" {
    var builder = try ir.Builder.init(std.testing.allocator, 8, 4, 1);
    defer builder.deinit();
    _ = try builder.addBlock();
    const parameter = (try builder.emit(.parameter, .number, &.{}, .{ .local = 0 }, .{ .start = 0, .end = 1 })).?;
    _ = try builder.emit(.local_store, .number, &.{parameter}, .{ .local = 0 }, .{ .start = 0, .end = 1 });
    const loaded = (try builder.emit(.local_load, .number, &.{}, .{ .local = 0 }, .{ .start = 2, .end = 3 })).?;
    const two = (try builder.emit(.constant, .number, &.{}, .{ .number = 2 }, .{ .start = 4, .end = 5 })).?;
    const sum = (try builder.emit(.add, .number, &.{ loaded, two }, .none, .{ .start = 2, .end = 5 })).?;
    try builder.terminate(.{ .ret = sum });
    var function = try builder.finish(.{ .start = 0, .end = 3 }, .number);
    defer function.deinit(std.testing.allocator);

    const c_source = try emitFunction(std.testing.allocator, "add", function);
    defer std.testing.allocator.free(c_source);
    try std.testing.expect(std.mem.indexOf(u8, c_source, "double ail_fn_add(double arg0)") != null);
    try std.testing.expect(std.mem.indexOf(u8, c_source, "return v3;") != null);
}

test "compares strings by contents rather than pointer identity" {
    const source = "check \"same\"";
    var builder = try ir.Builder.init(std.testing.allocator, 3, 2, 1);
    defer builder.deinit();
    _ = try builder.addBlock();
    const left = (try builder.emit(.constant, .string, &.{}, .{ .source_span = .{ .start = 6, .end = 12 } }, .{ .start = 6, .end = 12 })).?;
    const right = (try builder.emit(.constant, .string, &.{}, .{ .source_span = .{ .start = 6, .end = 12 } }, .{ .start = 6, .end = 12 })).?;
    const equal = (try builder.emit(.equal, .boolean, &.{ left, right }, .none, .{ .start = 0, .end = 6 })).?;
    try builder.terminate(.{ .ret = equal });
    var function = try builder.finish(.{ .start = 0, .end = 5 }, .boolean);
    defer function.deinit(std.testing.allocator);
    const generated = try emitFunction(std.testing.allocator, source, function);
    defer std.testing.allocator.free(generated);
    try std.testing.expect(std.mem.indexOf(u8, generated, "strcmp(v0, v1) == 0") != null);
}

test "rejects non-identifier function names before C emission" {
    const source = "x); injected(); void y";
    var builder = try ir.Builder.init(std.testing.allocator, 1, 0, 1);
    defer builder.deinit();
    _ = try builder.addBlock();
    try builder.terminate(.{ .ret = null });
    var function = try builder.finish(.{ .start = 0, .end = source.len }, .void);
    defer function.deinit(std.testing.allocator);
    try std.testing.expectError(error.InvalidFunctionName, emitFunction(std.testing.allocator, source, function));
}

test "emits builtin print calls as printf" {
    var builder = try ir.Builder.init(std.testing.allocator, 3, 1, 1);
    defer builder.deinit();
    _ = try builder.addBlock();
    const value = (try builder.emit(.constant, .number, &.{}, .{ .number = 5 }, .{ .start = 0, .end = 1 })).?;
    _ = try builder.emit(.call, .void, &.{value}, .{ .function = builtin_print_id }, .{ .start = 0, .end = 5 });
    try builder.terminate(.{ .ret = null });
    var function = try builder.finish(.{ .start = 0, .end = 4 }, .void);
    defer function.deinit(std.testing.allocator);

    const c_source = try emitFunction(std.testing.allocator, "print", function);
    defer std.testing.allocator.free(c_source);
    try std.testing.expect(std.mem.indexOf(u8, c_source, "printf(\"%g\\n\", (double)v0);") != null);
}

test "emits phi assignments on the selected predecessor edge" {
    var builder = try ir.Builder.init(std.testing.allocator, 8, 4, 4);
    defer builder.deinit();
    const entry = try builder.addBlock();
    const condition = (try builder.emit(.constant, .boolean, &.{}, .{ .boolean = true }, .{ .start = 7, .end = 11 })).?;
    const left_block = try builder.addBlock();
    const left = (try builder.emit(.constant, .number, &.{}, .{ .number = 10 }, .{ .start = 12, .end = 14 })).?;
    const right_block = try builder.addBlock();
    const right = (try builder.emit(.constant, .number, &.{}, .{ .number = 20 }, .{ .start = 15, .end = 17 })).?;
    const merge = try builder.addBlock();
    const phi = (try builder.emit(.phi, .number, &.{ left, right }, .{ .phi = .{ .first_block = left_block, .second_block = right_block } }, .{ .start = 12, .end = 17 })).?;
    try builder.terminate(.{ .ret = phi });
    builder.blocks[entry].terminator = .{ .conditional = .{ .condition = condition, .then_block = left_block, .else_block = right_block } };
    builder.blocks[left_block].terminator = .{ .branch = merge };
    builder.blocks[right_block].terminator = .{ .branch = merge };
    var function = try builder.finish(.{ .start = 0, .end = 6 }, .number);
    defer function.deinit(std.testing.allocator);
    const generated = try emitFunction(std.testing.allocator, "choose", function);
    defer std.testing.allocator.free(generated);
    try std.testing.expect(std.mem.indexOf(u8, generated, "double v3;") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "v3 = v1;") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "v3 = v2;") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "if (v0) goto L1; else goto L2;") != null);
}
