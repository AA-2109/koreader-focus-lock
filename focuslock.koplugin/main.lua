--[[--
Focus Lock — KOReader plugin entry point.

Folder-selective reading restriction for self-control: during a
scheduled window (Sleep 23:00-07:00, Study weekdays, ...) or a
manual focus session, books under blocked folders refuse to open,
while always-allowed folders (textbooks) open normally.

Enforcement, in order of preference:
  1. A guarded wrap of ReaderUI:showReader (the entry point the
     file manager, history and collections all open books through)
     refuses a blocked book before it ever renders.
  2. onReaderReady as fallback (book auto-opened at startup, or a
     KOReader version where the wrap does not apply): the book is
     closed again behind a dialog.
  3. A 30-second tick while reading: if a window starts with a
     blocked book already open, warn, wait out the grace period,
     then close it. Suspend/resume re-checks immediately, so
     waking the device inside a window does not grant a free pass
     beyond the grace already running.

Anti-self-sabotage: loosening settings (removing folders,
disabling/deleting schedules, ending a session early, lowering
strictness) while blocking is active goes through the strictness
gate — a countdown ("friction") or a PIN. Tightening is always
free. Emergency override opens blocked folders for a few minutes,
is counted, and cools down before it can be used again.

Honest limit: this is friction, not a prison. The user owns the
device and can disable the plugin or edit settings over USB.
Clock changes move schedule windows (manual sessions also keep a
monotonic in-memory deadline, so they survive clock fiddling
until KOReader restarts).

All rules live in core.lua and are unit-tested off-device.
This file is glue; version-sensitive calls are pcall-guarded.
--]]

local WidgetContainer = require("ui/widget/container/widgetcontainer")
local UIManager = require("ui/uimanager")
local InfoMessage = require("ui/widget/infomessage")
local ButtonDialog = require("ui/widget/buttondialog")
local InputDialog = require("ui/widget/inputdialog")
local ConfirmBox = require("ui/widget/confirmbox")
local Menu = require("ui/widget/menu")
local logger = require("logger")

local core = require("core")
local i18n = require("i18n")

local SETTINGS_KEY = "focuslock_settings"
local TICK_SECONDS = 30

-- Prefer KOReader's native SHA-256 for the PIN record; pure-Lua
-- core.sha256 is the fallback (same output, slower).
local hashfn = core.sha256
local hash_is_native = false
do
    local ok, sha2 = pcall(require, "ffi/sha2")
    if ok and sha2 and sha2.sha256 then
        local native = sha2.sha256
        local probe_ok, probe = pcall(native, "abc")
        if probe_ok and type(probe) == "string" then
            if #probe == 64 and string.find(probe, "^[0-9a-f]+$") then
                hashfn = function(msg)
                    return core.from_hex(native(msg))
                end
                hash_is_native = true
            elseif #probe == 32 then
                hashfn = native
                hash_is_native = true
            end
        end
    end
end

-- Monotonic clock for manual-session deadlines in memory, so
-- changing the wall clock mid-session does not end it early.
local monotonic_now
do
    local ok, time = pcall(require, "ui/time")
    if ok and time and time.now then
        monotonic_now = function()
            local ok2, v = pcall(time.now)
            if ok2 and type(v) == "number" then return v end
            return os.time()
        end
    else
        monotonic_now = function() return os.time() end
    end
end

----------------------------------------------------------------------
-- Settings (global; read fresh so file-manager and reader
-- instances, which KOReader recreates, always agree)
----------------------------------------------------------------------

local function load_settings()
    local raw = nil
    if G_reader_settings then
        local ok, v = pcall(function()
            return G_reader_settings:readSetting(SETTINGS_KEY)
        end)
        if ok then raw = v end
    end
    return core.sanitize_settings(raw)
end

local function save_settings(settings)
    if G_reader_settings then
        pcall(function()
            G_reader_settings:saveSetting(SETTINGS_KEY, settings)
            if G_reader_settings.flush then
                G_reader_settings:flush()
            end
        end)
    end
end

local function now_parts(epoch)
    return os.date("*t", epoch)
end

local function evaluate_now(settings)
    local now = os.time()
    return core.evaluate(settings, now, now_parts(now)), now
end

local function clock_text(epoch)
    return os.date("%H:%M", epoch)
end

local function show_message(text)
    UIManager:show(InfoMessage:new{ text = text })
end

