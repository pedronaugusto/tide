//! A calendar: how a clock's ticks read as a game's own time.
//!
//! Units nest, smallest first: a slot of ticks, a day of slots, a month of
//! days, a year of months. A unit's size is fixed or a repeating list of
//! sizes (months of 31, 28, 31… days), so a calendar is data and no date
//! arithmetic is written for it. Cycles count a unit round without nesting:
//! a week of seven days runs across months, a moon of twenty-nine and a half
//! days across weeks. A calendar's start is where the clock's tick zero falls
//! in it. From a tick, a calendar reads each unit's count since its start,
//! each unit's place in the next, and each cycle's place.
//!
//! A cycle may leave days out: a feast between two months belongs to no day
//! of the week, and the week goes on after it where it stopped.

const std = @import("std");
const expect = @import("shakedown").expect;

pub const max_units = 8;
pub const max_cycles = 8;
/// The most sizes in a unit's repeating list: a four-hundred-year leap cycle of months is 4,800.
pub const max_sizes = 4800;
/// The most names a place takes, as riverrun's `one of` holds them.
pub const max_names = 256;
/// The most steps `next` takes looking for a time, each to where a place it wants next holds: a million years, for a
/// day of a month.
pub const max_search = 1 << 20;
/// The most stretches a cycle leaves out before the calendar's units repeat: seventeen feasts a year over a
/// four-hundred-year leap cycle are 6,800.
pub const max_outside = 1 << 14;

pub const Error = error{
    OutOfMemory,
    NoUnits,
    TooManyUnits,
    TooManyCycles,
    TooManySizes,
    TooManyNames,
    EmptyName,
    /// A size of zero, or a repeating list with none.
    EmptySize,
    /// Names for a unit's places in a next unit of no fixed size, or not one name a place.
    NamesDoNotFit,
    /// A cycle over a unit the calendar does not have, of length zero, or starting past its end.
    BadCycle,
    /// What a cycle leaves out is not said by places of its own unit or a coarser one, never comes, or is every unit
    /// there is.
    BadOutside,
    /// A cycle leaves out more stretches than `max_outside` before the calendar's units repeat.
    TooManyOutside,
    /// The calendar's sizes overflow the ticks a clock counts.
    CalendarTooLarge,
};

pub const Size = union(enum) {
    fixed: u64,
    /// Repeating, in the order given: the first unit after the calendar's zero is the first.
    cycle: []const u32,
};

pub const Unit = struct {
    name: []const u8,
    /// In ticks for the first unit, in the unit before for each other.
    size: Size,
    /// The names of this unit's places in the next one, one each: the slots of a day, the days of a week as a
    /// unit, the months of a year. Empty: the place is a number.
    names: []const []const u8 = &.{},
};

pub const Cycle = struct {
    name: []const u8,
    /// The unit it counts round: a week counts days.
    unit: u8,
    length: u32,
    names: []const []const u8 = &.{},
    /// Its place at the calendar's zero: a week whose first day is a Friday starts at 4 of monday…sunday.
    offset: u32 = 0,
    /// The units it does not count, as a feast day outside the week: those where every want of one of these holds. Each
    /// want is a unit's place, the cycle's own unit's or a coarser one's. There the cycle's place is `length`, one past
    /// its last, and it goes on after where it stopped.
    outside: []const []const Want = &.{},
};

pub const Decl = struct {
    name: []const u8,
    units: []const Unit,
    cycles: []const Cycle = &.{},
    /// Where the clock's tick zero falls, in ticks from the calendar's zero.
    start: u64 = 0,
};

/// A tick read through a calendar.
pub const Moment = struct {
    /// Each unit's count since the calendar's zero.
    counts: [max_units]u64 = @splat(0),
    /// Each unit's place in the next unit up; the last unit has none.
    places: [max_units]u64 = @splat(0),
    /// Each cycle's place; its length where the cycle does not count.
    cycles: [max_cycles]u64 = @splat(0),
};

/// A condition on a moment: a unit's place in the next, or a cycle's place, is `value`. A cycle's length is a place of
/// it where it leaves units out: any of those.
pub const Want = struct {
    what: union(enum) {
        place: u8,
        cycle: u8,
        /// Beside a place of cycle `cycle`: it is the `value`-th of those in the unit `of`, a coarser one than the
        /// cycle goes round, from 1; counted from the unit's end where `last` is, 1 the last. The second Tuesday of a
        /// month, the last Friday of a year.
        nth: struct { cycle: u8, of: u8, last: bool = false },
    },
    value: u64,
};

/// What a schedule comes round with: a unit, or a cycle from its first place to its last.
pub const Round = union(enum) { unit: u8, cycle: u8 };

