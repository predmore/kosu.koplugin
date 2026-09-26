--[[
Exit paths. Loaded by tests/run.lua. Does not construct KOReader widgets.
]]

local Exit = require("kosu.exit")

return function(check, same)
    local on_chapters = Exit.reader_close_plan("chapters")
    same(on_chapters.reveal, "chapters", "reader close reveals the chapter list underneath")
    check(not on_chapters.dismiss_under, "reader close leaves the chapter list open")
    check(on_chapters.push_progress, "reader close keeps the progress push")
    check(not on_chapters.delete_cache, "reader close does not delete the cache")
    check(not on_chapters.delete_progress, "reader close does not delete progress")

    local on_library = Exit.reader_close_plan(nil)
    same(on_library.reveal, "library", "reader close reveals the library when no chapter list is open")
    check(on_library.push_progress, "reader close still pushes progress from the library")
    check(not on_library.delete_cache and not on_library.delete_progress, "library reveal keeps saved data")

    local one = Exit.after_close("reader", "chapters", "book")
    same(one.reveal, "chapters", "one close from the reader stops on the chapter list")
    check(not one.dismiss_under, "one reader close does not dismiss the screen under it")

    local library_plan = Exit.menu_close_action("library", "filemanager")
    same(library_plan.destination, "filemanager", "library close returns to the file manager")
    check(library_plan.dismiss_koreader_menu, "library close dismisses the KOReader menu")
    check(not library_plan.delete_cache and not library_plan.delete_progress, "library close keeps cache and progress")

    local library_book = Exit.menu_close_action("library", "book")
    same(library_book.destination, "book", "library close returns to the open book")

    local menu_plan = Exit.menu_close_action("menu", "book")
    same(menu_plan.destination, "book", "Kosu menu close returns to the open book")
    check(menu_plan.dismiss_koreader_menu, "Kosu menu close dismisses the KOReader menu")
    check(not menu_plan.delete_cache and not menu_plan.delete_progress, "menu close keeps cache and progress")

    local menu_files = Exit.menu_close_action("menu", "filemanager")
    same(menu_files.destination, "filemanager", "Kosu menu close returns to the file manager")

    local chapters_plan = Exit.menu_close_action("chapters", "book")
    same(chapters_plan.destination, "library", "chapter list close returns to the library")
    check(not chapters_plan.dismiss_koreader_menu, "chapter list close stays inside Kosu")
    check(not chapters_plan.delete_cache and not chapters_plan.delete_progress, "chapter list close keeps saved data")

    local precache_plan = Exit.menu_close_action("precache", "filemanager")
    same(precache_plan.destination, "chapters", "pre-cache close returns to the chapter list")
    check(not precache_plan.dismiss_koreader_menu, "pre-cache close does not leave Kosu")

    same(Exit.walk_back({ "reader", "chapters", "library" }, "filemanager"), "filemanager", "back from the reader ends at the file manager")
    same(Exit.walk_back({ "reader", "library" }, "book"), "book", "back from the reader ends at the open book")
    same(Exit.walk_back({ "reader", "chapters", "library" }, "book"), "book", "a full back walk does not stay inside Kosu")
    same(Exit.walk_back({ "menu" }, "filemanager"), "filemanager", "Kosu menu back returns to the file manager")
    same(Exit.walk_back({ "menu" }, "book"), "book", "Kosu menu back returns to the open book")
    same(Exit.walk_back({ "library" }, "book"), "book", "library back returns to the open book")
    same(Exit.walk_back({ "reader", "precache", "chapters", "library" }, "filemanager"), "filemanager", "pre-cache does not trap the back walk")
    local servers_plan = Exit.menu_close_action("servers", "filemanager")
    check(not servers_plan.dismiss_koreader_menu, "servers close does not dismiss the KOReader menu")
    check(not servers_plan.delete_cache and not servers_plan.delete_progress, "servers close keeps saved data")
    local other_plan = Exit.menu_close_action("other", "book")
    check(not other_plan.dismiss_koreader_menu, "an unrelated menu close stays out of the KOReader menu")
    check(not other_plan.delete_cache and not other_plan.delete_progress, "an unrelated menu close keeps saved data")
    same(Exit.walk_back({}, "book"), "book", "nothing open is already the book")
    check(Exit.walk_back({ "reader", "chapters", "library" }, "filemanager") ~= "trapped", "back is not trapped in a Kosu widget")
    check(Exit.walk_back({ "reader", "chapters", "library" }, "book") ~= "deleted", "leaving does not delete cache or progress")

    local items = { { text = "Continue" } }
    local closed = 0
    Exit.with_close_row(items, "Close", function()
        closed = closed + 1
    end)
    same(items[1].text, "Close", "close row is the first library row")
    check(items[1].kosu_close, "close row is marked")
    same(items[2].text, "Continue", "the previous first row stays")
    items[1].callback()
    same(closed, 1, "close row runs the leave callback")
    Exit.with_close_row(items, "Close", function() end)
    same(#items, 2, "close row is not added twice")

    check(not Exit.shelf_is_covered(nil), "nothing in front leaves the shelf free")
    check(not Exit.shelf_is_covered({}), "an empty front leaves the shelf free")
    check(Exit.shelf_is_covered({ reader = true }), "the pager covers the shelf")
    check(Exit.shelf_is_covered({ chapters = true }), "the chapter list covers the shelf")
    check(Exit.shelf_is_covered({ precache = true }), "pre-cache covers the shelf")
    check(Exit.shelf_is_covered({ servers = true }), "the server list covers the shelf")
    check(Exit.shelf_is_covered({ sources = true }), "source browsing covers the shelf")
    check(Exit.fill_can_resume({ server_id = "s", done = false }, "s"), "an unfinished walk for this server can resume")
    check(Exit.fill_can_resume({ server_id = "s", done = true, stalled = true }, "s"), "a stalled walk for this server can resume")
    check(not Exit.fill_can_resume({ server_id = "s", done = true }, "s"), "a finished walk does not resume")
    check(not Exit.fill_can_resume({ server_id = "other", done = false }, "s"), "another server's walk does not resume")
    check(not Exit.fill_can_resume(nil, "s"), "a missing walk does not resume")
    check(not Exit.reader_close_releases_library(true), "a chapter change does not release the library walk")
    check(Exit.reader_close_releases_library(false), "leaving the pager releases the library walk")
    check(Exit.reader_close_releases_library(nil), "a normal pager close releases the library walk")

    check(Exit.reopen_servers(false, false), "no open shelf still shows the server list")
    check(not Exit.reopen_servers("ready", false), "using a server leaves the updated shelf up")
    check(not Exit.reopen_servers("prompt", false), "a prompt stays in front of the shelf when switching servers")
    check(not Exit.reopen_servers("error", true), "a fetch error stays in front of the server list")
    check(not Exit.reopen_servers("deferred", true), "a wifi prompt stays in front of the server list")
    check(not Exit.reopen_servers("stale", true), "a stale refresh does not open the server list")
    check(Exit.reopen_servers("ready", true), "delete returns to the server list once the shelf matches")
    check(Exit.reopen_servers("closed", true), "deleting the last server continues on to login")
    check(Exit.reopen_servers(false, true), "delete with no shelf still opens the server list")

    local menu = {}
    local request = { id = 2, server_id = "s", menu = menu }
    check(Exit.library_refresh_applies(request, "s", menu, 2), "a refresh applies while the shelf and server still match")
    check(not Exit.library_refresh_applies(request, "other", menu, 2), "a refresh does not apply after the active server changes")
    check(not Exit.library_refresh_applies(request, "s", nil, 2), "a refresh does not reopen a shelf that was closed")
    check(not Exit.library_refresh_applies(request, "s", menu, 3), "an older refresh does not apply after a newer one")
    check(Exit.library_refresh_applies({ id = 1, server_id = "s", menu = nil }, "s", nil, 1), "the first open may create the shelf")
    check(not Exit.library_refresh_applies(nil, "s", menu, 2), "a missing refresh request does not apply")
end