local function random_hex(bytes)
    local parts = {}
    for _ = 1, bytes do
        parts[#parts + 1] = string.format("%02x",
            math.random(0, 255))
    end
    return table.concat(parts)
end

----------------------------------------------------------------------
-- Strictness gate + emergency override (shared by the showReader
-- wrap, which has no plugin instance, and the menu flows)
----------------------------------------------------------------------

local prompt_pin  -- forward declaration

local function friction_gate(seconds, callback)
    local remaining = seconds
    local dialog
    local cancelled = false
    local function tick()
        if cancelled then return end
        remaining = remaining - 1
        if remaining <= 0 then
            UIManager:close(dialog)
            callback()
            return
        end
        if dialog and dialog.setTitle then
            pcall(function()
                dialog:setTitle(i18n.t("friction_text", remaining))
            end)
        end
        UIManager:scheduleIn(1, tick)
    end
    dialog = InfoMessage:new{
        text = i18n.t("friction_text", remaining),
        timeout = seconds + 5,
        dismiss_callback = function() cancelled = true end,
    }
    UIManager:show(dialog)
    UIManager:scheduleIn(1, tick)
end

--- Run callback, gated when loosening during an active block.
local function gate(settings, loosening, callback)
    local info = evaluate_now(settings)
    if not core.needs_gate(settings.strictness, info.active,
            loosening) then
        callback()
        return
    end
    if settings.strictness == "pin" and settings.pin_record then
        prompt_pin(settings, callback)
    else
        friction_gate(settings.friction_sec, callback)
    end
end