/// A clock's ticks read as days, months and whatever else a game counts in: units
/// of the sizes `decl` gives them, and cycles beside them, as a week is.
pub const Calendar = struct {
    decl: Decl,
    /// For each unit of repeating sizes, the running sums of its list, one longer than the list.
    sums: [max_units][]const u64,
    /// What each cycle leaves out.
    outside: [max_cycles]Outside = @splat(.{}),

    /// The calendar `decl` declares, whose names and lists outlive it.
    pub fn init(gpa: std.mem.Allocator, decl: Decl) Error!Calendar {
        try validate(decl);
        var c: Calendar = .{ .decl = decl, .sums = @splat(&.{}) };
        errdefer c.deinit(gpa);
        for (decl.units, 0..) |u, i| if (u.size == .cycle) {
            const sizes = u.size.cycle;
            const sums = try gpa.alloc(u64, sizes.len + 1);
            sums[0] = 0;
            for (sizes, 0..) |s, k| sums[k + 1] = sums[k] + s;
            c.sums[i] = sums;
        };
        // the whole calendar's largest unit must fit a clock's count
        _ = c.startOf(decl.units.len - 1, 1) orelse return error.CalendarTooLarge;
        for (decl.cycles, 0..) |cy, j| if (cy.outside.len > 0) {
            c.outside[j] = try c.leftOut(gpa, cy);
        };
        return c;
    }

    pub fn deinit(c: *Calendar, gpa: std.mem.Allocator) void {
        for (c.sums) |s| if (s.len > 0) gpa.free(s);
        for (c.outside) |o| if (o.runs.len > 0) gpa.free(o.runs);
        c.* = undefined;
    }

    /// A clock's tick, read.
    pub fn moment(c: *const Calendar, tick: u64) Moment {
        return c.momentOf(tick +| c.decl.start);
    }

    /// The calendar's own tick (the clock's plus `start`), read.
    pub fn momentOf(c: *const Calendar, tick: u64) Moment {
        var m: Moment = .{};
        var amount = tick;
        for (c.decl.units, 0..) |_, i| {
            const count, const place = c.split(i, amount);
            m.counts[i] = count;
            if (i > 0) m.places[i - 1] = place;
            amount = count;
        }
        for (c.decl.cycles, 0..) |cy, j| {
            const count, const counts = c.outside[j].before(m.counts[cy.unit]);
            m.cycles[j] = if (counts) (count +| cy.offset) % cy.length else cy.length;
        }
        return m;
    }

    /// The clock's tick at which unit `level`'s `count`-th begins, or null when that is before the clock's zero
    /// or past what a clock counts.
    pub fn tickOf(c: *const Calendar, level: usize, count: u64) ?u64 {
        const at = c.startOf(level, count) orelse return null;
        return std.math.sub(u64, at, c.decl.start) catch null;
    }

    /// The first tick at or after `from` where every condition holds: `from` itself where they hold there, else where a
    /// unit begins that makes them hold. A time that never comes is told so once the calendar's places have come round.
    pub fn next(c: *const Calendar, from: u64, wants: []const Want) error{NoSuchTime}!u64 {
        const at = c.nextOf(from +| c.decl.start, wants) orelse return error.NoSuchTime;
        return std.math.sub(u64, at, c.decl.start) catch error.NoSuchTime;
    }

    /// `next` in the calendar's own ticks (the clock's plus `start`), null where no such time comes.
    ///
    /// Each condition that does not hold says when it could at the soonest, and the search goes to the latest of
    /// those: a leap day is looked for February by February, not day by day.
    pub fn nextOf(c: *const Calendar, from: u64, wants: []const Want) ?u64 {
        if (wants.len == 0) return null;
        const last = from +| (c.repeats(wants) orelse std.math.maxInt(u64));
        var at = from;
        var steps: u64 = 0;
        while (at <= last and steps <= max_search) : (steps += 1) {
            const m = c.momentOf(at);
            var to = at;
            for (wants) |w| to = @max(to, c.soonest(m, w, &steps) orelse return null);
            if (to == at) return at;
            at = to;
        }
        return null;
    }

    // When `w` could hold at the soonest from moment `m` on: 0 where it does now, null where never. What it goes
    // through to know is counted in `steps`.
    fn soonest(c: *const Calendar, m: Moment, w: Want, steps: *u64) ?u64 {
        switch (w.what) {
            .place => |u| return c.soonestPlace(m, u, w.value, steps),
            .cycle => |j| {
                if (j >= c.decl.cycles.len) return null;
                if (m.cycles[j] == w.value) return 0;
                const cy = c.decl.cycles[j];
                const now = m.counts[cy.unit];
                const o = c.outside[j];
                if (w.value == cy.length) return c.startOf(cy.unit, o.after(now) orelse return null);
                if (w.value > cy.length) return null;
                const count, _ = o.before(now);
                const ahead = (w.value + cy.length - (count +| cy.offset) % cy.length) % cy.length;
                return c.startOf(cy.unit, o.counted(std.math.add(u64, count, ahead) catch return null) orelse return null);
            },
            .nth => |n| {
                if (!c.has(w)) return null;
                const cy = c.decl.cycles[n.cycle];
                const o = c.outside[n.cycle];
                const up = m.counts[n.of];
                const following = std.math.add(u64, up, 1) catch return null;
                const first, _ = o.before(c.down(n.of, up, cy.unit) orelse return null);
                const end, _ = o.before(c.down(n.of, following, cy.unit) orelse return null);
                // a cycle's length of the units it counts has each of its places once, so the nth of any is in the
                // nth of those
                const near = (w.value - 1) *| cy.length;
                const far = near +| cy.length;
                const from = if (n.last) @max(first, end -| far) else first +| near;
                const to = if (n.last) end -| near else @min(end, first +| far);
                const now, const counts = o.before(m.counts[cy.unit]);
                if (now >= from and now < to and counts) return 0;
                const sought = @max(now, from);
                if (sought >= to) return c.startOf(n.of, following);
                return c.startOf(cy.unit, o.counted(sought) orelse return null);
            },
        }
    }

    /// Whether the calendar has the unit or the cycle a want names, whatever the place.
    pub fn has(c: *const Calendar, w: Want) bool {
        return switch (w.what) {
            .place => |u| u < c.decl.units.len,
            .cycle => |j| j < c.decl.cycles.len,
            .nth => |n| n.cycle < c.decl.cycles.len and n.of < c.decl.units.len and n.of > c.decl.cycles[n.cycle].unit and w.value > 0,
        };
    }

    /// Which round of `of` the calendar's own tick `tick` falls in, from 0: a unit's count, or how often a cycle went
    /// round. What a cycle leaves out goes with what it counts next.
    pub fn roundOf(c: *const Calendar, of: Round, tick: u64) u64 {
        const m = c.momentOf(tick);
        switch (of) {
            .unit => |u| return m.counts[u],
            .cycle => |j| {
                const cy = c.decl.cycles[j];
                const count, _ = c.outside[j].before(m.counts[cy.unit]);
                return (count +| cy.offset) / cy.length;
            },
        }
    }

    /// The calendar's own tick at which the `round`-th of `of` begins, 0 for a cycle's first, which begins with the
    /// calendar; null past a u64.
    pub fn roundBegins(c: *const Calendar, of: Round, round: u64) ?u64 {
        switch (of) {
            .unit => |u| return c.startOf(u, round),
            .cycle => |j| {
                const cy = c.decl.cycles[j];
                const count = (std.math.mul(u64, round, cy.length) catch return null) -| cy.offset;
                if (count == 0) return 0;
                // the unit after the last one the round before counts
                const last = c.outside[j].counted(count - 1) orelse return null;
                return c.startOf(cy.unit, std.math.add(u64, last, 1) catch return null);
            },
        }
    }

    /// The calendar's own tick in unit `level`'s `count`-th that has these places, `rest` ticks into its first unit; a
    /// place past a shorter unit's end is that unit's last. Null past a u64.
    pub fn placed(c: *const Calendar, level: usize, count: u64, places: [max_units]u64, rest: u64) ?u64 {
        var at = count;
        var i = level;
        while (i > 0) : (i -= 1) {
            const first = c.before(i, at) orelse return null;
            at = std.math.add(u64, first, @min(places[i - 1], c.sizeOf(i, at) - 1)) catch return null;
        }
        const first = c.before(0, at) orelse return null;
        return std.math.add(u64, first, @min(rest, c.sizeOf(0, at) - 1)) catch null;
    }

    fn soonestPlace(c: *const Calendar, m: Moment, u: u8, value: u64, steps: *u64) ?u64 {
        if (u >= c.decl.units.len) return null;
        // the last unit has one place
        if (u + 1 == c.decl.units.len) return if (value == 0) 0 else null;
        if (m.places[u] == value) return 0;
        var up = m.counts[u + 1];
        if (value < m.places[u] or value >= c.sizeOf(u + 1, up)) {
            up = std.math.add(u64, up, 1) catch return null;
            switch (c.decl.units[u + 1].size) {
                .fixed => |s| if (value >= s) return null,
                .cycle => |sizes| for (0..sizes.len) |_| {
                    if (c.sizeOf(u + 1, up) > value) break;
                    up = std.math.add(u64, up, 1) catch return null;
                    steps.* += 1;
                } else return null,
            }
        }
        const first = c.before(u + 1, up) orelse return null;
        return c.startOf(u, std.math.add(u64, first, value) catch return null);
    }

    /// How many of the calendar's own ticks until every place `wants` names has come round to where it is, so what did
    /// not hold in them never does; null past a u64.
    pub fn repeats(c: *const Calendar, wants: []const Want) ?u64 {
        var rounds = c.nest() orelse return null;
        const top = c.decl.units.len - 1;
        for (wants) |w| {
            const j = switch (w.what) {
                .place => continue,
                .cycle => |j| j,
                .nth => |n| n.cycle,
            };
            if (j >= c.decl.cycles.len) continue;
            const cy = c.decl.cycles[j];
            const units = c.down(top, rounds, cy.unit) orelse return null;
            const count, _ = c.outside[j].before(units);
            rounds = std.math.mul(u64, rounds, cy.length / std.math.gcd(@as(u64, cy.length), count % cy.length)) catch return null;
        }
        return c.startOf(top, rounds);
    }

    // How many of the last unit until the units' sizes all come round together; null past a u64.
    fn nest(c: *const Calendar) ?u64 {
        const top = c.decl.units.len - 1;
        var rounds: u64 = 1;
        var i = c.decl.units.len;
        while (i > 0) {
            i -= 1;
            if (c.decl.units[i].size != .cycle) continue;
            const sizes: u64 = c.decl.units[i].size.cycle.len;
            const units = c.down(top, rounds, i) orelse return null;
            rounds = std.math.mul(u64, rounds, sizes / std.math.gcd(sizes, units % sizes)) catch return null;
        }
        return rounds;
    }

    // What cycle `cy` leaves out, in one round of the calendar's units.
    fn leftOut(c: *const Calendar, gpa: std.mem.Allocator, cy: Cycle) Error!Outside {
        const top = c.decl.units.len - 1;
        const rounds = c.nest() orelse return error.CalendarTooLarge;
        const all = c.down(top, rounds, cy.unit) orelse return error.CalendarTooLarge;
        var runs: std.ArrayList(Run) = .empty;
        defer runs.deinit(gpa);
        var out: u64 = 0;
        var from: u64 = 0;
        while (from < all) {
            // the soonest of what is left out from here, and how far it goes: to where the finest unit it names ends
            var begin: u64 = all;
            var end: u64 = all;
            for (cy.outside) |wants| {
                const tick = c.nextOf(c.startOf(cy.unit, from) orelse return error.CalendarTooLarge, wants) orelse return error.BadOutside;
                const m = c.momentOf(tick);
                if (m.counts[cy.unit] > begin) continue;
                var finest: usize = top;
                for (wants) |w| finest = @min(finest, w.what.place);
                const to = c.down(finest, m.counts[finest] + 1, cy.unit) orelse return error.CalendarTooLarge;
                end = if (m.counts[cy.unit] == begin) @max(end, to) else to;
                begin = m.counts[cy.unit];
            }
            if (begin >= all) break;
            end = @min(end, all);
            if (runs.items.len == max_outside) return error.TooManyOutside;
            try runs.append(gpa, .{ .begin = begin, .len = end - begin, .out = out });
            out += end - begin;
            from = end;
        }
        if (runs.items.len == 0 or out == all) return error.BadOutside;
        return .{ .runs = try runs.toOwnedSlice(gpa), .all = all, .out = out };
    }

    /// The size of unit `i`'s `count`-th, in the unit before (ticks for the first).
    pub fn sizeOf(c: *const Calendar, i: usize, count: u64) u64 {
        return switch (c.decl.units[i].size) {
            .fixed => |s| s,
            .cycle => |sizes| sizes[@intCast(count % sizes.len)], // safe: below sizes.len
        };
    }

    // How many of unit `i` fit in `amount` of the unit before (ticks for the first), and what is left: the
    // place of the unit before in the one that `amount` falls in.
    fn split(c: *const Calendar, i: usize, amount: u64) struct { u64, u64 } {
        switch (c.decl.units[i].size) {
            .fixed => |s| return .{ amount / s, amount % s },
            .cycle => |sizes| {
                const sums = c.sums[i];
                const whole = sums[sizes.len];
                const rounds = amount / whole;
                const rest = amount % whole;
                // the last running sum not past `rest`
                var lo: usize = 0;
                var hi: usize = sizes.len;
                while (hi - lo > 1) {
                    const mid = (lo + hi) / 2;
                    if (sums[mid] <= rest) lo = mid else hi = mid;
                }
                return .{ rounds * sizes.len + lo, rest - sums[lo] };
            },
        }
    }

    /// The calendar's own tick (the clock's plus `start`) at which unit `level`'s `count`-th begins, or null
    /// past a u64.
    pub fn startOf(c: *const Calendar, level: usize, count: u64) ?u64 {
        return c.before(0, c.down(level, count, 0) orelse return null);
    }

    /// Which of unit `to` begins where unit `from`'s `count`-th does, `to` being `from` or finer; null past a u64.
    pub fn down(c: *const Calendar, from: usize, count: u64, to: usize) ?u64 {
        var amount = count;
        var i = from;
        while (i > to) : (i -= 1) amount = c.before(i, amount) orelse return null;
        return amount;
    }

    // How much of the unit before (ticks for the first) comes before unit `i`'s `count`-th.
    fn before(c: *const Calendar, i: usize, count: u64) ?u64 {
        switch (c.decl.units[i].size) {
            .fixed => |s| return std.math.mul(u64, count, s) catch null,
            .cycle => |sizes| {
                const sums = c.sums[i];
                const rounds = std.math.mul(u64, count / sizes.len, sums[sizes.len]) catch return null;
                return std.math.add(u64, rounds, sums[@intCast(count % sizes.len)]) catch null; // safe: below sizes.len
            },
        }
    }
};

