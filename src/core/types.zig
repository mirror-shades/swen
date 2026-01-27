const std = @import("std");

const helpers = @import("../utils/helpers.zig");

pub const NodeId = enum(u64) {
    invalid = 0,
    _,

    pub fn fromInt(value: u64) NodeId {
        return @enumFromInt(value);
    }

    pub fn toInt(self: NodeId) u64 {
        return @intFromEnum(self);
    }

    pub fn isValid(self: NodeId) bool {
        return self != .invalid;
    }
};

pub fn nodeIdFromStableString(id: []const u8) NodeId {
    // djb2 hash, with a high-bit tag to avoid collisions with the monotonic ids
    // we generate for anonymous nodes.
    var hash: u64 = 5381;
    for (id) |c| {
        hash = ((hash << 5) +% hash) +% c;
    }
    hash |= (@as(u64, 1) << 63);
    if (hash == 0) hash = 1;
    return NodeId.fromInt(hash);
}

pub const Owner = enum {
    system,
    desktop,
    app,
};

pub const Vector = struct { x: i32, y: i32 };
pub const Color = struct { r: u8, g: u8, b: u8, a: u8 };
pub const Matrix = struct { a: f32, b: f32, c: f32, d: f32, e: f32, f: f32 };

pub const Root = struct {
    desktop: Desktop,
    system: System,
};

pub const Desktop = struct {
    size: Vector,
    background: ?Color,
    active_workspace: ?Workspace,
    nodes: ?[]Node,
    workspaces: ?[]Workspace,
};

pub const Workspace = struct {
    id: []const u8,
};

pub const System = struct {
    apps: ?[]App,
};

pub const App = struct {
    id: []const u8,
    size: Vector,
    position: Vector,
    background: Color,
    children: []Node,
};

pub const Rect = struct {
    node_id: NodeId,
    id: ?[]const u8,
    size: Vector,
    position: ?Vector,
    local_position: Vector,
    background: ?Color,
    children: ?[]Node,
};

pub const Transform = struct {
    node_id: NodeId,
    id: ?[]const u8,
    position: ?Vector,
    local_position: Vector,
    matrix: ?Matrix,
    children: ?[]Node,
};

pub const Text = struct {
    node_id: NodeId,
    id: ?[]const u8,
    body: []const u8,
    color: Color,
    position: ?Vector,
    local_position: Vector,
    text_size: ?u16,
};

pub const Node = union(enum) {
    rect: Rect,
    text: Text,
    transform: Transform,
};

pub const Span = struct {
    line: usize,
    column: usize,
    offset: usize,
};

pub const Token = struct {
    literal: []const u8,
    tag: TokenTag,
    span: Span,
};

pub const TokenTag = enum {
    // root nodes
    root,
    desktop,
    system,

    // node types
    rect,
    text,
    wayland_surface,
    transform,
    clip,

    // properties
    app,
    nodes,
    id,
    size,
    text_size,
    position,
    background,
    body,
    color,

    // literals types
    identifier,
    string,
    int,
    float,
    boolean,
    nothing,
    array,
    object,
    matrix,

    // symbols
    rbrace,
    lbrace,
    rbracket,
    lbracket,
    rparen,
    lparen,
    comma,
    colon,
    semicolon,
    dot,

    // special
    eof,
};

