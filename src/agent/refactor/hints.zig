//! 类型提示（inlay hints）：读代码时向语言服务器要推断出来的类型、参数名，插进源码（`const id⟨: u32⟩ = …`、`get(⟨index:⟩ i)`），
//! 像 IDE 里那样一眼看到推断的结果。read_many 的 hints 用它（同 Rust 版 mat 的 refactor/hints.rs）。
//!
//! 不为它等语言服务器起来：没开着就在后台起一个，这次先不给（说明原因），下次再要就有了；
//! rust-analyzer 建索引时最多等 3 秒，zls 加载构建配置最多等 5 秒，给出来的可能不全。
const std = @import("std");
const Allocator = std.mem.Allocator;
const tool = @import("../tool.zig");
const lsp = @import("lsp.zig");
const get = lsp.get;
const str = lsp.str;

/// 一处提示：UTF-16 列和插进去的文字
pub const Hint = struct { col: u32, text: []const u8 };
pub const Map = std.AutoHashMapUnmanaged(u32, std.ArrayList(Hint));

/// 文件第 start–end 行（从 1 起）的提示，按行号（从 1 起）放；拿不到时返回 null、why 里是原因
pub fn inlayHints(ctx: *tool.Ctx, path: []const u8, start: u32, end: u32, why: *[]const u8) ?Map {
    const a = ctx.arena;
    const lang = lsp.Lang.of(path) orelse {
        why.* = "只有 TS/JS、Rust 和 Zig 文件有类型提示";
        return null;
    };
    const servers = ctx.service(lsp.Servers);
    const server = servers.running(a, lang, path) orelse {
        servers.warmUp(lang, path);
        why.* = a.print("{s} 刚开始启动，这次没有；过一会儿再读就有", .{lang.name()}) catch "";
        return null;
    };
    const provider = get(server.caps, "inlayHintProvider");
    if (provider == .null or (provider == .bool and !provider.bool)) {
        why.* = a.print("{s} 不给类型提示", .{lang.name()}) catch "";
        return null;
    }
    server.syncDisk();
    server.waitReady(3000);
    const doc = server.open(a, path) catch {
        why.* = "读不了文件";
        return null;
    };
    defer server.close(doc);
    server.settle(5000);
    var req_why: []const u8 = "";
    const result = server.requestWhy(a, "textDocument/inlayHint", .{
        .textDocument = .{ .uri = doc.uri },
        .range = .{ .start = .{ .line = start -| 1, .character = 0 }, .end = .{ .line = end, .character = 0 } },
    }, 15_000, &req_why) catch {
        why.* = req_why;
        return null;
    };
    var out: Map = .empty;
    for (lsp.items(result)) |hint| {
        const line = lsp.int(get(get(hint, "position"), "line")) + 1;
        const col = lsp.int(get(get(hint, "position"), "character"));
        const label_v = get(hint, "label");
        var label_buf: std.ArrayList(u8) = .empty;
        if (label_v == .string) {
            label_buf.appendSlice(a, label_v.string) catch continue;
        } else for (lsp.items(label_v)) |part| label_buf.appendSlice(a, str(get(part, "value")) orelse "") catch continue;
        const label = std.mem.trim(u8, label_buf.items, " ");
        if (label.len == 0) continue;
        // 类型提示（`: T`）紧跟在名字后面：TS 给的左边留空会写成 `tip ⟨: T⟩`
        const left = lsp.isTrue(get(hint, "paddingLeft")) and !std.mem.startsWith(u8, label, ":");
        const right = lsp.isTrue(get(hint, "paddingRight"));
        const text = a.print("{s}⟨{s}⟩{s}", .{ if (left) " " else "", label, if (right) " " else "" }) catch continue;
        const gop = out.getOrPut(a, line) catch continue;
        if (!gop.found_existing) gop.value_ptr.* = .empty;
        gop.value_ptr.append(a, .{ .col = col, .text = text }) catch {};
    }
    return out;
}

/// 把提示插进一行（按 UTF-16 列；超出行尾的接在末尾）
pub fn insertHints(a: Allocator, line: []const u8, hints: []const Hint) Allocator.Error![]const u8 {
    const sorted = try a.dupe(Hint, hints);
    std.mem.sort(Hint, sorted, {}, struct {
        fn lt(_: void, x: Hint, y: Hint) bool {
            return x.col < y.col;
        }
    }.lt);
    var out: std.ArrayList(u8) = .empty;
    var units: u32 = 0;
    var next: usize = 0;
    var it: std.unicode.Utf8Iterator = .{ .bytes = line, .i = 0 };
    while (true) {
        const at = it.i;
        const c = it.nextCodepoint() orelse break;
        while (next < sorted.len and sorted[next].col <= units) : (next += 1) try out.appendSlice(a, sorted[next].text);
        try out.appendSlice(a, line[at..it.i]);
        units += if (c >= 0x10000) 2 else 1;
    }
    for (sorted[next..]) |h| try out.appendSlice(a, h.text);
    return out.items;
}

test "类型提示：真起 zls，推断的类型插进源码" {
    var f: tool.Fixture = undefined;
    try f.init();
    defer f.deinit();
    const ctx = &f.ctx;
    try f.write("build.zig", "const std = @import(\"std\");\npub fn build(b: *std.Build) void {\n    const exe = b.addExecutable(.{ .name = \"x\", .root_module = b.createModule(.{ .root_source_file = b.path(\"main.zig\"), .target = b.graph.host }) });\n    b.installArtifact(exe);\n}\n");
    try f.write("main.zig", "fn seven() u32 {\n    return 7;\n}\npub fn main() void {\n    const n = seven();\n    _ = n;\n}\n");
    const p = try std.Io.Dir.path.join(ctx.arena, &.{ ctx.ws.root, "main.zig" });
    var why: []const u8 = "";
    _ = ctx.service(lsp.Servers).get(ctx.arena, .zig, p, &why) orelse return error.SkipZigTest;
    const m = inlayHints(ctx, p, 1, 7, &why) orelse {
        std.debug.print("{s}\n", .{why});
        return error.NoHints;
    };
    const line5 = m.get(5) orelse return error.NoHintOnLine5;
    const shown = try insertHints(ctx.arena, "    const n = seven();", line5.items);
    try std.testing.expectEqualStrings("    const n⟨: u32⟩ = seven();", shown);
}

test "类型提示按 UTF-16 列插进去，超出行尾的接在末尾" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("let 名⟨: String⟩ = f(⟨x:⟩ 1);", try insertHints(a, "let 名 = f(1);", &.{ .{ .col = 5, .text = "⟨: String⟩" }, .{ .col = 10, .text = "⟨x:⟩ " } }));
    try std.testing.expectEqualStrings("ab⟨!⟩", try insertHints(a, "ab", &.{.{ .col = 9, .text = "⟨!⟩" }}));
}