/// The units a cycle does not count, in one round of the calendar's units; none where `runs` is empty.
pub const Outside = struct {
    runs: []const Run = &.{},
    /// How many units a round has, and how many of them are left out.
    all: u64 = 0,
    out: u64 = 0,

    /// How many of the units before unit `n` the cycle counts, and whether it counts `n`.
    pub fn before(o: Outside, n: u64) struct { u64, bool } {
        if (o.runs.len == 0) return .{ n, true };
        const rest = n % o.all;
        const past = n / o.all * (o.all - o.out);
        const i = std.sort.partitionPoint(Run, o.runs, rest, Run.beginsBy);
        if (i == 0) return .{ past + rest, true };
        const run = o.runs[i - 1];
        const within = rest - run.begin;
        return .{ past + rest - run.out - @min(within, run.len), within >= run.len };
    }

    /// The unit that is the `count`-th the cycle counts, from 0; null past a u64.
    pub fn counted(o: Outside, count: u64) ?u64 {
        if (o.runs.len == 0) return count;
        const some = o.all - o.out;
        const rest = count % some;
        const past = std.math.mul(u64, count / some, o.all) catch return null;
        const i = std.sort.partitionPoint(Run, o.runs, rest, Run.countedBy);
        const left = if (i == 0) 0 else o.runs[i - 1].out + o.runs[i - 1].len;
        return std.math.add(u64, past, rest + left) catch null;
    }

    // The first unit after `n`, which the cycle counts, that it does not; null where it counts all, or past a u64.
    fn after(o: Outside, n: u64) ?u64 {
        if (o.runs.len == 0) return null;
        const i = std.sort.partitionPoint(Run, o.runs, n % o.all, Run.beginsBy);
        const round = n - n % o.all;
        if (i < o.runs.len) return std.math.add(u64, round, o.runs[i].begin) catch null;
        const following = std.math.add(u64, round, o.all) catch return null;
        return std.math.add(u64, following, o.runs[0].begin) catch null;
    }
};

