const std = @import("std");
const lexer = @import("lexer.zig");
const frontend = @import("frontend.zig");
const ir = @import("ir.zig");
const ir_lower = @import("ir_lower.zig");
const ir_opt = @import("ir_opt.zig");
const ir_dce = @import("ir_dce.zig");
const ir_cfg_opt = @import("ir_cfg_opt.zig");
const c_backend = @import("c_backend.zig");

pub const Status = enum {
    success,
    syntax_error,
    semantic_error,
    call_error,
    lowering_error,
};

pub const Compilation = struct {
    frontend_result: frontend.Result,
    functions: []ir.Function,
    c_source: []u8,
    status: Status,
    failed_function: ?usize = null,
    lower_error: ?anyerror = null,
    folded_constants: usize = 0,
    removed_instructions: usize = 0,
    removed_blocks: usize = 0,

    pub fn deinit(self: *Compilation, allocator: std.mem.Allocator) void {
        for (self.functions) |*function| function.deinit(allocator);
        allocator.free(self.functions);
        allocator.free(self.c_source);
        self.frontend_result.deinit(allocator);
        self.* = undefined;
    }
};

fn expectedType(source: []const u8, declaration: anytype) ?ir.Type {
    if (declaration.return_type_start == null or declaration.return_type_end == null) return null;
    const name = source[declaration.return_type_start.?..declaration.return_type_end.?];
    if (std.mem.eql(u8, name, "number")) return .number;
    if (std.mem.eql(u8, name, "string")) return .string;
    if (std.mem.eql(u8, name, "boolean")) return .boolean;
    return null;
}

/// Runs the front end and lowers every accepted function into verified typed
/// IR. A partial module is never reported as successful: on a lowering error,
/// already lowered functions are released and the result identifies the
/// failing function and error.
pub fn compileSource(allocator: std.mem.Allocator, source: []const u8) !Compilation {
    var analyzed = try frontend.analyze(allocator, source);
    errdefer analyzed.deinit(allocator);

    var status: ?Status = null;
    var failed_function: ?usize = null;
    if (analyzed.module.parse_error != null or analyzed.body_parse_error != null) {
        status = .syntax_error;
    } else if (analyzed.semantic_error != null) {
        status = .semantic_error;
        failed_function = analyzed.semantic_error_function;
    } else if (analyzed.call_error != null) {
        status = .call_error;
        failed_function = analyzed.call_error_function;
    }

    if (status) |failure| {
        return .{
            .frontend_result = analyzed,
            .functions = try allocator.alloc(ir.Function, 0),
            .c_source = try allocator.alloc(u8, 0),
            .status = failure,
            .failed_function = failed_function,
        };
    }

    var lowered_functions = std.ArrayList(ir.Function).init(allocator);
    errdefer {
        for (lowered_functions.items) |*function| function.deinit(allocator);
        lowered_functions.deinit();
    }

    var folded_constants: usize = 0;
    var removed_instructions: usize = 0;
    var removed_blocks: usize = 0;
    for (analyzed.module.functions, 0..) |declaration, function_index| {
        const body = analyzed.bodies[function_index];
        const open = declaration.body_token_start - 1;
        const close = declaration.body_token_end;
        const body_token_count = close - open + 1;
        const body_tokens = try allocator.alloc(lexer.Token, body_token_count + 1);
        defer allocator.free(body_tokens);
        @memcpy(body_tokens[0..body_token_count], analyzed.lexed.tokens[open .. close + 1]);
        const end_offset = analyzed.lexed.tokens[close].end;
        body_tokens[body_token_count] = .{ .kind = .eof, .start = end_offset, .end = end_offset };

        var function = ir_lower.lowerFunction(
            allocator,
            source,
            body_tokens,
            body.tree,
            body.resolved_symbols,
            body.scope_parents,
            .{ .start = declaration.name_start, .end = declaration.name_end },
            expectedType(source, declaration),
        ) catch |err| {
            if (err == error.OutOfMemory or err == error.IrTooLarge) return err;
            for (lowered_functions.items) |*completed| completed.deinit(allocator);
            lowered_functions.clearRetainingCapacity();
            lowered_functions.deinit();
            return .{
                .frontend_result = analyzed,
                .functions = try allocator.alloc(ir.Function, 0),
                .c_source = try allocator.alloc(u8, 0),
                .status = .lowering_error,
                .failed_function = function_index,
                .lower_error = err,
            };
        };
        errdefer function.deinit(allocator);
        folded_constants += try ir_opt.foldConstants(&function, allocator);
        removed_blocks += try ir_cfg_opt.simplifyControlFlow(&function, allocator);
        removed_instructions += try ir_dce.eliminateDeadCode(&function, allocator);
        try lowered_functions.append(function);
    }

    var c_buffer = std.ArrayList(u8).init(allocator);
    defer c_buffer.deinit();
    for (lowered_functions.items) |function| {
        const generated = try c_backend.emitFunction(allocator, source, function);
        defer allocator.free(generated);
        try c_buffer.appendSlice(generated);
        try c_buffer.append('\n');
    }
    const owned_c_source = try c_buffer.toOwnedSlice();
    errdefer allocator.free(owned_c_source);
    const owned_functions = try lowered_functions.toOwnedSlice();
    return .{
        .frontend_result = analyzed,
        .functions = owned_functions,
        .c_source = owned_c_source,
        .status = .success,
        .folded_constants = folded_constants,
        .removed_instructions = removed_instructions,
        .removed_blocks = removed_blocks,
    };
}

