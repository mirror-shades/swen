//! Messages between Swen and its apps, over a Unix socket. Both sides use this
//! file: Swen has a peer for every app, an app has one, Swen, as peer 0.
//!
//! A message is its length, its type, and that many bytes. This file knows
//! nothing of what they mean (see protocol.doxa). All its memory is fixed:
//! two buffers for each peer, given back when it goes.

const std = @import("std");

const PEERS = 256;
const HEADER = 8;
const LARGEST = 1024 * 1024;
/// What an app may leave unread before it is cut off.
const UNREAD = LARGEST;
/// What a buffer keeps in memory once it is empty.
const KEPT = 64 * 1024;
const GONE = -1;

const Peer = struct {
    fd: c_int = -1,
    owner: i64 = 0,
    version: i64 = 0,
    /// Received and not yet taken: in[start..have]. The message being read is
    /// the first `current` bytes of it.
    in: []u8 = &.{},
    start: usize = 0,
    have: usize = 0,
    current: usize = 0,
    readable: bool = false,
    broken: bool = false,
    /// How far the buffers have been written since they were last trimmed.
    in_peak: usize = 0,
    out_peak: usize = 0,
    out: []u8 = &.{},
    waiting: usize = 0,
    /// The last batch applied and not yet reported as shown.
    applied: i64 = -1,
};

var peers = [_]Peer{.{}} ** PEERS;
var loop = Peer{};
var listener: c_int = -1;
var knocking = false;
/// Owners are never used twice, so nothing left of one app can pass to another.
/// The first is GUEST in scene.doxa.
var next_owner: i64 = 1000000;
var serving = false;
var path_buffer: [108]u8 = [_]u8{0} ** 108;

// The message being taken apart, and the one being put together.
var reading: []const u8 = &.{};
var bad = false;
var writing: ?*Peer = null;
var write_start: usize = 0;

// ---- C, declared here because translate-c cannot express these headers

const Address = extern struct { family: u16, path: [108]u8 };
const Wait = extern struct { fd: c_int, events: c_short, revents: c_short };
const Credentials = extern struct { pid: i32, uid: u32, gid: u32 };
extern "c" fn socket(c_int, c_int, c_int) c_int;
extern "c" fn bind(c_int, *const Address, c_uint) c_int;
extern "c" fn connect(c_int, *const Address, c_uint) c_int;
extern "c" fn listen(c_int, c_int) c_int;
extern "c" fn accept4(c_int, ?*anyopaque, ?*c_uint, c_int) c_int;
extern "c" fn getsockopt(c_int, c_int, c_int, *anyopaque, *c_uint) c_int;
extern "c" fn recv(c_int, [*]u8, usize, c_int) isize;
extern "c" fn send(c_int, [*]const u8, usize, c_int) isize;
extern "c" fn ppoll([*]Wait, c_ulong, ?*const [2]c_long, ?*const Signals) c_int;
extern "c" fn sigemptyset(*Signals) c_int;
extern "c" fn sigaddset(*Signals, c_int) c_int;
extern "c" fn pthread_sigmask(c_int, *const Signals, ?*Signals) c_int;
extern "c" fn unlink([*:0]const u8) c_int;
extern "c" fn chmod([*:0]const u8, c_uint) c_int;
extern "c" fn close(c_int) c_int;
extern "c" fn madvise(*anyopaque, usize, c_int) c_int;
extern "c" fn getuid() c_uint;
extern "c" fn socketpair(c_int, c_int, c_int, *[2]c_int) c_int;
extern "c" fn fork() c_int;
extern "c" fn waitpid(c_int, ?*c_int, c_int) c_int;
extern "c" fn setsid() c_int;
extern "c" fn open([*:0]const u8, c_int, ...) c_int;
extern "c" fn dup2(c_int, c_int) c_int;
extern "c" fn fcntl(c_int, c_int, ...) c_int;
extern "c" fn close_range(c_uint, c_uint, c_int) c_int;
extern "c" var environ: [*:null]?[*:0]const u8;
extern "c" fn unsetenv([*:0]const u8) c_int;
extern "c" fn execve([*:0]const u8, [*:null]const ?[*:0]const u8, [*:null]const ?[*:0]const u8) c_int;
extern "c" fn execvp([*:0]const u8, [*:null]const ?[*:0]const u8) c_int;
extern "c" fn _exit(c_int) noreturn;
extern "c" fn getenv([*:0]const u8) ?[*:0]const u8;
extern "c" fn __errno_location() *c_int;

