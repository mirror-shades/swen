const std = @import("std");
const c = @cImport({ @cInclude("unistd.h"); @cInclude("stdio.h"); });

pub fn sleep(us: i64) void {
    if (us > 0) _ = c.usleep(@intCast(us));
}

pub fn mark(line: []const u8) void {
    _ = c.write(1, line.ptr, line.len);
}
