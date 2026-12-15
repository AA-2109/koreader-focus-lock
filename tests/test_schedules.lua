local core = require("core")

-- wday: 1=Sun .. 7=Sat. 2026-12-15 is a Tuesday (wday 3).
local function parts(wday, hour, min)
    return { wday = wday, hour = hour, min = min or 0, sec = 0 }
end

local function sched(name, days, start_min, end_min, enabled)
    return core.sanitize_schedule{
        name = name, days = days, start_min = start_min,
        end_min = end_min, enabled = enabled,
    }
end

run("time: parse and format", function()
    assert_eq(core.parse_time("23:00"), 1380)
    assert_eq(core.parse_time("7:05"), 425)
    assert_eq(core.parse_time("7"), 420)
    assert_eq(core.parse_time("24:00"), nil)
    assert_eq(core.parse_time("12:60"), nil)
    assert_eq(core.parse_time("noon"), nil)
    assert_eq(core.format_time(1380), "23:00")
    assert_eq(core.format_time(425), "07:05")
    assert_eq(core.format_time(0), "00:00")
end)

run("days: parse specs", function()
    assert_eq(table.concat(core.parse_days("daily"), ","),
        "1,2,3,4,5,6,7")
    assert_eq(table.concat(core.parse_days("weekdays"), ","),
        "2,3,4,5,6")
    assert_eq(table.concat(core.parse_days("weekends"), ","), "1,7")
    assert_eq(table.concat(core.parse_days("Mon-Fri"), ","),
        "2,3,4,5,6")
    assert_eq(table.concat(core.parse_days("Mon,Wed,Fri"), ","),
        "2,4,6")
    assert_eq(table.concat(core.parse_days("fri-mon"), ","),
        "2,6,7,1" == "2,6,7,1" and "1,2,6,7" or "")
    assert_eq(core.parse_days("whenever"), nil)
    assert_eq(core.parse_days(""), nil)
end)

run("days: format labels", function()
    assert_eq(core.format_days({ 1, 2, 3, 4, 5, 6, 7 }), "Daily")
    assert_eq(core.format_days({ 2, 3, 4, 5, 6 }), "Weekdays")
    assert_eq(core.format_days({ 1, 7 }), "Weekends")
    assert_eq(core.format_days({ 2, 4 }), "Mon, Wed")
end)

run("schedule: same-day window boundaries", function()
    local study = sched("Study", { 2, 3, 4, 5, 6 }, 540, 1020)
    local active, remaining = core.schedule_active(study,
        parts(3, 9, 0))
    assert_true(active)
    assert_eq(remaining, 480)
    assert_true(core.schedule_active(study, parts(3, 16, 59)))
    assert_true(not core.schedule_active(study, parts(3, 17, 0)))
    assert_true(not core.schedule_active(study, parts(3, 8, 59)))
    -- Saturday: not a study day.
    assert_true(not core.schedule_active(study, parts(7, 10, 0)))
end)

run("schedule: overnight window belongs to start day", function()
    local sleep = sched("Sleep", { 6 }, 1380, 420)  -- Fri 23-07
    local active, remaining = core.schedule_active(sleep,
        parts(6, 23, 30))
    assert_true(active)
    assert_eq(remaining, 450)
    -- Early Saturday is covered (started Friday).
    assert_true(core.schedule_active(sleep, parts(7, 3, 0)))
    assert_true(core.schedule_active(sleep, parts(7, 6, 59)))
    assert_true(not core.schedule_active(sleep, parts(7, 7, 0)))
    -- Early Friday is NOT covered (Thursday not in days).
    assert_true(not core.schedule_active(sleep, parts(6, 3, 0)))
    -- Friday evening before start.
    assert_true(not core.schedule_active(sleep, parts(6, 22, 59)))
end)

run("schedule: disabled never active; equal times rejected", function()
    local off = sched("Off", { 1, 2, 3, 4, 5, 6, 7 }, 0, 1439, false)
    assert_true(not core.schedule_active(off, parts(3, 12, 0)))
    assert_eq(core.sanitize_schedule{
        name = "Bad", days = { 2 }, start_min = 600, end_min = 600,
    }, nil)
    assert_eq(core.sanitize_schedule{ name = "Bad" }, nil)
    assert_eq(core.sanitize_schedule("nope"), nil)
end)

run("evaluate: active schedule reports reason and until", function()
    local s = core.sanitize_settings{ schedules = {
        { name = "Sleep", days = "daily",
          start_min = "23:00", end_min = "07:00" },
    } }
    local now = 1000000
    local info = core.evaluate(s, now, parts(3, 23, 30))
    assert_true(info.active)
    assert_eq(info.reason, "Sleep")
    assert_eq(info.source, "schedule")
    assert_eq(info.until_epoch, now + 450 * 60)
    local day = core.evaluate(s, now, parts(3, 12, 0))
    assert_true(not day.active)
end)

run("evaluate: latest-ending window wins the reason", function()
    local s = core.sanitize_settings{ schedules = {
        { name = "Sleep", days = "daily",
          start_min = "23:00", end_min = "07:00" },
        { name = "Study", days = "daily",
          start_min = "22:00", end_min = "23:45" },
    } }
    local info = core.evaluate(s, 1000000, parts(3, 23, 30))
    assert_eq(info.reason, "Sleep")
end)

run("next_window: later today, tomorrow, none", function()
    local s = core.sanitize_settings{ schedules = {
        { name = "Sleep", days = "daily",
          start_min = "23:00", end_min = "07:00" },
    } }
    local now = 1000000
    local nxt = core.next_window(s, now, parts(3, 12, 0))
    assert_eq(nxt.name, "Sleep")
    assert_eq(nxt.start_epoch, now + 11 * 3600)
    -- Inside the window, next start is tomorrow 23:00.
    local nxt2 = core.next_window(s, now, parts(3, 23, 30))
    assert_eq(nxt2.start_epoch, now + (23 * 60 + 30) * 60)
    local none = core.sanitize_settings{ schedules = {} }
    assert_eq(core.next_window(none, now, parts(3, 12, 0)), nil)
end)

run("is_blocked: folder + window must both match", function()
    local s = core.sanitize_settings{
        blocked_folders = { "/books/slop" },
        allowed_folders = { "/books/textbooks" },
        schedules = { { name = "Sleep", days = "daily",
            start_min = "23:00", end_min = "07:00" } },
    }
    local now = 1000000
    local blocked = core.is_blocked(s, "/books/slop/x.epub",
        now, parts(3, 23, 30))
    assert_true(blocked)
    assert_true(not core.is_blocked(s, "/books/textbooks/y.pdf",
        now, parts(3, 23, 30)))
    assert_true(not core.is_blocked(s, "/books/slop/x.epub",
        now, parts(3, 12, 0)))
    assert_true(not core.is_blocked(s, "/books/other/z.epub",
        now, parts(3, 23, 30)))
end)
