// correction.zig — how much the person corrects the cursor after a follow
// landed it: the cursor is polled for a while after the follow stops, and
// the travel (path and net), the time to the first motion and the net
// distance in mm make one log line. The baseline metric for the landing.
// Pure, no I/O.

const std = @import("std");

/// How long the cursor is watched after the stop.
pub const DURATION_MS: i64 = 1500;
/// Poll period of the cursor position (Hyprland cursorpos, ~0.1 ms).
pub const POLL_MS: i64 = 20;

pub const Watch = struct {
    t0: i64,
    landed: [2]f64,
    /// Physical size of a logical pixel of the tracker's output (mm).
    mm_per_px: [2]f64,
    last: [2]f64,
    last_t: i64,
    path_px: f64 = 0,
    first_motion_ns: ?i64 = null,

    pub fn start(landed: [2]f64, t0: i64, mm_per_px: [2]f64) Watch {
        return .{ .t0 = t0, .landed = landed, .mm_per_px = mm_per_px, .last = landed, .last_t = t0 };
    }

    /// A cursor position read at `t`.
    pub fn add(self: *Watch, p: [2]f64, t: i64) void {
        const d = std.math.hypot(p[0] - self.last[0], p[1] - self.last[1]);
        if (d >= 0.5) {
            self.path_px += d;
            if (self.first_motion_ns == null) self.first_motion_ns = t;
        }
        self.last = p;
        self.last_t = t;
    }

    pub fn done(self: Watch, t: i64) bool {
        return t - self.t0 >= DURATION_MS * std.time.ns_per_ms;
    }

    /// When the next poll is due.
    pub fn nextPoll(self: Watch) i64 {
        return @min(self.last_t + POLL_MS * std.time.ns_per_ms, self.t0 + DURATION_MS * std.time.ns_per_ms);
    }

    pub fn netPx(self: Watch) f64 {
        return std.math.hypot(self.last[0] - self.landed[0], self.last[1] - self.landed[1]);
    }

    pub fn netMm(self: Watch) f64 {
        return std.math.hypot((self.last[0] - self.landed[0]) * self.mm_per_px[0], (self.last[1] - self.landed[1]) * self.mm_per_px[1]);
    }

    /// The log line (without the "follow-correction: " prefix). `cut`: the
    /// watch ended early because the gaze moved the cursor again.
    pub fn format(self: Watch, buf: []u8, cut: bool) []const u8 {
        var fb: [48]u8 = undefined;
        const first = if (self.first_motion_ns) |t|
            std.fmt.bufPrint(&fb, "first motion after {d:.0} ms", .{@as(f64, @floatFromInt(t - self.t0)) / 1e6}) catch "?"
        else
            "no motion";
        return std.fmt.bufPrint(buf, "landed at {d:.0},{d:.0}; person moved {d:.0} px path / {d:.0} px net ({d:.1} mm) in {d:.2} s; {s}{s}", .{
            self.landed[0],
            self.landed[1],
            self.path_px,
            self.netPx(),
            self.netMm(),
            @as(f64, @floatFromInt(self.last_t - self.t0)) / 1e9,
            first,
            if (cut) "; cut by a gaze move" else "",
        }) catch "?";
    }
};

const testing = std.testing;
const MS: i64 = 1_000_000;

test "watch: path, net, first motion, mm, done" {
    var w = Watch.start(.{ 100, 100 }, 1000 * MS, .{ 0.25, 0.5 });
    try testing.expectEqual(@as(i64, 1020 * MS), w.nextPoll());
    w.add(.{ 100, 100 }, 1020 * MS);
    w.add(.{ 100.2, 100 }, 1040 * MS); // sub-pixel jitter: no motion
    try testing.expectEqual(@as(?i64, null), w.first_motion_ns);
    w.add(.{ 130, 140 }, 1060 * MS); // 3-4-5 ×10 from (100.2,100)≈49.8
    w.add(.{ 100, 140 }, 1080 * MS); // back 30 in x
    try testing.expectEqual(@as(?i64, 1060 * MS), w.first_motion_ns);
    try testing.expectApproxEqAbs(@as(f64, 79.8), w.path_px, 0.2);
    try testing.expectApproxEqAbs(@as(f64, 40), w.netPx(), 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 20), w.netMm(), 1e-9); // 40 px × 0.5 mm in y
    try testing.expect(!w.done(2499 * MS));
    try testing.expect(w.done(2500 * MS));
    w.add(.{ 100, 140 }, 2490 * MS);
    try testing.expectEqual(@as(i64, 2500 * MS), w.nextPoll()); // never past the end
    var buf: [256]u8 = undefined;
    try testing.expectEqualStrings(
        "landed at 100,100; person moved 80 px path / 40 px net (20.0 mm) in 1.49 s; first motion after 60 ms",
        w.format(&buf, false),
    );
}

test "watch: no motion, cut short" {
    var w = Watch.start(.{ 10, 20 }, 0, .{ 0.3, 0.3 });
    w.add(.{ 10, 20 }, 400 * MS);
    var buf: [256]u8 = undefined;
    try testing.expectEqualStrings(
        "landed at 10,20; person moved 0 px path / 0 px net (0.0 mm) in 0.40 s; no motion; cut by a gaze move",
        w.format(&buf, true),
    );
}