fn get_tag(word: []const u8) !TokenTag {
    const first_char = word[0];
    var tag: TokenTag = .identifier;
    switch (first_char) {
        'a' => {
            if (std.mem.eql(u8, word, "app")) {
                tag = .app;
            }
        },
        'b' => {
            if (std.mem.eql(u8, word, "background")) {
                tag = .background;
            } else if (std.mem.eql(u8, word, "body")) {
                tag = .body;
            }
        },
        'c' => {
            if (std.mem.eql(u8, word, "transform")) {
                tag = .transform;
            } else if (std.mem.eql(u8, word, "clip")) {
                tag = .clip;
            } else if (std.mem.eql(u8, word, "color")) {
                tag = .color;
            }
        },
        'd' => {
            if (std.mem.eql(u8, word, "desktop")) {
                tag = .desktop;
            }
        },
        'i' => {
            if (std.mem.eql(u8, word, "id")) {
                tag = .id;
            }
        },
        'm' => {
            if (std.mem.eql(u8, word, "matrix")) {
                tag = .matrix;
            }
        },
        'n' => {
            if (std.mem.eql(u8, word, "nodes")) {
                tag = .nodes;
            }
        },
        'p' => {
            if (std.mem.eql(u8, word, "position")) {
                tag = .position;
            }
        },
        'r' => {
            if (std.mem.eql(u8, word, "root")) {
                tag = .root;
            } else if (std.mem.eql(u8, word, "rect")) {
                tag = .rect;
            }
        },
        's' => {
            if (std.mem.eql(u8, word, "system")) {
                tag = .system;
            } else if (std.mem.eql(u8, word, "size")) {
                tag = .size;
            }
        },
        'w' => {
            if (std.mem.eql(u8, word, "wayland_surface")) {
                tag = .wayland_surface;
            }
        },
        't' => {
            if (std.mem.eql(u8, word, "text")) {
                tag = .text;
            } else if (std.mem.eql(u8, word, "transform")) {
                tag = .transform;
            } else if (std.mem.eql(u8, word, "text_size")) {
                tag = .text_size;
            }
        },
        '[' => {
            tag = .lbracket;
        },
        ']' => {
            tag = .rbracket;
        },
        '{' => {
            tag = .lbrace;
        },
        '}' => {
            tag = .rbrace;
        },
        '(' => {
            tag = .lparen;
        },
        ')' => {
            tag = .rparen;
        },
        ',' => {
            tag = .comma;
        },
        ':' => {
            tag = .colon;
        },
        ';' => {
            tag = .semicolon;
        },
        '.' => {
            tag = .dot;
        },
        '"' => {
            tag = .string;
        },
        else => {
            tag = .identifier;
        },
    }
    return tag;
}

pub fn makeToken(literal: []const u8, line: usize, column: usize, offset: usize) Token {
    if (helpers.isSymbol(literal[0])) {
        return Token{
            .literal = literal,
            .tag = try get_tag(literal),
            .span = Span{
                .line = line,
                .column = column,
                .offset = offset,
            },
        };
    } else {
        const tag = try get_tag(literal);
        return Token{
            .literal = literal,
            .tag = tag,
            .span = Span{
                .line = line,
                .column = column,
                .offset = offset,
            },
        };
    }
}

pub fn makeNumberToken(line: usize, column: usize, offset: usize, potential_number: []const u8) !Token {
    const is_float = helpers.isFloat(potential_number);

    return Token{
        .literal = potential_number,
        .tag = if (is_float) .float else .int,
        .span = Span{
            .line = line,
            .column = column,
            .offset = offset,
        },
    };
}

pub const Bounds = struct {
    x: i32,
    y: i32,
    width: i32,
    height: i32,

    pub fn intersects(self: Bounds, other: Bounds) bool {
        return self.x < other.x + other.width and
            self.x + self.width > other.x and
            self.y < other.y + other.height and
            self.y + self.height > other.y;
    }

    pub fn union_(self: Bounds, other: Bounds) Bounds {
        const min_x = @min(self.x, other.x);
        const min_y = @min(self.y, other.y);
        const max_x = @max(self.x + self.width, other.x + other.width);
        const max_y = @max(self.y + self.height, other.y + other.height);
        return .{
            .x = min_x,
            .y = min_y,
            .width = max_x - min_x,
            .height = max_y - min_y,
        };
    }
};

pub const TextRef = union(enum) {
    inline_text: struct {
        data: [64]u8,
        len: u8,
    },
    interned: u32,
};

pub const Instruction = union(enum) {
    draw_rect: struct {
        node_id: NodeId,
        bounds: Bounds,
        color: Color,
        corner_radius: u16 = 0,
    },

    draw_text: struct {
        node_id: NodeId,
        bounds: Bounds,
        text: TextRef,
        color: Color,
        text_size: u16,
    },

    push_state,
    pop_state,
    set_transform: struct {
        matrix: Matrix,
    },

    begin_clip: struct {
        clip_id: NodeId,
        bounds: Bounds,
    },

    end_clip,

    begin_cache_group: struct {
        group_id: NodeId,
        bounds: Bounds,
    },

    end_cache_group,

    nop,
};
