//! 文件类型图标（对照 IntelliJ IDEA：项目树、编辑器标签页、以后的 Git 改动列表里按文件名 / 扩展名给彩色图标）。
//! 用户 2026-12-04 要求。自己定的：图形用 Lucide 的 file-* / folder-*，颜色取主题令牌（亮暗主题都跟着变；
//! 品牌色用 accent_text：图标是前景，Rider 这类主题的 accent 是按钮底色、暗底上看不清）；
//! 文件夹按 IDEA 的习惯标出源码根（src，品牌色）、测试（绿）、第三方 / 构建产物（橙，同 IDEA 的 library root / excluded）。
//! 按文件名的规则先于按扩展名的；没有对上的是普通文件图标、次要色。插件要加类型时以后做成登记表的贡献点。
const std = @import("std");
const ui = @import("ui");
const kit = @import("kit");
const L = kit.lucide;

pub const Icon = struct {
    vector: *const ui.Vector,
    color: ui.Color,
};

const Rule = struct { []const u8, *const ui.Vector, ui.Color };

/// 整个文件名（忽略大小写）
const by_name = [_]Rule{
    .{ "build.zig", &L.hammer, .chart3 },
    .{ "build.zig.zon", &L.file_cog, .chart3 },
    .{ "license", &L.file_badge, .text_muted },
    .{ "license.txt", &L.file_badge, .text_muted },
    .{ "license.md", &L.file_badge, .text_muted },
    .{ ".gitignore", &L.file_minus, .chart3 },
    .{ ".gitattributes", &L.file_cog, .chart3 },
    .{ "agents.md", &L.file_user, .info },
    .{ "claude.md", &L.file_user, .info },
};

/// 扩展名（带点、小写）
const by_ext = [_]Rule{
    .{ ".zig", &L.file_code, .chart3 },
    .{ ".zon", &L.file_braces, .chart3 },
    .{ ".md", &L.file_text, .info },
    .{ ".txt", &L.file_text, .text_muted },
    .{ ".json", &L.file_braces, .warning },
    .{ ".jsonc", &L.file_braces, .warning },
    .{ ".toml", &L.file_cog, .chart6 },
    .{ ".yaml", &L.file_cog, .chart6 },
    .{ ".yml", &L.file_cog, .chart6 },
    .{ ".xml", &L.file_code, .chart6 },
    .{ ".ts", &L.file_code, .accent_text },
    .{ ".tsx", &L.file_code, .accent_text },
    .{ ".js", &L.file_code, .warning },
    .{ ".mjs", &L.file_code, .warning },
    .{ ".rs", &L.file_code, .danger },
    .{ ".c", &L.file_code, .chart6 },
    .{ ".h", &L.file_code, .chart5 },
    .{ ".cpp", &L.file_code, .chart6 },
    .{ ".hpp", &L.file_code, .chart5 },
    .{ ".cs", &L.file_code, .chart5 },
    .{ ".py", &L.file_code, .chart2 },
    .{ ".slang", &L.file_box, .chart5 },
    .{ ".hlsl", &L.file_box, .chart5 },
    .{ ".glsl", &L.file_box, .chart5 },
    .{ ".wgsl", &L.file_box, .chart5 },
    .{ ".spv", &L.file_digit, .chart5 },
    .{ ".ps1", &L.file_terminal, .success },
    .{ ".sh", &L.file_terminal, .success },
    .{ ".bat", &L.file_terminal, .success },
    .{ ".cmd", &L.file_terminal, .success },
    .{ ".png", &L.file_image, .chart4 },
    .{ ".jpg", &L.file_image, .chart4 },
    .{ ".jpeg", &L.file_image, .chart4 },
    .{ ".bmp", &L.file_image, .chart4 },
    .{ ".svg", &L.file_image, .chart4 },
    .{ ".ico", &L.file_image, .chart4 },
    .{ ".ktx2", &L.file_image, .chart4 },
    .{ ".obj", &L.file_axis_3d, .chart7 },
    .{ ".gltf", &L.file_axis_3d, .chart7 },
    .{ ".glb", &L.file_axis_3d, .chart7 },
    .{ ".ttf", &L.file_type, .chart8 },
    .{ ".otf", &L.file_type, .chart8 },
    .{ ".wav", &L.file_music, .chart5 },
    .{ ".ogg", &L.file_music, .chart5 },
    .{ ".mp3", &L.file_music, .chart5 },
    .{ ".lock", &L.file_lock, .text_muted },
    .{ ".exe", &L.file_digit, .text_muted },
    .{ ".dll", &L.file_digit, .text_muted },
    .{ ".pdb", &L.file_digit, .text_muted },
    .{ ".zip", &L.file_archive, .text_muted },
    .{ ".diff", &L.file_diff, .success },
    .{ ".patch", &L.file_diff, .success },
};

/// 文件的图标（name 是文件名，不带目录）
pub fn of(name: []const u8) Icon {
    for (by_name) |r| if (std.ascii.eqlIgnoreCase(name, r[0])) return .{ .vector = r[1], .color = r[2] };
    const ext = std.Io.Dir.path.extension(name);
    if (ext.len > 0) for (by_ext) |r| if (std.ascii.eqlIgnoreCase(ext, r[0])) return .{ .vector = r[1], .color = r[2] };
    return .{ .vector = &L.file, .color = .text_muted };
}

/// 文件夹的图标：源码根、测试、第三方 / 构建产物、文档有自己的颜色，其余展开 / 收起两种
fn folderColor(name: []const u8) ui.Color {
    const eql = std.ascii.eqlIgnoreCase;
    if (eql(name, "src") or eql(name, "lib")) return .accent_text;
    if (eql(name, "test") or eql(name, "tests")) return .success;
    if (eql(name, "third_party") or eql(name, "vendor") or eql(name, "node_modules") or eql(name, "zig-out") or eql(name, "refs")) return .chart3;
    if (eql(name, "docs")) return .info;
    return .text_muted;
}

pub fn folder(name: []const u8, open: bool) Icon {
    return .{ .vector = if (open) &L.folder_open else &L.folder, .color = folderColor(name) };
}

test "文件图标：文件名规则先于扩展名，忽略大小写，对不上的是普通文件" {
    const t = std.testing;
    try t.expectEqual(&L.hammer, of("build.zig").vector);
    try t.expectEqual(&L.file_code, of("main.zig").vector);
    try t.expectEqual(ui.Color.info, of("README.MD").color);
    try t.expectEqual(&L.file_badge, of("LICENSE").vector);
    try t.expectEqual(&L.file, of("Makefile").vector);
    try t.expectEqual(ui.Color.accent_text, folder("src", false).color);
    try t.expectEqual(&L.folder_open, folder("x", true).vector);
}