/// Units beside one another that a cycle does not count: `Outside.runs`.
pub const Run = struct {
    begin: u64,
    len: u64,
    /// How many are left out before these.
    out: u64,

    fn beginsBy(n: u64, r: Run) bool {
        return r.begin <= n;
    }

    // Whether these stand before the `count`-th unit counted.
    fn countedBy(count: u64, r: Run) bool {
        return r.begin - r.out <= count;
    }
};

fn validate(d: Decl) Error!void {
    if (d.name.len == 0) return error.EmptyName;
    if (d.units.len == 0) return error.NoUnits;
    if (d.units.len > max_units) return error.TooManyUnits;
    if (d.cycles.len > max_cycles) return error.TooManyCycles;
    for (d.units, 0..) |u, i| {
        if (u.name.len == 0) return error.EmptyName;
        switch (u.size) {
            .fixed => |s| if (s == 0) return error.EmptySize,
            .cycle => |sizes| {
                if (sizes.len == 0) return error.EmptySize;
                if (sizes.len > max_sizes) return error.TooManySizes;
                for (sizes) |s| if (s == 0) return error.EmptySize;
            },
        }
        if (u.names.len == 0) continue;
        if (u.names.len > max_names) return error.TooManyNames;
        // a place's names need a next unit that always holds that many
        if (i + 1 == d.units.len) return error.NamesDoNotFit;
        const up = d.units[i + 1].size;
        if (up != .fixed or up.fixed != u.names.len) return error.NamesDoNotFit;
        for (u.names) |n| if (n.len == 0) return error.EmptyName;
    }
    for (d.cycles) |cy| {
        if (cy.name.len == 0) return error.EmptyName;
        if (cy.unit >= d.units.len or cy.length == 0 or cy.offset >= cy.length) return error.BadCycle;
        if (cy.names.len > max_names) return error.TooManyNames;
        if (cy.names.len != 0 and cy.names.len != cy.length) return error.NamesDoNotFit;
        // where it does not count is a place more
        if (cy.outside.len > 0 and cy.names.len == max_names) return error.TooManyNames;
        for (cy.outside) |wants| {
            if (wants.len == 0) return error.BadOutside;
            for (wants) |w| if (w.what != .place or w.what.place < cy.unit or w.what.place + 1 >= d.units.len) return error.BadOutside;
        }
    }
}