test "compiles a multi-function source file through verified typed IR" {
    const source =
        "fn add(a: number) -> number { let b = a + 2\n return b }\n" ++
        "fn choose(flag: boolean) -> number { if flag { return 1 } else { return 2 } }";
    var result = try compileSource(std.testing.allocator, source);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(Status.success, result.status);
    try std.testing.expectEqual(@as(usize, 2), result.functions.len);
    try std.testing.expect(std.mem.indexOf(u8, result.c_source, "ail_fn_add") != null);
    try std.testing.expect(std.mem.indexOf(u8, result.c_source, "ail_fn_choose") != null);
    for (result.functions) |function| {
        try std.testing.expectEqual(@as(?ir.VerifyError, null), ir.verify(function));
    }
}

test "does not report success when an expression is not yet lowerable" {
    const source = "fn main(flag: boolean) { if flag {} else if false {} }";
    var result = try compileSource(std.testing.allocator, source);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(Status.lowering_error, result.status);
    try std.testing.expectEqual(@as(?usize, 0), result.failed_function);
    try std.testing.expectEqual(@as(usize, 0), result.functions.len);
}


test "lowers the builtin print call as a retained side effect" {
    const source = "fn main() { print(1) }";
    var result = try compileSource(std.testing.allocator, source);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(Status.success, result.status);
    var found_call = false;
    for (result.functions[0].instructions) |instruction| {
        if (instruction.opcode == .call and instruction.payload.function == std.math.maxInt(u32)) found_call = true;
    }
    try std.testing.expect(found_call);
    try std.testing.expect(std.mem.indexOf(u8, result.c_source, "printf(") != null);
}

test "runs constant folding and dead-code elimination in the compile pipeline" {
    const source = "fn compute() -> number { return 1 + 2 }";
    var result = try compileSource(std.testing.allocator, source);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(Status.success, result.status);
    try std.testing.expectEqual(@as(usize, 1), result.folded_constants);
    try std.testing.expectEqual(@as(usize, 2), result.removed_instructions);
    try std.testing.expectEqual(@as(usize, 1), result.functions[0].instructions.len);
    try std.testing.expectEqual(ir.Opcode.constant, result.functions[0].instructions[0].opcode);
    try std.testing.expectEqual(@as(f64, 3), result.functions[0].instructions[0].payload.number);
}


test "optimizes constant if branches before native source generation" {
    const source = "fn main() { if true { print(\"yes\") } else { print(\"no\") } }";
    var result = try compileSource(std.testing.allocator, source);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(Status.success, result.status);
    try std.testing.expectEqual(@as(usize, 1), result.removed_blocks);
    try std.testing.expect(std.mem.indexOf(u8, result.c_source, "yes") != null);
    try std.testing.expect(std.mem.indexOf(u8, result.c_source, "no") == null);
}
