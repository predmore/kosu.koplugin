-- Exercise the category picker and library startup without KOReader widgets.
return function(check, same)
    local Settings = require("kosu.settings")
    local Persist = require("kosu.persist")
    local dialog
    local scheduled = {}
    package.loaded["kosu.storage"] = {}
    package.loaded["kosu.ui.dialogs"] = { error = function() end }
    package.loaded["kosu.ui.reader"] = {}
    package.loaded["gettext"] = function(text) return text end
    package.loaded["ui/widget/buttondialog"] = {
        new = function(_, config) return config end,
    }
    package.loaded["ui/uimanager"] = {
        show = function(_, widget) dialog = widget end,
        close = function() end,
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
end
