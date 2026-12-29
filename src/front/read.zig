//! A checked story's time: its `(calendar)` sections and the schedules its
//! tags declare, read into tide's block, every instant worked out from the
//! calendar it names. What only the whole shows (a calendar that does not
//! hold together, a time it never reaches, a schedule with no calendar) is
//! a problem with the place it is written; what a tag gets wrong alone its
//! judge has said, and the reader passes over it. Ids are the checker's
//! until the compile pass maps them to the compiled story's.

const std = @import("std");
const riverrun = @import("riverrun-compiler");
const tide = @import("tide");
const written = @import("written.zig");

const check = riverrun.check;
const sym = check.symbols;
const ast = riverrun.syntax.ast;
const Span = riverrun.syntax.Span;
const block = tide.block;
const Calendar = tide.Calendar;

const tagOf = written.tagOf;
const only = written.only;
const number = written.number;

pub const Problem = struct { span: Span, message: []const u8 };

/// What a schedule's tags stand on: a section, or a part of one.
pub const Target = union(enum) { section: sym.SectionId, part: sym.PartRef };

pub const Read = struct {
    /// In the checker's ids: facts and sections as `check.symbols` numbers them.
    plan: block.Plan,
    /// The place of each of the plan's schedules.
    targets: []const Target,
    problems: []const Problem,
};

/// Reads `checked`'s time; lists are on `arena`, the calendars built to work out instants on `gpa` and freed.
pub fn read(gpa: std.mem.Allocator, arena: std.mem.Allocator, checked: *const check.Checked) error{OutOfMemory}!Read {
    var r: Reader = .{ .gpa = gpa, .a = arena, .checked = checked };
    defer for (r.cals.items) |*c| if (c.calendar) |*cal| cal.deinit(gpa);
    for (checked.facts, 0..) |f, i| if (f.clock) {
        if (r.clocks.items.len == block.max_clocks) {
            try r.problem(f.span, "a story holds at most {d} clocks", .{block.max_clocks});
            break;
        }
        try r.clocks.append(arena, @intCast(i)); // safe: as many facts as the checker takes
    };
    for (checked.sections, 0..) |s, i| if (written.isCalendar(s)) try r.calendarOf(sym.idOf(sym.SectionId, i));
    for (r.cals.items, 0..) |_, i| try r.derivedOf(@intCast(i)); // safe: at most max_calendars
    for (checked.sections, 0..) |s, i| {
        const id = sym.idOf(sym.SectionId, i);
        try r.scheduleOf(.{ .section = id }, s.node.tags, s.node.name.span);
        for (s.parts, 0..) |p, k| try r.scheduleOf(.{ .part = .{ .section = id, .index = @intCast(k) } }, p.node.tags, p.node.name.span); // safe: a section's parts number at most a u16
    }
    const cals = try arena.alloc(block.Cal, r.cals.items.len);
    for (cals, r.cals.items) |*out, c| out.* = c.out;
    return .{
        .plan = .{ .clocks = r.clocks.items, .calendars = cals, .derived = r.derived.items, .schedules = r.schedules.items },
        .targets = r.targets.items,
        .problems = r.problems.items,
    };
}

const Cal = struct {
    out: block.Cal,
    section: sym.SectionId,
    /// Null when the calendar does not hold together: its instants cannot be worked out.
    calendar: ?Calendar,
};

const What = @FieldType(block.Derived, "what");

const past_the_clock = "this schedule first comes due past what a clock counts";

