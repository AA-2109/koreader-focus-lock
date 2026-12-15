local i18n = require("i18n")

run("i18n: english strings and formatting", function()
    assert_eq(i18n.t("menu_title"), "Focus lock")
    assert_eq(i18n.t("grace", 5), "Grace period: 5 min…")
    assert_eq(i18n.t("no_such_key"), "no_such_key")
end)

run("i18n: every key used in main.lua exists", function()
    local f = assert(io.open(PLUGIN_DIR .. "/main.lua", "r"))
    local src = f:read("*a")
    f:close()
    local seen = {}
    for key in string.gmatch(src, 'i18n%.t%("([%w_]+)"') do
        seen[key] = true
        -- "strictness_" is a dynamically completed prefix.
        assert_true(i18n.strings[key] ~= nil
            or string.sub(key, -1) == "_",
            "missing string key used in main.lua: " .. key)
    end
    local count = 0
    for _ in pairs(seen) do count = count + 1 end
    assert_true(count >= 20,
        "expected many i18n.t call sites, got " .. count)
end)

run("i18n: no unused string keys", function()
    local f = assert(io.open(PLUGIN_DIR .. "/main.lua", "r"))
    local src = f:read("*a")
    f:close()
    for key in pairs(i18n.strings) do
        -- strictness_off/friction/pin are built dynamically as
        -- "strictness_" .. mode in addToMainMenu.
        local dynamic = key == "strictness_off"
            or key == "strictness_friction" or key == "strictness_pin"
        if not dynamic then
            assert_true(
                string.find(src, '"' .. key .. '"', 1, true) ~= nil,
                "unused string key: " .. key)
        end
    end
end)
