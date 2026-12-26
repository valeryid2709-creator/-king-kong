const std = @import("std");
const lexer = @import("lexer.zig");

pub const ParseError = enum {
    invalid_token,
    expected_function,
    expected_name,
    expected_left_paren,
    expected_right_paren,
    expected_left_brace,
    expected_right_brace,
};

pub const Result = struct {
    function_count: usize,
    parse_error: ?ParseError,
    error_offset: usize,
};

/// First structural parser: accepts top-level function declarations and
/// verifies their parameter-list and balanced-body boundaries.
pub fn parse(tokens: []const lexer.Token) Result {
    var i: usize = 0;
    var functions: usize = 0;

    while (i < tokens.len and tokens[i].kind != .eof) {
        const token = tokens[i];
        if (token.kind == .invalid) return fail(functions, .invalid_token, token.start);
        if (token.kind != .keyword) return fail(functions, .expected_function, token.start);
        i += 1;

        if (i >= tokens.len or tokens[i].kind != .identifier)
            return fail(functions, .expected_name, offset(tokens, i));
        i += 1;

        if (i >= tokens.len or tokens[i].kind != .left_paren)
            return fail(functions, .expected_left_paren, offset(tokens, i));
        i += 1;

        if (i >= tokens.len or tokens[i].kind != .right_paren)
            return fail(functions, .expected_right_paren, offset(tokens, i));
        i += 1;

        if (i >= tokens.len or tokens[i].kind != .left_brace)
            return fail(functions, .expected_left_brace, offset(tokens, i));

        var depth: usize = 1;
        i += 1;
        while (i < tokens.len and depth > 0) : (i += 1) {
            switch (tokens[i].kind) {
                .left_brace => depth += 1,
                .right_brace => depth -= 1,
                .invalid => return fail(functions, .invalid_token, tokens[i].start),
                .eof => return fail(functions, .expected_right_brace, tokens[i].start),
                else => {},
            }
        }
        if (depth != 0) return fail(functions, .expected_right_brace, offset(tokens, i));
        functions += 1;
    }

    return .{ .function_count = functions, .parse_error = null, .error_offset = 0 };
}

fn offset(tokens: []const lexer.Token, index: usize) usize {
    if (index < tokens.len) return tokens[index].start;
    return if (tokens.len == 0) 0 else tokens[tokens.len - 1].end;
}

fn fail(count: usize, err: ParseError, at: usize) Result {
    return .{ .function_count = count, .parse_error = err, .error_offset = at };
}

test "parses multiple function shells" {
    const source = "fn main() { print(\"ok\") } fn run() { if true { work() } }";
    const lexed = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(lexed.tokens);
    const result = parse(lexed.tokens);
    try std.testing.expectEqual(@as(?ParseError, null), result.parse_error);
    try std.testing.expectEqual(@as(usize, 2), result.function_count);
}

test "reports missing function name at exact byte" {
    const source = "fn () {}";
    const lexed = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(lexed.tokens);
    const result = parse(lexed.tokens);
    try std.testing.expectEqual(ParseError.expected_name, result.parse_error.?);
    try std.testing.expectEqual(@as(usize, 3), result.parse_error_offset);
}

test "reports unclosed function body" {
    const source = "fn main() {";
    const lexed = try lexer.tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(lexed.tokens);
    const result = parse(lexed.tokens);
    try std.testing.expectEqual(ParseError.expected_right_brace, result.parse_error.?);
}
