const std = @import("std");
const ir = @import("ir.zig");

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

fn localId(payload: ir.Payload) ?u32 {
    return switch (payload) {
        .local => |id| id,
        else => null,
    };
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

fn appendValue(buffer: *Buffer, function: ir.Function, instruction: ir.Instruction, operand_index: usize) !void {
    if (operand_index >= instruction.operand_count) return error.InvalidOperand;
    const value = function.operands[instruction.operand_start + operand_index];
    try appendFmt(buffer, std.heap.page_allocator, "v{d}", .{value});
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

/// Emits one verified IR function as C99 source. The backend is intentionally
/// conservative: it supports primitive values, local slots, CFG branches,
/// returns, and the builtin print call. User-defined calls are rejected.
pub fn emitFunction(allocator: std.mem.Allocator, source: []const u8, function: ir.Function) ![]u8 {
    if (ir.verify(function) != null) return error.InvalidIr;
    if (function.name.start > function.name.end or function.name.end > source.len) return error.InvalidSourceSpan;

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
    try append(&buffer, "#include <stdbool.h>\n#include <stdio.h>\n#include <math.h>\n\n");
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
            .string => "\" \"",
            .boolean => "false",
            .void => return error.InvalidLocalType,
        };
        try appendFmt(&buffer, allocator, "    {s} local{d} = {s};\n", .{ cType(local_type.?), index, zero });
    }
    if (local_count != 0) try append(&buffer, "\n");

    for (function.blocks, 0..) |block, block_id| {
        try appendFmt(&buffer, allocator, "L{d}: ;\n", .{block_id});
        const end = block.first_instruction + block.instruction_count;
        var index = block.first_instruction;
        while (index < end) : (index += 1) {
            const instruction = function.instructions[index];
            const result = instruction.result;
            switch (instruction.opcode) {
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
                .add, .subtract, .multiply, .divide, .less, .less_equal, .greater, .greater_equal, .equal, .not_equal, .logical_and, .logical_or => {
                    const id = result orelse return error.InvalidResult;
                    const op = binaryOperator(instruction.opcode) orelse return error.UnsupportedOpcode;
                    try appendFmt(&buffer, allocator, "    {s} v{d} = v{d}{s}v{d};\n", .{ cType(instruction.result_type), id, function.operands[instruction.operand_start], op, function.operands[instruction.operand_start + 1] });
                },
                .call => {
                    const function_id = switch (instruction.payload) {
                        .function => |id| id,
                        else => return error.InvalidCallTarget,
                    };
                    if (function_id != builtin_print_id) return error.UnsupportedCall;
                    if (instruction.operand_count == 0) {
                        try append(&buffer, "    printf(\"\\n\");\n");
                    } else {
                        try append(&buffer, "    printf(\"");
                        for (0..instruction.operand_count) |argument_index| {
                            if (argument_index != 0) try append(&buffer, " ");
                            const argument = function.operands[instruction.operand_start + argument_index];
                            const argument_type = valueType(function, argument) orelse return error.InvalidOperand;
                            try append(&buffer, switch (argument_type) {
                                .number => "%g",
                                .string => "%s",
                                .boolean => "%d",
                                .void => return error.InvalidOperand,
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
                },
                .discard => {
                    try appendFmt(&buffer, allocator, "    (void)v{d};\n", .{function.operands[instruction.operand_start]});
                },
            }
        }

        switch (block.terminator) {
            .unset => return error.UnterminatedBlock,
            .branch => |target| try appendFmt(&buffer, allocator, "    goto L{d};\n", .{target}),
            .conditional => |branch| {
                try appendFmt(&buffer, allocator, "    if (v{d}) goto L{d}; else goto L{d};\n", .{ branch.condition, branch.then_block, branch.else_block });
            },
            .ret => |value| {
                if (value) |id| try appendFmt(&buffer, allocator, "    return v{d};\n", .{id}) else try append(&buffer, "    return;\n");
            },
            .trap => try append(&buffer, "    __builtin_trap();\n"),
        }
    }

    try append(&buffer, "}\n");
    return buffer.toOwnedSlice();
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
    try std.testing.expect(std.mem.indexOf(u8, c_source, "return v4;") != null);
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
