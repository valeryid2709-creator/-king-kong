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
        if (source[i] == '\n') {
            line += 1;
            start = i + 1;
        }
        i += 1;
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