const UNIX = 1;
const STREAM = 1 | 0o2000000; // closed in programs this one starts
const NONBLOCK = 0o4000;
const NOSIGNAL = 0x4000;
const IN = 1;
const OUT = 4;
const EINTR = 4;
const EAGAIN = 11;

/// `SWEN_SOCKET`, or `swen-<n>` where the user's other sockets are.
fn address(n: u8) ?Address {
    var a = Address{ .family = UNIX, .path = [_]u8{0} ** 108 };
    if (getenv("SWEN_SOCKET")) |p| {
        const given = std.mem.span(p);
        if (given.len == 0 or given.len >= a.path.len) return null;
        @memcpy(a.path[0..given.len], given);
        return a;
    }
    const dir = std.mem.span(getenv("XDG_RUNTIME_DIR") orelse return null);
    const name = "/swen-";
    if (dir.len == 0 or dir.len + name.len + 1 >= a.path.len) return null;
    @memcpy(a.path[0..dir.len], dir);
    @memcpy(a.path[dir.len..][0..name.len], name);
    a.path[dir.len + name.len] = '0' + n;
    return a;
}

// ---- connecting

/// Starts taking apps, on the first free name. False if there is none.
pub fn serve() bool {
    var n: u8 = 0;
    while (n < 10) : (n += 1) {
        const a = address(n) orelse return false;
        const s = socket(UNIX, STREAM | NONBLOCK, 0);
        if (s < 0) return false;
        const file: [*:0]const u8 = @ptrCast(&a.path);
        if (bind(s, &a, @sizeOf(Address)) != 0) {
            // Someone's, or left by a Swen that crashed: only the latter
            // refuses a connection.
            const probe = socket(UNIX, STREAM | NONBLOCK, 0);
            const refused = connect(probe, &a, @sizeOf(Address)) != 0 and __errno_location().* == 111;
            _ = close(probe);
            if (!refused or unlink(file) != 0 or bind(s, &a, @sizeOf(Address)) != 0) {
                _ = close(s);
                continue;
            }
        }
        _ = chmod(file, 0o600);
        if (listen(s, 16) != 0) {
            _ = close(s);
            _ = unlink(file);
            return false;
        }
        listener = s;
        path_buffer = a.path;
        serving = true;
        return true;
    }
    return false;
}

/// Where apps connect.
pub fn servedAt() []const u8 {
    return std.mem.sliceTo(&path_buffer, 0);
}

/// Connects an app to Swen, as peer 0.
pub fn join() bool {
    if (getenv("SWEN_FD")) |given| {
        const fd = std.fmt.parseInt(c_int, std.mem.span(given), 10) catch return false;
        // For this program alone, not for those it starts.
        _ = unsetenv("SWEN_FD");
        if (fd < 3 or fcntl(fd, 2, @as(c_int, 1)) != 0) return false;
        return seat(&peers[0], fd);
    }
    const a = address(0) orelse return false;
    const s = socket(UNIX, STREAM, 0);
    if (s < 0) return false;
    if (connect(s, &a, @sizeOf(Address)) != 0 or !seat(&peers[0], s)) {
        _ = close(s);
        return false;
    }
    return true;
}

pub fn stop() void {
    for (0..PEERS) |i| release(@intCast(i));
    if (listener >= 0) {
        _ = close(listener);
        _ = unlink(@ptrCast(&path_buffer));
    }
    listener = -1;
}

