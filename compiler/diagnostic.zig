const std = @import("std");

pub const Location = struct {
    line: usize,
    column: usize,
    line_start: usize,
    line_end: usize,
};

/// Converts a zero-based UTF-8 byte offset into a one-based line and byte column.
/// CRLF is treated as one line break; columns intentionally count bytes so they
/// map directly to lexer/parser source ranges without lossy character conversion.
pub fn locate(source: []const u8, requested_offset: usize) Location {
    const target = @min(requested_offset, source.len);
    var line: usize = 1;
    var start: usize = 0;
    var i: usize = 0;

    while (i < target) {
        if (source[i] == '\r') {
            line += 1;
            i += 1;
            if (i < target and source[i] == '\n') i += 1;
            start = i;
        } else if (source[i] == '\n') {
            line += 1;
            i += 1;
            start = i;
        } else {
            i += 1;
        }
    }

    var end = start;
    while (end < source.len and source[end] != '\n' and source[end] != '\r') : (end += 1) {}

    return .{
        .line = line,
        .column = target - start + 1,
        .line_start = start,
        .line_end = end,
    };
}

test "locates offsets across LF lines" {
    const source = "first\nsecond\nthird";
    const loc = locate(source, 8);
    try std.testing.expectEqual(@as(usize, 2), loc.line);
    try std.testing.expectEqual(@as(usize, 3), loc.column);
    try std.testing.expectEqualStrings("second", source[loc.line_start..loc.line_end]);
}

test "handles CRLF and end of file" {
    const source = "a\r\nb";
    const loc = locate(source, source.len);
    try std.testing.expectEqual(@as(usize, 2), loc.line);
    try std.testing.expectEqual(@as(usize, 2), loc.column);
}

test "handles standalone carriage-return line endings" {
    const source = "first\rsecond\rthird";
    const loc = locate(source, 8);
    try std.testing.expectEqual(@as(usize, 2), loc.line);
    try std.testing.expectEqual(@as(usize, 3), loc.column);
    try std.testing.expectEqualStrings("second", source[loc.line_start..loc.line_end]);
}

test "clamps offsets beyond source" {
    const loc = locate("abc", 100);
    try std.testing.expectEqual(@as(usize, 1), loc.line);
    try std.testing.expectEqual(@as(usize, 4), loc.column);
}

test "columns are byte based for UTF-8 source mapping" {
    const source = "яx";
    const loc = locate(source, 2);
    try std.testing.expectEqual(@as(usize, 3), loc.column);
}

pub const Severity = enum { err, warning, note };

pub const Code = enum(u16) {
    lex_invalid_token = 1001,
    parse_expected_function = 2001,
    parse_expected_name = 2002,
    parse_expected_type = 2003,
    parse_expected_expression = 2004,
    parse_expected_block = 2005,
    semantic_duplicate_declaration = 3001,
    semantic_unknown_identifier = 3002,
    semantic_use_before_declaration = 3003,
    type_mismatch = 4001,
    unsupported_feature = 9001,
};

/// Stable machine-facing diagnostic. Offsets are zero-based UTF-8 byte ranges,
/// end-exclusive. Numeric codes are the compatibility contract; messages are not.
pub const Diagnostic = struct {
    code: Code,
    severity: Severity = .err,
    file_id: u32 = 0,
    start: u32,
    end: u32,
    related_start: ?u32 = null,
    related_end: ?u32 = null,
    message_id: u16 = 0,
};

test "diagnostic codes are stable numeric machine identifiers" {
    try std.testing.expectEqual(@as(u16, 1001), @intFromEnum(Code.lex_invalid_token));
    try std.testing.expectEqual(@as(u16, 3001), @intFromEnum(Code.semantic_duplicate_declaration));
    const d = Diagnostic{ .code = .semantic_duplicate_declaration, .start = 12, .end = 16, .related_start = 2, .related_end = 6 };
    try std.testing.expectEqual(@as(u32, 12), d.start);
    try std.testing.expectEqual(@as(?u32, 2), d.related_start);
}