prompt_pin = function(settings, callback)
    local dialog
    dialog = InputDialog:new{
        title = i18n.t("pin_title"),
        input_hint = i18n.t("pin_hint"),
        text_type = "password",
        buttons = { {
            {
                text = i18n.t("cancel"),
                callback = function() UIManager:close(dialog) end,
            },
            {
                text = i18n.t("ok"),
                is_enter_default = true,
                callback = function()
                    local text = dialog:getInputText() or ""
                    UIManager:close(dialog)
                    if core.verify_pin(text, settings.pin_record,
                            hashfn) then
                        callback()
                    else
                        show_message(i18n.t("pin_wrong"))
                    end
                end,
            },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

--- Emergency override flow. on_done (optional) runs after a
--- successful override, e.g. to open the book that was refused.
local function emergency_override(on_done)
    local settings = load_settings()
    local now = os.time()
    local ok, wait = core.can_override(settings, now)
    if not ok then
        if settings.override_until_epoch
                and now < settings.override_until_epoch then
            show_message(i18n.t("override_already"))
        else
            show_message(i18n.t("override_cooldown",
                core.format_duration(math.ceil(wait / 60))))
        end
        return
    end
    local today = os.date("%Y-%m-%d", now)
    local confirm
    confirm = ConfirmBox:new{
        text = i18n.t("override_confirm", settings.override_min,
            core.overrides_today(settings, today)),
        ok_text = i18n.t("override_button"),
        ok_callback = function()
            -- The override itself always costs friction, whatever
            -- the strictness mode: it is the escape hatch.
            local function apply()
                local fresh = load_settings()
                local ok2 = core.can_override(fresh, os.time())
                if not ok2 then
                    show_message(i18n.t("override_already"))
                    return
                end
                core.apply_override(fresh, os.time(),
                    os.date("%Y-%m-%d"))
                save_settings(fresh)
                show_message(i18n.t("override_started",
                    fresh.override_min))
                if on_done then on_done() end
            end
            if settings.strictness == "pin"
                    and settings.pin_record then
                prompt_pin(settings, apply)
            elseif settings.strictness == "off" then
                apply()
            else
                friction_gate(settings.friction_sec, apply)
            end
        end,
    }
    UIManager:show(confirm)
end

----------------------------------------------------------------------
-- Blocked-book dialog
----------------------------------------------------------------------

local function book_title(path)
    local name = string.match(path or "", "([^/]+)$") or path or "?"
    return (string.gsub(name, "%.%w+$", ""))
end

--- on_override_done: optional, runs if the user overrides.
--- on_home: optional custom "go to file manager" action (the
--- reader fallback passes a close-book action).
local function show_blocked_dialog(path, info, settings,
        on_override_done, on_home)
    local minutes_left = math.max(1, math.ceil(
        ((info.until_epoch or os.time()) - os.time()) / 60))
    local dialog
    local buttons = { {
        {
            text = i18n.t("go_home"),
            callback = function()
                UIManager:close(dialog)
                if on_home then on_home() end
            end,
        },
    } }
    if settings.allowed_folders[1] then
        buttons[#buttons + 1] = { {
            text = i18n.t("open_allowed"),
            callback = function()
                UIManager:close(dialog)
                if on_home then on_home() end
                local ok, FileManager = pcall(require,
                    "apps/filemanager/filemanager")
                if ok and FileManager and FileManager.instance
                        and FileManager.instance.file_chooser then
                    pcall(function()
                        FileManager.instance.file_chooser
                            :changeToPath(settings.allowed_folders[1])
                    end)
                end
            end,
        } }
    end
    buttons[#buttons + 1] = { {
        text = i18n.t("override_button"),
        callback = function()
            UIManager:close(dialog)
            emergency_override(on_override_done)
        end,
    } }
    dialog = ButtonDialog:new{
        title = i18n.t("blocked_text", book_title(path),
            info.reason or "Focus lock",
            clock_text(info.until_epoch or os.time()),
            core.format_duration(minutes_left)),
        buttons = buttons,
    }
    UIManager:show(dialog)
end

----------------------------------------------------------------------
-- Pre-open interception: wrap ReaderUI:showReader once.
----------------------------------------------------------------------

local function install_showreader_wrap()
    local ok, ReaderUI = pcall(require, "apps/reader/readerui")
    if not ok or type(ReaderUI) ~= "table" then return false end
    if ReaderUI._focuslock_patched then return true end
    if type(ReaderUI.showReader) ~= "function" then return false end
    local original = ReaderUI.showReader
    ReaderUI.showReader = function(self, file, provider, seamless, ...)
        local settings = load_settings()
        local now = os.time()
        local blocked, info = core.is_blocked(settings, file,
            now, now_parts(now))
        if blocked then
            logger.info("FocusLock: refused", tostring(file),
                "until", tostring(info.until_epoch))
            show_blocked_dialog(file, info, settings, function()
                original(self, file, provider, seamless)
            end)
            return
        end
        return original(self, file, provider, seamless, ...)
    end
    ReaderUI._focuslock_patched = true
    return true
end

----------------------------------------------------------------------
-- Plugin
----------------------------------------------------------------------

-- KOReader recreates plugin instances per host (file manager /
-- reader); file-scope state keeps exactly one tick chain alive
-- and preserves the manual-session monotonic deadline.
local tick_owner = nil
local session_mono_deadline = nil

local FocusLock = WidgetContainer:extend{
    name = "focuslock",
    is_doc_only = false,  -- file manager AND reader
}

function FocusLock:init()
    install_showreader_wrap()
    self.ui.menu:registerToMainMenu(self)
    self._blocked_since = nil
    self._warned = false
    tick_owner = self
    UIManager:scheduleIn(TICK_SECONDS, function() self:tick() end)
end

function FocusLock:current_book_path()
    if self.ui and self.ui.document and self.ui.document.file then
        return tostring(self.ui.document.file)
    end
    return nil
end

function FocusLock:close_current_book()
    -- ReaderUI:onClose returns to the file manager on stock
    -- KOReader; fall back to the Close event, then to showing the
    -- file manager directly. All guarded: worst case the blocking
    -- dialog stays up and the user closes the book manually.
    local closed = false
    if self.ui and self.ui.onClose then
        closed = pcall(function() self.ui:onClose() end)
    end
    if not closed and self.ui and self.ui.handleEvent then
        local ok_event, Event = pcall(require, "ui/event")
        if ok_event and Event then
            closed = pcall(function()
                self.ui:handleEvent(Event:new("Close"))
            end)
        end
    end
    if not closed then
        local ok, FileManager = pcall(require,
            "apps/filemanager/filemanager")
        if ok and FileManager and FileManager.showFiles then
            pcall(function() FileManager:showFiles() end)
        end
    end
end

--- Enforcement check for the currently open book. `immediate`
--- skips the grace period (book was just opened into a block).
function FocusLock:enforce(immediate)
    local path = self:current_book_path()
    if not path then
        self._blocked_since = nil
        self._warned = false
        return
    end
    local settings = load_settings()
    -- Manual session: monotonic deadline wins in memory.
    if settings.session and session_mono_deadline
            and monotonic_now() >= session_mono_deadline then
        settings.session = nil
        session_mono_deadline = nil
        save_settings(settings)
    end
    local now = os.time()
    local blocked, info = core.is_blocked(settings, path,
        now, now_parts(now))
    if not blocked then
        self._blocked_since = nil
        self._warned = false
        return
    end
    if immediate or settings.grace_min == 0 then
        self._blocked_since = nil
        self._warned = false
        show_blocked_dialog(path, info, settings, nil, function()
            self:close_current_book()
        end)
        -- Close behind the dialog so dismissing it cannot leave
        -- the blocked book readable.
        UIManager:nextTick(function() self:close_current_book() end)
        return
    end
    local decision, grace_left = core.grace_decision(
        self._blocked_since, now, settings.grace_min)
    if decision == "warn" then
        if not self._blocked_since then
            self._blocked_since = now
        end
        if not self._warned then
            self._warned = true
            show_message(i18n.t("grace_warning",
                info.reason or "Focus lock",
                core.format_duration(math.ceil(grace_left / 60))))
        end
    else  -- close
        self._blocked_since = nil
        self._warned = false
        show_message(i18n.t("grace_closed",
            info.reason or "Focus lock",
            clock_text(info.until_epoch or now)))
        self:close_current_book()
    end
end

function FocusLock:tick()
    if tick_owner ~= self then return end  -- superseded instance
    local ok, err = pcall(function() self:enforce(false) end)
    if not ok then logger.warn("FocusLock tick:", tostring(err)) end
    UIManager:scheduleIn(TICK_SECONDS, function() self:tick() end)
end

function FocusLock:onReaderReady()
    install_showreader_wrap()
    -- Fallback for books the wrap could not intercept.
    UIManager:nextTick(function() self:enforce(true) end)
end

function FocusLock:onResume()
    -- Waking inside a window: re-check now, grace keeps running
    -- from when it started (no free reset by sleeping).
    UIManager:nextTick(function() self:enforce(false) end)
end

function FocusLock:onCloseDocument()
    self._blocked_since = nil
    self._warned = false
end

----------------------------------------------------------------------
-- Small dialog helpers
----------------------------------------------------------------------

function FocusLock:promptText(title, hint, callback, initial)
    local dialog
    dialog = InputDialog:new{
        title = title,
        input = initial or "",
        input_hint = hint,
        buttons = { {
            {
                text = i18n.t("cancel"),
                callback = function() UIManager:close(dialog) end,
            },
            {
                text = i18n.t("next"),
                is_enter_default = true,
                callback = function()
                    local text = dialog:getInputText() or ""
                    UIManager:close(dialog)
                    callback(text)
                end,
            },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function FocusLock:showMenu(title, items)
    local menu
    menu = Menu:new{
        title = title,
        item_table = items,
        close_callback = function() UIManager:close(menu) end,
    }
    UIManager:show(menu)
    return menu
end

--- Mutate settings through the gate. loosening=true for changes
--- that weaken an active block.
function FocusLock:mutate(loosening, fn, after)
    local settings = load_settings()
    gate(settings, loosening, function()
        local fresh = load_settings()
        fn(fresh)
        save_settings(core.sanitize_settings(fresh))
        if after then after() end
    end)
end

----------------------------------------------------------------------
-- Status / session
----------------------------------------------------------------------

function FocusLock:showStatus()
    local settings = load_settings()
    local info, now = evaluate_now(settings)
    local lines = {}
    if info.override_active then
        lines[#lines + 1] = i18n.t("status_override",
            clock_text(info.override_until_epoch))
    elseif info.active then
        local minutes = math.max(1, math.ceil(
            (info.until_epoch - now) / 60))
        lines[#lines + 1] = i18n.t("status_active",
            info.reason or "Focus lock",
            clock_text(info.until_epoch),
            core.format_duration(minutes))
    else
        lines[#lines + 1] = i18n.t("status_inactive")
    end
    if info.next then
        lines[#lines + 1] = i18n.t("status_next", info.next.name,
            os.date("%a %H:%M", info.next.start_epoch))
    else
        lines[#lines + 1] = i18n.t("status_no_next")
    end
    lines[#lines + 1] = i18n.t("status_folders",
        #settings.blocked_folders, #settings.allowed_folders)
    lines[#lines + 1] = i18n.t("status_overrides",
        core.overrides_today(settings, os.date("%Y-%m-%d")),
        settings.stats.total_overrides)
    show_message(table.concat(lines, "\n\n"))
end

function FocusLock:startSessionFlow()
    self:promptText(i18n.t("start_session"),
        i18n.t("session_minutes_hint"), function(text)
            local minutes = tonumber(text)
            if not minutes or minutes < 1 or minutes > 10080 then
                show_message(i18n.t("invalid_minutes"))
                return
            end
            minutes = math.floor(minutes)
            self:mutate(false, function(settings)
                core.start_session(settings, os.time(), minutes)
            end, function()
                session_mono_deadline =
                    monotonic_now() + minutes * 60
                show_message(i18n.t("session_started",
                    core.format_duration(minutes)))
            end)
        end, "60")
end

function FocusLock:endSessionFlow()
    local settings = load_settings()
    if not settings.session then
        show_message(i18n.t("session_none"))
        return
    end
    self:mutate(true, function(fresh)
        core.end_session(fresh)
    end, function()
        session_mono_deadline = nil
        show_message(i18n.t("session_ended"))
    end)
end

----------------------------------------------------------------------
-- Folders
----------------------------------------------------------------------

function FocusLock:currentFolder()
    -- File manager: the folder being browsed. Reader: the open
    -- book's folder. Accessors vary by version; try them guarded.
    local ui = self.ui
    if ui and ui.file_chooser then
        local fc = ui.file_chooser
        if fc.path then return tostring(fc.path) end
        if fc.getPath then
            local ok, p = pcall(function() return fc:getPath() end)
            if ok and p then return tostring(p) end
        end
    end
    local book = self:current_book_path()
    if book then return core.dirname(book) end
    return nil
end

function FocusLock:addFolderFlow(list_key)
    local items = {}
    local current = self:currentFolder()
    if current then
        items[#items + 1] = {
            text = (list_key == "blocked_folders"
                and i18n.t("block_current")
                or i18n.t("allow_current")) .. ": " .. current,
            callback = function() self:addFolder(list_key, current) end,
        }
    end
    items[#items + 1] = {
        text = i18n.t("browse"),
        callback = function()
            local ok, PathChooser = pcall(require,
                "ui/widget/pathchooser")
            if ok and PathChooser then
                local chooser
                chooser = PathChooser:new{
                    path = current or "/mnt/us",
                    onConfirm = function(path)
                        pcall(function()
                            UIManager:close(chooser)
                        end)
                        self:addFolder(list_key, path)
                    end,
                }
                UIManager:show(chooser)
            else
                self:typeFolderFlow(list_key)
            end
        end,
    }
    items[#items + 1] = {
        text = i18n.t("type_path"),
        callback = function() self:typeFolderFlow(list_key) end,
    }
    self:showMenu(i18n.t("add"), items)
end

function FocusLock:typeFolderFlow(list_key)
    self:promptText(i18n.t("type_path"),
        i18n.t("folder_path_hint"), function(text)
            self:addFolder(list_key, text)
        end)
end

function FocusLock:addFolder(list_key, path)
    local norm = core.normalize_path(path)
    if not norm or norm == "." then
        show_message(i18n.t("folder_invalid"))
        return
    end
    -- Adding a blocked folder tightens (free); adding an allowed
    -- folder loosens (gated during a block).
    self:mutate(list_key == "allowed_folders", function(settings)
        local list = settings[list_key]
        for _, existing in ipairs(list) do
            if string.lower(existing) == string.lower(norm) then
                return
            end
        end
        list[#list + 1] = norm
    end, function()
        show_message(i18n.t("folder_added", norm))
    end)
end

function FocusLock:showFolders(list_key, title_key, empty_key)
    local settings = load_settings()
    local items = {}
    if #settings[list_key] == 0 then
        items[#items + 1] = { text = i18n.t(empty_key) }
    end
    for _, folder in ipairs(settings[list_key]) do
        items[#items + 1] = {
            text = folder,
            callback = function()
                local confirm
                confirm = ConfirmBox:new{
                    text = i18n.t("remove_folder_confirm", folder),
                    ok_text = i18n.t("delete"),
                    ok_callback = function()
                        -- Removing a blocked folder loosens;
                        -- removing an allowed folder tightens.
                        self:mutate(list_key == "blocked_folders",
                            function(fresh)
                                local kept = {}
                                for _, f in ipairs(fresh[list_key]) do
                                    if f ~= folder then
                                        kept[#kept + 1] = f
                                    end
                                end
                                fresh[list_key] = kept
                            end, function()
                                show_message(i18n.t(
                                    "folder_removed", folder))
                            end)
                    end,
                }
                UIManager:show(confirm)
            end,
        }
    end
    items[#items + 1] = {
        text = i18n.t("add"),
        callback = function() self:addFolderFlow(list_key) end,
    }
    self:showMenu(i18n.t(title_key), items)
end

----------------------------------------------------------------------
-- Schedules
----------------------------------------------------------------------

function FocusLock:scheduleLine(sched)
    return i18n.t("schedule_line", sched.name,
        core.format_days(sched.days),
        core.format_time(sched.start_min),
        core.format_time(sched.end_min),
        sched.enabled and "" or i18n.t("schedule_off_suffix"))
end

function FocusLock:showSchedules()
    local settings = load_settings()
    local items = {}
    for index, sched in ipairs(settings.schedules) do
        items[#items + 1] = {
            text = self:scheduleLine(sched),
            callback = function()
                self:scheduleActions(index)
            end,
        }
    end
    items[#items + 1] = {
        text = i18n.t("schedule_add"),
        callback = function() self:editScheduleFlow(nil) end,
    }
    self:showMenu(i18n.t("schedules"), items)
end

function FocusLock:scheduleActions(index)
    local settings = load_settings()
    local sched = settings.schedules[index]
    if not sched then return end
    local items = {
        {
            text = sched.enabled and i18n.t("schedule_disable")
                or i18n.t("schedule_enable"),
            callback = function()
                -- Disabling loosens; enabling tightens.
                self:mutate(sched.enabled, function(fresh)
                    if fresh.schedules[index] then
                        fresh.schedules[index].enabled =
                            not sched.enabled
                    end
                end, function() self:showSchedules() end)
            end,
        },
        {
            text = i18n.t("schedule_edit"),
            callback = function() self:editScheduleFlow(index) end,
        },
        {
            text = i18n.t("delete"),
            callback = function()
                local confirm
                confirm = ConfirmBox:new{
                    text = i18n.t("schedule_delete_confirm",
                        sched.name),
                    ok_text = i18n.t("delete"),
                    ok_callback = function()
                        self:mutate(true, function(fresh)
                            table.remove(fresh.schedules, index)
                        end, function() self:showSchedules() end)
                    end,
                }
                UIManager:show(confirm)
            end,
        },
    }
    self:showMenu(self:scheduleLine(sched), items)
end

--- Add (index=nil) or edit a schedule via four prompts.
function FocusLock:editScheduleFlow(index)
    local settings = load_settings()
    local existing = index and settings.schedules[index] or nil
    self:promptText(i18n.t("schedule_add"),
        i18n.t("schedule_name_hint"), function(name)
        self:promptText(name, i18n.t("schedule_days_hint"),
            function(days_text)
            self:promptText(name, i18n.t("schedule_start_hint"),
                function(start_text)
                self:promptText(name, i18n.t("schedule_end_hint"),
                    function(end_text)
                    local sched = core.sanitize_schedule{
                        name = name,
                        enabled = existing and existing.enabled
                            or true,
                        days = core.parse_days(days_text),
                        start_min = core.parse_time(start_text),
                        end_min = core.parse_time(end_text),
                    }
                    if not sched then
                        show_message(i18n.t("schedule_invalid"))
                        return
                    end
                    -- Editing an existing schedule can loosen;
                    -- adding a new enabled one only tightens.
                    self:mutate(index ~= nil, function(fresh)
                        if index then
                            fresh.schedules[index] = sched
                        else
                            fresh.schedules[#fresh.schedules + 1] =
                                sched
                        end
                    end, function()
                        show_message(i18n.t("schedule_saved",
                            self:scheduleLine(sched)))
                    end)
                end, existing
                    and core.format_time(existing.end_min) or "07:00")
            end, existing
                and core.format_time(existing.start_min) or "23:00")
        end, existing and core.format_days(existing.days)
            or "daily")
    end, existing and existing.name or "")
end

----------------------------------------------------------------------
-- Strictness / PIN / grace
----------------------------------------------------------------------

function FocusLock:setPinFlow(done)
    local function prompt(title, hint, callback)
        local dialog
        dialog = InputDialog:new{
            title = title,
            input_hint = hint,
            text_type = "password",
            buttons = { {
                {
                    text = i18n.t("cancel"),
                    callback = function()
                        UIManager:close(dialog)
                    end,
                },
                {
                    text = i18n.t("ok"),
                    is_enter_default = true,
                    callback = function()
                        local text = dialog:getInputText() or ""
                        UIManager:close(dialog)
                        callback(text)
                    end,
                },
            } },
        }
        UIManager:show(dialog)
        dialog:onShowKeyboard()
    end
    prompt(i18n.t("pin_set_title"), i18n.t("pin_set_hint"),
        function(first)
            if #first < 4 then
                show_message(i18n.t("pin_too_short"))
                return
            end
            prompt(i18n.t("pin_confirm_title"),
                i18n.t("pin_confirm_hint"), function(second)
                    if first ~= second then
                        show_message(i18n.t("pin_mismatch"))
                        return
                    end
                    local record = core.make_pin_record(first,
                        core.from_hex(random_hex(16)), hashfn,
                        hash_is_native and 5000 or 1000)
                    self:mutate(false, function(settings)
                        settings.pin_record = record
                    end, function()
                        show_message(i18n.t("pin_set"))
                        if done then done() end
                    end)
                end)
        end)
end

function FocusLock:strictnessFlow()
    local items = {}
    local choices = {
        { "off", "strictness_off_desc" },
        { "friction", "strictness_friction_desc" },
        { "pin", "strictness_pin_desc" },
    }
    for _, choice in ipairs(choices) do
        local mode = choice[1]
        items[#items + 1] = {
            text = i18n.t(choice[2]),
            callback = function()
                local settings = load_settings()
                if mode == "pin" and not settings.pin_record then
                    show_message(i18n.t("pin_needed_first"))
                    self:setPinFlow(function()
                        self:mutate(true, function(fresh)
                            fresh.strictness = "pin"
                        end, function()
                            show_message(i18n.t("settings_saved"))
                        end)
                    end)
                    return
                end
                -- Lowering strictness loosens; raising tightens.
                local rank = { off = 0, friction = 1, pin = 2 }
                local loosening =
                    rank[mode] < rank[settings.strictness]
                self:mutate(loosening, function(fresh)
                    fresh.strictness = mode
                end, function()
                    show_message(i18n.t("settings_saved"))
                end)
            end,
        }
    end
    self:showMenu(i18n.t("strictness_pick"), items)
end

function FocusLock:graceFlow()
    local settings = load_settings()
    self:promptText(i18n.t("grace", settings.grace_min),
        i18n.t("grace_hint"), function(text)
            local minutes = tonumber(text)
            if not minutes or minutes < 0 or minutes > 120 then
                show_message(i18n.t("invalid_number"))
                return
            end
            minutes = math.floor(minutes)
            self:mutate(minutes > settings.grace_min,
                function(fresh) fresh.grace_min = minutes end,
                function()
                    show_message(i18n.t("grace_saved", minutes))
                end)
        end, tostring(settings.grace_min))
end

----------------------------------------------------------------------
-- Menu registration
----------------------------------------------------------------------

function FocusLock:addToMainMenu(menu_items)
    local settings = load_settings()
    menu_items.focus_lock = {
        text = i18n.t("menu_title"),
        sorting_hint = "tools",
        sub_item_table = {
            {
                text = i18n.t("status"),
                callback = function() self:showStatus() end,
            },
            {
                text = i18n.t("start_session"),
                callback = function() self:startSessionFlow() end,
            },
            {
                text = i18n.t("end_session"),
                callback = function() self:endSessionFlow() end,
            },
            {
                text = i18n.t("schedules"),
                callback = function() self:showSchedules() end,
            },
            {
                text = i18n.t("blocked_folders"),
                callback = function()
                    self:showFolders("blocked_folders",
                        "blocked_folders", "folder_none_blocked")
                end,
            },
            {
                text = i18n.t("allowed_folders"),
                callback = function()
                    self:showFolders("allowed_folders",
                        "allowed_folders", "folder_none_allowed")
                end,
            },
            {
                text = i18n.t("strictness",
                    i18n.t("strictness_" .. settings.strictness)),
                callback = function() self:strictnessFlow() end,
            },
            {
                text = i18n.t("set_pin"),
                callback = function() self:setPinFlow() end,
            },
            {
                text = i18n.t("grace", settings.grace_min),
                callback = function() self:graceFlow() end,
            },
            {
                text = i18n.t("emergency_override",
                    settings.override_min),
                callback = function() emergency_override() end,
            },
        },
    }
end

return FocusLock