/// Gives a connection a place and its buffers. They cost memory only as far as
/// they are used.
fn seat(p: *Peer, fd: c_int) bool {
    const in = std.heap.page_allocator.alloc(u8, HEADER + LARGEST) catch return false;
    const out = std.heap.page_allocator.alloc(u8, HEADER + LARGEST) catch {
        std.heap.page_allocator.free(in);
        return false;
    };
    p.* = .{ .fd = fd, .in = in, .out = out, .owner = next_owner };
    next_owner += 1;
    return true;
}

/// Takes everyone who has knocked. With no place left they are turned away.
pub fn admit() void {
    if (!knocking) return;
    knocking = false;
    while (true) {
        const fd = accept4(listener, null, null, 0o2000000 | NONBLOCK);
        if (fd < 0) return;
        var who: Credentials = undefined;
        var size: c_uint = @sizeOf(Credentials);
        const known = getsockopt(fd, 1, 17, &who, &size) == 0 and who.uid == getuid();
        const place = if (known) freePlace() else null;
        if (place == null or !seat(place.?, fd)) _ = close(fd);
    }
}

/// Whether a peer reads what it is sent well enough to be told of things it can
/// miss, such as the pointer's way.
pub fn keepsUp(i: i64) bool {
    const p = &peers[@intCast(i)];
    return p.fd >= 0 and p.waiting < KEPT;
}

/// Starts a program that is connected from its birth, over a socket nobody else
/// can reach. Returns its owner number, or 0.
pub fn launch(program: []const u8) i64 {
    if (program.len == 0 or program.len >= 4096) return 0;
    var path: [4096]u8 = [_]u8{0} ** 4096;
    @memcpy(path[0..program.len], program);
    const file: [*:0]const u8 = @ptrCast(&path);
    // Put together before the fork: SDL has threads, and one of them may hold the
    // allocator's lock at that moment, for good in the child.
    var count: usize = 0;
    while (environ[count] != null) count += 1;
    const env = std.heap.page_allocator.allocSentinel(?[*:0]const u8, count + 1, null) catch return 0;
    defer std.heap.page_allocator.free(env);
    var kept: usize = 0;
    for (environ[0..count]) |given| {
        if (std.mem.startsWith(u8, std.mem.span(given.?), "SWEN_FD=")) continue;
        env[kept] = given;
        kept += 1;
    }
    env[kept] = "SWEN_FD=3";
    for (env[kept + 1 ..]) |*rest| rest.* = null;
    const place = freePlace() orelse return 0;
    var ends: [2]c_int = undefined;
    if (socketpair(UNIX, STREAM, 0, &ends) != 0) return 0;
    const child = fork();
    if (child == 0) {
        // Only the program's own child stays, so nobody has to wait for it.
        if (fork() != 0) _exit(0);
        _ = setsid();
        letSignals();
        const nowhere = open("/dev/null", 0);
        if (nowhere > 0) _ = dup2(nowhere, 0);
        // As fd 3 it stays open in the program, and nothing else of Swen's does.
        if (ends[1] == 3) _ = fcntl(3, 2, @as(c_int, 0)) else _ = dup2(ends[1], 3);
        _ = close_range(4, ~@as(c_uint, 0), 0);
        var args = [_:null]?[*:0]const u8{file};
        _ = execve(file, &args, env.ptr);
        _exit(127);
    }
    _ = close(ends[1]);
    if (child > 0) _ = waitpid(child, null, 0);
    _ = fcntl(ends[0], 4, @as(c_int, NONBLOCK | 2));
    if (child < 0 or !seat(place, ends[0])) {
        _ = close(ends[0]);
        return 0;
    }
    return place.owner;
}

/// Starts a program that has nothing to do with this one any more, for a launcher.
/// It is found through PATH, and no shell reads its name.
pub fn start(program: []const u8) bool {
    if (program.len == 0 or program.len >= 4096) return false;
    var path: [4096]u8 = [_]u8{0} ** 4096;
    @memcpy(path[0..program.len], program);
    const file: [*:0]const u8 = @ptrCast(&path);
    const child = fork();
    if (child == 0) {
        if (fork() != 0) _exit(0);
        _ = setsid();
        letSignals();
        _ = close_range(3, ~@as(c_uint, 0), 0);
        var args = [_:null]?[*:0]const u8{file};
        _ = execvp(file, &args);
        _exit(127);
    }
    if (child > 0) _ = waitpid(child, null, 0);
    return child > 0;
}