const Reader = struct {
    gpa: std.mem.Allocator,
    a: std.mem.Allocator,
    checked: *const check.Checked,
    problems: std.ArrayList(Problem) = .empty,
    clocks: std.ArrayList(u16) = .empty,
    cals: std.ArrayList(Cal) = .empty,
    derived: std.ArrayList(block.Derived) = .empty,
    schedules: std.ArrayList(block.Schedule) = .empty,
    targets: std.ArrayList(Target) = .empty,
    /// A calendar was refused, here or by a judge: what would have stood on it says nothing more.
    refused: bool = false,

    fn problem(r: *Reader, span: Span, comptime fmt: []const u8, args: anytype) error{OutOfMemory}!void {
        r.refused = true;
        try r.problems.append(r.a, .{ .span = span, .message = try r.a.print(fmt, args) });
    }

    // What a judge refused, which it said: the reader passes over it.
    fn judged(r: *Reader, comptime T: type) ?T {
        r.refused = true;
        return null;
    }

    // A fact the calendar section declares.
    fn kept(r: *const Reader, section: sym.SectionId, name: []const u8) ?u16 {
        for (r.checked.facts, 0..) |f, i| if (f.by != null and f.by.?.eql(section) and std.mem.eql(u8, f.name, name)) return @intCast(i); // safe: as many facts as the checker takes
        return null;
    }

    fn clockOf(r: *const Reader, module: sym.ModuleId, name: []const u8) ?u8 {
        const named = r.checked.value_names.find(module, name) orelse return null;
        if (named != .fact) return null;
        for (r.clocks.items, 0..) |c, i| if (named.fact.eql(.fromRaw(c))) return @intCast(i); // safe: at most max_clocks
        return null;
    }

    fn calendarOf(r: *Reader, id: sym.SectionId) error{OutOfMemory}!void {
        const s = r.checked.sections[id.raw()];
        if (r.cals.items.len == block.max_calendars) return r.problem(s.node.name.span, "a story holds at most {d} calendars", .{block.max_calendars});
        var c: Cal = .{ .section = id, .calendar = null, .out = .{ .section = id.raw(), .clock = 0, .start = 0, .units = &.{}, .cycles = &.{} } };
        const clock = tagOf(s.node.tags, "clock") orelse return r.problem(s.node.name.span, "a calendar reads a clock: `[clock …]` and a `(clock)` fact", .{});
        c.out.clock = r.clockOf(s.module, only(clock)) orelse {
            r.refused = true;
            return;
        };
        if (tagOf(s.node.tags, "start")) |t| c.out.start = number(only(t)) orelse {
            r.refused = true;
            return;
        };
        var units: std.ArrayList(block.Unit) = .empty;
        var cycles: std.ArrayList(block.Cycle) = .empty;
        var whole = true;
        // the units first: a cycle may stand above the unit it goes round
        for (s.parts) |p| if (written.what(p.node) == .unit) {
            if (units.items.len == tide.calendar.max_units) return r.problem(p.node.name.span, "a calendar holds at most {d} units", .{tide.calendar.max_units});
            try units.append(r.a, try r.unitOf(id, p) orelse {
                whole = false;
                continue;
            });
        };
        for (s.parts) |p| switch (written.what(p.node)) {
            .cycle => {
                if (cycles.items.len == tide.calendar.max_cycles) return r.problem(p.node.name.span, "a calendar holds at most {d} cycles", .{tide.calendar.max_cycles});
                const y = try r.cycleOf(s, id, p, units.items) orelse {
                    whole = false;
                    continue;
                };
                try cycles.append(r.a, y);
            },
            .unit, .derived => {},
            .other => {
                try r.problem(p.node.name.span, "a calendar's part is a unit (`size`), a cycle (`cycle`) or a time fact it keeps (`until`, `since`, `drift`)", .{});
                whole = false;
            },
        };
        if (!whole) return;
        c.out.units = units.items;
        c.out.cycles = cycles.items;
        c.calendar = try r.build(s, c.out);
        try r.cals.append(r.a, c);
    }

    // The calendar itself, to work out instants and to know it holds together.
    fn build(r: *Reader, s: sym.Section, out: block.Cal) error{OutOfMemory}!?Calendar {
        const units = try r.a.alloc(tide.calendar.Unit, out.units.len);
        for (units, out.units, 0..) |*u, o, i| u.* = .{ .name = o.name, .size = switch (o.size) {
            .fixed => |f| .{ .fixed = f },
            .cycle => |sizes| .{ .cycle = sizes },
        }, .names = written.names(written.nth(s.node, .unit, i).?) };
        const cycles = try r.a.alloc(tide.calendar.Cycle, out.cycles.len);
        for (cycles, out.cycles, 0..) |*y, o, j| y.* = .{ .name = o.name, .unit = o.unit, .length = o.length, .offset = o.offset, .names = written.names(written.nth(s.node, .cycle, j).?), .outside = o.outside };
        return Calendar.init(r.gpa, .{ .name = s.name, .units = units, .cycles = cycles, .start = out.start }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                try r.problem(s.node.name.span, "the calendar does not hold together: {s}", .{describe(err)});
                return null;
            },
        };
    }

    fn unitOf(r: *Reader, id: sym.SectionId, p: sym.Part) error{OutOfMemory}!?block.Unit {
        var u: block.Unit = .{ .name = p.name, .size = .{ .fixed = 1 } };
        const size = tagOf(p.node.tags, "size").?;
        if (size.values.len == 1) {
            u.size = .{ .fixed = number(size.values[0]) orelse return r.judged(block.Unit) };
        } else {
            const sizes = try r.a.alloc(u32, size.values.len);
            for (sizes, size.values) |*n, v| n.* = std.math.cast(u32, number(v) orelse return r.judged(block.Unit)) orelse {
                try r.problem(p.node.name.span, "a size in a unit's list is at most {d}: `{s}` is more", .{ std.math.maxInt(u32), v });
                return null;
            };
            u.size = .{ .cycle = sizes };
        }
        if (tagOf(p.node.tags, "place")) |t| u.place = r.kept(id, only(t)) orelse block.none16;
        if (tagOf(p.node.tags, "count")) |t| u.count = r.kept(id, only(t)) orelse block.none16;
        return u;
    }

    // A cycle's length is its `length`, else how many `names` its places have.
    fn cycleOf(r: *Reader, s: sym.Section, id: sym.SectionId, p: sym.Part, units: []const block.Unit) error{OutOfMemory}!?block.Cycle {
        const over = tagOf(p.node.tags, "cycle").?;
        var y: block.Cycle = .{ .name = p.name, .unit = 0, .length = 0, .offset = 0 };
        y.unit = unitNamed(units, only(over)) orelse return r.judged(block.Cycle);
        if (tagOf(p.node.tags, "length")) |t| {
            y.length = std.math.cast(u32, number(only(t)) orelse return r.judged(block.Cycle)) orelse {
                try r.problem(p.node.name.span, "a cycle's `length` is at most {d}: `{s}` is more", .{ std.math.maxInt(u32), only(t) });
                return null;
            };
        } else {
            y.length = std.math.cast(u32, written.names(p.node).len) orelse 0;
            if (y.length == 0) {
                try r.problem(p.node.name.span, "a cycle has a `length`, or the `names` of its places", .{});
                return null;
            }
        }
        // an offset past a u32 is past any length, which `Calendar.init` refuses
        if (tagOf(p.node.tags, "offset")) |t| y.offset = std.math.cast(u32, number(only(t)) orelse return r.judged(block.Cycle)) orelse std.math.maxInt(u32);
        if (tagOf(p.node.tags, "place")) |t| y.place = r.kept(id, only(t)) orelse block.none16;
        if (tagOf(p.node.tags, "outside")) |t| {
            if (t.values.len > block.max_sets) {
                try r.problem(t.key.span, "a cycle leaves out at most {d} times", .{block.max_sets});
                return null;
            }
            const sets = try r.a.alloc([]const tide.calendar.Want, t.values.len);
            for (sets, t.values) |*set, v| switch (try written.outside(r.a, s.node, y.unit, v)) {
                .instant => |i| set.* = try r.a.dupe(tide.calendar.Want, i.places()),
                .problem => return r.judged(block.Cycle),
            };
            y.outside = sets;
        }
        return y;
    }

    fn derivedOf(r: *Reader, ci: u8) error{OutOfMemory}!void {
        const c = &r.cals.items[ci];
        const s = r.checked.sections[c.section.raw()];
        for (s.parts) |p| if (written.what(p.node) == .derived) {
            if (r.derived.items.len == block.max_derived) return r.problem(p.node.name.span, "a story keeps at most {d} time facts", .{block.max_derived});
            // the calendar declares it, unless the story declares the name itself, which the checker said
            const id = r.kept(c.section, p.name) orelse continue;
            if (try r.derivation(ci, p)) |what| try r.derived.append(r.a, .{ .fact = id, .what = what });
        };
    }

    fn derivation(r: *Reader, ci: u8, p: sym.Part) error{OutOfMemory}!?What {
        const c = r.cals.items[ci];
        const tags = p.node.tags;
        if (tagOf(tags, "drift")) |t| {
            const b = r.clockOf(r.checked.sections[c.section.raw()].module, only(t)) orelse return r.judged(What);
            const per = perTicks(c, tags) orelse return r.judged(What);
            return .{ .drift = .{ .a = c.out.clock, .b = b, .per = per } };
        }
        const until = tagOf(tags, "until");
        const named = until orelse tagOf(tags, "since").?;
        const at = try r.tickOf(ci, try r.wordsOf(ci, only(named), null) orelse return null, named.key.span) orelse return null;
        const per = r.perOf(ci, tags) orelse return r.judged(What);
        if (until != null) return .{ .until = .{ .clock = c.out.clock, .at = at, .per = per } };
        return .{ .since = .{ .clock = c.out.clock, .at = at, .per = per } };
    }

    // `per day` or `per 4`: counted in a unit of the calendar, or in ticks; one tick when unsaid.
    fn perOf(r: *const Reader, ci: u8, tags: []const ast.Tag) ?block.Per {
        const t = tagOf(tags, "per") orelse return .{ .ticks = 1 };
        if (number(only(t))) |n| return if (n == 0) null else .{ .ticks = n };
        const u = unitNamed(r.cals.items[ci].out.units, only(t)) orelse return null;
        return .{ .unit = .{ .calendar = ci, .unit = u } };
    }

    // What value `v` of a tag says, read against calendar `ci`; `round` is what the schedule comes every of. Null where
    // its judge refused it.
    fn wordsOf(r: *Reader, ci: u8, v: []const u8, round: ?[]const u8) error{OutOfMemory}!?written.Instant {
        return switch (try written.instant(r.a, r.checked.sections[r.cals.items[ci].section.raw()].node, v, round)) {
            .instant => |i| i,
            .problem => r.judged(written.Instant),
        };
    }

    // The tick `words` name on calendar `ci`: the first at or after its count's start where every place it names holds,
    // and tick 0 where the clock starts inside that time. It is found in the calendar's own ticks, for the day a clock
    // starts in begins before the clock does. `span` is where the words are.
    fn tickOf(r: *Reader, ci: u8, words: written.Instant, span: Span) error{OutOfMemory}!?u64 {
        const c = r.cals.items[ci];
        const cal = &(c.calendar orelse return null);
        const start = cal.decl.start;
        var own = cal.*;
        own.decl.start = 0;
        const from = if (words.count) |count| own.tickOf(count.unit, count.n) orelse {
            try r.problem(span, "{s} {d} is past what a clock counts", .{ c.out.units[count.unit].name, count.n });
            return null;
        } else start;
        const at = if (words.len == 0) from else own.next(from, words.places()) catch {
            try r.problem(span, "the calendar has no such time", .{});
            return null;
        };
        if (at >= start) return at - start;
        // only a count reaches back before the start; what is named holds all through one of the finest unit named
        const unit = finest(cal, words) orelse words.count.?.unit;
        if (own.moment(at).counts[unit] == own.moment(start).counts[unit]) return 0;
        try r.problem(span, "this time is before the clock starts", .{});
        return null;
    }

    // The last tick of the time a schedule's `until` names: `until day 34` takes in the whole day.
    fn endOf(r: *Reader, ci: u8, t: *const ast.Tag) error{OutOfMemory}!?u64 {
        const words = try r.wordsOf(ci, only(t), null) orelse return null;
        const at = try r.tickOf(ci, words, t.key.span) orelse return null;
        const cal = if (r.cals.items[ci].calendar) |*c| c else return null; // a calendar that does not hold together said why
        const unit = finest(cal, words) orelse if (words.count) |count| count.unit else 0;
        const over = cal.tickOf(unit, cal.moment(at).counts[unit] +| 1) orelse return tide.schedule.max_tick;
        return @max(over -| 1, at);
    }

    fn scheduleOf(r: *Reader, target: Target, tags: []const ast.Tag, span: Span) error{OutOfMemory}!void {
        const at = tagOf(tags, "at");
        const every = tagOf(tags, "every");
        if (at == null and every == null) return;
        if (target == .part) switch (r.checked.sections[target.part.section.raw()].kind) {
            .pool, .rules => return r.problem(span, "a pool's candidate or a rule comes due with its section: schedule the section", .{}),
            .scene, .other => {},
        };
        if (r.schedules.items.len == block.max_schedules) return r.problem(span, "a story declares at most {d} schedules", .{block.max_schedules});
        const ci = try r.calendarFor(tags, span) orelse return;
        var s: block.Schedule = .{ .section = 0, .clock = r.cals.items[ci].out.clock, .first = 0 };
        const times: []const []const u8 = if (at) |t| t.values else &.{};
        if (times.len > block.max_sets) return r.problem(at.?.key.span, "a schedule has at most {d} times", .{block.max_sets});
        const words = try r.a.alloc(written.Instant, times.len);
        for (words, times) |*w, v| w.* = try r.wordsOf(ci, v, written.everyOf(tags)) orelse return;
        const come = (if (every != null) try r.recurring(ci, tags, at, words, span) else try r.listed(ci, at.?, words)) orelse return;
        s.first = come.first;
        s.every = come.every;
        if (tagOf(tags, "times")) |t| s.times = number(only(t)) orelse return; // its judge said so
        if (tagOf(tags, "until")) |t| {
            if (s.every == null) return r.problem(t.key.span, "`until` ends a schedule that comes again, and this one comes once", .{});
            s.until = try r.endOf(ci, t) orelse return;
        }
        if (tagOf(tags, "policy")) |t| s.policy = if (std.mem.eql(u8, only(t), "once")) .once else .each;
        if (s.every) |e| {
            const cal = if (r.cals.items[ci].calendar) |*c| c else return; // a calendar that does not hold together said why
            const rule: tide.schedule.Every = switch (e) {
                .ticks => |n| .{ .ticks = n },
                .units => |u| .{ .units = .{ .calendar = u.calendar, .unit = u.unit, .n = u.n } },
                .pattern => .{ .pattern = 0 },
            };
            const with: tide.schedule.With = .{ .calendar = cal, .pattern = if (e == .pattern) &e.pattern else null };
            _ = tide.schedule.begin(.{ .first = s.first, .every = rule, .times = s.times, .until = s.until, .policy = s.policy }, with) catch |err| return r.problem(span, "{s}", .{switch (err) {
                error.NoStep => "a schedule's step moves time: give `interval` at least 1",
                error.NoTimes => "`times 0` never comes due: give at least 1, or leave `times` out for ever",
                error.PastTheClock => past_the_clock,
                error.NeverComes => "this schedule never comes due: the calendar has no such time",
                error.EndsFirst => "this schedule ends before it first comes due: its `until` is too early",
            }});
        } else if (s.first > tide.schedule.max_tick) return r.problem(span, past_the_clock, .{});
        try r.schedules.append(r.a, s);
        try r.targets.append(r.a, target);
    }

    // When a schedule first comes, and how again.
    const Comes = struct { first: u64, every: ?block.Every };

    // One without `every`: once, or at each time of a list.
    fn listed(r: *Reader, ci: u8, at: *const ast.Tag, words: []const written.Instant) error{OutOfMemory}!?Comes {
        const ticks = try r.a.alloc(u64, words.len);
        for (ticks, words, 0..) |*tick, w, i| tick.* = try r.tickOf(ci, w, if (words.len == 1) at.key.span else at.at(i)) orelse return null;
        if (ticks.len == 1) return .{ .first = ticks[0], .every = null };
        std.mem.sortUnstable(u64, ticks, {}, std.sort.asc(u64));
        // two of its times may be one tick
        var n: usize = 1;
        for (ticks[1..]) |tick| if (tick != ticks[n - 1]) {
            ticks[n] = tick;
            n += 1;
        };
        return .{ .first = ticks[0], .every = .{ .pattern = .{ .ticks = ticks[0..n] } } };
    }

    // One that comes `every` unit or cycle, `interval` of them apart, at the places `at` gives.
    //
    // A place finer than what it comes every of is in each: `every week` at `sunday evening`. A coarser one, or a
    // count, says from when: `every day` at `day 3 noon`. One time of plain places is a step from its first; several
    // times, or a week's day in every month, is a pattern.
    fn recurring(r: *Reader, ci: u8, tags: []const ast.Tag, at: ?*const ast.Tag, words: []const written.Instant, span: Span) error{OutOfMemory}!?Comes {
        const c = r.cals.items[ci];
        const cal = if (c.calendar) |*built| built else return null; // a calendar that does not hold together said why
        const interval = if (tagOf(tags, "interval")) |i| (number(only(i)) orelse return r.judged(Comes)) else 1;
        const round = roundNamed(c.out, written.everyOf(tags).?) orelse return null; // its judge said so
        const said = if (at) |t| t.key.span else span;
        const one: written.Instant = if (words.len > 0) words[0] else .{};
        if (words.len <= 1 and isStep(cal, round, one)) {
            const unit: u8 = if (round == .cycle) cal.decl.cycles[round.cycle].unit else round.unit;
            const length: u64 = if (round == .cycle) cal.decl.cycles[round.cycle].length else 1;
            const n = std.math.mul(u64, length, interval) catch {
                try r.problem(span, "this schedule's step is past what a clock counts", .{});
                return null;
            };
            const first = try r.tickOf(ci, one, said) orelse return null;
            return .{ .first = first, .every = .{ .units = .{ .calendar = ci, .unit = unit, .n = n } } };
        }
        var from: written.Instant = .{ .count = one.count };
        const sets = try r.a.alloc([]const tide.calendar.Want, @max(words.len, 1));
        for (sets, 0..) |*set, i| {
            const w = if (i < words.len) words[i] else one;
            var within: std.ArrayList(tide.calendar.Want) = .empty;
            var begins = w.count != null;
            for (w.places()) |want| {
                if (isWithin(cal, round, want)) try within.append(r.a, want);
                if (!saysWhen(cal, round, w, want)) continue;
                begins = true;
                if (i == 0) from.add(want);
            }
            if (i > 0 and begins) {
                try r.problem(at.?.at(i), "of several times the first alone says when they begin: `{s}` does too", .{at.?.values[i]});
                return null;
            }
            // one of several that never comes would be missed by no one but its writer
            if (words.len > 1 and within.items.len > 0 and cal.nextOf(0, within.items) == null) {
                try r.problem(at.?.at(i), "the calendar has no such time", .{});
                return null;
            }
            set.* = within.items;
        }
        const first = try r.tickOf(ci, from, said) orelse return null;
        // a time that names no place in what it comes every of has the places of the first
        for (sets) |*set| if (set.len == 0) {
            set.* = try placesAt(r.a, cal, round, cal.moment(first));
        };
        return .{ .first = first, .every = .{ .pattern = .{ .places = .{ .calendar = ci, .of = round, .n = interval, .sets = sets } } } };
    }

    // The calendar a schedule means, by its place among those read; what leaves it none or several is said here.
    fn calendarFor(r: *Reader, tags: []const ast.Tag, span: Span) error{OutOfMemory}!?u8 {
        switch (written.which(r.checked.sections, tags)) {
            .one => |i| {
                for (r.cals.items, 0..) |c, k| if (c.section.eql(.fromRaw(std.math.cast(@TypeOf(c.section.raw()), i) orelse continue))) return @intCast(k); // safe: at most max_calendars
                return null; // a calendar refused, which said why
            },
            .named_none => return null,
            .several => try r.problem(span, "these times are of more than one calendar: say which, `calendar name`", .{}),
            .none => try r.problem(span, "a schedule needs a calendar: the story declares none", .{}),
            .unsaid => if (!r.refused) try r.problem(span, "say which calendar: `calendar name`", .{}),
        }
        return null;
    }
};