// ---------------------------------------------------------------- tests

/// Persona's kind: four slots a day, seven days a week as a cycle, months of real lengths in a year.
pub const persona: Decl = .{
    .name = "year",
    .units = &.{
        .{ .name = "slot", .size = .{ .fixed = 1 }, .names = &.{ "morning", "noon", "afternoon", "evening" } },
        .{ .name = "day", .size = .{ .fixed = 4 } },
        .{ .name = "month", .size = .{ .cycle = &.{ 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 } } },
        .{ .name = "year", .size = .{ .fixed = 12 } },
    },
    .cycles = &.{.{ .name = "weekday", .unit = 1, .length = 7, .names = &.{ "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday" } }},
};

test "a tick reads as slots, days, months and weekdays" {
    var c = try Calendar.init(std.testing.allocator, persona);
    defer c.deinit(std.testing.allocator);
    // day 40 is the tenth of February; its evening is slot 3
    const m = c.moment(40 * 4 + 3);
    try expect.equal(@as(u64, 3), m.places[0]);
    try expect.equal(@as(u64, 40), m.counts[1]);
    try expect.equal(@as(u64, 9), m.places[1]);
    try expect.equal(@as(u64, 1), m.places[2]);
    try expect.equal(@as(u64, 40 % 7), m.cycles[0]);
    // the first of March, and of the next January
    try expect.equal(@as(?u64, 59 * 4), c.tickOf(2, 2));
    try expect.equal(@as(?u64, 365 * 4), c.tickOf(2, 12));
}