fn freePlace() ?*Peer {
    for (&peers) |*p| if (p.fd < 0) return p;
    return null;
}

/// One more than the last peer there is.
pub fn places() i64 {
    var n: usize = PEERS;
    while (n > 0 and peers[n - 1].fd < 0) n -= 1;
    return @intCast(n);
}

/// The scene owner number of a peer's nodes.
pub fn owner(i: i64) i64 {
    return peers[@intCast(i)].owner;
}

pub fn setVersion(i: i64, v: i64) void {
    peers[@intCast(i)].version = v;
}

pub fn versionOf(i: i64) i64 {
    return peers[@intCast(i)].version;
}

/// The peer with this owner number, or -1.
pub fn peerOf(number: i64) i64 {
    for (&peers, 0..) |*p, i| if (p.fd >= 0 and p.owner == number) return @intCast(i);
    return -1;
}

/// Ends a connection and gives its memory back.
pub fn release(i: i64) void {
    const p = &peers[@intCast(i)];
    if (p.fd < 0) return;
    _ = close(p.fd);
    std.heap.page_allocator.free(p.in);
    std.heap.page_allocator.free(p.out);
    p.* = .{};
}

// ---- receiving

fn word(b: []const u8) u32 {
    return std.mem.readInt(u32, b[0..4], .little);
}

/// Whether a message, or the news that the peer is gone, is there to be taken.
fn ready(p: *const Peer) bool {
    if (p.fd < 0) return false;
    if (p.broken) return true;
    const rest = p.in[p.start + p.current .. p.have];
    if (rest.len < HEADER) return false;
    const size = word(rest);
    return size > LARGEST or rest.len >= HEADER + @as(usize, size);
}

/// The size of the peer's next message, or 0 if none has arrived whole. The one
/// before it is forgotten.
pub fn nextSize(i: i64) i64 {
    const p = &peers[@intCast(i)];
    if (p.fd < 0) return 0;
    advance(p);
    return if (!p.broken and ready(p)) word(p.in[p.start..]) else 0;
}

/// Takes the peer's next message and returns its type, 0 if none has arrived,
/// or -1 if the connection is over. The one before it is forgotten.
pub fn receive(i: i64) i64 {
    const p = &peers[@intCast(i)];
    if (p.fd < 0) return 0;
    advance(p);
    if (p.broken) return GONE;
    if (!ready(p)) return 0;
    const size = word(p.in[p.start..]);
    if (size > LARGEST) return GONE;
    const kind = word(p.in[p.start + 4 ..]);
    p.current = HEADER + @as(usize, size);
    reading = p.in[p.start + HEADER ..][0..size];
    bad = false;
    return if (kind == 0) GONE else kind;
}

/// Leaves the message that was read, and receives more if the next is not all there.
fn advance(p: *Peer) void {
    p.start += p.current;
    p.current = 0;
    if (p.start == p.have) {
        p.start = 0;
        p.have = 0;
        trim(p.in, &p.in_peak);
    }
    if (!ready(p) and p.readable) fill(p);
}

/// Gives back what one large message made an empty buffer take.
fn trim(buffer: []u8, peak: *usize) void {
    if (peak.* > KEPT) _ = madvise(buffer.ptr + KEPT, buffer.len - KEPT, 4);
    peak.* = 0;
}

fn fill(p: *Peer) void {
    p.readable = false;
    if (p.start > 0) {
        std.mem.copyForwards(u8, p.in, p.in[p.start..p.have]);
        p.have -= p.start;
        p.start = 0;
    }
    const n = recv(p.fd, p.in.ptr + p.have, p.in.len - p.have, NOSIGNAL | 0x40);
    if (n > 0) {
        p.have += @intCast(n);
        p.in_peak = @max(p.in_peak, p.have);
    } else if (n == 0) {
        p.broken = true;
    } else {
        const e = __errno_location().*;
        if (e != EAGAIN and e != EINTR) p.broken = true;
    }
}

