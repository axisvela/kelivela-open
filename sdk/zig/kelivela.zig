const std = @import("std");

pub const Json = std.json.Value;
pub const Allocator = std.mem.Allocator;
pub const PROTOCOL_VERSION = "0.1.0";

pub const Response = struct { status: u16, body: []u8 };

pub const Transport = struct {
    ctx: *anyopaque,
    sendFn: *const fn (ctx: *anyopaque, method: []const u8, url: []const u8,
        headers: []const std.http.Header, body: ?[]const u8) anyerror!Response,

    pub fn send(self: Transport, method: []const u8, url: []const u8,
        headers: []const std.http.Header, body: ?[]const u8) !Response {
        return self.sendFn(self.ctx, method, url, headers, body);
    }
};

pub const Client = struct {
    allocator: Allocator,
    base: []const u8,
    token: []const u8,
    transport: ?Transport,

    pub fn init(allocator: Allocator, base_url: []const u8, token: []const u8) !Client {
        const trimmed = std.mem.trimRight(u8, base_url, "/");
        return .{
            .allocator = allocator,
            .base = try std.fmt.allocPrint(allocator, "{s}/sandbox/v1", .{trimmed}),
            .token = token,
            .transport = null,
        };
    }

    pub fn initWithTransport(allocator: Allocator, base_url: []const u8, token: []const u8,
        transport: Transport) !Client {
        var client = try init(allocator, base_url, token);
        client.transport = transport;
        return client;
    }

    pub fn request(self: *Client, method: []const u8, path: []const u8,
        body: ?Json, key: ?[]const u8) !Json {
        const url = try std.fmt.allocPrint(self.allocator, "{s}{s}", .{ self.base, path });
        defer self.allocator.free(url);
        const auth = try std.fmt.allocPrint(self.allocator, "Bearer {s}", .{self.token});
        defer self.allocator.free(auth);
        var header_buf: [2]std.http.Header = undefined;
        var count: usize = 0;
        header_buf[count] = .{ .name = "authorization", .value = auth };
        count += 1;
        if (key) |value| {
            header_buf[count] = .{ .name = "idempotency-key", .value = value };
            count += 1;
        }
        const payload = if (body) |value| try stringify(self.allocator, value) else null;
        defer if (payload) |value| self.allocator.free(value);
        const response = if (self.transport) |transport|
            try transport.send(method, url, header_buf[0..count], payload)
        else
            try defaultTransport(self.allocator, method, url, header_buf[0..count], payload);
        defer self.allocator.free(response.body);
        if (response.status < 200 or response.status >= 300) {
            const value = parse(self.allocator, response.body) catch Json{ .null = {} };
            const code = getString(value, "error", "code") orelse "UNAVAILABLE";
            const message = getString(value, "error", "message") orelse "unexpected status";
            std.debug.print("kelivela: {s}: {s}\n", .{ code, message });
            return error.KelivelaAPI;
        }
        if (std.mem.trim(u8, response.body, " \t\r\n").len == 0) return Json{ .object = .empty };
        return parse(self.allocator, response.body);
    }

    pub fn info(self: *Client) !Json {
        return self.request("GET", "/info", null, null);
    }

    pub fn createSandbox(self: *Client, key: []const u8, body: Json) !Json {
        if (key.len == 0) return error.InvalidArgument;
        return self.request("POST", "/sandboxes", body, key);
    }

    pub fn getSandbox(self: *Client, id: []const u8) !Json {
        const path = try std.fmt.allocPrint(self.allocator, "/sandboxes/{s}", .{id});
        defer self.allocator.free(path);
        return self.request("GET", path, null, null);
    }

    pub fn attachSandbox(self: *Client, id: []const u8) !Json {
        const path = try std.fmt.allocPrint(self.allocator, "/sandboxes/{s}/attach", .{id});
        defer self.allocator.free(path);
        return self.request("POST", path, null, null);
    }

    pub fn closeSandbox(self: *Client, id: []const u8, key: []const u8) !Json {
        const path = try std.fmt.allocPrint(self.allocator, "/sandboxes/{s}/close", .{id});
        defer self.allocator.free(path);
        return self.request("POST", path, null, key);
    }

    pub fn waitSandbox(self: *Client, id: []const u8, timeout_ms: u64, closed: bool) !Json {
        const deadline = std.time.milliTimestamp() + @as(i64, @intCast(timeout_ms));
        while (true) {
            const value = try self.getSandbox(id);
            const state = getString(value, "state", null) orelse "";
            const done = if (closed)
                std.mem.eql(u8, state, "closed") or std.mem.eql(u8, state, "failed") or std.mem.eql(u8, state, "cleanup_unknown")
            else
                std.mem.eql(u8, state, "ready") or std.mem.eql(u8, state, "closed") or std.mem.eql(u8, state, "failed") or std.mem.eql(u8, state, "cleanup_unknown");
            if (done) return value;
            if (std.time.milliTimestamp() >= deadline) return error.DeadlineExceeded;
            std.Thread.sleep(50 * std.time.ns_per_ms);
        }
    }

    pub fn writeFile(self: *Client, id: []const u8, path: []const u8, data: []const u8) !Json {
        const encoded = try self.allocator.alloc(u8, std.base64.standard.Encoder.calcSize(data.len));
        defer self.allocator.free(encoded);
        _ = std.base64.standard.Encoder.encode(encoded, data);
        var object = std.json.ObjectMap.empty;
        try object.put(self.allocator, "contentBase64", .{ .string = encoded });
        const target = try std.fmt.allocPrint(self.allocator, "/sandboxes/{s}/files?path={s}", .{ id, path });
        defer self.allocator.free(target);
        return self.request("PUT", target, .{ .object = object }, null);
    }

    pub fn readFile(self: *Client, id: []const u8, path: []const u8) !Json {
        const target = try std.fmt.allocPrint(self.allocator, "/sandboxes/{s}/files?path={s}", .{ id, path });
        defer self.allocator.free(target);
        return self.request("GET", target, null, null);
    }

    pub fn listEntries(self: *Client, id: []const u8, path: []const u8) !Json {
        const target = try std.fmt.allocPrint(self.allocator, "/sandboxes/{s}/entries?path={s}", .{ id, path });
        defer self.allocator.free(target);
        return self.request("GET", target, null, null);
    }

    pub fn deleteFile(self: *Client, id: []const u8, path: []const u8, recursive: bool) !void {
        const target = try std.fmt.allocPrint(self.allocator, "/sandboxes/{s}/files?path={s}{s}",
            .{ id, path, if (recursive) "&recursive=true" else "" });
        defer self.allocator.free(target);
        _ = try self.request("DELETE", target, null, null);
    }

    pub fn submitOperation(self: *Client, id: []const u8, key: []const u8, body: Json) !Json {
        const target = try std.fmt.allocPrint(self.allocator, "/sandboxes/{s}/operations", .{id});
        defer self.allocator.free(target);
        return self.request("POST", target, body, key);
    }

    pub fn waitOperation(self: *Client, id: []const u8, timeout_ms: u64) !Json {
        const target = try std.fmt.allocPrint(self.allocator, "/operations/{s}", .{id});
        defer self.allocator.free(target);
        const deadline = std.time.milliTimestamp() + @as(i64, @intCast(timeout_ms));
        while (true) {
            const value = try self.request("GET", target, null, null);
            const state = getString(value, "state", null) orelse "";
            if (std.mem.eql(u8, state, "succeeded") or std.mem.eql(u8, state, "failed") or
                std.mem.eql(u8, state, "canceled") or std.mem.eql(u8, state, "outcome_unknown")) return value;
            if (std.time.milliTimestamp() >= deadline) return error.DeadlineExceeded;
            std.Thread.sleep(50 * std.time.ns_per_ms);
        }
    }
};

