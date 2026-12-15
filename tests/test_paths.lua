local core = require("core")

local function settings(blocked, allowed)
    return core.sanitize_settings{
        blocked_folders = blocked or {},
        allowed_folders = allowed or {},
        schedules = {},
    }
end

run("paths: normalize trailing and duplicate slashes", function()
    assert_eq(core.normalize_path("/mnt/us/books/slop/"),
        "/mnt/us/books/slop")
    assert_eq(core.normalize_path("//mnt//us//books//"),
        "/mnt/us/books")
    assert_eq(core.normalize_path("  /a/b  "), "/a/b")
    assert_eq(core.normalize_path("/"), "/")
    assert_eq(core.normalize_path(""), nil)
    assert_eq(core.normalize_path(nil), nil)
    assert_eq(core.normalize_path(42), nil)
end)

run("paths: normalize dot segments and backslashes", function()
    assert_eq(core.normalize_path("/a/b/../c"), "/a/c")
    assert_eq(core.normalize_path("/a/./b"), "/a/b")
    assert_eq(core.normalize_path("/../a"), "/a")
    assert_eq(core.normalize_path("\\mnt\\us\\slop"), "/mnt/us/slop")
end)

run("paths: prefix match respects directory boundary", function()
    assert_true(core.path_in_folder(
        "/mnt/us/books/slop/x.epub", "/mnt/us/books/slop"))
    assert_true(core.path_in_folder(
        "/mnt/us/books/slop/sub/x.epub", "/mnt/us/books/slop/"))
    assert_true(not core.path_in_folder(
        "/mnt/us/books/slop2/x.epub", "/mnt/us/books/slop"))
    assert_true(not core.path_in_folder(
        "/mnt/us/books/slo", "/mnt/us/books/slop"))
    assert_true(core.path_in_folder("/anything.epub", "/"))
end)

run("paths: matching is case-insensitive", function()
    assert_true(core.path_in_folder(
        "/mnt/us/Books/SLOP/x.epub", "/mnt/us/books/slop"))
    assert_true(core.path_in_folder(
        "/mnt/us/books/slop/x.epub", "/MNT/US/BOOKS/Slop"))
end)

run("paths: dirname", function()
    assert_eq(core.dirname("/a/b/c.epub"), "/a/b")
    assert_eq(core.dirname("/c.epub"), "/")
    assert_eq(core.dirname("c.epub"), ".")
end)

run("classify: blocked folder blocks, others pass", function()
    local s = settings({ "/books/slop" }, { "/books/textbooks" })
    assert_eq(core.classify_path(s, "/books/slop/x.epub"), "blocked")
    assert_eq(core.classify_path(s, "/books/textbooks/y.pdf"),
        "allowed")
    assert_eq(core.classify_path(s, "/books/other/z.epub"), nil)
end)

run("classify: allowed subfolder wins inside blocked parent", function()
    local s = settings({ "/books" }, { "/books/textbooks" })
    assert_eq(core.classify_path(s, "/books/textbooks/y.pdf"),
        "allowed")
    assert_eq(core.classify_path(s, "/books/slop/x.epub"), "blocked")
end)

run("classify: blocked subfolder wins inside allowed parent", function()
    local s = settings({ "/books/slop" }, { "/books" })
    assert_eq(core.classify_path(s, "/books/slop/x.epub"), "blocked")
    assert_eq(core.classify_path(s, "/books/textbooks/y.pdf"),
        "allowed")
end)

run("classify: allowed wins an exact tie", function()
    local s = settings({ "/books/mixed" }, { "/books/mixed/" })
    assert_eq(core.classify_path(s, "/books/mixed/x.epub"), "allowed")
end)

run("classify: no folders means nothing blocked", function()
    local s = settings({}, {})
    assert_eq(core.classify_path(s, "/books/slop/x.epub"), nil)
    assert_eq(core.classify_path(s, nil), nil)
end)