fn take(n: usize) ?[]const u8 {
    if (bad or n > reading.len) {
        bad = true;
        return null;
    }
    defer reading = reading[n..];
    return reading[0..n];
}

pub fn takeInt() i64 {
    const b = take(4) orelse return 0;
    return std.mem.readInt(i32, b[0..4], .little);
}

/// A color: 32 bits without a sign.
pub fn takeColor() i64 {
    return word(take(4) orelse return 0);
}

pub fn takeFloat() f64 {
    const b = take(8) orelse return 0;
    return @bitCast(std.mem.readInt(u64, b[0..8], .little));
}

/// Borrowed from the buffer: good until the peer's next message is taken.
pub fn takeText() []const u8 {
    const size = word(take(4) orelse return "");
    return take(size) orelse "";
}

/// Whether the message was exactly as long as what was taken from it.
pub fn takenWhole() bool {
    return !bad and reading.len == 0;
}

/// Whether something was taken that was not there.
pub fn spoiled() bool {
    return bad;
}

/// Gives up on the message: what it says makes no sense.
pub fn spoil() void {
    bad = true;
}

// ---- sending

/// Starts a message to a peer; put what it holds, then `finish`.
pub fn begin(i: i64, kind: i64) void {
    const p = &peers[@intCast(i)];
    writing = null;
    if (p.fd < 0 or p.broken) return;
    // An app may wait for Swen, but Swen for no app.
    if (!serving) flush(p, true);
    writing = p;
    write_start = p.waiting;
    put(&[_]u8{0} ** 4);
    putInt(kind);
}

/// Starts a message to this same program, for trying ops without a connection.
/// Between `begin` and `finish` for others, `compose` and `reread` stand here.
pub fn compose() bool {
    if (loop.out.len == 0) loop.out = std.heap.page_allocator.alloc(u8, 16 * LARGEST) catch return false;
    loop.waiting = 0;
    loop.broken = false;
    writing = &loop;
    return true;
}

/// Makes what was composed the message being read. False if it was too long.
pub fn reread() bool {
    writing = null;
    reading = loop.out[0..loop.waiting];
    bad = false;
    return !loop.broken;
}

fn put(bytes: []const u8) void {
    const p = writing orelse return;
    const room = if (serving) UNREAD else p.out.len;
    if (bytes.len > room - @min(room, p.waiting)) {
        // Swen gives up on an app that does not read. An app's message was
        // over the limit, and Swen would refuse it.
        p.broken = true;
        writing = null;
        return;
    }
    @memcpy(p.out[p.waiting..][0..bytes.len], bytes);
    p.waiting += bytes.len;
    p.out_peak = @max(p.out_peak, p.waiting);
}

pub fn putInt(v: i64) void {
    var b: [4]u8 = undefined;
    std.mem.writeInt(u32, &b, @truncate(@as(u64, @bitCast(v))), .little);
    put(&b);
}

pub fn putFloat(v: f64) void {
    var b: [8]u8 = undefined;
    std.mem.writeInt(u64, &b, @bitCast(v), .little);
    put(&b);
}

pub fn putText(text: []const u8) void {
    putInt(@intCast(text.len));
    put(text);
}

/// The first part of a text that may be any length.
pub fn putSome(text: []const u8) void {
    putText(text[0..@min(text.len, 200)]);
}

pub fn finish() void {
    const p = writing orelse return;
    writing = null;
    std.mem.writeInt(u32, p.out[write_start..][0..4], @intCast(p.waiting - write_start - HEADER), .little);
    flush(p, !serving);
}

