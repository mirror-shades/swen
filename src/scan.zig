//! Takes `.swen` markup apart, one word, number, text or sign at a time. The parser
//! in markup.doxa is always at one of them, and asks here what it is. Words come as
//! numbers, so nothing is copied but ids and texts.
//!
//! The first mistake stops everything: from then on every list has ended and every
//! number is 0. Only one source is read at a time, and it is only borrowed: `finish`
//! must follow.

const std = @import("std");
const memory = std.heap.c_allocator;

/// Doxa's constants in markup.doxa give the same numbers; its test compares them.
const words = [_][]const u8{
    "",       "rect",        "text",           "transform", "container", "nodes",      "id",     "position", "size",   "background", "color", "body",
    "radius", "text_size",   "opacity",        "z",         "visible",   "hittest",    "clip",   "events",   "matrix", "root",       "system", "desktop",
    "app",    "$screen_width", "$screen_height", "true",      "false",     "press",      "move",   "scroll",   "keys",
};
const SCREEN_WIDTH = 25;
const SCREEN_HEIGHT = 26;

const Kind = enum(u8) { word, number, text, sign, end };

var source: []const u8 = "";
var screen: [2]i64 = .{ 0, 0 };
/// No number may be larger.
var limit: f64 = 0;

/// What the parser is at: its first byte and the one after its last, without quotes.
var kind: Kind = .end;
var from: usize = 0;
var to: usize = 0;
/// Where the next one is looked for.
var next: usize = 0;
/// A word's place in `words`, or a sign's byte. 0 is another word.
var code: u8 = 0;
var value: f64 = 0;

/// The word that `word` read last.
var word_from: usize = 0;
var word_to: usize = 0;

/// The numbers read since `fresh`, and what each follows: 0 nothing, 1 the width of
/// the screen, 2 its height.
var numbers: [6]f64 = undefined;
var follows: [6]u8 = undefined;
var count: usize = 0;

var failed = false;
/// "line:column: what is wrong"
var mistake: []u8 = &.{};

/// Starts to read. Without a size, the screen's cannot be used.
pub fn begin(text: []const u8, width: i64, height: i64, most: f64) void {
    if (mistake.len > 0) memory.free(mistake);
    mistake = &.{};
    failed = false;
    source = text;
    screen = .{ width, height };
    limit = most;
    next = 0;
    count = 0;
    step();
}

pub fn finish() void {
    source = "";
    kind = .end;
    from = 0;
    to = 0;
    next = 0;
}

pub fn hasFailed() bool {
    return failed;
}

/// The mistake, or "".
pub fn error_() []const u8 {
    return if (failed and mistake.len == 0) "no memory" else mistake;
}

/// Where the parser is, for `failAt`.
pub fn place() i64 {
    // A text begins with its quote.
    return @intCast(if (kind == .text) from - 1 else from);
}

pub fn fail(what: []const u8) void {
    failAt(place(), what);
}

pub fn failAt(where: i64, what: []const u8) void {
    if (failed) return;
    failed = true;
    const before = source[0..@intCast(where)];
    const line = std.mem.count(u8, before, "\n") + 1;
    const start = if (std.mem.lastIndexOfScalar(u8, before, '\n')) |i| i + 1 else 0;
    mistake = std.fmt.allocPrint(memory, "{d}:{d}: {s}", .{ line, before.len - start + 1, what }) catch &.{};
}

fn failFound(expected: []const u8) void {
    if (failed) return;
    const what = if (kind == .end)
        std.fmt.allocPrint(memory, "expected {s}, found the end of the file", .{expected}) catch return fail("no memory")
    else
        std.fmt.allocPrint(memory, "expected {s}, found '{s}'", .{ expected, here() }) catch return fail("no memory");
    defer memory.free(what);
    fail(what);
}

pub fn atEnd() bool {
    return kind == .end;
}

pub fn atWord() bool {
    return kind == .word;
}

pub fn atNumber() bool {
    return kind == .number;
}

pub fn atText() bool {
    return kind == .text;
}

pub fn here() []const u8 {
    return source[from..to];
}

/// The number of the word or sign the parser is at, or 0.
pub fn codeHere() i64 {
    return code;
}

/// The number of any word, or 0.
pub fn codeOf(name: []const u8) i64 {
    return lookUp(name);
}

fn lookUp(name: []const u8) u8 {
    @setEvalBranchQuota(20000);
    switch (name.len) {
        inline 1...14 => |n| {
            // Compared as one number, which is quicker than byte by byte.
            const Whole = std.meta.Int(.unsigned, n * 8);
            const it: Whole = @bitCast(name[0..n].*);
            inline for (words[1..], 1..) |w, i| {
                if (comptime w.len == n) if (it == comptime @as(Whole, @bitCast(w[0..n].*))) return i;
            }
        },
        else => {},
    }
    return 0;
}

const Class = enum(u8) { bad, space, letter, digit, minus, quote, slash, sign };
const classes = blk: {
    var t: [256]Class = @splat(.bad);
    for ("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_$") |b| t[b] = .letter;
    for ("0123456789") |b| t[b] = .digit;
    for (" \t\r\n") |b| t[b] = .space;
    for ("{}[](),") |b| t[b] = .sign;
    t['-'] = .minus;
    t['"'] = .quote;
    t['/'] = .slash;
    break :blk t;
};

fn byteAt(i: usize) u8 {
    return if (i < source.len) source[i] else 0;
}

fn isDigit(b: u8) bool {
    return b >= '0' and b <= '9';
}