test "the next Sunday evening, from anywhere in the week" {
    var c = try Calendar.init(std.testing.allocator, persona);
    defer c.deinit(std.testing.allocator);
    const sunday_evening = [_]Want{ .{ .what = .{ .cycle = 0 }, .value = 6 }, .{ .what = .{ .place = 0 }, .value = 3 } };
    try expect.equal(@as(u64, 6 * 4 + 3), try c.next(0, &sunday_evening));
    try expect.equal(@as(u64, 6 * 4 + 3), try c.next(6 * 4 + 3, &sunday_evening));
    try expect.equal(@as(u64, 13 * 4 + 3), try c.next(6 * 4 + 4, &sunday_evening));
}

test "the next time is found from the middle of a unit, one the clock's zero falls in too" {
    var decl = persona;
    decl.start = 2;
    var c = try Calendar.init(std.testing.allocator, decl);
    defer c.deinit(std.testing.allocator);
    // tick 0 is Monday's afternoon: Monday holds already, Wednesday begins two slots and a day on
    try expect.equal(@as(u64, 0), try c.next(0, &.{.{ .what = .{ .cycle = 0 }, .value = 0 }}));
    try expect.equal(@as(u64, 2 * 4 - 2), try c.next(0, &.{.{ .what = .{ .cycle = 0 }, .value = 2 }}));
    // from Wednesday's noon it is Wednesday still, and Monday is the next one
    try expect.equal(@as(u64, 2 * 4 - 1), try c.next(2 * 4 - 1, &.{.{ .what = .{ .cycle = 0 }, .value = 2 }}));
    try expect.equal(@as(u64, 7 * 4 - 2), try c.next(2 * 4 - 1, &.{.{ .what = .{ .cycle = 0 }, .value = 0 }}));
}

test "a calendar that does not hold together is refused" {
    const gpa = std.testing.allocator;
    try expect.failure(error.NamesDoNotFit, Calendar.init(gpa, .{ .name = "x", .units = &.{
        .{ .name = "slot", .size = .{ .fixed = 1 }, .names = &.{ "a", "b" } },
        .{ .name = "day", .size = .{ .fixed = 4 } },
    } }));
    try expect.failure(error.BadCycle, Calendar.init(gpa, .{ .name = "x", .units = &.{.{ .name = "day", .size = .{ .fixed = 1 } }}, .cycles = &.{.{ .name = "w", .unit = 1, .length = 7 }} }));
    try expect.failure(error.EmptySize, Calendar.init(gpa, .{ .name = "x", .units = &.{.{ .name = "day", .size = .{ .fixed = 0 } }} }));
    try expect.failure(error.CalendarTooLarge, Calendar.init(gpa, .{ .name = "x", .units = &.{
        .{ .name = "a", .size = .{ .fixed = 1 << 40 } },
        .{ .name = "b", .size = .{ .fixed = 1 << 40 } },
    } }));
}

/// Months of three days with a feast day after each, two of each in a year; a week of four days, which leaves the
/// feasts out.
const feasts: Decl = .{
    .name = "feasts",
    .units = &.{
        .{ .name = "day", .size = .{ .fixed = 1 } },
        .{ .name = "month", .size = .{ .cycle = &.{ 3, 1, 3, 1 } }, .names = &.{ "hammer", "midwinter", "mirtul", "greengrass" } },
        .{ .name = "year", .size = .{ .fixed = 4 } },
    },
    .cycles = &.{.{ .name = "week", .unit = 0, .length = 4, .names = &.{ "a", "b", "c", "d" }, .outside = &.{ &.{.{ .what = .{ .place = 1 }, .value = 1 }}, &.{.{ .what = .{ .place = 1 }, .value = 3 }} } }},
};

