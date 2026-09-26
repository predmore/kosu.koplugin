-- Source browsing and follow mutations, with no KOReader widgets.
return function(check, same)
    local Client = require("kosu.client")
    local Json = require("kosu.json")
    local Settings = require("kosu.settings")
    local requests = {}
    local replies = {
        { sources = {
            nodes = { { id = "9876543210123", displayName = "Zeta", lang = "en", supportsLatest = false } },
            pageInfo = { hasNextPage = true },
        } },
        { sources = {
            nodes = { { id = "42", displayName = "Alpha", lang = "ja", supportsLatest = true } },
            pageInfo = { hasNextPage = false },
        } },
        { fetchSourceManga = {
            mangas = { { id = 7, title = "A", inLibrary = false, categories = { nodes = {} } } },
            hasNextPage = true,
        } },
        { categories = { nodes = { { id = 3, name = "Favorites", order = 1, default = false } } } },
        { updateManga = { manga = { id = 7, title = "A", inLibrary = true, categories = { nodes = {} } } } },
        { updateMangaCategories = { manga = {
            id = 7, title = "A", inLibrary = true, categories = { nodes = { { id = 2 }, { id = 3 } } },
        } } },
        { updateMangaCategories = { manga = {
            id = 7, title = "A", inLibrary = true, categories = { nodes = {} },
        } } },
        { updateMangaCategories = { manga = {
            id = 7, title = "A", inLibrary = true, categories = { nodes = {} },
        } } },
        { createCategory = { category = { id = 8, name = "New", order = 2, default = false } } },
    }
    local client = Client.new({ base_url = "http://example.test", auth_mode = "none" }, function(request)
        local payload = assert(Json.decode(request.body))
        requests[#requests + 1] = payload
        return 200, assert(Json.encode({ data = replies[#requests] })), {}
    end)

    local sources = assert(client:sources())
    same(sources[1].name, "Alpha", "sources are sorted by display name")
    same(sources[2].id, "9876543210123", "large source ids stay strings")
    check(not sources[2].supports_latest, "latest support comes from the server")
    same(requests[1].variables.offset, 0, "source browsing starts at the first page")
    same(requests[2].variables.offset, 1, "source browsing loads the next server page")
    local page = assert(client:source_manga(sources[1].id, 2, "SEARCH", "A"))
    same(requests[3].variables.page, 2, "source page number is passed to the server")
    same(requests[3].variables.type, "SEARCH", "search mode is passed to the server")
    same(requests[3].variables.query, "A", "search text is passed to the server")
    check(page.has_next, "source next page is preserved")
    check(not page.mangas[1].in_library, "unfollowed manga stays unfollowed")
    local categories = assert(client:categories())
    same(categories[1].name, "Favorites", "server categories are available for following")
    check(assert(client:follow_manga(7)).in_library, "follow mutation marks manga in the library")
    local categorized = assert(client:set_manga_category(7, 3))
    same(categorized.category_ids[1], 2, "adding a category keeps the old membership")
    same(categorized.category_ids[2], 3, "category mutation returns the new membership")
    same(requests[6].variables.categoryId, 3, "chosen category is sent")
    check(requests[6].query:find("addToCategories: [$categoryId]", 1, true) ~= nil,
        "choosing a category adds membership")
    check(requests[6].query:find("clearCategories", 1, true) == nil,
        "adding a category does not clear other memberships")
    same(#assert(client:set_manga_category(7, nil)).category_ids, 0,
        "Uncategorized clears all category membership")
    check(requests[7].query:find("clearCategories: true", 1, true) ~= nil,
        "Uncategorized explicitly clears all categories")
    same(#assert(client:set_manga_category(7, 0)).category_ids, 0,
        "Suwayomi's default category is treated as Uncategorized")
    check(requests[8].query:find("clearCategories: true", 1, true) ~= nil,
        "the default category id clears memberships")
    same(assert(client:create_category("New")).id, 8, "new category is returned")

    local App = require("kosu.ui.app")
    local Dialogs = package.loaded["kosu.ui.dialogs"]
    Dialogs.busy = function(_, action) return action() end
    local messages = {}
    Dialogs.message = function(message) messages[#messages + 1] = message end
    Dialogs.error = function(code) messages[#messages + 1] = code end
    local app = App:new()
    app.settings = Settings.normalize(nil)
    Settings.add_server(app.settings, { base_url = "http://browse.test", auth_mode = "none" })
    app._library = { menu = {} }
    app._sources_menu = {}
    app._source_menu = {}
    local follow_calls, category_calls, refreshes = 0, 0, 0
    app._online = function() return true end
    app._client = function()
        return {
            follow_manga = function()
                follow_calls = follow_calls + 1
                return { id = 9, in_library = true }
            end,
            set_manga_category = function(_, _, category_id)
                category_calls = category_calls + 1
                return { category_ids = category_id and { 2, category_id } or {} }
            end,
        }
    end
    app._refresh_library = function() refreshes = refreshes + 1 end
    app._render_source = function() end
    local manga = { id = 9, in_library = false }
    app:_follow_in_category(manga, 3)
    check(manga.in_library, "a new follow updates the browse row")
    same(manga.category_ids[1], 2, "follow preserves an existing category")
    same(manga.category_ids[2], 3, "a new follow is placed in the chosen category")
    same(follow_calls, 1, "new title is followed once")
    same(refreshes, 1, "library refreshes after a follow")
    app:_follow_in_category(manga, nil)
    same(follow_calls, 1, "moving an existing follow does not follow again")
    same(category_calls, 2, "an existing follow can move to Uncategorized")
    same(#manga.category_ids, 0, "Uncategorized clears category membership")

    app._render_source = nil
    app._sources_menu = nil
    app._source_menu = nil
    local browsed_page
    local source_calls = 0
    app._client = function()
        return {
            sources = function()
                source_calls = source_calls + 1
                return { { id = "42", name = "Alpha", lang = "ja", supports_latest = true } }
            end,
            source_manga = function(_, _, page_number, kind)
                browsed_page = page_number
                if kind == "LATEST" then
                    return nil, "network"
                end
                if page_number == 2 then
                    return { mangas = { { id = 7, title = "A" } }, has_next = true }
                end
                if page_number == 3 then
                    return { mangas = { { id = 8, title = "B" } }, has_next = false }
                end
                return { mangas = { { id = 7, title = "A" } }, has_next = true }
            end,
        }
    end
    app._menu = function(_, title, items)
        return {
            title = title,
            items = items,
            switchItemTable = function(self, replacement_title, replacement_items)
                self.title = replacement_title
                self.items = replacement_items
            end,
        }
    end
    app:open_sources()
    same(app._sources_menu.items[1].text, "Alpha", "installed sources appear in the browse menu")
    app._sources_menu.items[1].callback()
    same(browsed_page, 1, "source browsing begins on page one")
    same(app._source_menu.items[3].text, "Search", "source menu offers search")
    same(app._source_menu.items[4].text, "A", "source results appear in the menu")

    local popular = app._source_browse
    app._source_menu.items[2].callback()
    same(app._source_browse, popular, "failed Latest request keeps the visible Popular page active")
    same(app._source_menu.items[1].mandatory, "Selected", "failed switch keeps the visible mode")
    app._source_menu.items[#app._source_menu.items].callback()
    same(browsed_page, 2, "More still works after a failed mode switch")
    same(#app._source_browse.mangas, 1, "an overlapping page does not duplicate a title")
    same(app._source_menu.items[#app._source_menu.items].text, "More manga",
        "an overlapping page keeps the server's next-page action")
    app._source_menu.items[#app._source_menu.items].callback()
    same(browsed_page, 3, "the page after an overlap remains reachable")
    same(app._source_menu.items[5].text, "B", "a later unique title is shown")

    local pending
    local delayed_writes = 0
    app._online = function(_, callback)
        pending = callback
        return false
    end
    app._client = function()
        return {
            follow_manga = function()
                delayed_writes = delayed_writes + 1
                return { in_library = true }
            end,
            set_manga_category = function() return { category_ids = { 3 } } end,
        }
    end
    app:_follow_in_category({ id = 11, in_library = false }, 3)
    check(type(pending) == "function", "offline follow has a reconnect callback")
    local first_server = Settings.active(app.settings)
    local other_server = Settings.add_server(app.settings, {
        base_url = "http://other.test", auth_mode = "none",
    })
    Settings.activate(app.settings, other_server.id)
    app._online = function() return true end
    pending()
    same(delayed_writes, 0, "switching servers cancels a delayed follow")
    Settings.activate(app.settings, first_server.id)

    app._online = function(_, callback)
        pending = callback
        return false
    end
    app:_follow_in_category({ id = 12, in_library = false }, 3)
    app._source_menu = nil
    app._source_browse = nil
    app._online = function() return true end
    pending()
    same(delayed_writes, 0, "closing the browse screen cancels a delayed follow")

    app._sources_menu = nil
    app._client = function()
        return { sources = function()
            source_calls = source_calls + 1
            return {}
        end }
    end
    app._online = function(_, callback)
        pending = callback
        return false
    end
    app:open_sources()
    app._library.menu = nil
    app._online = function() return true end
    pending()
    same(source_calls, 1, "closing Kosu cancels a delayed source-list request")
    check(app._sources_menu == nil, "a delayed source list does not reopen after close")
end
