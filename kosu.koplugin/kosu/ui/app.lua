--[[--
Menu and screen flow for Kosu.

`main.lua` owns the plugin lifecycle. This module owns server setup, the
library, chapter lists, and opening the pager.
]]

local Auth = require("kosu.auth")
local Client = require("kosu.client")
local Http = require("kosu.http")
local Images = require("kosu.images")
local Library = require("kosu.library")
local Paths = require("kosu.paths")
local Persist = require("kosu.persist")
local Progress = require("kosu.progress")
local Session = require("kosu.session")
local Settings = require("kosu.settings")
local Storage = require("kosu.storage")
local version = require("kosu.version")
local Dialogs = require("kosu.ui.dialogs")
local Reader = require("kosu.ui.reader")
local _ = require("gettext")

local App = {}
App.__index = App

function App:new()
    return setmetatable({}, App)
end

function App:load()
    self.storage = Storage.open()
    self.settings = self.storage:load_settings()
    self.progress = self.storage:load_progress()
    self.library_cache = self.storage:load_library()
end

function App:_client_for(server)
    return Client.new(server, Http.request, {
        on_auth = function()
            self.storage:save_settings(self.settings)
        end,
    })
end

function App:_client()
    local server = Settings.active(self.settings)
    if not server then
        return nil, "no_server"
    end
    return self:_client_for(server)
end

function App:_online(callback)
    local NetworkMgr = require("ui/network/manager")
    if NetworkMgr:willRerunWhenOnline(callback) then
        return false
    end
    return true
end

function App:_is_online()
    local NetworkMgr = require("ui/network/manager")
    return NetworkMgr:isOnline()
end

function App:_menu(title, items)
    local Menu = require("ui/widget/menu")
    local UIManager = require("ui/uimanager")
    local menu = Menu:new{
        title = title,
        item_table = items,
        covers_fullscreen = true,
        is_popout = false,
        is_borderless = true,
        title_bar_fm_style = true,
    }
    UIManager:show(menu)
    return menu
end

function App:_replace_menu(menu, title, items)
    if menu and menu.switchItemTable then
        menu:switchItemTable(title, items)
        return menu
    end
    return self:_menu(title, items)
end

function App:add_menu(menu_items)
    menu_items.kosu = {
        text = _("Kosu"),
        sorting_hint = "search",
        sub_item_table = {
            {
                text = _("Library"),
                callback = function()
                    self:open_library()
                end,
            },
            {
                text = _("Continue reading"),
                callback = function()
                    self:continue_reading()
                end,
            },
            {
                text = _("Sync progress"),
                callback = function()
                    self:sync_progress()
                end,
            },
            {
                text = _("Servers"),
                callback = function()
                    self:open_servers()
                end,
            },
            {
                text = _("Read right to left"),
                checked_func = function()
                    return self.settings.reader.direction ~= "ltr"
                end,
                callback = function()
                    if self.settings.reader.direction == "ltr" then
                        self.settings.reader.direction = "rtl"
                    else
                        self.settings.reader.direction = "ltr"
                    end
                    self.storage:save_settings(self.settings)
                end,
            },
            {
                text = _("Newest chapters first"),
                checked_func = function()
                    return self.settings.reader.chapter_order ~= "asc"
                end,
                callback = function()
                    if self.settings.reader.chapter_order == "asc" then
                        self.settings.reader.chapter_order = "desc"
                    else
                        self.settings.reader.chapter_order = "asc"
                    end
                    self.storage:save_settings(self.settings)
                end,
            },
            {
                text = _("Delete downloaded pages and covers"),
                callback = function()
                    self:_confirm_clear_downloads()
                end,
            },
            {
                text = _("About Kosu"),
                callback = function()
                    Dialogs.message(Dialogs.template(
                        _("Kosu %1\nRead manga from a Suwayomi server. Pages are cached on this device, and reading progress is saved back to the server."),
                        version
                    ))
                end,
            },
        },
    }
end

function App:_confirm_clear_downloads()
    Dialogs.confirm(
        _("Delete pages and covers saved on this device? Reading progress is kept."),
        _("Delete"),
        function()
            local ok, err = self.storage:clear_downloads()
            if not ok then
                Dialogs.message(tostring(err))
                return
            end
            Dialogs.message(_("Downloaded pages and covers were deleted."))
        end
    )