// A drift is counted in ticks, so `per` names a unit of fixed size.
fn perTicks(c: Cal, tags: []const ast.Tag) ?u64 {
    const t = tagOf(tags, "per") orelse return 1;
    if (number(only(t))) |n| return if (n == 0) null else n;
    const u = unitNamed(c.out.units, only(t)) orelse return null;
    var ticks: u64 = 1;
    for (c.out.units[0 .. @as(usize, u) + 1]) |unit| switch (unit.size) {
        .fixed => |n| ticks = std.math.mul(u64, ticks, n) catch return null,
        .cycle => return null,
    };
    return ticks;
}

// What a schedule comes `every` of: a unit or a cycle.
fn roundNamed(c: block.Cal, name: []const u8) ?tide.calendar.Round {
    if (unitNamed(c.units, name)) |u| return .{ .unit = u };
    for (c.cycles, 0..) |y, j| if (std.mem.eql(u8, y.name, name)) return .{ .cycle = @intCast(j) }; // safe: at most max_cycles
    return null;
}

// Whether a place says where in each round it is, and not from which round on: that of a finer unit than the round's,
// or of the cycle that goes round.
fn isWithin(cal: *const Calendar, round: tide.calendar.Round, w: tide.calendar.Want) bool {
    const level = switch (round) {
        .unit => |u| u,
        .cycle => |j| cal.decl.cycles[j].unit,
    };
    return switch (w.what) {
        .place => |u| u < level,
        .cycle => |j| (round == .cycle and round.cycle == j) or cal.decl.cycles[j].unit < level,
        .nth => |n| round == .unit and n.of <= level,
    };
}

