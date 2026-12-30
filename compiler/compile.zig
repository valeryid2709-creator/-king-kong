const std = @import("std");
const lexer = @import("lexer.zig");
const frontend = @import("frontend.zig");
const ir = @import("ir.zig");
const ir_lower = @import("ir_lower.zig");
const ir_opt = @import("ir_opt.zig");
const ir_dce = @import("ir_dce.zig");
const ir_cfg_opt = @import("ir_cfg_opt.zig");
const ir_effects = @import("ir_effects.zig");
const ir_interproc = @import("ir_interproc.zig");
const ir_inline = @import("ir_inline.zig");
const ir_local = @import("ir_local.zig");
const ir_gvn = @import("ir_gvn.zig");
const ir_sccp = @import("ir_sccp.zig");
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
    interprocedural_constants: usize = 0,
    inlined_calls: usize = 0,
    forwarded_local_loads: usize = 0,
    common_expressions: usize = 0,
    sccp_constants: usize = 0,
    sccp_rewritten_constants: usize = 0,
    sccp_executable_blocks: usize = 0,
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

fn parseTypeName(source: []const u8, start: usize, end: usize) ?ir.Type {
    const name = source[start..end];
    if (std.mem.eql(u8, name, "number")) return .number;
    if (std.mem.eql(u8, name, "string")) return .string;
    if (std.mem.eql(u8, name, "boolean")) return .boolean;
    return null;
}