end

function App:open_servers()
    local items = {
        {
            text = _("Add server"),
            callback = function()
                self:_pick_auth_mode(function(mode)
                    self:_edit_server(nil, mode)
                end)
            end,
        },
    }
    for i = 1, #self.settings.servers do
        local server = self.settings.servers[i]
        local active = server.id == self.settings.active_server_id
        items[#items + 1] = {
            text = server.name,
            mandatory = active and _("Active") or server.auth_mode,
            callback = function()
                self:_server_actions(server)
            end,
        }
    end
    self._servers_menu = self:_menu(_("Servers"), items)
end

function App:_pick_auth_mode(callback)
    local ButtonDialog = require("ui/widget/buttondialog")
    local UIManager = require("ui/uimanager")
    local dialog
    local function choose(mode)
        UIManager:close(dialog)
        callback(mode)
    end
    dialog = ButtonDialog:new{
        title = _("How does this server log in?"),
        buttons = {
            {{ text = _("No login"), callback = function() choose("none") end }},
            {{ text = _("Basic auth"), callback = function() choose("basic_auth") end }},
            {{ text = _("UI login (JWT)"), callback = function() choose("ui_login") end }},
            {{ text = _("Simple login"), callback = function() choose("simple_login") end }},
            {{ text = _("Cancel"), callback = function() UIManager:close(dialog) end }},
        },
    }
    UIManager:show(dialog)
end