pub fn parse(allocator: Allocator, text: []const u8) !Json {
    const parsed = try std.json.parseFromSlice(Json, allocator, text, .{});
    return parsed.value;
}

pub fn stringify(allocator: Allocator, value: Json) ![]u8 {
    return std.json.Stringify.valueAlloc(allocator, value, .{});
}

pub fn get(value: Json, key: []const u8) ?Json {
    return switch (value) {
        .object => |map| map.get(key),
        else => null,
    };
}

pub fn getString(value: Json, key: []const u8, nested: ?[]const u8) ?[]const u8 {
    const item = get(value, key) orelse return null;
    if (nested) |name| {
        const child = get(item, name) orelse return null;
        return switch (child) { .string => |text| text, else => null };
    }
    return switch (item) { .string => |text| text, else => null };
}

fn defaultTransport(allocator: Allocator, method: []const u8, url: []const u8,
    headers: []const std.http.Header, body: ?[]const u8) !Response {
    var client = std.http.Client{
        .allocator = allocator,
        .io = std.Io.Threaded.global_single_threaded.io(),
    };
    defer client.deinit();
    var output = std.Io.Writer.Allocating.init(allocator);
    defer output.deinit();
    const response = try client.fetch(.{
        .location = .{ .url = url },
        .method = if (std.mem.eql(u8, method, "POST")) .POST else if (std.mem.eql(u8, method, "PUT")) .PUT else if (std.mem.eql(u8, method, "DELETE")) .DELETE else .GET,
        .payload = body,
        .extra_headers = headers,
        .response_writer = &output.writer,
    });
    return .{ .status = @intFromEnum(response.status), .body = try output.toOwnedSlice() };
}
