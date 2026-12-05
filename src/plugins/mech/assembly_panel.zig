//! 装配的面板：工具栏的「装配」菜单（加零件、关节、驱动、作用器）和选中项的属性（kit.propertyGridOf 按文档类型生成，
//! 各类型的 docs 就是名字的说明）。改动都交成 `edit.Op.set_assembly`（整个装配换成新的），文本怎么改在 edit.zig。
const std = @import("std");
const Allocator = std.mem.Allocator;
const kit = @import("kit");
const document = @import("document.zig");
const edit = @import("edit.zig");
const asmdoc = document.assembly;
const Assembly = asmdoc.Assembly;

/// 装配里选中的一项
pub const Item = union(enum) { part: usize, joint: usize, driver: usize, actuator: usize, study, bom };

/// 新加一项之后选中它
pub fn added(old: ?Assembly, op_new: Assembly) ?Item {
    const o = old orelse Assembly{};
    if (op_new.parts.len > o.parts.len) return .{ .part = op_new.parts.len - 1 };
    if (op_new.joints.len > o.joints.len) return .{ .joint = op_new.joints.len - 1 };
    if (op_new.drivers.len > o.drivers.len) return .{ .driver = op_new.drivers.len - 1 };
    if (op_new.actuators.len > o.actuators.len) return .{ .actuator = op_new.actuators.len - 1 };
    return null;
}

/// 这一项还在不在（删了、外面改了）
pub fn valid(asm_doc: ?Assembly, item: Item) bool {
    const d = asm_doc orelse return false;
    return switch (item) {
        .part => |i| i < d.parts.len,
        .joint => |i| i < d.joints.len,
        .driver => |i| i < d.drivers.len,
        .actuator => |i| i < d.actuators.len,
        .study, .bom => true,
    };
}

fn append(comptime T: type, a: Allocator, items: []const T, x: T) ![]const T {
    const out = try a.alloc(T, items.len + 1);
    @memcpy(out[0..items.len], items);
    out[items.len] = x;
    return out;
}

fn remove(comptime T: type, a: Allocator, items: []const T, i: usize) ![]const T {
    const out = try a.alloc(T, items.len - 1);
    @memcpy(out[0..i], items[0..i]);
    @memcpy(out[i..], items[i + 1 ..]);
    return out;
}

/// 工具栏的「装配」菜单。body：选中的体（加零件时用它，没选就用第一个体）
pub fn menu(g: *kit.Gui, doc: *const document.Document, body: ?usize) ?edit.Op {
    const a = g.core.arena();
    const d = doc.assembly orelse Assembly{};
    const r = g.button("装配", .{ .variant = .ghost, .size = .sm, .icon = &kit.lucide.layers, .icon_end = &kit.lucide.chevron_down, .disabled = doc.bodies.len == 0 });
    g.tooltip(r, if (doc.bodies.len == 0) "先建一个体，再把它作为零件放进装配" else "把体放进装配、连关节、加驱动和作用器", .{});
    const m = g.menu(r, .{}) orelse return null;
    defer m.end();
    var next = d;
    if (m.item("加零件（选中的体）", .{})) {
        const bi = body orelse 0;
        const b = doc.bodies[@min(bi, doc.bodies.len - 1)];
        const name = a.print("{s} {d}", .{ if (b.name.len > 0) b.name else "零件", d.parts.len + 1 }) catch return null;
        next.parts = append(asmdoc.Part, a, d.parts, .{ .name = name, .body = b.name }) catch return null;
        return .{ .set_assembly = next };
    }
    if (m.item("加转动关节", .{ .disabled = d.parts.len == 0 })) {
        // 连最后两个零件；只有一个零件时连地面
        const n = d.parts.len;
        const name = a.print("关节 {d}", .{d.joints.len + 1}) catch return null;
        next.joints = append(asmdoc.JointDoc, a, d.joints, .{
            .name = name,
            .kind = .revolute,
            .a = if (n >= 2) d.parts[n - 2].name else null,
            .b = d.parts[n - 1].name,
        }) catch return null;
        return .{ .set_assembly = next };
    }
    if (m.item("加驱动（最后一个关节）", .{ .disabled = d.joints.len == 0 })) {
        next.drivers = append(asmdoc.DriverDoc, a, d.drivers, .{ .joint = d.joints[d.joints.len - 1].name, .rate = 90 }) catch return null;
        return .{ .set_assembly = next };
    }
    if (m.item("加作用器（最后一个关节）", .{ .disabled = d.joints.len == 0 })) {
        next.actuators = append(asmdoc.ActuatorDoc, a, d.actuators, .{ .joint = d.joints[d.joints.len - 1].name, .kp = 100, .kd = 5 }) catch return null;
        return .{ .set_assembly = next };
    }
    return null;
}