test "a feast day is outside the week, which goes on after it where it stopped" {
    const gpa = std.testing.allocator;
    var c = try Calendar.init(gpa, feasts);
    defer c.deinit(gpa);
    // six days of each year's eight are the week's, so it comes round with the year after two
    const week = [_]u64{ 0, 1, 2, 4, 3, 0, 1, 4, 2, 3, 0, 4, 1, 2, 3, 4, 0, 1 };
    for (week, 0..) |place, day| try expect.equal(place, c.moment(day).cycles[0]);
    const wants = struct {
        fn day(value: u64) [1]Want {
            return .{.{ .what = .{ .cycle = 0 }, .value = value }};
        }
    };
    try expect.equal(@as(u64, 4), try c.next(0, &wants.day(3)));
    try expect.equal(@as(u64, 9), try c.next(5, &wants.day(3)));
    // the next feast, and the day after one
    try expect.equal(@as(u64, 7), try c.next(4, &wants.day(4)));
    try expect.equal(@as(u64, 7), try c.next(7, &wants.day(4)));
    try expect.equal(@as(u64, 8), try c.next(7, &wants.day(2)));
    // the year begins on an a and on a c, never on a b
    const new_year = [_]Want{ .{ .what = .{ .place = 0 }, .value = 0 }, .{ .what = .{ .place = 1 }, .value = 0 } };
    try expect.equal(@as(u64, 8), try c.next(1, &(new_year ++ wants.day(2))));
    try expect.failure(error.NoSuchTime, c.next(0, &(new_year ++ wants.day(1))));
}

test "what a cycle leaves out is places of its unit or a coarser one, and never all there is" {
    const gpa = std.testing.allocator;
    const refused = [_]struct { []const []const Want, Error }{
        .{ &.{&.{}}, error.BadOutside },
        .{ &.{&.{.{ .what = .{ .cycle = 0 }, .value = 1 }}}, error.BadOutside },
        // the year's place in what holds it, which nothing does
        .{ &.{&.{.{ .what = .{ .place = 2 }, .value = 0 }}}, error.BadOutside },
        // a month's fourth day, which none has
        .{ &.{&.{.{ .what = .{ .place = 0 }, .value = 3 }}}, error.BadOutside },
        .{ &.{ &.{.{ .what = .{ .place = 0 }, .value = 0 }}, &.{.{ .what = .{ .place = 0 }, .value = 1 }}, &.{.{ .what = .{ .place = 0 }, .value = 2 }} }, error.BadOutside },
    };
    for (refused) |r| {
        var decl = feasts;
        decl.cycles = &.{.{ .name = "week", .unit = 0, .length = 4, .outside = r[0] }};
        try expect.failure(r[1], Calendar.init(gpa, decl));
    }
    // every day of two sizes in turn, over more days than a list of feasts holds
    const long = try gpa.alloc(u32, max_sizes);
    defer gpa.free(long);
    @memset(long, 8);
    const many: Decl = .{ .name = "many", .units = &.{ .{ .name = "hour", .size = .{ .fixed = 1 } }, .{ .name = "day", .size = .{ .cycle = &.{ 2, 3 } } }, .{ .name = "month", .size = .{ .cycle = long } }, .{ .name = "year", .size = .{ .fixed = 2 } } }, .cycles = &.{.{ .name = "bells", .unit = 0, .length = 4, .outside = &.{&.{.{ .what = .{ .place = 0 }, .value = 1 }}} }} };
    try expect.failure(error.TooManyOutside, Calendar.init(gpa, many));
    try std.testing.checkAllAllocationFailures(gpa, struct {
        fn made(a: std.mem.Allocator) !void {
            var c = try Calendar.init(a, feasts);
            c.deinit(a);
        }
    }.made, .{});
}

// The months of the four hundred years from 2000, whose lengths then repeat.
fn civil(out: *[max_sizes]u32) void {
    const usual = [_]u32{ 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 };
    for (out, 0..) |*days, i| {
        const y = 2000 + i / 12;
        const leap = y % 4 == 0 and (y % 100 != 0 or y % 400 == 0);
        days.* = usual[i % 12] + @intFromBool(leap and i % 12 == 1);
    }
}