// Whether a place of `words` says from which round on: one that is not within the round, and the cycle's place such a
// one counts, `tuesday` in `every week` at `second tuesday may`.
fn saysWhen(cal: *const Calendar, round: tide.calendar.Round, words: written.Instant, w: tide.calendar.Want) bool {
    if (!isWithin(cal, round, w)) return true;
    if (w.what != .cycle) return false;
    for (words.places()) |other| {
        if (other.what == .nth and other.what.nth.cycle == w.what.cycle and !isWithin(cal, round, other)) return true;
    }
    return false;
}

// Whether a schedule at one time is a step: the same places in every round, a round of a number of units.
fn isStep(cal: *const Calendar, round: tide.calendar.Round, words: written.Instant) bool {
    if (round == .cycle and cal.decl.cycles[round.cycle].outside.len > 0) return false;
    for (words.places()) |w| if (isWithin(cal, round, w)) switch (w.what) {
        .place => {},
        .cycle => |j| if (round != .cycle or round.cycle != j) return false,
        .nth => return false,
    };
    return true;
}

// The places moment `m` has in the round it is in.
fn placesAt(a: std.mem.Allocator, cal: *const Calendar, round: tide.calendar.Round, m: tide.calendar.Moment) error{OutOfMemory}![]const tide.calendar.Want {
    var out: std.ArrayList(tide.calendar.Want) = .empty;
    const level = switch (round) {
        .unit => |u| u,
        .cycle => |j| cal.decl.cycles[j].unit,
    };
    if (round == .cycle) try out.append(a, .{ .what = .{ .cycle = round.cycle }, .value = m.cycles[round.cycle] });
    for (0..level) |u| try out.append(a, .{ .what = .{ .place = @intCast(u) }, .value = m.places[u] }); // safe: below max_units
    return out.items;
}

