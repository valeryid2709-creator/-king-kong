const std = @import("std");
const lexer = @import("lexer.zig");

pub const ParseError = enum {
    invalid_token,
    expected_function,
    expected_project_name,
    expected_module_name,
    duplicate_function_name,
    duplicate_project,
    metadata_after_function,
    expected_name,
    expected_left_paren,
    expected_parameter_name,
    expected_colon,
    expected_type,
    expected_comma_or_right_paren,
    expected_return_type,
    expected_left_brace,
    expected_right_brace,
};

pub const FunctionDecl = struct {
    name_start: usize,
    name_end: usize,
    parameter_token_start: usize,
    parameter_token_end: usize,
    return_type_start: ?usize,
    return_type_end: ?usize,
    body_token_start: usize,
    body_token_end: usize,
    declaration_start: usize,
    declaration_end: usize,
};

pub const Module = struct {
    functions: []FunctionDecl,
    parse_error: ?ParseError,
    error_offset: usize,

    pub fn deinit(self: *Module, allocator: std.mem.Allocator) void {
        allocator.free(self.functions);
        self.* = .{ .functions = &.{}, .parse_error = null, .error_offset = 0 };
    }
};

/// Parses top-level function declarations into compact AST nodes.
/// Token and source offsets are retained instead of allocating identifier strings.
pub fn parse(allocator: std.mem.Allocator, source: []const u8, tokens: []const lexer.Token) !Module {
    var nodes = try allocator.alloc(FunctionDecl, tokens.len);
    errdefer allocator.free(nodes);
    var count: usize = 0;
    var i: usize = 0;

    var project_seen = false;
    var function_seen = false;
    while (i < tokens.len and tokens[i].kind != .eof) {
        const start = tokens[i].start;
        if (tokens[i].kind == .invalid) return failed(allocator, nodes, count, .invalid_token, start);
        if (isWord(source, tokens[i], "project")) {
            if (function_seen) return failed(allocator, nodes, count, .metadata_after_function, start);
            if (project_seen) return failed(allocator, nodes, count, .duplicate_project, start);
            if (i + 1 >= tokens.len or tokens[i + 1].kind != .string)
                return failed(allocator, nodes, count, .expected_project_name, at(tokens, i + 1));
            project_seen = true;
            i += 2;
            continue;
        }
        if (isWord(source, tokens[i], "use")) {
            if (function_seen) return failed(allocator, nodes, count, .metadata_after_function, start);
            if (i + 1 >= tokens.len or tokens[i + 1].kind != .identifier)
                return failed(allocator, nodes, count, .expected_module_name, at(tokens, i + 1));
            i += 2;
            continue;
        }
        if (!isWord(source, tokens[i], "fn"))
            return failed(allocator, nodes, count, .expected_function, start);
        function_seen = true;
        i += 1;

        if (i >= tokens.len or tokens[i].kind != .identifier)
            return failed(allocator, nodes, count, .expected_name, at(tokens, i));
        const name = tokens[i];
        for (nodes[0..count]) |existing| {
            if (std.mem.eql(
                u8,
                source[existing.name_start..existing.name_end],
                source[name.start..name.end],
            )) {
                return failed(allocator, nodes, count, .duplicate_function_name, name.start);
            }
        }
        i += 1;

        if (i >= tokens.len or tokens[i].kind != .left_paren)
            return failed(allocator, nodes, count, .expected_left_paren, at(tokens, i));
        i += 1;
        const params_start = i;

        if (i < tokens.len and tokens[i].kind != .right_paren) {
            while (true) {
                if (i >= tokens.len or tokens[i].kind != .identifier)
                    return failed(allocator, nodes, count, .expected_parameter_name, at(tokens, i));
                i += 1;
                if (i >= tokens.len or tokens[i].kind != .colon)
                    return failed(allocator, nodes, count, .expected_colon, at(tokens, i));
                i += 1;
                if (i >= tokens.len or tokens[i].kind != .identifier)
                    return failed(allocator, nodes, count, .expected_type, at(tokens, i));
                i += 1;

                if (i < tokens.len and tokens[i].kind == .comma) {
                    i += 1;
                    continue;
                }
                if (i < tokens.len and tokens[i].kind == .right_paren) break;
                return failed(allocator, nodes, count, .expected_comma_or_right_paren, at(tokens, i));
            }
        }
        const params_end = i;
        if (i >= tokens.len or tokens[i].kind != .right_paren)
            return failed(allocator, nodes, count, .expected_comma_or_right_paren, at(tokens, i));
        i += 1;

        var return_start: ?usize = null;
        var return_end: ?usize = null;
        if (i < tokens.len and tokens[i].kind == .arrow) {
            i += 1;
            if (i >= tokens.len or tokens[i].kind != .identifier)
                return failed(allocator, nodes, count, .expected_return_type, at(tokens, i));
            return_start = tokens[i].start;
            return_end = tokens[i].end;
            i += 1;
        }

        if (i >= tokens.len or tokens[i].kind != .left_brace)
            return failed(allocator, nodes, count, .expected_left_brace, at(tokens, i));
        i += 1;
        const body_start = i;
        var depth: usize = 1;
        while (i < tokens.len and depth > 0) : (i += 1) {
            switch (tokens[i].kind) {
                .left_brace => depth += 1,
                .right_brace => depth -= 1,
                .invalid => return failed(allocator, nodes, count, .invalid_token, tokens[i].start),
                .eof => return failed(allocator, nodes, count, .expected_right_brace, tokens[i].start),
                else => {},
            }
        }
        if (depth != 0)
            return failed(allocator, nodes, count, .expected_right_brace, at(tokens, i));

        nodes[count] = .{
            .name_start = name.start,
            .name_end = name.end,
            .parameter_token_start = params_start,
            .parameter_token_end = params_end,
            .return_type_start = return_start,
            .return_type_end = return_end,
            .body_token_start = body_start,
            .body_token_end = i - 1,
            .declaration_start = start,
            .declaration_end = tokens[i - 1].end,
        };
        count += 1;
    }

    const compact = try allocator.realloc(nodes, count);
    return .{ .functions = compact, .parse_error = null, .error_offset = 0 };
}