fn flush(p: *Peer, patient: bool) void {
    var sent: usize = 0;
    while (sent < p.waiting) {
        const n = send(p.fd, p.out.ptr + sent, p.waiting - sent, NOSIGNAL | @as(c_int, if (patient) 0 else 0x40));
        if (n > 0) {
            sent += @intCast(n);
            continue;
        }
        const e = __errno_location().*;
        if (n < 0 and e == EINTR) continue;
        if (n == 0 or e != EAGAIN) p.broken = true;
        break;
    }
    // A full socket can stay full for thousands of events. Only move the
    // unsent tail when a write actually made room at the front.
    if (sent == 0) return;
    if (sent < p.waiting) std.mem.copyForwards(u8, p.out, p.out[sent..p.waiting]);
    p.waiting -= sent;
    if (p.waiting == 0) trim(p.out, &p.out_peak);
}

// ---- batches on their way to the screen

pub fn applied(i: i64, number: i64) void {
    peers[@intCast(i)].applied = number;
}

/// The batch to report as shown to a peer, or -1. Asking forgets it.
pub fn takeApplied(i: i64) i64 {
    const p = &peers[@intCast(i)];
    if (p.fd < 0) return -1;
    defer p.applied = -1;
    return p.applied;
}

// ---- waiting

/// The C library's sigset_t.
const Signals = [16]c_ulong;
const SIG_BLOCK = 0;
const SIG_SETMASK = 2;
var stop_signals: Signals = undefined;
/// What is let through while asleep, once `holdSignals` was called.
var asleep: Signals = undefined;
var holding = false;

/// From here on, the signals to stop only come in during `sleep`. One that came just
/// before it would otherwise be noted after the last look and wake nobody. For the
/// main thread, before there are others.
pub fn holdSignals() void {
    _ = sigemptyset(&stop_signals);
    _ = sigaddset(&stop_signals, 2);
    _ = sigaddset(&stop_signals, 15);
    holding = pthread_sigmask(SIG_BLOCK, &stop_signals, &asleep) == 0;
}

/// For a program that is about to be started, which would inherit the mask.
fn letSignals() void {
    if (holding) _ = pthread_sigmask(SIG_SETMASK, &asleep, null);
}

/// `poll`, with the signals let in.
fn pollOpen(w: [*]Wait, n: usize, ms: i64) c_int {
    const time: [2]c_long = .{ @intCast(@divTrunc(@max(ms, 0), 1000)), @intCast(@rem(@max(ms, 0), 1000) * 1000000) };
    const got = ppoll(w, n, if (ms < 0) null else &time, if (holding) &asleep else null);
    // With something to read, it returns without letting any in.
    if (got > 0 and holding) {
        letSignals();
        _ = pthread_sigmask(SIG_BLOCK, &stop_signals, null);
    }
    return got;
}

/// Sleeps until a message can be taken, someone knocks, `display` has something
/// or `ms` have passed; for good if `ms` is negative. A `display` of -1 is none.
pub fn sleep(display: i64, ms: i64) void {
    // With a message left to take there is no sleep, but still a look at the
    // others: a peer that always has one must not hide them.
    var limit = ms;
    for (&peers) |*p| if (ready(p)) {
        limit = 0;
    };
    var w: [PEERS + 2]Wait = undefined;
    var who: [PEERS + 2]usize = undefined;
    var n: usize = 0;
    if (display >= 0) {
        w[n] = .{ .fd = @intCast(display), .events = IN, .revents = 0 };
        who[n] = PEERS;
        n += 1;
    }
    if (listener >= 0) {
        w[n] = .{ .fd = listener, .events = IN, .revents = 0 };
        who[n] = PEERS + 1;
        n += 1;
    }
    for (&peers, 0..) |*p, i| if (p.fd >= 0) {
        w[n] = .{ .fd = p.fd, .events = @intCast(IN | @as(c_int, if (p.waiting > 0) OUT else 0)), .revents = 0 };
        who[n] = i;
        n += 1;
    };
    if (pollOpen(&w, n, limit) <= 0) return;
    for (w[0..n], who[0..n]) |x, i| {
        if (x.revents == 0 or i == PEERS) continue;
        if (i == PEERS + 1) {
            knocking = true;
            continue;
        }
        if (x.revents & OUT != 0) flush(&peers[i], false);
        // An error or a hang-up shows when reading.
        if (x.revents & ~@as(c_short, OUT) != 0) peers[i].readable = true;
    }
}