// The finest unit whose place, or a cycle of which, an instant names; null where it names a count alone.
fn finest(cal: *const Calendar, words: written.Instant) ?u8 {
    var unit: ?u8 = null;
    for (words.places()) |w| {
        const of = switch (w.what) {
            .place => |u| u,
            .cycle => |j| cal.decl.cycles[j].unit,
            .nth => |n| cal.decl.cycles[n.cycle].unit,
        };
        unit = @min(unit orelse of, of);
    }
    return unit;
}

fn unitNamed(units: []const block.Unit, name: []const u8) ?u8 {
    for (units, 0..) |u, i| if (std.mem.eql(u8, u.name, name)) return @intCast(i); // safe: at most max_units
    return null;
}

fn describe(err: tide.calendar.Error) []const u8 {
    return switch (err) {
        error.NoUnits => "it has no unit, a part with a `size`",
        error.EmptyName => "a unit or cycle has no name",
        error.EmptySize => "a unit has a size of zero",
        error.TooManySizes => std.fmt.comptimePrint("a unit has more sizes than a calendar takes ({d})", .{tide.calendar.max_sizes}),
        error.TooManyNames => std.fmt.comptimePrint("a unit or a cycle names more places than a calendar takes ({d})", .{tide.calendar.max_names}),
        // the reader counts its units and cycles as it reads them
        error.TooManyUnits, error.TooManyCycles => "it has more units or cycles than a calendar takes",
        error.NamesDoNotFit => "a unit's names are not one for each of its places in the next unit, or a cycle's for each of its length",
        error.BadCycle => "a cycle is of length zero, or starts past its end",
        error.BadOutside => "what a cycle leaves out never comes, or is all there is",
        error.TooManyOutside => std.fmt.comptimePrint("a cycle leaves out more times than a calendar takes ({d}) before its units come round", .{tide.calendar.max_outside}),
        error.CalendarTooLarge => "its sizes overflow what a clock counts",
        error.OutOfMemory => "there was no memory to hold it",
    };
}
