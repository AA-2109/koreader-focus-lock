--[[--
Focus Lock — pure logic (no KOReader dependencies, unit-tested).

Folder-selective reading restriction for self-control: during a
scheduled window (Sleep, Study, ...) or a manual focus session,
books under "blocked" folders refuse to open, while books under
"always allowed" folders (textbooks) open normally.

Rules that matter:
  * Folder match is a path-prefix match on a directory boundary:
    /books/slop matches /books/slop/x.epub, not /books/slop2/x.
    Matching is case-insensitive (typing "Slop" still works on a
    case-sensitive Kindle filesystem) and trailing slashes /
    duplicate slashes / "." / ".." segments are normalized away.
  * Longest matching folder wins; on a tie, allowed beats blocked.
    So blocked=/books + allowed=/books/textbooks lets textbooks
    through, and allowed=/books + blocked=/books/slop still blocks
    the slop. Equal paths in both lists: allowed wins.
  * Schedule windows may cross midnight (23:00-07:00). The window
    belongs to the day it *starts*: Fri 23:00-07:00 covers early
    Saturday, not early Friday.
  * An emergency override suspends blocking for a few minutes,
    is counted, and cannot be repeated until a cooldown passes.
  * This is friction, not a prison: the user owns the device.
    core only decides; main.lua enforces and gates settings edits.
--]]

local core = {}

----------------------------------------------------------------------
-- Paths
----------------------------------------------------------------------