function App:_edit_server(existing, auth_mode)
    local MultiInputDialog = require("ui/widget/multiinputdialog")
    local UIManager = require("ui/uimanager")
    local dialog
    dialog = MultiInputDialog:new{
        title = existing and _("Edit server") or _("Add server"),
        fields = {
            {
                text = existing and existing.name or "",
                hint = _("Name"),
            },
            {
                text = existing and existing.base_url or "http://",
                hint = _("Server URL"),
            },
            {
                text = existing and existing.username or "",
                hint = _("Username"),
            },
            {
                hint = _("Password"),
                text_type = "password",
            },
        },
        buttons = {
            {
                {
                    text = _("Cancel"),
                    id = "close",
                    callback = function()
                        UIManager:close(dialog)
                    end,
                },
                {
                    text = _("Save"),
                    callback = function()
                        local name, base_url, username, password = unpack(dialog:getFields())
                        local fields = {
                            name = name,
                            base_url = base_url,
                            auth_mode = auth_mode or (existing and existing.auth_mode),
                            username = username,
                        }
                        if password ~= "" then
                            fields.password = password
                        elseif not existing then
                            fields.password = ""
                        end
                        local server, err
                        if existing then
                            server, err = Settings.update_server(self.settings, existing.id, fields)
                        else
                            server, err = Settings.add_server(self.settings, fields)
                        end
                        if not server then
                            Dialogs.error(err)
                            return
                        end
                        self.storage:save_settings(self.settings)
                        UIManager:close(dialog)
                        if self._servers_menu then
                            UIManager:close(self._servers_menu)
                            self._servers_menu = nil
                        end
                        self:open_servers()
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function App:_server_actions(server)
    local ButtonDialog = require("ui/widget/buttondialog")
    local UIManager = require("ui/uimanager")
    local dialog
    local function close()
        UIManager:close(dialog)
    end
    dialog = ButtonDialog:new{
        title = server.name,
        buttons = {
            {{
                text = _("Use this server"),
                callback = function()
                    close()
                    Settings.activate(self.settings, server.id)
                    self.storage:save_settings(self.settings)
                    if self._servers_menu then
                        UIManager:close(self._servers_menu)
                    end
                    self:open_servers()
                end,
            }},
            {{
                text = _("Test connection"),
                callback = function()
                    close()
                    self:_test_server(server)
                end,
            }},
            {{
                text = _("Edit"),
                callback = function()
                    close()
                    self:_edit_server(server, server.auth_mode)
                end,
            }},
            {{
                text = _("Delete"),
                callback = function()
                    close()
                    Dialogs.confirm(
                        Dialogs.template(_("Delete %1? Saved progress on this device is kept."), server.name),
                        _("Delete"),
                        function()
                            Settings.delete_server(self.settings, server.id)
                            self.storage:save_settings(self.settings)
                            if self._servers_menu then
                                UIManager:close(self._servers_menu)
                            end
                            self:open_servers()
                        end
                    )
                end,
            }},
        },
    }
    UIManager:show(dialog)
end

function App:_test_server(server)
    local function run()
        if not self:_online(run) then
            return
        end
        local about, err, detail = Dialogs.busy(_("Connecting…"), function()
            return self:_client_for(server):connect()
        end)
        if not about then
            Dialogs.error(err, detail)
            return
        end
        Dialogs.message(Dialogs.template(
            _("Connected to %1 %2."),
            about.name or server.name,
            about.version or ""
        ))
    end
    run()
end

function App:_cached_library(server_id)
    local bucket = self.library_cache.servers and self.library_cache.servers[server_id]
    if type(bucket) ~= "table" or type(bucket.mangas) ~= "table" then
        return nil
    end
    return bucket
end

function App:_store_library(server_id, page, append)
    self.library_cache.servers = self.library_cache.servers or {}
    local previous = self.library_cache.servers[server_id]
    local mangas = page.mangas
    if append and previous and previous.mangas then
        mangas = Library.merge_page(previous.mangas, page.mangas)
    end
    self.library_cache.servers[server_id] = {
        fetched_at = os.time(),
        categories = page.categories or (previous and previous.categories) or {},
        mangas = mangas,
        has_next = page.has_next and true or false,
        offset = page.offset or 0,
    }
    self.storage:save_library(self.library_cache)
    return self.library_cache.servers[server_id]
end

function App:open_library()
    -- Drop any previous menu object. It may already have been closed.
    self._library = nil
    local server = Settings.active(self.settings)
    if not server then
        Dialogs.error("no_server")
        return
    end
    local cached = self:_cached_library(server.id)
    if cached then
        self:_show_library(server, cached, true)
        return
    end
    self:_refresh_library()
end

function App:_refresh_library()
    local function run()
        if not self:_online(run) then
            return
        end
        local page, err, detail = Dialogs.busy(_("Loading library…"), function()
            local client, client_err = self:_client()
            if not client then
                return nil, client_err
            end
            return client:library(0)
        end)
        local server = Settings.active(self.settings)
        if not page then
            local cached = server and self:_cached_library(server.id)
            if cached then
                self:_show_library(server, cached, true)
            else
                Dialogs.error(err, detail)
            end
            return
        end
        local stored = self:_store_library(server.id, page, false)
        self:_show_library(server, stored, false)
    end
    run()
end

function App:_library_more()
    local state = self._library
    if not state or not state.has_next then
        return
    end
    local function run()
        if not self:_online(run) then
            return
        end
        local offset = #state.mangas
        local page, err, detail = Dialogs.busy(_("Loading library…"), function()
            local client, client_err = self:_client()
            if not client then
                return nil, client_err
            end
            return client:library(offset)
        end)
        if not page then
            Dialogs.error(err, detail)
            return
        end
        local server = Settings.active(self.settings)
        local stored = self:_store_library(server.id, page, true)
        state.mangas = stored.mangas
        state.categories = stored.categories
        state.has_next = stored.has_next
        state.offline = false
        self:_render_library()
    end
    run()
end

function App:_show_library(server, bucket, offline)
    self._library = {
        server = server,
        mangas = bucket.mangas or {},
        categories = bucket.categories or {},
        has_next = bucket.has_next and true or false,
        offline = offline and true or false,
        category_id = self._library and self._library.category_id or nil,
        menu = self._library and self._library.menu or nil,
    }
    self:_render_library()
end

function App:_category_name(category_id)
    local categories = self._library and self._library.categories or {}
    for i = 1, #categories do
        if categories[i].id == category_id then
            return categories[i].name
        end
    end
    return _("All")
end

function App:_render_library()
    local state = self._library
    local shown = Library.filter_category(state.mangas, state.category_id)
    local items = {
        {
            text = state.category_id and Dialogs.template(_("Category: %1"), self:_category_name(state.category_id)) or _("Category: All"),
            callback = function()
                self:_pick_category()
            end,
        },
        {
            text = _("Refresh library"),
            callback = function()
                self:_refresh_library()
            end,
        },
    }
    for i = 1, #shown do
        local manga = shown[i]
        items[#items + 1] = {
            text = manga.title,
            mandatory = manga.unread and manga.unread > 0 and tostring(manga.unread) or nil,
            callback = function()
                self:open_manga(manga)
            end,
        }
    end
    if #shown == 0 then
        items[#items + 1] = {
            text = state.offline and _("No saved manga in this category.") or _("No manga in the library yet."),
            callback = function() end,
        }
    end
    if state.has_next then
        items[#items + 1] = {
            text = _("More manga"),
            callback = function()
                self:_library_more()
            end,
        }
    end
    local title = state.offline and _("Library (saved)") or _("Library")
    state.menu = self:_replace_menu(state.menu, title, items)
end

function App:_pick_category()
    local ButtonDialog = require("ui/widget/buttondialog")
    local UIManager = require("ui/uimanager")
    local buttons = {{
        {
            text = _("All"),
            callback = function()
                UIManager:close(self._category_dialog)
                self._library.category_id = nil
                self:_render_library()
            end,
        },
    }}
    local categories = self._library.categories or {}
    for i = 1, #categories do
        local category = categories[i]
        buttons[#buttons + 1] = {{
            text = category.name,
            callback = function()
                UIManager:close(self._category_dialog)
                self._library.category_id = category.id
                self:_render_library()
            end,
        }}
    end
    self._category_dialog = ButtonDialog:new{
        title = _("Category"),
        buttons = buttons,
    }
    UIManager:show(self._category_dialog)
end

function App:_cache_cover(client, manga)
    local server = Settings.active(self.settings)
    if not server or not manga or not manga.id then
        return
    end
    local existing = Paths.find_cover(self.storage.cache_root, server.id, manga.id, Storage.file_ready)
    if existing then
        return existing
    end
    local url, url_err = Images.cover_url(server.base_url, manga.id)
    if not url then
        return nil, url_err
    end
    local base, base_err = Paths.cover_base(self.storage.cache_root, server.id, manga.id)
    if not base then
        return nil, base_err
    end
    local parent = Paths.parent(base)
    self.storage:ensure_dir(parent)
    local part = base .. ".part"
    local headers = Images.headers_for(server.base_url, url, Auth.request_headers(server))
    local ok, response_headers, err = Http.download({
        url = url,
        headers = headers,
        dest = part,
    })
    if not ok then
        return nil, err or response_headers
    end
    local ext = Images.extension_for(
        Storage.prefix(part, 16),
        Auth.header(response_headers, "content-type"),
        url
    )
    local final = base .. ext
    os.remove(final)
    if not os.rename(part, final) then
        os.remove(part)
        return nil, "missing_page"
    end
    return final
end

function App:open_manga(manga)
    local function run()
        if not self:_online(run) then
            return
        end
        local listing, err, detail = Dialogs.busy(_("Loading chapters…"), function()
            local client, client_err = self:_client()
            if not client then
                return nil, client_err
            end
            local found, found_err, found_detail = client:chapters(manga.id)
            if found and #found.chapters == 0 then
                local fetched, fetch_err, fetch_detail = client:fetch_chapters(manga.id)
                if not fetched then
                    return nil, fetch_err, fetch_detail
                end
                found.chapters = fetched.chapters
            end
            if found then
                self:_cache_cover(client, manga)
            end
            return found, found_err, found_detail
        end)
        if not listing then
            Dialogs.error(err, detail)
            return
        end
        if listing.manga and listing.manga.title and listing.manga.title ~= "" then
            manga.title = listing.manga.title
        end
        self:_show_chapters(manga, listing.chapters)
    end
    run()
end

function App:_show_chapters(manga, chapters)
    local ordered = Library.sort_chapters(chapters, self.settings.reader.chapter_order)
    local server = Settings.active(self.settings)
    local items = {}
    local cover = server and Paths.find_cover(self.storage.cache_root, server.id, manga.id, Storage.file_ready)
    if cover then
        items[#items + 1] = {
            text = _("View cover"),
            callback = function()
                self:_show_local_image(cover, manga.title)
            end,
        }
    end
    if #ordered == 0 then
        items[#items + 1] = {
            text = _("No chapters yet."),
            callback = function() end,
        }
    end
    for i = 1, #ordered do
        local chapter = ordered[i]
        local mark = chapter.is_read and _("Read") or nil
        if not mark and chapter.last_page_read and chapter.last_page_read > 0 then
            mark = _("Started")
        end
        items[#items + 1] = {
            text = Library.chapter_label(chapter),
            mandatory = mark,
            callback = function()
                self:open_chapter(manga, chapter, chapters)
            end,
        }
    end
    self:_menu(manga.title or _("Chapters"), items)
end

function App:_show_local_image(path, title)
    local UIManager = require("ui/uimanager")
    local session = Session.new({
        chapter_id = 0,
        pages = { path },
        index = 0,
        chapter_title = title,
    })
    UIManager:show(Reader:new{
        session = session,
        direction = "ltr",
        prefetch = 0,
        full_refresh_every = self.settings.reader.full_refresh_every,
        ensure_page = function()
            return path
        end,
    })
end

function App:_manifest(dir)
    local loaded = Persist.read(Paths.manifest(dir))
    if type(loaded) ~= "table" or type(loaded.pages) ~= "table" then
        return nil
    end
    return loaded
end

function App:_write_manifest(dir, previous, opened, manga, chapter)
    local old_pages = previous and previous.pages or {}
    local pages = {}
    for i = 1, #opened.pages do
        local prior = old_pages[i]
        pages[i] = {
            index = i - 1,
            url = opened.pages[i],
            file = prior and prior.file or nil,
        }
    end
    local manifest = {
        version = 1,
        chapter_id = opened.chapter_id,
        manga_id = (manga and manga.id) or opened.manga_id,
        manga_title = manga and manga.title or nil,
        chapter_title = Library.chapter_label(chapter),
        page_count = opened.page_count,
        pages = pages,
    }
    Persist.write(Paths.manifest(dir), manifest)
    return manifest
end

function App:_ensure_page(server, dir, manifest, index)
    local entry = manifest.pages and manifest.pages[index + 1]
    if not entry or type(entry.url) ~= "string" or entry.url == "" then
        return nil, _("Page unavailable")
    end
    if entry.file then
        local cached = dir .. "/" .. entry.file
        if Storage.file_ready(cached) then
            return cached
        end
    end
    if not self:_is_online() then
        return nil, Dialogs.text("missing_page")
    end
    local headers = Images.headers_for(server.base_url, entry.url, Auth.request_headers(server))
    local part = Paths.page_base(dir, index) .. ".part"
    local ok, response_headers, err = Http.download({
        url = entry.url,
        headers = headers,
        dest = part,
    })
    if not ok then
        return nil, Dialogs.text(response_headers or "network", err)
    end
    local ext = Images.extension_for(
        Storage.prefix(part, 16),
        Auth.header(response_headers, "content-type"),
        entry.url
    )
    local final = Paths.page_base(dir, index) .. ext
    os.remove(final)
    if not os.rename(part, final) then
        os.remove(part)
        return nil, Dialogs.text("missing_page")
    end
    entry.file = Paths.basename(final)
    Persist.write(Paths.manifest(dir), manifest)
    return final
end

function App:_touch(server, session, index)
    local key = Paths.safe(session.chapter_id)
    if not key then
        return nil
    end
    local chapters = Progress.chapters(self.progress, server.id)
    local record = Progress.touch(chapters[key], {
        chapter_id = session.chapter_id,
        manga_id = session.manga_id,
        manga_title = session.manga_title,
        chapter_title = session.chapter_title,
    }, index, Session.page_count(session), os.time())
    chapters[key] = record
    self.storage:save_progress(self.progress)
    return record
end

function App:_push_one(record)
    if not record or not Progress.is_dirty(record) or not self:_is_online() then
        return
    end
    local client = self:_client()
    if not client then
        return
    end
    local ack = client:push_progress(record)
    if not ack then
        return
    end
    Progress.mark_synced(record)
    if ack.is_read then
        record.is_read = true
    end
    self.storage:save_progress(self.progress)
end

function App:_save_chapter(server, dir, manifest)
    Dialogs.busy(_("Saving chapter…"), function()
        for index = 0, #manifest.pages - 1 do
            local path, err = self:_ensure_page(server, dir, manifest, index)
            if not path then
                Dialogs.error("missing_page", err)
                return
            end
        end
        Dialogs.message(_("Chapter saved on this device."))
    end)
end

function App:_show_reader(server, session, manifest, dir, manga, chapters)
    local UIManager = require("ui/uimanager")
    local neighbors = Library.neighbors(chapters or {}, session.chapter_id)
    local reader
    local function after_close(other)
        UIManager:nextTick(function()
            self:open_chapter(manga, other, chapters)
        end)
    end
    reader = Reader:new{
        session = session,
        direction = self.settings.reader.direction,
        prefetch = self.settings.reader.prefetch,
        full_refresh_every = self.settings.reader.full_refresh_every,
        has_previous = neighbors.previous ~= nil,
        has_next = neighbors.next ~= nil,
        ensure_page = function(index)
            return self:_ensure_page(server, dir, manifest, index)
        end,
        on_progress = function(index)
            self:_touch(server, session, index)
        end,
        on_close = function()
            local record = self:_touch(server, session, session.index)
            self:_push_one(record)
        end,
        on_finished = function()
            if not neighbors.next then
                Dialogs.message(_("End of this title."))
                return
            end
            Dialogs.confirm(_("Open the next chapter?"), _("Next chapter"), function()
                UIManager:close(reader)
                after_close(neighbors.next)
            end)
        end,
        on_before_start = function()
            if not neighbors.previous then
                return
            end
            Dialogs.confirm(_("Open the previous chapter?"), _("Previous chapter"), function()
                UIManager:close(reader)
                after_close(neighbors.previous)
            end)
        end,
        on_save = function()
            self:_save_chapter(server, dir, manifest)
        end,
        open_previous = function()
            if neighbors.previous then
                UIManager:close(reader)
                after_close(neighbors.previous)
            end
        end,
        open_next = function()
            if neighbors.next then
                UIManager:close(reader)
                after_close(neighbors.next)
            end
        end,
    }
    UIManager:show(reader)
end

function App:open_chapter(manga, chapter, chapters)
    local server = Settings.active(self.settings)
    if not server then
        Dialogs.error("no_server")
        return
    end
    local dir, dir_err = Paths.chapter_dir(self.storage.cache_root, server.id, chapter.id)
    if not dir then
        Dialogs.error(dir_err)
        return
    end
    self.storage:ensure_dir(dir)
    local manifest = self:_manifest(dir)

    local function show(pages, progress_hint, source_manifest)
        local key = Paths.safe(chapter.id)
        local chapters_map = Progress.chapters(self.progress, server.id)
        local local_record = key and chapters_map[key] or nil
        local merged = local_record
        if progress_hint then
            merged = Progress.merge(local_record, progress_hint, manga and manga.id or chapter.manga_id)
        end
        if not pages or #pages == 0 then
            Dialogs.error("no_pages")
            return
        end
        local session = Session.new({
            chapter_id = chapter.id,
            manga_id = (manga and manga.id) or chapter.manga_id,
            manga_title = (manga and manga.title) or (merged and merged.manga_title),
            chapter_title = (merged and merged.chapter_title) or Library.chapter_label(chapter),
            pages = pages,
            index = merged and merged.last_page_read or 0,
        })
        if merged and key then
            merged.chapter_id = chapter.id
            merged.manga_id = session.manga_id
            merged.manga_title = session.manga_title
            merged.chapter_title = session.chapter_title
            if not merged.page_count or merged.page_count < 1 then
                merged.page_count = #pages
            end
            chapters_map[key] = merged
            self.storage:save_progress(self.progress)
        end
        local entry = source_manifest.pages[session.index + 1]
        local cached = entry and entry.file and Storage.file_ready(dir .. "/" .. entry.file)
        local first_path, first_err
        if cached then
            first_path = dir .. "/" .. entry.file
        else
            first_path, first_err = Dialogs.busy(_("Loading page…"), function()
                return self:_ensure_page(server, dir, source_manifest, session.index)
            end)
        end
        if not first_path then
            Dialogs.message(first_err or Dialogs.text("missing_page"))
            return
        end
        self:_show_reader(server, session, source_manifest, dir, manga, chapters)
    end

    local function from_manifest()
        if not manifest or not manifest.pages or #manifest.pages == 0 then
            return false
        end
        local pages = {}
        for i = 1, #manifest.pages do
            pages[i] = manifest.pages[i].url
        end
        show(pages, nil, manifest)
        return true
    end

    local function online()
        local opened, err, detail = Dialogs.busy(_("Fetching pages…"), function()
            local client, client_err = self:_client()
            if not client then
                return nil, client_err
            end
            return client:open_chapter(chapter.id)
        end)
        if not opened then
            if not from_manifest() then
                Dialogs.error(err, detail)
            end
            return
        end
        if #opened.pages == 0 then
            Dialogs.error("no_pages")
            return
        end
        manifest = self:_write_manifest(dir, manifest, opened, manga, chapter)
        show(opened.pages, opened.server_progress, manifest)
    end

    if manifest and manifest.pages and #manifest.pages > 0 and not self:_is_online() then
        from_manifest()
        return
    end
    if not self:_online(online) then
        return
    end
    online()
end

function App:continue_reading()
    local server = Settings.active(self.settings)
    if not server then
        Dialogs.error("no_server")
        return
    end
    local record = Progress.continue_from(Progress.chapters(self.progress, server.id))
    if not record then
        Dialogs.error("no_progress")
        return
    end
    local manga = {
        id = record.manga_id,
        title = record.manga_title or _("Manga"),
    }
    local chapter = {
        id = record.chapter_id,
        manga_id = record.manga_id,
        name = record.chapter_title or "",
    }
    if self:_is_online() and record.manga_id then
        local client = self:_client()
        local listing = client and client:chapters(record.manga_id)
        if listing and listing.chapters and #listing.chapters > 0 then
            local match = chapter
            for i = 1, #listing.chapters do
                if listing.chapters[i].id == record.chapter_id then
                    match = listing.chapters[i]
                    break
                end
            end
            if listing.manga and listing.manga.title and listing.manga.title ~= "" then
                manga.title = listing.manga.title
            end
            self:open_chapter(manga, match, listing.chapters)
            return
        end
    end
    self:open_chapter(manga, chapter, { chapter })
end

function App:sync_progress()
    local function run()
        if not self:_online(run) then
            return
        end
        local server = Settings.active(self.settings)
        if not server then
            Dialogs.error("no_server")
            return
        end
        local list = Progress.dirty_list(Progress.chapters(self.progress, server.id))
        if #list == 0 then
            Dialogs.message(_("Reading progress is already saved on the server."))
            return
        end
        local failed_code, failed_detail
        local synced = Dialogs.busy(_("Syncing progress…"), function()
            local client, err, detail = self:_client()
            if not client then
                failed_code, failed_detail = err, detail
                return 0
            end
            local count = 0
            for i = 1, #list do
                local ack, push_err, push_detail = client:push_progress(list[i])
                if not ack then
                    failed_code, failed_detail = push_err, push_detail
                    break
                end
                Progress.mark_synced(list[i])
                if ack.is_read then
                    list[i].is_read = true
                end
                count = count + 1
            end
            self.storage:save_progress(self.progress)
            return count
        end)
        if failed_code then
            Dialogs.error(failed_code, failed_detail)
            return
        end
        Dialogs.message(Dialogs.template(_("Synced %1 chapter(s)."), synced or 0))
    end
    run()
end

function App:attach_native_reader(ui)
    local file = ui.document and ui.document.file
    local parsed = Paths.parse_native(self.storage.cache_root, file)
    self.native = parsed
    self.native_ui = parsed and ui or nil
end

function App:on_native_page(page)
    if not self.native or not self.native_ui then
        return
    end
    local server = Settings.find(self.settings, self.native.server_id)
    if not server then
        return
    end
    local document = self.native_ui.document
    local page_count = 0
    if document and document.getPageCount then
        page_count = document:getPageCount() or 0
    end
    local index = Progress.from_koreader_page(page, page_count)
    local key = Paths.safe(self.native.chapter_id)
    if not key then
        return
    end
    local chapters = Progress.chapters(self.progress, server.id)
    local previous = chapters[key]
    local chapter_id = tonumber(self.native.chapter_id) or self.native.chapter_id
    local record = Progress.touch(previous, {
        chapter_id = chapter_id,
        manga_id = previous and previous.manga_id,
        manga_title = previous and previous.manga_title,
        chapter_title = previous and previous.chapter_title,
    }, index, page_count, os.time())
    chapters[key] = record
    self.storage:save_progress(self.progress)
end

function App:on_native_close()
    if not self.native then
        return
    end
    local server = Settings.find(self.settings, self.native.server_id)
    local key = Paths.safe(self.native.chapter_id)
    if server and key then
        local record = Progress.chapters(self.progress, server.id)[key]
        self:_push_one(record)
    end
    self.native = nil
    self.native_ui = nil
end

return App
