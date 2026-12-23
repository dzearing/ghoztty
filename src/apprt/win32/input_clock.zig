//! Whether the last input was a PERSON (T4566) - the pure half.
//!
//! The defect: the idle auto-install (`update_auto_apply.decide`) read
//! `GetLastInputInfo`, which counts every input event, injected ones included.
//! Unreal Editor's PreventScreenSaver sends a zero-distance `SendInput` mouse
//! move every 50 s, so with the editor open the idle clock never passed 50 s and
//! the installed app sat on 1.59.4 overnight with five newer builds staged.
//!
//! The fix is the same classification T4567 landed for the go-loop's night
//! window (`test\win32\lib\InputClock.ps1`, whose `IsMachine` and
//! `Resolve-HumanInputTick` this mirrors): a passive raw-input listener
//! (`input_clock_sink.zig`) labels each event, and `GetLastInputInfo`'s reading
//! is discounted ONLY when that exact tick was labelled machine input. Every
//! other case keeps `GetLastInputInfo`'s answer, so a fault here can only make
//! the box read "somebody is here" - an install that waits - never an install
//! over a person.
//!
//! No OS imports: every lane runs the tests below.
const std = @import("std");

/// The keep-awake nudge, named for the log line.
pub const machine_shape = "zero-distance injected mouse move";

/// `RAWINPUTHEADER.dwType` for a mouse.
pub const rim_type_mouse: u32 = 0;
/// `RAWMOUSE.usFlags` bit 0: absolute coordinates (a tablet, an RDP pointer).
pub const mouse_move_absolute: u16 = 0x0001;

/// The one classification. Machine input is a mouse event with no device
/// handle (it was injected), no button or wheel flags, relative, and zero
/// movement - the shape of a keep-awake nudge. Everything else is a person,
/// exactly as `GetLastInputInfo` already treats it: a key, a click, any
/// movement, a KVM's injected moves.
pub fn isMachine(kind: u32, device_null: bool, flags: u16, buttons: u16, dx: i32, dy: i32) bool {
    return kind == rim_type_mouse and device_null and
        (flags & mouse_move_absolute) == 0 and buttons == 0 and dx == 0 and dy == 0;
}

/// What the listener has seen, as `GetTickCount` ticks (wrapping u32 like
/// `LASTINPUTINFO.dwTime` and `MSG.time`). `running` is false until the
/// listener is registered and while it is not; then nothing is discounted.
pub const Reading = struct {
    running: bool = false,
    /// The last input labelled a person. At start it is `GetLastInputInfo`'s
    /// tick, which is never later than the truth, so never reads "away".
    last_human: u32 = 0,
    /// The last input labelled machine; 0 = none seen.
    last_machine: u32 = 0,
    machine_count: u32 = 0,
};

/// Ticks either side within which `GetLastInputInfo`'s tick IS the labelled
/// event. Measured equal to the millisecond; the slack absorbs nothing else.
pub const slack_ms: u32 = 100;

pub const Idle = struct {
    /// Milliseconds since the last input a PERSON made.
    ms: u64,
    /// True when `GetLastInputInfo`'s last input was a machine nudge and the
    /// answer came from the listener's last human tick instead.
    discounted: bool,
};

/// The decision. `last_input` is `LASTINPUTINFO.dwTime`, `now` is
/// `GetTickCount()`.
pub fn humanIdle(last_input: u32, now: u32, r: Reading) Idle {
    const plain: Idle = .{ .ms = now -% last_input, .discounted = false };
    if (!r.running or r.last_machine == 0 or last_input == 0) return plain;
    const near = last_input -% r.last_machine;
    const is_machine = near <= slack_ms or near >= (0 -% slack_ms);
    if (!is_machine) return plain;
    // A person at the same instant wins: only a strictly earlier human tick
    // (beyond the slack, and not "after" by wraparound) is discounted to.
    const human_gap = last_input -% r.last_human;
    if (human_gap <= slack_ms or human_gap >= 0x8000_0000) return plain;
    return .{ .ms = now -% r.last_human, .discounted = true };
}