fn inWord(b: u8) bool {
    return switch (classes[b]) {
        .letter, .digit, .minus => true,
        else => false,
    };
}

/// Goes on to the next one. At the end it stays there.
pub fn step() void {
    if (failed) return;
    const s = source;
    var i = next;
    while (i < s.len) {
        switch (classes[s[i]]) {
            .space => i += 1,
            .slash => {
                if (byteAt(i + 1) != '/') break;
                while (i < s.len and s[i] != '\n') i += 1;
            },
            else => break,
        }
    }
    from = i;
    code = 0;
    if (i >= s.len) {
        kind = .end;
        to = i;
        next = i;
        return;
    }
    const b = s[i];
    switch (classes[b]) {
        .sign => {
            kind = .sign;
            code = b;
            to = i + 1;
            next = to;
        },
        .letter => wordFrom(i),
        .digit => numberFrom(i),
        .minus => if (isDigit(byteAt(i + 1))) numberFrom(i) else wordFrom(i),
        .quote => {
            var end = i + 1;
            while (end < s.len and s[end] != '"' and s[end] != '\n') end += 1;
            if (byteAt(end) != '"') return failAt(@intCast(i), "string is not closed on its line");
            kind = .text;
            from = i + 1;
            to = end;
            next = end + 1;
        },
        .slash, .bad, .space => failAt(@intCast(i), "unexpected character"),
    }
}

fn wordFrom(i: usize) void {
    var end = i + 1;
    while (inWord(byteAt(end))) end += 1;
    kind = .word;
    to = end;
    next = end;
    code = lookUp(source[i..end]);
}

fn numberFrom(i: usize) void {
    var end = i;
    if (source[end] == '-') end += 1;
    // Exact as long as there are no more than 15 digits.
    var n: u64 = 0;
    const first = end;
    while (isDigit(byteAt(end))) : (end += 1) n = n *% 10 +% (source[end] - '0');
    var digits = end - first;
    var after: usize = 0;
    if (byteAt(end) == '.' and isDigit(byteAt(end + 1))) {
        end += 1;
        const dot = end;
        while (isDigit(byteAt(end))) : (end += 1) n = n *% 10 +% (source[end] - '0');
        after = end - dot;
        digits += after;
    }
    if (inWord(byteAt(end)) or byteAt(end) == '.') return failAt(@intCast(i), "malformed number");
    if (end - i > 32) return failAt(@intCast(i), "number is too long");
    kind = .number;
    to = end;
    next = end;
    if (digits <= 15) {
        const tens = [_]f64{ 1, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15 };
        value = @as(f64, @floatFromInt(n)) / tens[after];
        if (source[i] == '-') value = -value;
    } else value = std.fmt.parseFloat(f64, source[i..end]) catch return fail("malformed number");
}

/// Goes past a sign that must be here.
pub fn expect(sign: i64) void {
    if (failed) return;
    if (kind == .sign and code == sign) return step();
    failFound(&.{ '\'', @intCast(sign), '\'' });
}

/// True, going past it, when `sign` ends the list being read.
pub fn closes(sign: i64) bool {
    if (failed) return true;
    if (kind == .sign and code == sign) {
        step();
        return true;
    }
    if (kind != .end) return false;
    var what = "expected '?' before the end of the file".*;
    what[10] = @intCast(sign);
    fail(&what);
    return true;
}

/// Goes past a word that must be here, and gives its number.
pub fn word() i64 {
    if (failed) return 0;
    if (kind != .word) {
        failFound("a name");
        return 0;
    }
    const is = code;
    word_from = from;
    word_to = to;
    step();
    return is;
}

/// The word that `word` read last, for messages.
pub fn lastWord() []const u8 {
    return source[word_from..word_to];
}

/// Forgets the numbers read so far.
pub fn fresh() void {
    count = 0;
}

pub fn number() f64 {
    if (failed) return 0;
    var v = value;
    var what: u8 = 0;
    if (kind != .number) {
        const width = kind == .word and code == SCREEN_WIDTH and screen[0] > 0;
        const height = kind == .word and code == SCREEN_HEIGHT and screen[1] > 0;
        if (!width and !height) {
            failFound("a number");
            return 0;
        }
        what = if (width) 1 else 2;
        v = @floatFromInt(screen[what - 1]);
    }
    if (!(v >= -limit and v <= limit)) {
        fail("number out of range");
        return 0;
    }
    if (count < numbers.len) {
        numbers[count] = v;
        follows[count] = what;
        count += 1;
    }
    step();
    return v;
}

/// "(n, n, ...)" with exactly `n` numbers; a trailing comma is allowed. False if that
/// is not here.
pub fn list(n: i64) bool {
    expect('(');
    var i: i64 = 0;
    while (i < n) : (i += 1) {
        if (i > 0) expect(',');
        _ = number();
    }
    if (kind == .sign and code == ',') step();
    expect(')');
    return !failed;
}

pub fn numberAt(i: i64) f64 {
    return numbers[@intCast(i)];
}

pub fn followsAt(i: i64) i64 {
    return follows[@intCast(i)];
}

/// How many numbers were read since `fresh`.
pub fn numbersRead() i64 {
    return @intCast(count);
}

pub fn followsAny() bool {
    for (follows[0..count]) |f| if (f != 0) return true;
    return false;
}

/// The number the parser is at, if it is whole and from 0 to `most`, or -1.
pub fn wholeHere(most: i64) i64 {
    var n: i64 = 0;
    for (here()) |b| {
        if (!isDigit(b)) return -1;
        n = n * 10 + (b - '0');
        if (n > most) return -1;
    }
    return n;
}
