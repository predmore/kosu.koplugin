-- Exercise the category picker and library startup without KOReader widgets.
return function(check, same)
    local Settings = require("kosu.settings")
    local Persist = require("kosu.persist")
    local dialog
    local scheduled = {}
    package.loaded["kosu.storage"] = {}
    package.loaded["kosu.ui.dialogs"] = {
        error = function() end,
        template = function(format, ...)
            local args = { ... }
            return format:gsub("%%(%d+)", function(index)
                return tostring(args[tonumber(index)])
            end)
        end,
    }
    package.loaded["kosu.ui.reader"] = {}
    package.loaded["gettext"] = function(text) return text end
    package.loaded["ui/widget/buttondialog"] = {
        new = function(_, config) return config end,
    }
    package.loaded["ui/uimanager"] = {
        show = function(_, widget) dialog = widget end,
        close = function() end,
        nextTick = function(_, callback) callback() end,
        scheduleIn = function(_, _, callback)
            scheduled[#scheduled + 1] = callback
        end,
    }

    local App = require("kosu.ui.app")
    local settings = Settings.normalize(nil)
    local first = Settings.add_server(settings, { base_url = "http://first.example", auth_mode = "none" })
    local second = Settings.add_server(settings, { base_url = "http://second.example", auth_mode = "none" })
    local saved
    local saves = 0
    local app = App:new()
    app.settings = settings
    app.storage = {
        save_settings = function(_, value)
            saved = assert(Persist.dump(value))
            saves = saves + 1
        end,
    }
    app._render_library = function() end
    local library = {
        mangas = {},
        categories = { { id = 7, name = "Favorites" } },
    }
    app:_show_library(first, library, false, { quiet = true })
    check(app._library.category_id == nil, "new library starts with All")
    app:_pick_category()
    dialog.buttons[2][1].callback()
    same(app._library.category_id, 7, "category picker applies the choice")
    same(saves, 1, "category picker saves the choice immediately")

    app:_show_library(second, library, false, { quiet = true })
    check(app._library.category_id == nil, "other server starts with All")
    app:_show_library(first, library, false, { quiet = true })
    same(app._library.category_id, 7, "category returns after switching servers")

    local reopened = App:new()
    reopened.settings = Settings.normalize(assert(Persist.load(saved)))
    reopened._render_library = function() end
    reopened:_show_library(first, library, false, { quiet = true })
    same(reopened._library.category_id, 7, "category returns after restart")
    reopened.storage = app.storage
    reopened:_pick_category()
    dialog.buttons[1][1].callback()
    same(saves, 2, "choosing All saves immediately")
    check(Settings.library_category(Settings.normalize(assert(Persist.load(saved))), first.id) == nil,
        "All returns after restart")

    local refresh_settings = Settings.normalize(assert(Persist.load(saved)))
    Settings.set_library_category(refresh_settings, first.id, 7)
    local refresh_app = App:new()
    refresh_app.settings = refresh_settings
    refresh_app.storage = app.storage
    refresh_app._render_library = function() end
    refresh_app._is_online = function() return true end
    refresh_app._online = function() return true end
    refresh_app._repaint_now = function() end
    refresh_app._paint_library = function() end
    refresh_app._finish_library_fill = function() end
    refresh_app._store_library = function(_, _, page) return page end
    refresh_app:_show_library(first, library, false, { quiet = true })
    refresh_app._library.menu = {}
    local pages = {
        { mangas = { { id = 1 } }, categories = { { id = 8, name = "New" } }, has_next = true },
        { mangas = {}, categories = { { id = 8, name = "New" } }, has_next = false },
    }
    local fetched = 0
    refresh_app._client = function()
        return { library = function()
            fetched = fetched + 1
            return pages[fetched]
        end }
    end
    refresh_app:_fill_library()
    table.remove(scheduled, 1)()
    same(refresh_app._library.category_id, 7, "partial refresh keeps the saved category")
    same(saves, 2, "partial refresh does not replace the saved category")
    table.remove(scheduled, 1)()
    check(refresh_app._library.category_id == nil, "completed refresh clears a deleted category")
    same(saves, 3, "clearing a deleted category is saved")
    check(Settings.library_category(Settings.normalize(assert(Persist.load(saved))), first.id) == nil,
        "deleted category stays cleared after restart")

    Settings.set_library_category(refresh_settings, first.id, 7)
    refresh_app:_show_library(first, library, false, { quiet = true })
    refresh_app._client = function() return nil, "network" end
    refresh_app:_fill_library()
    table.remove(scheduled, 1)()
    same(refresh_app._library.category_id, 7, "failed refresh keeps the saved category")
    same(saves, 3, "failed refresh does not change settings on disk")

    refresh_app._client = function()
        return { library = function()
            return { mangas = {}, categories = { { id = 7, name = "Favorites" } }, has_next = false }
        end }
    end
    refresh_app:_fill_library()
    table.remove(scheduled, 1)()
    same(refresh_app._library.category_id, 7, "completed refresh keeps an existing category")
    same(saves, 3, "existing category does not trigger a settings save")

    refresh_app._client = function()
        return { library = function()
            return { mangas = {}, categories = { { id = 8, name = "New" } }, has_next = true }
        end }
    end
    refresh_app:_fill_library()
    table.remove(scheduled, 1)()
    same(refresh_app._library.category_id, 7, "stalled refresh keeps the saved category")
    same(saves, 3, "stalled refresh does not change settings on disk")

    -- Closing the pager updates the visible Continue action, even when a
    -- chapter list temporarily covers the shelf.
    local Progress = require("kosu.progress")
    local reader_stub = package.loaded["kosu.ui.reader"]
    reader_stub.new = function(_, config) return config end
    local reading_settings = Settings.normalize(nil)
    local reading_server = Settings.add_server(reading_settings, {
        base_url = "http://reading.example", auth_mode = "none",
    })
    local reading_app = App:new()
    reading_app.settings = reading_settings
    reading_app.progress = Progress.empty()
    reading_app.library_cache = {
        servers = { [reading_server.id] = { mangas = { { id = 1, title = "Title" } } } },
    }
    reading_app.storage = { save_progress = function() end, prune_cache = function() end }
    reading_app._is_online = function() return false end
    reading_app._local_chapters = function() return {} end
    reading_app._progress_hint = function(_, _, chapter) return chapter end
    reading_app._cover_columns = function() return 2 end
    reading_app._cover_file = function() return nil end
    local menu = { page = 1, page_num = 3, updates = 0 }
    function menu:updateItems()
        self.updates = self.updates + 1
        self.visible_continue = self.library_toolbar[1][1].text
    end
    function menu:switchItemTable(title, items)
        self.title = title
        self.item_table = items
        self.page = 1
        self:updateItems()
    end
    reading_app._library = {
        server = reading_server, menu = menu, categories = {},
        mangas = { { id = 1, title = "Title" } },
    }
    local session = {
        chapter_id = 2, manga_id = 1, manga_title = "Title",
        chapter_title = "Chapter", index = 1,
        pages = { "1", "2", "3", "4", "5", "6", "7", "8" },
    }
    reading_app:_touch(reading_server, session, 1, true)
    reading_app:_render_library()
    same(menu.visible_continue, "Continue p.2: Title", "shelf starts at the saved page")
    menu.page = 2
    local first_menu_updates = menu.updates
    reading_app:_show_reader(reading_server, session, {}, "", { id = 1 }, {})
    local reader = dialog
    reader.on_progress(1, true)
    session.index = 4
    reader.on_progress(4)
    reader.on_close()
    same(menu.visible_continue, "Continue p.5: Title", "reader close refreshes the menu toolbar")
    check(menu.updates > first_menu_updates, "reader close updates the existing menu")
    same(reading_app._library.menu, menu, "reader close keeps the same library menu")
    same(menu.page, 2, "reader close keeps the library page")

    reading_app:_show_reader(reading_server, session, {}, "", { id = 1 }, {})
    reader = dialog
    reading_app._chapters_menu = {}
    session.index = 6
    reader.on_progress(6)
    reader.on_close()
    same(menu.visible_continue, "Continue p.5: Title", "covered shelf waits to repaint")
    reading_app._chapters_menu = nil
    reading_app:_flush_library_paint()
    same(menu.visible_continue, "Continue p.7: Title", "chapter list close refreshes Continue")
    local opened_at
    reading_app._open_continue = function(_, target) opened_at = target.index end
    menu.library_toolbar[1][1].callback()
    same(opened_at, 6, "refreshed Continue opens the latest page")

    local next_chapter, next_options
    reading_app.open_chapter = function(_, _, chapter, _, options)
        next_chapter, next_options = chapter, options
        return true
    end
    reading_app:_show_reader(reading_server, session, {}, "", { id = 1 }, {
        { id = 2, source_order = 1 },
        { id = 3, source_order = 2 },
    })
    dialog.on_finished()
    same(next_chapter.id, 3, "turning past the last page opens the next chapter")
    check(next_options.start_at_first_page, "the next chapter opens at its first page")

    -- Saving from the reader protects the chapter before the first missing
    -- page is fetched, including when the download is interrupted.
    local original_write = Persist.write
    local dialogs = package.loaded["kosu.ui.dialogs"]
    dialogs.busy = function(_, action) return action() end
    dialogs.message = function() end
    Persist.write = function() return true end
    local saved_manifest = { pages = { { url = "page", file = "0000.jpg" } }, offline_saved = false }
    reading_app.storage.cache_root = "/cache"
    reading_app._manifest = function() return saved_manifest end
    package.loaded["kosu.storage"].file_ready = function() return true end
    check(not reading_app:_chapter_saved(reading_server, { id = 2 }),
        "a fully read automatic chapter is not labeled Saved")
    local marked_before_fetch
    reading_app._ensure_page = function(_, _, _, current)
        marked_before_fetch = current.offline_saved
        return "page"
    end
    reading_app:_save_chapter(reading_server, "/unused", saved_manifest)
    check(marked_before_fetch, "reader Save marks the chapter offline before downloading")
    check(reading_app:_chapter_saved(reading_server, { id = 2 }),
        "an explicitly saved complete chapter is labeled Saved")
    saved_manifest.offline_saved = false
    marked_before_fetch = nil
    Persist.write = function() return nil, "disk full" end
    reading_app:_save_chapter(reading_server, "/unused", saved_manifest)
    Persist.write = original_write
    check(not marked_before_fetch and saved_manifest.offline_saved == false,
        "a failed marker write stops the offline download")

    -- A long reading session must be current in the on-disk cache index
    -- before closing the reader can evict old automatic chapters.
    local original_time = os.time
    local close_manifest = { pages = { { url = "page" } }, offline_saved = false, last_access_at = 1 }
    local persisted_access
    os.time = function() return 100 end
    Persist.write = function(path, value)
        if path == "/cache/pages/1/2/manifest.lua" then
            persisted_access = value.last_access_at
        end
        return true
    end
    reading_app.storage.prune_cache = function()
        same(persisted_access, 100, "reader close persists recent use before pruning")
    end
    reading_app:_show_reader(reading_server, session, close_manifest, "/cache/pages/1/2", { id = 1 }, {})
    dialog.on_close()
    Persist.write = original_write
    os.time = original_time
end