const testing = std.testing;

test "isMachine: only the zero-distance injected relative move is machine" {
    try testing.expect(isMachine(0, true, 0, 0, 0, 0));
    // A real device always carries its handle.
    try testing.expect(!isMachine(0, false, 0, 0, 0, 0));
    // Any movement is a person, injected or not (the 1 px positive control).
    try testing.expect(!isMachine(0, true, 0, 0, 1, 0));
    try testing.expect(!isMachine(0, true, 0, 0, 0, -1));
    // A click or a wheel turn.
    try testing.expect(!isMachine(0, true, 0, 0x0001, 0, 0));
    // Absolute coordinates (a tablet, a remote pointer).
    try testing.expect(!isMachine(0, true, mouse_move_absolute, 0, 0, 0));
    // A keyboard event (dwType 1) is always a person.
    try testing.expect(!isMachine(1, true, 0, 0, 0, 0));
}

test "humanIdle: no listener keeps GetLastInputInfo's answer" {
    const got = humanIdle(1000, 61_000, .{ .running = false, .last_human = 0, .last_machine = 1000 });
    try testing.expectEqual(@as(u64, 60_000), got.ms);
    try testing.expect(!got.discounted);
}

test "humanIdle: the Unreal shape - last input a nudge, person long gone" {
    // The person left at tick 10_000; nudges every 50 s since; the last at 400_000.
    const r: Reading = .{ .running = true, .last_human = 10_000, .last_machine = 400_000, .machine_count = 8 };
    const got = humanIdle(400_000, 420_000, r);
    try testing.expectEqual(@as(u64, 410_000), got.ms);
    try testing.expect(got.discounted);
    // Within the slack it is still the same event.
    try testing.expect(humanIdle(400_050, 420_000, r).discounted);
    try testing.expect(humanIdle(399_950, 420_000, r).discounted);
}

test "humanIdle: a person after the nudge is a person" {
    const r: Reading = .{ .running = true, .last_human = 405_000, .last_machine = 400_000 };
    const got = humanIdle(405_000, 406_000, r);
    try testing.expectEqual(@as(u64, 1_000), got.ms);
    try testing.expect(!got.discounted);
}

test "humanIdle: input the listener never labelled is never discounted" {
    // GetLastInputInfo moved at 500_000 but the listener's last machine tick is
    // 400_000: some input class it did not see. Safe side: present.
    const r: Reading = .{ .running = true, .last_human = 10_000, .last_machine = 400_000 };
    const got = humanIdle(500_000, 501_000, r);
    try testing.expectEqual(@as(u64, 1_000), got.ms);
    try testing.expect(!got.discounted);
}

test "humanIdle: a person at the same instant as the nudge wins" {
    const r: Reading = .{ .running = true, .last_human = 400_020, .last_machine = 400_000 };
    try testing.expect(!humanIdle(400_000, 401_000, r).discounted);
}

test "humanIdle: no machine input seen, nothing to discount" {
    const r: Reading = .{ .running = true, .last_human = 10_000, .last_machine = 0 };
    try testing.expectEqual(@as(u64, 1_000), humanIdle(400_000, 401_000, r).ms);
}

test "humanIdle: tick wraparound at 49.7 days" {
    const human: u32 = 0xFFFF_0000;
    const machine: u32 = 0x0000_1000; // after the wrap
    const r: Reading = .{ .running = true, .last_human = human, .last_machine = machine };
    const got = humanIdle(machine, 0x0000_2000, r);
    try testing.expect(got.discounted);
    try testing.expectEqual(@as(u64, 0x0000_2000 -% human), got.ms);
    // A "human" tick that reads as after the nudge by wraparound is not discounted to.
    const odd: Reading = .{ .running = true, .last_human = machine +% 5000, .last_machine = machine };
    try testing.expect(!humanIdle(machine, machine +% 6000, odd).discounted);
}