/// 算例的结果和回放到的时刻（显示关节载荷用）
pub const Study = struct { result: *const asmdoc.Result, t: f32 };

/// 关节力矩报告的一行（数值留一位小数：表格按 {d} 写数，排序按数值）
const ReportRow = struct { joint: []const u8, axial: f64, moment: f64, force: f64 };

fn round1(x: f64) f64 {
    return @round(x * 10) / 10;
}

/// 零件清单的一行：一种体（同一个体、同一密度的零件算一种）
const BomRow = struct { body: []const u8, count: f64, volume: f64, mass: f64, total: f64 };

/// 零件清单（BOM）：按体和密度归并，单件体积（cm³）、单件质量和合计（kg），最后是总质量
fn bom(g: *kit.Gui, d: Assembly, st: ?Study) void {
    _ = g.heading(6, "零件清单", .{});
    const r = (st orelse {
        _ = g.text("建好模、算完装配后列出。", .{ .size = .sm, .tone = .muted });
        return;
    }).result;
    if (r.part_mass.len != d.parts.len) return;
    const a = g.core.arena();
    var rows: std.ArrayList(BomRow) = .empty;
    var total: f64 = 0;
    for (d.parts, r.part_volume, r.part_mass) |p, v, m| {
        total += m;
        const same = for (rows.items) |*x| {
            if (std.mem.eql(u8, x.body, p.body) and @abs(x.mass - round2(m)) < 1e-9) break x;
        } else null;
        if (same) |x| {
            x.count += 1;
            x.total = round2(x.total + m);
        } else rows.append(a, .{ .body = p.body, .count = 1, .volume = @round(v / 1000), .mass = round2(m), .total = round2(m) }) catch return;
    }
    const sort = g.state(kit.data_table.Sort(BomRow), 0x424F_4D30, .{});
    _ = g.dataTable(BomRow, "零件清单", rows.items, .{
        .columns = .{
            .body = .{ .title = "体", .sortable = true, .min_width_px = 52 },
            .count = .{ .title = "数", .sortable = true, .min_width_px = 30 },
            .volume = .{ .title = "cm³", .sortable = true, .min_width_px = 52 },
            .mass = .{ .title = "单件", .sortable = true, .min_width_px = 46 },
            .total = .{ .title = "合计", .sortable = true, .min_width_px = 46 },
        },
        .sort = sort,
        .density = .compact,
    });
    _ = g.text(g.fmt("{d} 个零件、{d} 种，总质量 {d:.1} kg（体积 cm³，质量 kg）", .{ d.parts.len, rows.items.len, total }), .{ .size = .sm, .tone = .muted });
}

fn round2(x: f64) f64 {
    return @round(x * 100) / 100;
}

