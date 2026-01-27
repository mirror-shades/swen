const std = @import("std");
const types = @import("./types.zig");

pub const Scene = struct {
    allocator: std.mem.Allocator,
    next_id: u64,
    nodes: std.AutoHashMap(types.NodeId, Node),

    pub const Node = struct {
        owner: types.Owner,
        parent: ?types.NodeId,
        data: NodeData,
        children: std.ArrayList(types.NodeId),
    };

    pub const NodeData = union(enum) {
        rect: Rect,
        text: Text,
        transform: Transform,
    };

    pub const Rect = struct {
        id: ?[]const u8,
        size: types.Vector,
        position: ?types.Vector,
        local_position: types.Vector,
        background: ?types.Color,
    };

    pub const Transform = struct {
        id: ?[]const u8,
        position: ?types.Vector,
        local_position: types.Vector,
        matrix: ?types.Matrix,
    };

    pub const Text = struct {
        id: ?[]const u8,
        body: []const u8,
        color: types.Color,
        position: ?types.Vector,
        local_position: types.Vector,
        text_size: ?u16,
    };

    pub fn init(allocator: std.mem.Allocator) Scene {
        return .{
            .allocator = allocator,
            .next_id = 1,
            .nodes = std.AutoHashMap(types.NodeId, Node).init(allocator),
        };
    }

    pub fn deinit(self: *Scene) void {
        var it = self.nodes.valueIterator();
        while (it.next()) |node| {
            node.children.deinit(self.allocator);
        }
        self.nodes.deinit();
    }

    pub fn create(self: *Scene, owner: types.Owner, data: NodeData) !types.NodeId {
        const id = types.NodeId.fromInt(self.next_id);
        self.next_id += 1;
        try self.nodes.put(id, .{
            .owner = owner,
            .parent = null,
            .data = data,
            .children = .empty,
        });
        return id;
    }

    pub fn get(self: *Scene, id: types.NodeId) ?*Node {
        return self.nodes.getPtr(id);
    }

    pub fn getConst(self: *const Scene, id: types.NodeId) ?*const Node {
        return self.nodes.getPtr(id);
    }

    pub fn attachChild(self: *Scene, actor: types.Owner, parent_id: types.NodeId, child_id: types.NodeId) !void {
        const parent = self.nodes.getPtr(parent_id) orelse return error.UnknownNode;
        const child = self.nodes.getPtr(child_id) orelse return error.UnknownNode;

        if (parent.owner != actor or child.owner != actor) return error.PermissionDenied;
        if (child.parent != null) return error.AlreadyHasParent;
        try parent.children.append(self.allocator, child_id);
        child.parent = parent_id;
    }

    pub fn detachChild(self: *Scene, actor: types.Owner, parent_id: types.NodeId, child_id: types.NodeId) !void {
        const parent = self.nodes.getPtr(parent_id) orelse return error.UnknownNode;
        const child = self.nodes.getPtr(child_id) orelse return error.UnknownNode;
        if (parent.owner != actor or child.owner != actor) return error.PermissionDenied;
        if (child.parent == null or child.parent.? != parent_id) return error.NotAChild;

        var idx: usize = 0;
        while (idx < parent.children.items.len) : (idx += 1) {
            if (parent.children.items[idx] == child_id) {
                _ = parent.children.orderedRemove(idx);
                break;
            }
        } else {
            return error.NotAChild;
        }

        child.parent = null;
    }

    pub fn importNodeTree(
        self: *Scene,
        owner: types.Owner,
        node: types.Node,
        parent: ?types.NodeId,
    ) !types.NodeId {
        const new_id = switch (node) {
            .rect => |r| try self.create(owner, .{ .rect = .{
                .id = r.id,
                .size = r.size,
                .position = r.position,
                .local_position = r.local_position,
                .background = r.background,
            } }),
            .transform => |t| try self.create(owner, .{ .transform = .{
                .id = t.id,
                .position = t.position,
                .local_position = t.local_position,
                .matrix = t.matrix,
            } }),
            .text => |t| try self.create(owner, .{ .text = .{
                .id = t.id,
                .body = t.body,
                .color = t.color,
                .position = t.position,
                .local_position = t.local_position,
                .text_size = t.text_size,
            } }),
        };

        if (parent) |parent_id| {
            try self.attachChild(owner, parent_id, new_id);
        }

        switch (node) {
            .rect => |r| if (r.children) |children| {
                for (children) |child| {
                    _ = try self.importNodeTree(owner, child, new_id);
                }
            },
            .transform => |t| if (t.children) |children| {
                for (children) |child| {
                    _ = try self.importNodeTree(owner, child, new_id);
                }
            },
            else => {},
        }

        return new_id;
    }

    pub fn importRoots(self: *Scene, owner: types.Owner, roots: []const types.Node) ![]types.NodeId {
        var ids = try std.ArrayList(types.NodeId).initCapacity(self.allocator, roots.len);
        errdefer ids.deinit(self.allocator);
        for (roots) |node| {
            const id = try self.importNodeTree(owner, node, null);
            ids.appendAssumeCapacity(id);
        }
        return ids.toOwnedSlice(self.allocator);
    }
};
