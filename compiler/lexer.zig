const std = @import("std");

pub const Kind = enum {
    identifier,
    number,
    string,
    keyword,
    left_paren,
    right_paren,
    left_brace,
    right_brace,
    comma,
    colon,
    dot,
    plus,
    minus,
    star,
    slash,
    equal,
    equal_equal,
    bang,
    bang_equal,
    less,
    less_equal,
    greater,
    greater_equal,
    arrow,
    and_and,
    or_or,
    invalid,
    eof,
};

pub const Token = struct {
    kind: Kind,
    start: usize,
    end: usize,
};

pub const Lexed = struct {
    tokens: []Token,
    invalid_count: usize,
};

fn isStart(c: u8) bool {
    return std.ascii.isAlphabetic(c) or c == '_';
}

fn isContinue(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

fn isKeyword(word: []const u8) bool {
    const words = [_][]const u8{
        "project", "use", "fn", "entity", "let", "const", "var",
        "if", "else", "while", "for", "return", "true",
        "false", "null", "and", "or", "not",
    };
    for (words) |candidate| {
        if (std.mem.eql(u8, word, candidate)) return true;
    }
    return false;
}

/// Tokenizes source into compact source ranges. Whitespace and comments are skipped.
/// Invalid characters become explicit tokens so the parser can report exact locations.
pub fn tokenize(allocator: std.mem.Allocator, source: []const u8) !Lexed {
    var tokens = try allocator.alloc(Token, source.len + 1);
    var count: usize = 0;
    var invalid_count: usize = 0;
    var i: usize = 0;

    while (i < source.len) {
        const c = source[i];
        if (std.ascii.isWhitespace(c)) {
            i += 1;
            continue;
        }

        if (c == '/' and i + 1 < source.len and source[i + 1] == '/') {
            i += 2;
            while (i < source.len and source[i] != '\n') : (i += 1) {}
            continue;
        }

        const start = i;
        var kind: Kind = .invalid;

        if (isStart(c)) {
            i += 1;
            while (i < source.len and isContinue(source[i])) : (i += 1) {}
            const word = source[start..i];
            kind = if (isKeyword(word)) .keyword else .identifier;
        } else if (std.ascii.isDigit(c)) {
            i += 1;
            while (i < source.len and std.ascii.isDigit(source[i])) : (i += 1) {}
            if (i + 1 < source.len and source[i] == '.' and std.ascii.isDigit(source[i + 1])) {
                i += 1;
                while (i < source.len and std.ascii.isDigit(source[i])) : (i += 1) {}
            }
            kind = .number;
        } else if (c == '"') {
            i += 1;
            var closed = false;
            while (i < source.len) {
                if (source[i] == '\\' and i + 1 < source.len) {
                    i += 2;
                } else if (source[i] == '"') {
                    i += 1;
                    closed = true;
                    break;
                } else if (source[i] == '\n') {
                    break;
                } else {
                    i += 1;
                }
            }
            kind = if (closed) .string else .invalid;
        } else {
            i += 1;
            switch (c) {
                '(' => kind = .left_paren,
                ')' => kind = .right_paren,
                '{' => kind = .left_brace,
                '}' => kind = .right_brace,
                ',' => kind = .comma,
                ':' => kind = .colon,
                '.' => kind = .dot,
                '+' => kind = .plus,
                '*' => kind = .star,
                '/' => kind = .slash,
                '=' => {
                    if (i < source.len and source[i] == '=') {
                        i += 1;
                        kind = .equal_equal;
                    } else kind = .equal;
                },
                '!' => {
                    if (i < source.len and source[i] == '=') {
                        i += 1;
                        kind = .bang_equal;
                    } else kind = .bang;
                },
                '<' => {
                    if (i < source.len and source[i] == '=') {
                        i += 1;
                        kind = .less_equal;
                    } else kind = .less;
                },
                '>' => {
                    if (i < source.len and source[i] == '=') {
                        i += 1;
                        kind = .greater_equal;
                    } else kind = .greater;
                },
                '-' => {
                    if (i < source.len and source[i] == '>') {
                        i += 1;
                        kind = .arrow;
                    } else kind = .minus;
                },
                '&' => {
                    if (i < source.len and source[i] == '&') {
                        i += 1;
                        kind = .and_and;
                    }
                },
                '|' => {
                    if (i < source.len and source[i] == '|') {
                        i += 1;
                        kind = .or_or;
                    }
                },
                else => {},
            }
        }

        if (kind == .invalid) invalid_count += 1;
        tokens[count] = .{ .kind = kind, .start = start, .end = i };
        count += 1;
    }

    tokens[count] = .{ .kind = .eof, .start = source.len, .end = source.len };
    count += 1;
    const compact = try allocator.realloc(tokens, count);
    return .{ .tokens = compact, .invalid_count = invalid_count };
}

test "tokenizes the minimal AIL program" {
    const source = "fn main() { print(\"Hello\") }";
    const result = try tokenize(std.testing.allocator, source);
    defer std.testing.allocator.free(result.tokens);

    try std.testing.expectEqual(@as(usize, 0), result.invalid_count);
    try std.testing.expectEqual(11, result.tokens.len);
    try std.testing.expectEqual(Kind.keyword, result.tokens[0].kind);
    try std.testing.expectEqual(Kind.identifier, result.tokens[1].kind);
    try std.testing.expectEqual(Kind.string, result.tokens[7].kind);
    try std.testing.expectEqual(Kind.eof, result.tokens[10].kind);
}

test "skips whitespace and line comments" {
    const result = try tokenize(std.testing.allocator, "// note\nlet value = 12",);
    defer std.testing.allocator.free(result.tokens);

    try std.testing.expectEqual(@as(usize, 0), result.invalid_count);
    try std.testing.expectEqual(5, result.tokens.len);
    try std.testing.expectEqual(Kind.keyword, result.tokens[0].kind);
    try std.testing.expectEqual(Kind.number, result.tokens[3].kind);
}

test "recognizes compound operators and invalid characters" {
    const result = try tokenize(std.testing.allocator, "a == b -> c && @");
    defer std.testing.allocator.free(result.tokens);

    try std.testing.expectEqual(@as(usize, 1), result.invalid_count);
    try std.testing.expectEqual(Kind.equal_equal, result.tokens[1].kind);
    try std.testing.expectEqual(Kind.arrow, result.tokens[3].kind);
    try std.testing.expectEqual(Kind.and_and, result.tokens[5].kind);
    try std.testing.expectEqual(Kind.invalid, result.tokens[6].kind);
}

test "unterminated strings are invalid" {
    const result = try tokenize(std.testing.allocator, "\"unfinished");
    defer std.testing.allocator.free(result.tokens);

    try std.testing.expectEqual(@as(usize, 1), result.invalid_count);
    try std.testing.expectEqual(Kind.invalid, result.tokens[0].kind);
}