fn failed(allocator: std.mem.Allocator, nodes: []FunctionDecl, count: usize, err: ParseError, offset: usize) !Module {
    const compact = try allocator.realloc(nodes, count);
    return .{ .functions = compact, .parse_error = err, .error_offset = offset };
}

fn at(tokens: []const lexer.Token, index: usize) usize {
    if (index < tokens.len) return tokens[index].start;
    return if (tokens.len == 0) 0 else tokens[tokens.len - 1].end;
}

fn isWord(source: []const u8, token: lexer.Token, word: []const u8) bool {
    return token.end <= source.len and std.mem.eql(u8, source[token.start..token.end], word);
}

test "builds function AST for typed parameters and return type" {
    const source = "fn add(a: number, b: number) -> number { return a + b }";
    const lexed = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(lexed.tokens);
    var module = try parse(std.testing.allocator, source, lexed.tokens);
    defer module.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(?ParseError, null), module.parse_error);
    try std.testing.expectEqual(@as(usize, 1), module.functions.len);
    try std.testing.expectEqualStrings("add", source[module.functions[0].name_start..module.functions[0].name_end]);
    try std.testing.expect(module.functions[0].return_type_start != null);
    try std.testing.expectEqual(@as(usize, 7), module.functions[0].parameter_token_end - module.functions[0].parameter_token_start);
}

test "parses multiple function declarations and nested blocks" {
    const source = "fn main() { if true { work() } } fn run() {}";
    const lexed = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(lexed.tokens);
    var module = try parse(std.testing.allocator, source, lexed.tokens);
    defer module.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(?ParseError, null), module.parse_error);
    try std.testing.expectEqual(@as(usize, 2), module.functions.len);
}

test "reports missing parameter type at exact byte" {
    const source = "fn run(value:) {}";
    const lexed = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(lexed.tokens);
    var module = try parse(std.testing.allocator, source, lexed.tokens);
    defer module.deinit(std.testing.allocator);
    try std.testing.expectEqual(ParseError.expected_type, module.parse_error.?);
    try std.testing.expectEqual(@as(usize, 13), module.error_offset);
}

test "rejects non-function top-level declarations clearly" {
    const source = "let value = 2";
    const lexed = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(lexed.tokens);
    var module = try parse(std.testing.allocator, source, lexed.tokens);
    defer module.deinit(std.testing.allocator);
    try std.testing.expectEqual(ParseError.expected_function, module.parse_error.?);
}


test "rejects duplicate top-level function names at the second declaration" {
    const source = "fn run() {} fn run() {}";
    const lexed = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(lexed.tokens);
    var module = try parse(std.testing.allocator, source, lexed.tokens);
    defer module.deinit(std.testing.allocator);
    try std.testing.expectEqual(ParseError.duplicate_function_name, module.parse_error.?);
    const second_name = std.mem.lastIndexOf(u8, source, "run").?;
    try std.testing.expectEqual(second_name, module.error_offset);
}


test "accepts project metadata and module imports before functions" {
    const source = "project \"Demo\"\nuse graphics\nfn main() {}";
    const lexed = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(lexed.tokens);
    var module = try parse(std.testing.allocator, source, lexed.tokens);
    defer module.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(?ParseError, null), module.parse_error);
    try std.testing.expectEqual(@as(usize, 1), module.functions.len);
}

test "rejects project metadata after function declarations" {
    const source = "fn main() {} use graphics";
    const lexed = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(lexed.tokens);
    var module = try parse(std.testing.allocator, source, lexed.tokens);
    defer module.deinit(std.testing.allocator);
    try std.testing.expectEqual(ParseError.metadata_after_function, module.parse_error.?);
    try std.testing.expectEqual(@as(usize, std.mem.indexOf(u8, source, "use").?), module.error_offset);
}

test "rejects duplicate project declarations with a dedicated error" {
    const source = "project \"A\" project \"B\" fn main() {}";
    const lexed = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(lexed.tokens);
    var module = try parse(std.testing.allocator, source, lexed.tokens);
    defer module.deinit(std.testing.allocator);
    try std.testing.expectEqual(ParseError.duplicate_project, module.parse_error.?);
}

test "rejects a project declaration without a string name" {
    const source = "project 123\nfn main() {}";
    const lexed = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(lexed.tokens);
    var module = try parse(std.testing.allocator, source, lexed.tokens);
    defer module.deinit(std.testing.allocator);
    try std.testing.expectEqual(ParseError.expected_project_name, module.parse_error.?);
}