fn buildFunctionSignatures(
    allocator: std.mem.Allocator,
    source: []const u8,
    tokens: []const lexer.Token,
    declarations: []const @import("parser.zig").FunctionDecl,
) !struct { signatures: []ir_lower.FunctionSignature, parameters: [][]ir.Type } {
    const signatures = try allocator.alloc(ir_lower.FunctionSignature, declarations.len);
    errdefer allocator.free(signatures);
    const parameters = try allocator.alloc([]ir.Type, declarations.len);
    errdefer allocator.free(parameters);
    for (declarations, 0..) |declaration, index| {
        var count: usize = 0;
        var cursor = declaration.parameter_token_start;
        while (cursor < declaration.parameter_token_end) : (cursor += 1) {
            if (tokens[cursor].kind == .comma) count += 1;
        }
        if (declaration.parameter_token_start < declaration.parameter_token_end) count += 1;
        const types = try allocator.alloc(ir.Type, count);
        errdefer allocator.free(types);
        var parameter_index: usize = 0;
        cursor = declaration.parameter_token_start;
        while (cursor < declaration.parameter_token_end) {
            if (cursor + 2 >= declaration.parameter_token_end) return error.InvalidFunctionSignature;
            const parsed_type = parseTypeName(source, tokens[cursor + 2].start, tokens[cursor + 2].end) orelse return error.UnsupportedType;
            types[parameter_index] = parsed_type;
            parameter_index += 1;
            cursor += 3;
            if (cursor < declaration.parameter_token_end and tokens[cursor].kind == .comma) cursor += 1;
        }
        parameters[index] = types;
        const return_type = if (declaration.return_type_start) |start|
            parseTypeName(source, start, declaration.return_type_end.?) orelse return error.UnsupportedType
        else
            ir.Type.void;
        signatures[index] = .{
            .name = .{ .start = declaration.name_start, .end = declaration.name_end },
            .return_type = return_type,
            .parameter_types = types,
        };
    }
    return .{ .signatures = signatures, .parameters = parameters };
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

    const signature_data = try buildFunctionSignatures(allocator, source, analyzed.lexed.tokens, analyzed.module.functions);
    defer {
        for (signature_data.parameters) |types| allocator.free(types);
        allocator.free(signature_data.parameters);
        allocator.free(signature_data.signatures);
    }

    var lowered_functions = std.ArrayList(ir.Function).init(allocator);
    errdefer {
        for (lowered_functions.items) |*function| function.deinit(allocator);
        lowered_functions.deinit();
    }

    var folded_constants: usize = 0;
    var removed_instructions: usize = 0;
    var forwarded_local_loads: usize = 0;
    var common_expressions: usize = 0;
    var sccp_constants: usize = 0;
    var sccp_rewritten_constants: usize = 0;
    var sccp_executable_blocks: usize = 0;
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

        var function = ir_lower.lowerFunctionWithSignatures(
            allocator,
            source,
            body_tokens,
            body.tree,
            body.resolved_symbols,
            body.scope_parents,
            .{ .start = declaration.name_start, .end = declaration.name_end },
            expectedType(source, declaration),
            signature_data.signatures,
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
        try lowered_functions.append(function);
    }

    const effect_summaries = try ir_effects.analyze(lowered_functions.items, allocator);
    defer allocator.free(effect_summaries);
    const removable_functions = try allocator.alloc(bool, effect_summaries.len);
    defer allocator.free(removable_functions);
    for (effect_summaries, 0..) |summary, index| removable_functions[index] = summary.removable;
    const interprocedural_constants = try ir_interproc.propagateConstants(lowered_functions.items, removable_functions, allocator);
    const inlined_calls = try ir_inline.inlineSmallFunctions(lowered_functions.items, removable_functions, allocator);
    for (lowered_functions.items) |*function| {
        folded_constants += try ir_opt.foldConstants(function, allocator);
    }
    for (lowered_functions.items) |*function| {
        forwarded_local_loads += try ir_local.forwardLocalLoads(function, allocator);
    }
    for (lowered_functions.items) |*function| {
        common_expressions += try ir_gvn.eliminateCommonExpressions(function, allocator);
    }
    for (lowered_functions.items) |*function| {
        var analysis = try ir_sccp.analyze(function.*, allocator);
        defer analysis.deinit();
        for (analysis.values) |value| if (value == .number or value == .boolean) {
            sccp_constants += 1;
        };
        for (analysis.executable_blocks) |is_executable| if (is_executable) {
            sccp_executable_blocks += 1;
        };
        sccp_rewritten_constants += try ir_sccp.rewriteConstants(function, analysis, allocator);
        removed_blocks += try ir_cfg_opt.simplifyControlFlow(function, allocator);
    }
    for (lowered_functions.items) |*function| {
        removed_instructions += try ir_dce.eliminateDeadCodeWithEffects(function, allocator, removable_functions);
    }

    const owned_c_source = try c_backend.emitModule(allocator, source, lowered_functions.items);
    errdefer allocator.free(owned_c_source);
    const owned_functions = try lowered_functions.toOwnedSlice();
    return .{
        .frontend_result = analyzed,
        .functions = owned_functions,
        .c_source = owned_c_source,
        .status = .success,
        .folded_constants = folded_constants,
        .interprocedural_constants = interprocedural_constants,
        .inlined_calls = inlined_calls,
        .forwarded_local_loads = forwarded_local_loads,
        .common_expressions = common_expressions,
        .sccp_constants = sccp_constants,
        .sccp_rewritten_constants = sccp_rewritten_constants,
        .sccp_executable_blocks = sccp_executable_blocks,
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

test "rejects a typed function with a reachable fallthrough in the compile pipeline" {
    const source = "fn value(flag: boolean) -> number { if flag { return 1 } }";
    var result = try compileSource(std.testing.allocator, source);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(Status.semantic_error, result.status);
    try std.testing.expectEqual(@as(?usize, 0), result.failed_function);
    try std.testing.expectEqual(@as(usize, 0), result.functions.len);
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

test "lowers user-defined calls with typed arguments and return values" {
    const source =
        "fn add(a: number, b: number) -> number { print(\"add called\")\n return a + b }\n" ++
        "fn main(left: number, right: number) { let total = add(left, right)\n print(total) }";
    var result = try compileSource(std.testing.allocator, source);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(Status.success, result.status);
    try std.testing.expectEqual(@as(usize, 2), result.functions.len);
    var found_user_call = false;
    for (result.functions[1].instructions) |instruction| {
        if (instruction.opcode == .call and instruction.payload.function == 0) {
            found_user_call = true;
            try std.testing.expectEqual(ir.Type.number, instruction.result_type);
            try std.testing.expectEqual(@as(usize, 2), instruction.operand_count);
        }
    }
    try std.testing.expect(found_user_call);
    try std.testing.expect(std.mem.indexOf(u8, result.c_source, "double ail_fn_add(double arg0, double arg1);") != null);
    try std.testing.expect(std.mem.indexOf(u8, result.c_source, "double v") != null);
    try std.testing.expect(std.mem.indexOf(u8, result.c_source, "ail_fn_add(v") != null);
}

test "lowers void user-defined calls as statements" {
    const source =
        "fn announce(value: string) { print(value) }\n" ++
        "fn main() { announce(\"ready\") }";
    var result = try compileSource(std.testing.allocator, source);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(Status.success, result.status);
    var found_void_call = false;
    for (result.functions[1].instructions) |instruction| {
        if (instruction.opcode == .call and instruction.payload.function == 0) {
            found_void_call = true;
            try std.testing.expectEqual(ir.Type.void, instruction.result_type);
            try std.testing.expectEqual(@as(?ir.ValueId, null), instruction.result);
        }
    }
    try std.testing.expect(found_void_call);
}

test "supports forward references between functions" {
    const source =
        "fn main(value: number) { print(double_value(value)) }\n" ++
        "fn double_value(value: number) -> number { print(\"double called\")\n return value * 2 }";
    var result = try compileSource(std.testing.allocator, source);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(Status.success, result.status);
    try std.testing.expect(std.mem.indexOf(u8, result.c_source, "double ail_fn_double_value(double arg0);") != null);
    try std.testing.expect(std.mem.indexOf(u8, result.c_source, "ail_fn_double_value(v") != null);
}

test "supports recursive user-defined calls" {
    const source =
        "fn factorial(value: number) -> number { if value <= 1 { return 1 } else { return value * factorial(value - 1) } }\n" ++
        "fn main() { print(factorial(5)) }";
    var result = try compileSource(std.testing.allocator, source);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(Status.success, result.status);
    try std.testing.expect(std.mem.indexOf(u8, result.c_source, "ail_fn_factorial(v") != null);
    try std.testing.expect(std.mem.indexOf(u8, result.c_source, "double ail_fn_factorial(double arg0);") != null);
}

test "uses transitive function effects to remove dead pure calls only" {
    const source =
        "fn pure_value(x: number) -> number { return x * 2 }\n" ++
        "fn pure_wrapper(x: number) -> number { return pure_value(x) }\n" ++
        "fn unused_pure() { pure_wrapper(21) }\n" ++
        "fn announce() { print(\"effect retained\") }\n" ++
        "fn effect_wrapper() { announce() }\n" ++
        "fn main() { unused_pure()\n effect_wrapper() }";
    var result = try compileSource(std.testing.allocator, source);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(Status.success, result.status);
    try std.testing.expectEqual(@as(usize, 6), result.functions.len);
    var pure_call_in_main = false;
    var effect_call_in_main = false;
    for (result.functions[5].instructions) |instruction| {
        if (instruction.opcode != .call) continue;
        if (instruction.payload.function == 2) pure_call_in_main = true;
        if (instruction.payload.function == 4) effect_call_in_main = true;
    }
    try std.testing.expect(!pure_call_in_main);
    try std.testing.expect(effect_call_in_main);
    var pure_call_in_unused = false;
    for (result.functions[2].instructions) |instruction| {
        if (instruction.opcode == .call and instruction.payload.function == 1) pure_call_in_unused = true;
    }
    try std.testing.expect(!pure_call_in_unused);
    try std.testing.expect(std.mem.indexOf(u8, result.c_source, "effect retained") != null);
}

test "propagates constants through nested pure function calls" {
    const source =
        "fn double(value: number) -> number { return value * 2 }\n" ++
        "fn triple(value: number) -> number { return value * 3 }\n" ++
        "fn main() { print(\"constant result\", triple(double(7))) }";
    var result = try compileSource(std.testing.allocator, source);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(Status.success, result.status);
    try std.testing.expectEqual(@as(usize, 2), result.interprocedural_constants);
    for (result.functions[2].instructions) |instruction| {
        if (instruction.opcode == .call and instruction.payload.function != std.math.maxInt(u32)) {
            try std.testing.expect(false);
        }
    }
    try std.testing.expect(std.mem.indexOf(u8, result.c_source, "constant result") != null);
    var found_42 = false;
    for (result.functions[2].instructions) |instruction| {
        if (instruction.opcode == .constant and instruction.result_type == .number and instruction.payload.number == 42) found_42 = true;
    }
    try std.testing.expect(found_42);
}

test "inlines small pure functions with runtime arguments in the compile pipeline" {
    const source =
        "fn twice(value: number) -> number { return value * 2 }\n" ++
        "fn main(input: number) -> number { return twice(input) }";
    var result = try compileSource(std.testing.allocator, source);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(Status.success, result.status);
    try std.testing.expectEqual(@as(usize, 1), result.inlined_calls);
    for (result.functions[1].instructions) |instruction| {
        try std.testing.expect(instruction.opcode != .call);
    }
    try std.testing.expectEqual(@as(?ir.VerifyError, null), ir.verify(result.functions[1]));
}


test "eliminates repeated expressions in the end-to-end compile pipeline" {
    const source = "fn main(input: number) -> number { return (input + 2) * (input + 2) }";
    var result = try compileSource(std.testing.allocator, source);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(Status.success, result.status);
    try std.testing.expectEqual(@as(usize, 1), result.common_expressions);
    try std.testing.expectEqual(@as(?ir.VerifyError, null), ir.verify(result.functions[0]));
}

test "forwards local loads in the end-to-end compile pipeline" {
    const source = "fn main() -> number { let value = 17\n return value }";
    var result = try compileSource(std.testing.allocator, source);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(Status.success, result.status);
    try std.testing.expect(result.forwarded_local_loads >= 1);
    for (result.functions[0].instructions) |instruction| {
        try std.testing.expect(instruction.opcode != .local_load);
    }
    try std.testing.expectEqual(@as(?ir.VerifyError, null), ir.verify(result.functions[0]));
}