/// 一个关节的载荷：回放到的时刻的和整段的峰值，沿轴力矩随时间的曲线（竖线是回放到的时刻）
fn jointLoad(g: *kit.Gui, st: Study, i: usize) void {
    if (i >= st.result.peaks.len) return;
    g.separator(.{});
    loadCurve(g, st, i);
    var d = g.descriptions(.{ .title = "载荷（逆动力学）", .size = .sm });
    defer d.end();
    if (st.result.frameAt(st.t)) |f| if (i < f.loads.len) {
        const l = f.loads[i];
        d.text("此刻沿轴力矩", g.fmt("{d:.2} N·m", .{l.axial()}), .{});
        d.text("此刻力矩", g.fmt("{d:.2} N·m（{d:.1}, {d:.1}, {d:.1}）", .{ l.momentMagnitude(), l.moment[0], l.moment[1], l.moment[2] }), .{});
        d.text("此刻力", g.fmt("{d:.1} N", .{l.forceMagnitude()}), .{});
    };
    const p = st.result.peaks[i];
    d.text("峰值沿轴力矩", g.fmt("{d:.2} N·m", .{p.axial}), .{});
    d.text("峰值力矩", g.fmt("{d:.2} N·m", .{p.moment}), .{});
    d.text("峰值力", g.fmt("{d:.1} N", .{p.force}), .{});
}

/// 沿轴力矩和力矩大小随时间的折线（帧多时抽到最多 200 个点）
fn loadCurve(g: *kit.Gui, st: Study, i: usize) void {
    const frames = st.result.frames;
    if (frames.len < 2) return;
    const a = g.core.arena();
    const step = @max(1, frames.len / 200);
    const n = (frames.len + step - 1) / step;
    const cats = a.alloc([]const u8, n) catch return;
    const axial = a.alloc(?f64, n) catch return;
    const mag = a.alloc(?f64, n) catch return;
    var now: usize = 0;
    for (0..n) |k| {
        const f = &frames[k * step];
        cats[k] = g.fmt("{d:.2} s", .{f.t});
        axial[k] = if (i < f.loads.len) f.loads[i].axial() else null;
        mag[k] = if (i < f.loads.len) f.loads[i].momentMagnitude() else null;
        if (f.t <= st.t + 1e-9) now = k;
    }
    _ = g.lineChart("力矩随时间", cats, &.{ .{ .label = "沿轴 N·m", .values = axial }, .{ .label = "大小 N·m", .values = mag } }, .{
        .annotations = &.{.{ .at = now, .label = "此刻" }},
        .height_px = 180,
        .unit = "N·m",
    });
}

/// 关节力矩报告：每个关节整段的峰值（电机选型看沿轴力矩，球关节 / 万向节看力矩）
fn report(g: *kit.Gui, d: Assembly, st: Study) void {
    if (st.result.min_margin) |mm| {
        g.separator(.{});
        _ = g.heading(6, "平衡", .{});
        const msg = g.fmt("最小稳定裕度 {d:.0} mm（t = {d:.2} s）：ZMP 离支撑多边形边界的距离。", .{ mm.margin, mm.t });
        if (mm.margin < 0) {
            var al = g.alert(.{ .tone = .warning, .variant = .surface, .title = "按这个步态会翻倒" });
            defer al.end();
            _ = g.text(g.fmt("{s}ZMP 跑到了支撑多边形外面：加大骨盆横摆（让质心移到支撑脚上）、放慢、加宽脚。", .{msg}), .{ .size = .sm });
        } else _ = g.text(msg, .{ .size = .sm, .tone = .muted });
    }
    if (st.result.clashes.len > 0) {
        g.separator(.{});
        var al = g.alert(.{ .tone = .warning, .variant = .surface, .title = g.fmt("{d} 处干涉", .{st.result.clashes.len}) });
        defer al.end();
        for (st.result.clashes) |c| {
            const pa = if (c.a < d.parts.len) d.parts[c.a].name else "?";
            const pb = if (c.b < d.parts.len) d.parts[c.b].name else "?";
            _ = g.text(g.fmt("{s} ↔ {s}：t = {d:.2} s 起", .{ pa, pb, c.t }), .{ .size = .sm });
        }
    } else if (st.result.frames.len > 0) _ = g.text("没有干涉（没有关节连着的零件之间没碰上）。", .{ .size = .sm, .tone = .muted });
    const n = @min(d.joints.len, st.result.peaks.len);
    if (n == 0) return;
    g.separator(.{});
    _ = g.heading(6, "关节力矩报告", .{});
    _ = g.text("整段算例里的峰值（N·m、N）。按记录的帧做逆动力学；有目标、步态时每个关节都算有电机，着地的零件算支撑。", .{ .size = .sm, .tone = .muted });
    const a = g.core.arena();
    const rows = a.alloc(ReportRow, n) catch return;
    for (rows, d.joints[0..n], st.result.peaks[0..n]) |*r, j, p| r.* = .{ .joint = j.name, .axial = round1(p.axial), .moment = round1(p.moment), .force = round1(p.force) };
    const sort = g.state(kit.data_table.Sort(ReportRow), 0x4A4F_5254, .{});
    _ = g.dataTable(ReportRow, "关节力矩报告", rows, .{
        .columns = .{
            .joint = .{ .title = "关节", .sortable = true, .min_width_px = 56 },
            .axial = .{ .title = "沿轴", .sortable = true, .min_width_px = 48 },
            .moment = .{ .title = "力矩", .sortable = true, .min_width_px = 48 },
            .force = .{ .title = "力", .sortable = true, .min_width_px = 48 },
        },
        .sort = sort,
        .density = .compact,
    });
}

