const std = @import("std");
const compiler = @import("compile.zig");

pub fn main() !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    const args = try std.process.argsAlloc(allocator);
    if (args.len < 2 or args.len > 3) {
        std.debug.print("Usage: ailc <source.ail> [output.c]\n", .{});
        return error.InvalidArguments;
    }

    const input_path = args[1];
    const output_path = if (args.len == 3) args[2] else "out.c";
    const source = try std.fs.cwd().readFileAlloc(allocator, input_path, 16 * 1024 * 1024);
    var result = try compiler.compileSource(allocator, source);
    defer result.deinit(allocator);

    if (result.status != .success) {
        std.debug.print("AIL compilation failed: {s}", .{@tagName(result.status)});
        if (result.failed_function) |function_index|
            std.debug.print(" in function #{d}", .{function_index});
        if (result.lower_error) |err|
            std.debug.print(" ({s})", .{@errorName(err)});
        std.debug.print("\n", .{});
        return error.CompilationFailed;
    }

    try std.fs.cwd().writeFile(.{ .sub_path = output_path, .data = result.c_source });
    std.debug.print("Generated C99 source: {s}\n", .{output_path});
}
