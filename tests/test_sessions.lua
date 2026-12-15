local core = require("core")

local function parts(wday, hour, min)
    return { wday = wday, hour = hour, min = min or 0, sec = 0 }
end

local function base()
    return core.sanitize_settings{
        blocked_folders = { "/books/slop" },
        schedules = {},
    }
end

run("session: manual session blocks until expiry", function()
    local s = base()
    local now = 2000000
    core.start_session(s, now, 45)
    local info = core.evaluate(s, now + 60, parts(3, 12, 0))
    assert_true(info.active)
    assert_eq(info.source, "session")
    assert_eq(info.until_epoch, now + 45 * 60)
    local after = core.evaluate(s, now + 45 * 60, parts(3, 12, 0))
    assert_true(not after.active)
    assert_true(core.is_blocked(s, "/books/slop/x.epub",
        now + 60, parts(3, 12, 0)))
    core.end_session(s)
    assert_true(not core.evaluate(s, now + 60,
        parts(3, 12, 0)).active)
end)

run("session: duration clamped", function()
    local s = base()
    core.start_session(s, 0, 999999)
    assert_eq(s.session.duration_min, 10080)
    core.start_session(s, 0, 0)
    assert_eq(s.session.duration_min, 1)
end)

run("override: suspends blocking and counts", function()
    local s = base()
    local now = 3000000
    core.start_session(s, now, 120)
    assert_true(core.can_override(s, now))
    core.apply_override(s, now, "2026-12-15")
    local info = core.evaluate(s, now + 60, parts(3, 12, 0))
    assert_true(not info.active)
    assert_true(info.override_active)
    assert_true(not core.is_blocked(s, "/books/slop/x.epub",
        now + 60, parts(3, 12, 0)))
    assert_eq(core.overrides_today(s, "2026-12-15"), 1)
    assert_eq(core.overrides_today(s, "2026-12-16"), 0)
    assert_eq(s.stats.total_overrides, 1)
    -- After override expiry, blocking resumes.
    local later = core.evaluate(s, now + 11 * 60, parts(3, 12, 0))
    assert_true(later.active)
end)

run("override: cooldown blocks repeats", function()
    local s = base()  -- default cooldown 60 min, override 10 min
    local now = 3000000
    core.apply_override(s, now, "2026-12-15")
    local ok, wait = core.can_override(s, now + 11 * 60)
    assert_true(not ok)
    assert_eq(wait, 49 * 60)
    assert_true(core.can_override(s, now + 60 * 60))
    -- Zero cooldown disables the wait (but not while running).
    s.override_cooldown_min = 0
    assert_true(core.can_override(s, now + 11 * 60))
    assert_true(not core.can_override(s, now + 5 * 60))
end)

run("override: per-day counter resets on new date", function()
    local s = base()
    s.override_cooldown_min = 0
    core.apply_override(s, 1000, "2026-12-15")
    core.apply_override(s, 1000 + 3600, "2026-12-15")
    assert_eq(core.overrides_today(s, "2026-12-15"), 2)
    core.apply_override(s, 1000 + 7200, "2026-12-16")
    assert_eq(core.overrides_today(s, "2026-12-16"), 1)
    assert_eq(s.stats.total_overrides, 3)
end)

run("grace: warn then close after grace minutes", function()
    local decision, left = core.grace_decision(nil, 1000, 5)
    assert_eq(decision, "warn")
    assert_eq(left, 300)
    decision, left = core.grace_decision(1000, 1100, 5)
    assert_eq(decision, "warn")
    assert_eq(left, 200)
    decision = core.grace_decision(1000, 1300, 5)
    assert_eq(decision, "close")
    decision = core.grace_decision(1000, 1000, 0)
    assert_eq(decision, "close")
end)

run("gate: only loosening during active block is gated", function()
    assert_true(core.needs_gate("friction", true, true))
    assert_true(core.needs_gate("pin", true, true))
    assert_true(not core.needs_gate("off", true, true))
    assert_true(not core.needs_gate("friction", false, true))
    assert_true(not core.needs_gate("friction", true, false))
    assert_true(not core.needs_gate("pin", false, false))
end)

run("pin: record verifies, wrong PIN fails", function()
    local record = core.make_pin_record("1234", "salt1234",
        core.sha256, 10)
    assert_true(core.verify_pin("1234", record))
    assert_true(not core.verify_pin("9999", record))
    assert_true(not core.verify_pin("1234", nil))
    assert_true(not core.verify_pin("1234", { salt = "zz",
        hash = "00" }))
    -- Different salt, same PIN: different stored hash.
    local other = core.make_pin_record("1234", "salt9999",
        core.sha256, 10)
    assert_true(record.hash ~= other.hash)
end)

run("sha256: known vector", function()
    assert_eq(core.to_hex(core.sha256("abc")),
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
end)

run("sanitize: first run seeds disabled examples", function()
    local s = core.sanitize_settings(nil)
    assert_eq(#s.schedules, 2)
    assert_eq(s.schedules[1].name, "Sleep")
    assert_true(not s.schedules[1].enabled)
    assert_eq(s.strictness, "friction")
    assert_eq(s.grace_min, 5)
    -- Saved empty schedule list stays empty (no re-seeding).
    local s2 = core.sanitize_settings{ schedules = {} }
    assert_eq(#s2.schedules, 0)
end)

run("sanitize: corrupt data never crashes, bad entries dropped", function()
    local s = core.sanitize_settings{
        blocked_folders = { "/a/", "/a", 42, "", "/B" },
        allowed_folders = "nope",
        schedules = { { name = "X" }, "junk",
            { name = "Ok", days = "daily",
              start_min = 60, end_min = 120 } },
        strictness = "maximum",
        grace_min = 9999,
        friction_sec = -5,
        session = { until_epoch = "soon" },
        pin_record = { salt = 1, hash = 2 },
        stats = { overrides_today = -3 },
    }
    assert_eq(#s.blocked_folders, 2)
    assert_eq(#s.allowed_folders, 0)
    assert_eq(#s.schedules, 1)
    assert_eq(s.schedules[1].name, "Ok")
    assert_eq(s.strictness, "friction")
    assert_eq(s.grace_min, 120)
    assert_eq(s.friction_sec, 5)
    assert_eq(s.session, nil)
    assert_eq(s.pin_record, nil)
    assert_eq(s.stats.overrides_today, 0)
    local s2 = core.sanitize_settings("garbage")
    assert_eq(#s2.schedules, 2)
end)

run("sanitize: round-trip preserves user settings", function()
    local s = core.sanitize_settings{
        blocked_folders = { "/books/slop" },
        allowed_folders = { "/books/textbooks" },
        schedules = { { name = "Sleep", days = "daily",
            start_min = "23:00", end_min = "07:00",
            enabled = true } },
        strictness = "pin",
        grace_min = 3,
    }
    local s2 = core.sanitize_settings(s)
    assert_eq(s2.blocked_folders[1], "/books/slop")
    assert_eq(s2.schedules[1].start_min, 1380)
    assert_true(s2.schedules[1].enabled)
    assert_eq(s2.strictness, "pin")
    assert_eq(s2.grace_min, 3)
end)

run("format_duration", function()
    assert_eq(core.format_duration(45), "45 min")
    assert_eq(core.format_duration(60), "1 h")
    assert_eq(core.format_duration(90), "1 h 30 min")
    assert_eq(core.format_duration(0), "0 min")
end)