/// 选中项的属性；改了、删了返回操作。study：算例的结果（有就显示关节载荷和报告）
pub fn props(g: *kit.Gui, asm_doc: Assembly, item: Item, study: ?Study) ?edit.Op {
    const a = g.core.arena();
    var d = asm_doc;
    var changed = false;
    var del = false;
    switch (item) {
        .part => |i| {
            _ = g.heading(6, g.fmt("零件 · {s}", .{d.parts[i].name}), .{});
            const list = a.dupe(asmdoc.Part, d.parts) catch return null;
            changed = g.propertyGridOf("零件", &list[i], .{ .decimals = 4 });
            d.parts = list;
        },
        .joint => |i| {
            _ = g.heading(6, g.fmt("关节 · {s}", .{d.joints[i].name}), .{});
            const list = a.dupe(asmdoc.JointDoc, d.joints) catch return null;
            changed = g.propertyGridOf("关节", &list[i], .{ .decimals = 4 });
            d.joints = list;
            if (study) |st| jointLoad(g, st, i);
        },
        .driver => |i| {
            _ = g.heading(6, g.fmt("驱动 · {s}", .{d.drivers[i].joint}), .{});
            const list = a.dupe(asmdoc.DriverDoc, d.drivers) catch return null;
            changed = g.propertyGridOf("驱动", &list[i], .{ .decimals = 4 });
            d.drivers = list;
        },
        .actuator => |i| {
            _ = g.heading(6, g.fmt("作用器 · {s}", .{d.actuators[i].joint}), .{});
            const list = a.dupe(asmdoc.ActuatorDoc, d.actuators) catch return null;
            changed = g.propertyGridOf("作用器", &list[i], .{ .decimals = 4 });
            d.actuators = list;
        },
        .study => {
            _ = g.heading(6, "运动算例", .{});
            changed = g.propertyGridOf("算例", &d.study, .{ .decimals = 4 });
            if (study) |st| report(g, d, st);
        },
        .bom => bom(g, d, study),
    }
    if (item != .study and item != .bom) {
        g.separator(.{});
        del = g.button("删除", .{ .size = .sm, .variant = .ghost, .tone = .danger, .icon = &kit.lucide.trash }).clicked;
    }
    if (del) {
        switch (item) {
            .part => |i| d.parts = remove(asmdoc.Part, a, d.parts, i) catch return null,
            .joint => |i| d.joints = remove(asmdoc.JointDoc, a, d.joints, i) catch return null,
            .driver => |i| d.drivers = remove(asmdoc.DriverDoc, a, d.drivers, i) catch return null,
            .actuator => |i| d.actuators = remove(asmdoc.ActuatorDoc, a, d.actuators, i) catch return null,
            .study, .bom => {},
        }
        return .{ .set_assembly = d };
    }
    return if (changed) .{ .set_assembly = d } else null;
}