--- Normalize a path: trim, backslashes to slashes, collapse "//",
--- resolve "." and ".." lexically, drop trailing slash (root "/"
--- stays). Returns nil for empty/non-string input.
function core.normalize_path(path)
    if type(path) ~= "string" then return nil end
    path = string.gsub(path, "^%s+", "")
    path = string.gsub(path, "%s+$", "")
    if path == "" then return nil end
    path = string.gsub(path, "\\", "/")
    local absolute = string.sub(path, 1, 1) == "/"
    local parts = {}
    for seg in string.gmatch(path, "[^/]+") do
        if seg == ".." then
            if #parts > 0 and parts[#parts] ~= ".." then
                parts[#parts] = nil
            elseif not absolute then
                parts[#parts + 1] = seg
            end
        elseif seg ~= "." then
            parts[#parts + 1] = seg
        end
    end
    local out = table.concat(parts, "/")
    if absolute then out = "/" .. out end
    if out == "" then out = absolute and "/" or "." end
    return out
end

local function lower(s) return string.lower(s) end

--- True when `path` is `folder` itself or lives underneath it.
--- Boundary-aware and case-insensitive.
function core.path_in_folder(path, folder)
    local p = core.normalize_path(path)
    local f = core.normalize_path(folder)
    if not p or not f then return false end
    p, f = lower(p), lower(f)
    if f == "/" then return string.sub(p, 1, 1) == "/" end
    return p == f or string.sub(p, 1, #f + 1) == f .. "/"
end

--- Directory part of a file path ("/a/b/c.epub" -> "/a/b").
function core.dirname(path)
    local p = core.normalize_path(path)
    if not p then return nil end
    local dir = string.match(p, "^(.*)/[^/]+$")
    if dir == nil or dir == "" then
        return string.sub(p, 1, 1) == "/" and "/" or "."
    end
    return dir
end

--- Classify a book path against blocked/allowed folder lists.
--- Returns "blocked", "allowed", or nil (no rule matches).
--- Longest matching folder wins; allowed wins ties.
function core.classify_path(settings, path)
    if type(settings) ~= "table" or not core.normalize_path(path) then
        return nil
    end
    local best_len, best_kind = -1, nil
    local function scan(list, kind)
        if type(list) ~= "table" then return end
        for _, folder in ipairs(list) do
            if core.path_in_folder(path, folder) then
                local len = #core.normalize_path(folder)
                if len > best_len
                        or (len == best_len and kind == "allowed") then
                    best_len, best_kind = len, kind
                end
            end
        end
    end
    scan(settings.blocked_folders, "blocked")
    scan(settings.allowed_folders, "allowed")
    return best_kind
end

----------------------------------------------------------------------
-- Times and weekdays
-- Weekdays use os.date wday numbering: 1=Sunday .. 7=Saturday.
----------------------------------------------------------------------

core.DAY_NAMES = { "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" }
local DAY_BY_NAME = {}
for i, name in ipairs(core.DAY_NAMES) do
    DAY_BY_NAME[string.lower(name)] = i
end
DAY_BY_NAME["sunday"] = 1
DAY_BY_NAME["monday"] = 2
DAY_BY_NAME["tuesday"] = 3
DAY_BY_NAME["wednesday"] = 4
DAY_BY_NAME["thursday"] = 5
DAY_BY_NAME["friday"] = 6
DAY_BY_NAME["saturday"] = 7

--- "23:00" / "7:05" / "7" -> minutes since midnight, or nil.
function core.parse_time(text)
    if type(text) == "number" then
        if text >= 0 and text < 1440 and text == math.floor(text) then
            return text
        end
        return nil
    end
    if type(text) ~= "string" then return nil end
    local h, m = string.match(text, "^%s*(%d%d?)%s*:%s*(%d%d)%s*$")
    if not h then
        h = string.match(text, "^%s*(%d%d?)%s*$")
        m = "0"
    end
    if not h then return nil end
    h, m = tonumber(h), tonumber(m)
    if h > 23 or m > 59 then return nil end
    return h * 60 + m
end

--- Minutes since midnight -> "23:00".
function core.format_time(minutes)
    minutes = math.floor(minutes) % 1440
    return string.format("%02d:%02d",
        math.floor(minutes / 60), minutes % 60)
end

--- Parse a weekday spec: "daily", "weekdays", "weekends",
--- "Mon-Fri", "Mon,Wed,Fri", "Mon Wed". Returns sorted array of
--- wday numbers, or nil when nothing valid was found.
function core.parse_days(text)
    if type(text) == "table" then
        local seen, out = {}, {}
        for _, d in ipairs(text) do
            d = tonumber(d)
            if d and d >= 1 and d <= 7 and not seen[d] then
                seen[d] = true
                out[#out + 1] = d
            end
        end
        table.sort(out)
        if #out == 0 then return nil end
        return out
    end
    if type(text) ~= "string" then return nil end
    local s = string.lower(text)
    s = string.gsub(s, "^%s+", "")
    s = string.gsub(s, "%s+$", "")
    if s == "daily" or s == "every day" or s == "all" then
        return { 1, 2, 3, 4, 5, 6, 7 }
    elseif s == "weekdays" or s == "weekday" then
        return { 2, 3, 4, 5, 6 }
    elseif s == "weekends" or s == "weekend" then
        return { 1, 7 }
    end
    local seen, out = {}, {}
    local function add(d)
        if d and not seen[d] then
            seen[d] = true
            out[#out + 1] = d
        end
    end
    -- Ranges first ("mon-fri", wrapping allowed: "fri-mon").
    s = string.gsub(s, "(%a+)%s*%-%s*(%a+)", function(a, b)
        local da, db = DAY_BY_NAME[a], DAY_BY_NAME[b]
        if da and db then
            local d = da
            while true do
                add(d)
                if d == db then break end
                d = d % 7 + 1
            end
            return " "
        end
        return a .. "-" .. b
    end)
    for word in string.gmatch(s, "%a+") do
        add(DAY_BY_NAME[word])
    end
    table.sort(out)
    if #out == 0 then return nil end
    return out
end

--- Weekday array -> "Mon-Fri" / "Daily" / "Mon, Wed" style label.
function core.format_days(days)
    local parsed = core.parse_days(days)
    if not parsed then return "—" end
    if #parsed == 7 then return "Daily" end
    local set = {}
    for _, d in ipairs(parsed) do set[d] = true end
    if #parsed == 5 and set[2] and set[3] and set[4]
            and set[5] and set[6] then
        return "Weekdays"
    end
    if #parsed == 2 and set[1] and set[7] then return "Weekends" end
    -- Display Monday-first.
    local order = { 2, 3, 4, 5, 6, 7, 1 }
    local names = {}
    for _, d in ipairs(order) do
        if set[d] then names[#names + 1] = core.DAY_NAMES[d] end
    end
    return table.concat(names, ", ")
end

----------------------------------------------------------------------
-- Settings: defaults + sanitization of whatever was persisted
----------------------------------------------------------------------

core.STRICTNESS = { off = true, friction = true, pin = true }

local function clamp_int(value, default, lo, hi)
    value = tonumber(value)
    if not value then return default end
    value = math.floor(value)
    if value < lo then return lo end
    if value > hi then return hi end
    return value
end

local function sanitize_folders(list)
    local out, seen = {}, {}
    if type(list) ~= "table" then return out end
    for _, folder in ipairs(list) do
        local norm = core.normalize_path(folder)
        if norm and not seen[string.lower(norm)] then
            seen[string.lower(norm)] = true
            out[#out + 1] = norm
        end
    end
    return out
end

--- One schedule, or nil when unusable. A window whose start equals
--- its end is rejected (ambiguous: never vs always).
function core.sanitize_schedule(raw)
    if type(raw) ~= "table" then return nil end
    local start_min = core.parse_time(raw.start_min or raw.start)
    local end_min = core.parse_time(raw.end_min or raw["end"])
    local days = core.parse_days(raw.days)
    if not start_min or not end_min or not days
            or start_min == end_min then
        return nil
    end
    local name = raw.name
    if type(name) ~= "string" or name == "" then name = "Focus" end
    name = string.sub(name, 1, 60)
    return {
        name = name,
        enabled = raw.enabled ~= false,
        days = days,
        start_min = start_min,
        end_min = end_min,
    }
end

function core.default_schedules()
    return {
        { name = "Sleep", enabled = false,
          days = { 1, 2, 3, 4, 5, 6, 7 },
          start_min = 23 * 60, end_min = 7 * 60 },
        { name = "Study", enabled = false,
          days = { 2, 3, 4, 5, 6 },
          start_min = 9 * 60, end_min = 17 * 60 },
    }
end

--- Always returns a complete, usable settings table. Passing nil
--- (first run) seeds disabled Sleep/Study example schedules;
--- passing a table (even empty) respects what the user saved.
function core.sanitize_settings(raw)
    local fresh = type(raw) ~= "table"
    raw = fresh and {} or raw
    local s = {}
    s.version = 1
    s.blocked_folders = sanitize_folders(raw.blocked_folders)
    s.allowed_folders = sanitize_folders(raw.allowed_folders)
    s.schedules = {}
    if fresh then
        s.schedules = core.default_schedules()
    elseif type(raw.schedules) == "table" then
        for _, item in ipairs(raw.schedules) do
            local sched = core.sanitize_schedule(item)
            if sched then s.schedules[#s.schedules + 1] = sched end
        end
    end
    if type(raw.session) == "table"
            and tonumber(raw.session.until_epoch) then
        s.session = {
            until_epoch = tonumber(raw.session.until_epoch),
            duration_min = clamp_int(raw.session.duration_min, 60, 1, 10080),
            name = type(raw.session.name) == "string"
                and string.sub(raw.session.name, 1, 60)
                or "Focus session",
        }
    end
    s.override_until_epoch = tonumber(raw.override_until_epoch)
    s.last_override_epoch = tonumber(raw.last_override_epoch)
    s.strictness = core.STRICTNESS[raw.strictness]
        and raw.strictness or "friction"
    if type(raw.pin_record) == "table"
            and type(raw.pin_record.salt) == "string"
            and type(raw.pin_record.hash) == "string" then
        s.pin_record = {
            salt = raw.pin_record.salt,
            hash = raw.pin_record.hash,
            rounds = clamp_int(raw.pin_record.rounds, 1000, 1, 100000),
        }
    end
    s.grace_min = clamp_int(raw.grace_min, 5, 0, 120)
    s.friction_sec = clamp_int(raw.friction_sec, 60, 5, 600)
    s.override_min = clamp_int(raw.override_min, 10, 1, 120)
    s.override_cooldown_min =
        clamp_int(raw.override_cooldown_min, 60, 0, 1440)
    local stats = type(raw.stats) == "table" and raw.stats or {}
    s.stats = {
        date = type(stats.date) == "string" and stats.date or "",
        overrides_today = clamp_int(stats.overrides_today, 0, 0, 100000),
        total_overrides = clamp_int(stats.total_overrides, 0, 0, 1000000),
    }
    return s
end

----------------------------------------------------------------------
-- Schedule evaluation
-- `parts` is an os.date("*t")-style table: wday (1=Sun), hour, min,
-- sec. Epoch math is minute-granular; DST transitions can shift an
-- "until" by an hour twice a year, which is acceptable here.
----------------------------------------------------------------------

local function day_in(days, wday)
    for _, d in ipairs(days) do
        if d == wday then return true end
    end
    return false
end

--- Is this schedule active at `parts`? Returns active, minutes
--- remaining in the window (nil when inactive).
function core.schedule_active(sched, parts)
    if not sched or sched.enabled == false then return false end
    local t = parts.hour * 60 + parts.min
    local start_min, end_min = sched.start_min, sched.end_min
    if start_min < end_min then
        if day_in(sched.days, parts.wday)
                and t >= start_min and t < end_min then
            return true, end_min - t
        end
        return false
    end
    -- Overnight window, owned by its start day.
    if day_in(sched.days, parts.wday) and t >= start_min then
        return true, (1440 - t) + end_min
    end
    local yesterday = parts.wday == 1 and 7 or parts.wday - 1
    if day_in(sched.days, yesterday) and t < end_min then
        return true, end_min - t
    end
    return false
end

--- Next start of any enabled schedule after now, scanning 8 days.
--- Returns { name=..., start_epoch=... } or nil.
function core.next_window(settings, now_epoch, parts)
    local t = parts.hour * 60 + parts.min
    local best = nil
    for offset = 0, 8 do
        local wday = (parts.wday - 1 + offset) % 7 + 1
        for _, sched in ipairs(settings.schedules or {}) do
            if sched.enabled ~= false and day_in(sched.days, wday) then
                local delta_min = offset * 1440 + sched.start_min - t
                if delta_min > 0 then
                    local start_epoch = now_epoch
                        + delta_min * 60 - (parts.sec or 0)
                    if not best or start_epoch < best.start_epoch then
                        best = { name = sched.name,
                                 start_epoch = start_epoch }
                    end
                end
            end
        end
        if best and offset > 0 then break end
    end
    return best
end

--- Full state at a moment:
--- { active, reason, source, until_epoch,
---   override_active, override_until_epoch, next }
--- An active override suspends blocking (active=false) but is
--- reported so the UI can show it.
function core.evaluate(settings, now_epoch, parts)
    local info = { active = false }
    if settings.override_until_epoch
            and now_epoch < settings.override_until_epoch then
        info.override_active = true
        info.override_until_epoch = settings.override_until_epoch
    end
    local best_until, best_name, best_source = nil, nil, nil
    for _, sched in ipairs(settings.schedules or {}) do
        local active, remaining = core.schedule_active(sched, parts)
        if active then
            local until_epoch = now_epoch + remaining * 60
                - (parts.sec or 0)
            if not best_until or until_epoch > best_until then
                best_until, best_name = until_epoch, sched.name
                best_source = "schedule"
            end
        end
    end
    if settings.session
            and now_epoch < settings.session.until_epoch then
        if not best_until
                or settings.session.until_epoch > best_until then
            best_until = settings.session.until_epoch
            best_name = settings.session.name or "Focus session"
            best_source = "session"
        end
    end
    if best_until and not info.override_active then
        info.active = true
        info.reason = best_name
        info.source = best_source
        info.until_epoch = best_until
    elseif best_until then
        -- Would be blocking, but an override is running.
        info.reason = best_name
        info.source = best_source
        info.until_epoch = best_until
    end
    info.next = core.next_window(settings, now_epoch, parts)
    return info
end

--- Should opening `path` be refused right now?
--- Returns blocked (bool), evaluate() info, classification.
function core.is_blocked(settings, path, now_epoch, parts)
    local info = core.evaluate(settings, now_epoch, parts)
    local class = core.classify_path(settings, path)
    return info.active and class == "blocked", info, class
end

----------------------------------------------------------------------
-- Manual sessions, overrides, grace
----------------------------------------------------------------------

function core.start_session(settings, now_epoch, minutes, name)
    minutes = clamp_int(minutes, 60, 1, 10080)
    settings.session = {
        until_epoch = now_epoch + minutes * 60,
        duration_min = minutes,
        name = name or "Focus session",
    }
    return settings.session
end

function core.end_session(settings)
    settings.session = nil
end

--- May an emergency override start now? Returns ok, wait_seconds.
function core.can_override(settings, now_epoch)
    if settings.override_until_epoch
            and now_epoch < settings.override_until_epoch then
        return false, settings.override_until_epoch - now_epoch
    end
    if settings.last_override_epoch
            and settings.override_cooldown_min > 0 then
        local ready = settings.last_override_epoch
            + settings.override_cooldown_min * 60
        if now_epoch < ready then
            return false, ready - now_epoch
        end
    end
    return true, 0
end

--- Start an override; caller checks can_override first. date_str
--- is "YYYY-MM-DD" local, for the per-day counter.
function core.apply_override(settings, now_epoch, date_str)
    settings.override_until_epoch =
        now_epoch + settings.override_min * 60
    settings.last_override_epoch = now_epoch
    if settings.stats.date ~= date_str then
        settings.stats.date = date_str
        settings.stats.overrides_today = 0
    end
    settings.stats.overrides_today =
        settings.stats.overrides_today + 1
    settings.stats.total_overrides =
        settings.stats.total_overrides + 1
    return settings.override_until_epoch
end

function core.overrides_today(settings, date_str)
    if settings.stats.date ~= date_str then return 0 end
    return settings.stats.overrides_today
end

--- A blocked book is open and a window has just become active.
--- blocked_since_epoch: when enforcement first noticed (nil = not
--- yet). Returns "ok" | "warn" | "close", seconds of grace left.
function core.grace_decision(blocked_since_epoch, now_epoch, grace_min)
    if not blocked_since_epoch then return "warn", grace_min * 60 end
    local deadline = blocked_since_epoch + grace_min * 60
    if now_epoch >= deadline then return "close", 0 end
    return "warn", deadline - now_epoch
end

--- Settings edits that loosen restrictions during an active block
--- need the strictness gate; tightening never does.
function core.needs_gate(strictness, block_active, loosening)
    if not block_active or not loosening then return false end
    return strictness == "friction" or strictness == "pin"
end

--- Human duration: 45 -> "45 min", 90 -> "1 h 30 min".
function core.format_duration(minutes)
    minutes = math.max(0, math.floor(minutes + 0.5))
    if minutes < 60 then return minutes .. " min" end
    local h = math.floor(minutes / 60)
    local m = minutes % 60
    if m == 0 then return h .. " h" end
    return h .. " h " .. m .. " min"
end

----------------------------------------------------------------------
-- SHA-256 (pure Lua, arithmetic bit ops — LuaJIT/5.1/5.4 safe)
----------------------------------------------------------------------

local MOD = 4294967296  -- 2^32

local function band(a, b)
    local r, bit = 0, 1
    for _ = 1, 32 do
        local ab, bb = a % 2, b % 2
        if ab == 1 and bb == 1 then r = r + bit end
        a = (a - ab) / 2
        b = (b - bb) / 2
        bit = bit * 2
    end
    return r
end

local function bxor(a, b)
    local r, bit = 0, 1
    for _ = 1, 32 do
        if a % 2 ~= b % 2 then r = r + bit end
        a = math.floor(a / 2)
        b = math.floor(b / 2)
        bit = bit * 2
    end
    return r
end

local function bnot(a) return MOD - 1 - a end

local function rotr(x, n)
    local low = x % (2 ^ n)
    return math.floor(x / (2 ^ n)) + low * (2 ^ (32 - n))
end

local function shr(x, n) return math.floor(x / (2 ^ n)) end

local K = {
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b,
    0x59f111f1, 0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01,
    0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7,
    0xc19bf174, 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc,
    0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da, 0x983e5152,
    0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147,
    0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc,
    0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819,
    0xd6990624, 0xf40e3585, 0x106aa070, 0x19a4c116, 0x1e376c08,
    0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f,
    0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
    0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
}

local H0 = {
    0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
    0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
}

--- SHA-256 of a string, returned as raw 32-byte string.
function core.sha256(msg)
    local bitlen = #msg * 8
    msg = msg .. "\128"
    while (#msg % 64) ~= 56 do msg = msg .. "\0" end
    -- 64-bit big-endian bit length (messages here are small)
    local hi = math.floor(bitlen / MOD)
    local lo = bitlen % MOD
    for _, v in ipairs({ hi, lo }) do
        msg = msg .. string.char(
            math.floor(v / 16777216) % 256,
            math.floor(v / 65536) % 256,
            math.floor(v / 256) % 256,
            v % 256)
    end
    local h = {}
    for i = 1, 8 do h[i] = H0[i] end
    local w = {}
    for block = 1, #msg, 64 do
        for i = 0, 15 do
            local j = block + i * 4
            w[i + 1] = ((string.byte(msg, j) * 256
                + string.byte(msg, j + 1)) * 256
                + string.byte(msg, j + 2)) * 256
                + string.byte(msg, j + 3)
        end
        for i = 17, 64 do
            local x, y = w[i - 15], w[i - 2]
            local s0 = bxor(bxor(rotr(x, 7), rotr(x, 18)), shr(x, 3))
            local s1 = bxor(bxor(rotr(y, 17), rotr(y, 19)), shr(y, 10))
            w[i] = (w[i - 16] + s0 + w[i - 7] + s1) % MOD
        end
        local a, b, c, d, e, f, g, hh =
            h[1], h[2], h[3], h[4], h[5], h[6], h[7], h[8]
        for i = 1, 64 do
            local S1 = bxor(bxor(rotr(e, 6), rotr(e, 11)), rotr(e, 25))
            local ch = bxor(band(e, f), band(bnot(e), g))
            local t1 = (hh + S1 + ch + K[i] + w[i]) % MOD
            local S0 = bxor(bxor(rotr(a, 2), rotr(a, 13)), rotr(a, 22))
            local maj = bxor(bxor(band(a, b), band(a, c)), band(b, c))
            local t2 = (S0 + maj) % MOD
            hh, g, f, e, d, c, b, a =
                g, f, e, (d + t1) % MOD, c, b, a, (t1 + t2) % MOD
        end
        h[1] = (h[1] + a) % MOD
        h[2] = (h[2] + b) % MOD
        h[3] = (h[3] + c) % MOD
        h[4] = (h[4] + d) % MOD
        h[5] = (h[5] + e) % MOD
        h[6] = (h[6] + f) % MOD
        h[7] = (h[7] + g) % MOD
        h[8] = (h[8] + hh) % MOD
    end
    local out = {}
    for i = 1, 8 do
        local v = h[i]
        out[#out + 1] = string.char(
            math.floor(v / 16777216) % 256,
            math.floor(v / 65536) % 256,
            math.floor(v / 256) % 256,
            v % 256)
    end
    return table.concat(out)
end

function core.to_hex(s)
    return (string.gsub(s, ".", function(c)
        return string.format("%02x", string.byte(c))
    end))
end

function core.from_hex(s)
    if type(s) ~= "string" or #s % 2 ~= 0
            or string.find(s, "[^0-9a-fA-F]") then
        return nil
    end
    return (string.gsub(s, "..", function(cc)
        return string.char(tonumber(cc, 16))
    end))
end

--- Constant-time-ish equality for hashes/tags.
function core.secure_eq(a, b)
    if type(a) ~= "string" or type(b) ~= "string" or #a ~= #b then
        return false
    end
    local diff = 0
    for i = 1, #a do
        local x, y = string.byte(a, i), string.byte(b, i)
        -- xor via arithmetic
        local d, bit = 0, 1
        for _ = 1, 8 do
            if x % 2 ~= y % 2 then d = d + bit end
            x = math.floor(x / 2)
            y = math.floor(y / 2)
            bit = bit * 2
        end
        diff = diff + d
    end
    return diff == 0
end

----------------------------------------------------------------------
-- PIN record (salted, iterated SHA-256)
-- hashfn defaults to core.sha256; main.lua may inject KOReader's
-- ffi/sha2 sha256 (same output, much faster) when available.
----------------------------------------------------------------------


-- Pure-Lua SHA-256 costs ~4 ms/hash on desktop, more on e-ink;
-- 1000 rounds keeps the fallback near a second or two. main.lua
-- asks for more rounds when KOReader's native ffi/sha2 is present.
local PIN_ROUNDS = 1000

--- Salted, iterated PIN record. salt: raw bytes string.
function core.make_pin_record(PIN, salt, hashfn, rounds)
    hashfn = hashfn or core.sha256
    rounds = rounds or PIN_ROUNDS
    local h = hashfn(salt .. "\0" .. PIN)
    for _ = 2, rounds do h = hashfn(h .. salt) end
    return { salt = core.to_hex(salt), hash = core.to_hex(h),
             rounds = rounds }
end

function core.verify_pin(PIN, record, hashfn)
    if type(record) ~= "table" or not record.salt or not record.hash then
        return false
    end
    local salt = core.from_hex(record.salt)
    if not salt then return false end
    local rec = core.make_pin_record(
        PIN, salt, hashfn, record.rounds or PIN_ROUNDS)
    return core.secure_eq(rec.hash, record.hash)
end


return core
