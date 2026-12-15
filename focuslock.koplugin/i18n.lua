--[[--
Focus Lock — UI strings (English only, deliberately; does not
follow KOReader's UI language).
--]]

local i18n = {}

local strings = {
    menu_title = "Focus lock",
    status = "Status…",
    start_session = "Start focus session…",
    end_session = "End focus session early…",
    schedules = "Schedules…",
    blocked_folders = "Blocked folders…",
    allowed_folders = "Always-allowed folders…",
    strictness = "Strictness: %s…",
    strictness_off = "off",
    strictness_friction = "friction",
    strictness_pin = "PIN",
    set_pin = "Set / change PIN…",
    grace = "Grace period: %d min…",
    emergency_override = "Emergency override (%d min)…",
    cancel = "Cancel",
    ok = "OK",
    next = "Next",
    delete = "Delete",
    add = "Add…",
    browse = "Browse for folder…",
    type_path = "Type folder path…",
    block_current = "Block current folder",
    allow_current = "Always allow current folder",
    folder_path_hint = "Folder path, e.g. /mnt/us/books/slop",
    folder_added = "Folder added: %s",
    folder_removed = "Folder removed: %s",
    folder_invalid = "That does not look like a folder path.",
    folder_none_blocked = "No blocked folders yet. Add the folder with your slop books.",
    folder_none_allowed = "No always-allowed folders yet. Add your textbooks folder so it always opens.",
    remove_folder_confirm = "Remove this folder rule?\n\n%s",
    status_active = "Blocking now: %s\nBlocked folders stay closed until %s (%s left).",
    status_inactive = "Not blocking right now.",
    status_override = "Emergency override running until %s. Blocking resumes after that.",
    status_next = "Next window: %s at %s.",
    status_no_next = "No enabled schedule coming up.",
    status_overrides = "Emergency overrides today: %d (total %d).",
    status_folders = "Blocked folders: %d · Always-allowed: %d",
    session_minutes_hint = "Minutes (e.g. 45, 120, 480)",
    session_started = "Focus session started. Blocked folders are closed for %s.",
    session_none = "No focus session is running.",
    session_ended = "Focus session ended.",
    invalid_minutes = "Enter a number of minutes between 1 and 10080.",
    schedule_add = "Add schedule…",
    schedule_name_hint = "Name, e.g. Sleep or Study",
    schedule_days_hint = "Days: daily, weekdays, weekends, Mon-Fri, Mon,Wed",
    schedule_start_hint = "Starts at (HH:MM, e.g. 23:00)",
    schedule_end_hint = "Ends at (HH:MM, e.g. 07:00)",
    schedule_invalid = "Could not parse that. Days like Mon-Fri, times like 23:00, and start must differ from end.",
    schedule_saved = "Schedule saved: %s",
    schedule_delete_confirm = "Delete schedule “%s”?",
    schedule_edit = "Edit…",
    schedule_enable = "Enable",
    schedule_disable = "Disable",
    schedule_line = "%s · %s %s–%s%s",
    schedule_off_suffix = " (off)",
    blocked_text = "“%s” is in a blocked folder.\n\n%s is active until %s (%s left).\nTextbooks and other always-allowed folders still open.",
    go_home = "Go to file manager",
    open_allowed = "Open allowed folder",
    override_button = "Emergency override…",
    override_confirm = "Really override? Blocked folders open for %d min, and this is counted. Overrides today so far: %d.",
    override_started = "Override running for %d min. Use it well.",
    override_cooldown = "Override is cooling down. Next one in %s.",
    override_already = "An override is already running.",
    grace_warning = "Focus lock: %s started. This book closes in %s unless it is in an always-allowed folder.",
    grace_closed = "Focus lock closed this book: %s is active until %s.",
    pin_title = "Enter PIN",
    pin_hint = "Your Focus Lock PIN",
    pin_set_title = "Set PIN",
    pin_set_hint = "New PIN (at least 4 characters)",
    pin_confirm_title = "Repeat PIN",
    pin_confirm_hint = "Same PIN again",
    pin_too_short = "PIN needs at least 4 characters.",
    pin_mismatch = "PINs do not match. Try again.",
    pin_set = "PIN set.",
    pin_wrong = "Wrong PIN.",
    pin_needed_first = "Set a PIN first, then strictness can use it.",
    friction_text = "Blocking is active. If you still want this in %d seconds, it will go ahead.\n\nClosing this dialog cancels.",
    strictness_pick = "How hard should it be to loosen settings while blocking?",
    strictness_off_desc = "Off — change anything anytime",
    strictness_friction_desc = "Friction — wait out a countdown",
    strictness_pin_desc = "PIN — enter your PIN",
    grace_hint = "Grace minutes before an open blocked book closes (0-120)",
    grace_saved = "Grace period: %d min.",
    invalid_number = "Enter a whole number in range.",
    settings_saved = "Saved.",
}

function i18n.t(key, ...)
    local s = strings[key] or key
    if select("#", ...) > 0 then
        local ok, out = pcall(string.format, s, ...)
        if ok then return out end
    end
    return s
end

-- Exposed for the i18n completeness test.
i18n.strings = strings

return i18n