test "a leap day on a Monday is found year by year, and a day no month has is known never to come" {
    const gpa = std.testing.allocator;
    var months: [max_sizes]u32 = undefined;
    civil(&months);
    var c = try Calendar.init(gpa, .{
        .name = "civil",
        .units = &.{ .{ .name = "day", .size = .{ .fixed = 1 } }, .{ .name = "month", .size = .{ .cycle = &months } }, .{ .name = "year", .size = .{ .fixed = 12 } } },
        // the first of January 2000 was a Saturday
        .cycles = &.{.{ .name = "week", .unit = 0, .length = 7, .offset = 5 }},
    });
    defer c.deinit(gpa);
    const leap_day = [_]Want{ .{ .what = .{ .place = 1 }, .value = 1 }, .{ .what = .{ .place = 0 }, .value = 28 } };
    try expect.equal(@as(u64, 59), try c.next(0, &leap_day));
    // Tuesday in 2000, then two days on a leap year: Sunday, Friday, Wednesday, and Monday in 2016
    try expect.equal(@as(u64, 5844 + 59), try c.next(0, &(leap_day ++ [_]Want{.{ .what = .{ .cycle = 0 }, .value = 0 }})));
    // the calendar is the same again after 146,097 days, which are 20,871 weeks
    try expect.equal(@as(?u64, 146_097), c.repeats(&.{.{ .what = .{ .cycle = 0 }, .value = 0 }}));
    const thirtieth = [_]Want{ .{ .what = .{ .place = 1 }, .value = 1 }, .{ .what = .{ .place = 0 }, .value = 29 } };
    try expect.failure(error.NoSuchTime, c.next(0, &thirtieth));
    // from the second of January 2001, the next year's first
    const first = [_]Want{ .{ .what = .{ .place = 1 }, .value = 0 }, .{ .what = .{ .place = 0 }, .value = 0 } };
    try expect.equal(@as(u64, 731), try c.next(367, &first));
}

test "a time is the first of the days counted one by one where its places hold, or none is" {
    const shakedown = @import("shakedown");
    try shakedown.check(std.testing.allocator, {}, struct {
        fn one(_: void, case: *shakedown.Case) anyerror!void {
            const gen = shakedown.gen;
            const s = case.source;
            const gpa = std.testing.allocator;
            var sizes: [4]u32 = undefined;
            const list = sizes[0..gen.intRange(s, usize, 1, 4)];
            for (list) |*n| n.* = gen.intRange(s, u32, 1, 5);
            const year = gen.intRange(s, u64, 1, 4);
            const length = gen.intRange(s, u32, 1, 5);
            const left_out = [_]Want{ .{ .what = .{ .place = 1 }, .value = gen.intRange(s, u64, 0, year - 1) }, .{ .what = .{ .place = 0 }, .value = gen.intRange(s, u64, 0, 1) } };
            const sets = [_][]const Want{left_out[0..gen.intRange(s, usize, 1, 2)]};
            const feast = gen.boolean(s);
            var c = Calendar.init(gpa, .{
                .name = "any",
                .units = &.{ .{ .name = "day", .size = .{ .fixed = 1 } }, .{ .name = "month", .size = .{ .cycle = list } }, .{ .name = "year", .size = .{ .fixed = year } } },
                .cycles = &.{.{ .name = "week", .unit = 0, .length = length, .offset = gen.intRange(s, u32, 0, length - 1), .outside = if (feast) &sets else &.{} }},
                .start = gen.intRange(s, u64, 0, 20),
            }) catch |err| switch (err) {
                error.BadOutside => return, // every day left out, or one that never comes
                else => return err,
            };
            defer c.deinit(gpa);
            // one day at a time: the month, the year and the week counted as a person counts them
            var month: usize = 0;
            var day: u64 = 0;
            var week: u64 = c.decl.cycles[0].offset;
            const value = [_]u64{ gen.intRange(s, u64, 0, 4), gen.intRange(s, u64, 0, 4), gen.intRange(s, u64, 0, 5) };
            const all = [_]Want{ .{ .what = .{ .place = 0 }, .value = value[0] }, .{ .what = .{ .place = 1 }, .value = value[1] }, .{ .what = .{ .cycle = 0 }, .value = value[2] } };
            const from = gen.intRange(s, usize, 0, 2);
            const wants = all[from..gen.intRange(s, usize, from + 1, 3)];
            const asked = c.next(0, wants) catch null;
            // twelve months of five days at the most till the units come round, and five of those till the week does
            var found: ?u64 = null;
            for (0..1000) |at| {
                var out = feast;
                for (sets[0]) |w| out = out and w.value == if (w.what.place == 0) day else month % year;
                if (at >= c.decl.start) {
                    const m = c.moment(at - c.decl.start);
                    try expect.equal(if (out) length else week % length, m.cycles[0]);
                    var holds = true;
                    for (wants) |w| holds = holds and w.value == if (w.what == .cycle) (if (out) length else week % length) else if (w.what.place == 0) day else month % year;
                    if (holds and found == null) found = at - c.decl.start;
                }
                if (!out) week += 1;
                day += 1;
                if (day == list[month % list.len]) {
                    day = 0;
                    month += 1;
                }
            }
            try expect.equal(found, asked);
            case.reached(if (found == null) "never comes" else if (feast) "comes past a feast" else "comes");
        }
    }.one, .{ .cases = 600, .seed = 0xca1e, .reach = &.{ "never comes", "comes past a feast", "comes" } });
}
