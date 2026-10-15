--[[--
Menu and screen flow for Kosu.

`main.lua` owns the plugin lifecycle. This module owns server setup, the
library, chapter lists, and opening the pager.
]]

local Auth = require("kosu.auth")
local Client = require("kosu.client")
local Exit = require("kosu.exit")
local Http = require("kosu.http")
local Images = require("kosu.images")
local Library = require("kosu.library")
local Paths = require("kosu.paths")
local Persist = require("kosu.persist")
local Precache = require("kosu.precache")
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
    self.storage:prune_cache()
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
    if self._arm_menu then
        self._arm_menu(menu)
    end
    return menu
end

function App:_cover_columns()
    local Device = require("device")
    local width = Device.screen:getWidth()
    return Library.grid_columns(width)
end

function App:_chapter_columns()
    local Device = require("device")
    local width = Device.screen:getWidth()
    return Library.choice_columns(width)
end

function App:_shelf(title, items, opts)
    opts = opts or {}
    local ShelfMenu = require("kosu.ui.shelf")
    local UIManager = require("ui/uimanager")
    local menu = ShelfMenu:new{
        title = title,
        item_table = items,
        covers_fullscreen = true,
        is_popout = false,
        is_borderless = true,
        title_bar_fm_style = true,
        cover_grid = opts.cover_grid and true or false,
        choice_grid = opts.choice_grid and true or false,
        grid_columns = opts.grid_columns,
        library_toolbar = opts.library_toolbar,
    }
    UIManager:show(menu)
    if self._arm_menu then
        self._arm_menu(menu)
    end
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
    -- One search-menu entry. Library, continue, sync, and servers live on
    -- the library screen that this opens.
    menu_items.kosu = {
        text = _("Kosu"),
        sorting_hint = "search",
        callback = function()
            self:open_library()
        end,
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
    if #self.settings.servers == 0 then
        self:open_login()
        return
    end
    local items = {
        {
            text = _("Add server"),
            callback = function()
                self:open_login()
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

function App:_auth_label(mode)
    if mode == "basic_auth" then
        return _("Basic auth")
    elseif mode == "ui_login" then
        return _("UI login")
    elseif mode == "simple_login" then
        return _("Simple login")
    end
    return _("No login")
end

function App:open_login(opts)
    opts = opts or {}
    local existing = opts.server
    if self._login and self._login.menu and not existing then
        return
    end
    local menu = self._login and self._login.menu
    local has_password = false
    if existing and type(existing.password) == "string" and existing.password ~= "" then
        has_password = true
    end
    self._login = {
        base_url = existing and existing.base_url or "http://",
        auth_mode = existing and existing.auth_mode or "none",
        username = existing and existing.username or "",
        password = "",
        server_id = existing and existing.id or nil,
        has_password = has_password,
        after = opts.after,
        menu = menu,
    }
    self:_render_login()
end

function App:_login_field(title, value, is_password, on_done)
    local InputDialog = require("ui/widget/inputdialog")
    local UIManager = require("ui/uimanager")
    local dialog
    dialog = InputDialog:new{
        title = title,
        input = value or "",
        text_type = is_password and "password" or nil,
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
                    text = _("OK"),
                    callback = function()
                        local entered = dialog:getInputText() or ""
                        UIManager:close(dialog)
                        on_done(entered)
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function App:_render_login()
    local draft = self._login
    if not draft then
        return
    end
    local items = {
        {
            text = _("Server URL"),
            mandatory = draft.base_url ~= "" and draft.base_url or _("Not set"),
            callback = function()
                self:_login_field(_("Server URL"), draft.base_url, false, function(value)
                    draft.base_url = value
                    self:_render_login()
                end)
            end,
        },
        {
            text = _("Login"),
            mandatory = self:_auth_label(draft.auth_mode),
            callback = function()
                draft.auth_mode = Settings.cycle_auth_mode(draft.auth_mode)
                self:_render_login()
            end,
        },
    }
    if Settings.login_needs_credentials(draft.auth_mode) then
        items[#items + 1] = {
            text = _("Username"),
            mandatory = draft.username ~= "" and draft.username or _("Not set"),
            callback = function()
                self:_login_field(_("Username"), draft.username, false, function(value)
                    draft.username = value
                    self:_render_login()
                end)
            end,
        }
        local password_label = _("Not set")
        if draft.password ~= "" then
            password_label = _("Set")
        elseif draft.has_password then
            password_label = _("Saved")
        end
        items[#items + 1] = {
            text = _("Password"),
            mandatory = password_label,
            callback = function()
                self:_login_field(_("Password"), "", true, function(value)
                    draft.password = value
                    self:_render_login()
                end)
            end,
        }
    end
    items[#items + 1] = {
        text = _("Connect"),
        callback = function()
            self:_connect_login()
        end,
    }
    local title = _("Log in")
    if draft.menu and draft.menu.switchItemTable then
        draft.menu = self:_replace_menu(draft.menu, title, items)
    else
        draft.menu = self:_menu(title, items)
    end
    self._login.menu = draft.menu
end

function App:_connect_login()
    local draft = self._login
    if not draft then
        return
    end
    local password = draft.password
    if password == "" and draft.has_password and draft.server_id then
        local existing = Settings.find(self.settings, draft.server_id)
        if existing then
            password = existing.password or ""
        end
    end
    local clean, err = Settings.validate_login({
        base_url = draft.base_url,
        auth_mode = draft.auth_mode,
        username = draft.username,
        password = password,
    })
    if not clean then
        Dialogs.error(err)
        return
    end
    local function run()
        if not self:_online(run) then
            return
        end
        local server, save_err
        if draft.server_id then
            local existing = Settings.find(self.settings, draft.server_id)
            if existing and existing.name and existing.name ~= "" then
                clean.name = existing.name
            end
            server, save_err = Settings.update_server(self.settings, draft.server_id, clean)
        else
            server, save_err = Settings.add_server(self.settings, clean)
        end
        if not server then
            Dialogs.error(save_err)
            return
        end
        Settings.activate(self.settings, server.id)
        self.storage:save_settings(self.settings)
        local about, connect_err, detail = Dialogs.busy(_("Connecting…"), function()
            return self:_client_for(server):connect()
        end)
        if not about then
            if not draft.server_id then
                Settings.delete_server(self.settings, server.id)
                self.storage:save_settings(self.settings)
            end
            Dialogs.error(connect_err, detail)
            return
        end
        local after = draft.after
        local UIManager = require("ui/uimanager")
        if draft.menu then
            UIManager:close(draft.menu)
        end
        self._login = nil
        if self._servers_menu then
            UIManager:close(self._servers_menu)
            self._servers_menu = nil
        end
        Dialogs.message(Dialogs.template(
            _("Connected to %1 %2."),
            about.name or server.name,
            about.version or ""
        ))
        if after == "library" then
            self:open_library()
        elseif after == "continue" then
            self:continue_reading()
        elseif after == "sync" then
            self:sync_progress()
        else
            self:open_servers()
        end
    end
    run()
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
                        self._servers_menu = nil
                    end
                    if Exit.reopen_servers(self:_replace_open_library(), false) then
                        self:open_servers()
                    end
                end,
            }},
            {{
                text = _("Edit"),
                callback = function()
                    close()
                    self:open_login({ server = server })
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
                                self._servers_menu = nil
                            end
                            -- The list comes back only after the replacement
                            -- shelf's walk has succeeded. An in-flight walk
                            -- returns "deferred" and opens the list itself.
                            self._servers_after_library = true
                            local outcome = self:_replace_open_library()
                            if outcome ~= "deferred" then
                                self._servers_after_library = nil
                                if Exit.reopen_servers(outcome, true) then
                                    self:open_servers()
                                end
                            end
                        end
                    )
                end,
            }},
        },
    }
    UIManager:show(dialog)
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
    local stored = Library.store_page(previous, page, append, os.time())
    self.library_cache.servers[server_id] = stored
    self.storage:save_library(self.library_cache)
    return stored
end

function App:_store_chapters(server_id, manga_id, chapters)
    self.library_cache.servers = self.library_cache.servers or {}
    local previous = self.library_cache.servers[server_id] or { mangas = {} }
    local stored = Library.store_chapters(previous, manga_id, chapters)
    self.library_cache.servers[server_id] = stored
    self.storage:save_library(self.library_cache)
    return stored
end

function App:_cover_file(server_id, manga_id)
    return Paths.find_cover(self.storage.cache_root, server_id, manga_id, Storage.file_ready)
end

function App:_local_chapters(server, manga_id)
    if not server or manga_id == nil then
        return {}
    end
    local bucket = self:_cached_library(server.id)
    local saved = {}
    if bucket and type(bucket.chapter_lists) == "table" then
        local list = bucket.chapter_lists[tostring(manga_id)]
        if type(list) == "table" then
            saved = list
        end
    end
    local index_path = Paths.chapter_index(self.storage.cache_root, server.id)
    local indexed = Library.chapters_from_index(index_path and Persist.read(index_path) or nil, manga_id)
    local scanned = Library.chapters_from_manifests(self:_manifests_on_disk(server.id), manga_id)
    return Library.merge_chapters(Library.merge_chapters(saved, indexed), scanned)
end

function App:_manifests_on_disk(server_id)
    local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
    if not ok_lfs then
        return {}
    end
    local dir = Paths.pages_dir(self.storage.cache_root, server_id)
    if not dir or lfs.attributes(dir, "mode") ~= "directory" then
        return {}
    end
    local manifests = {}
    for entry in lfs.dir(dir) do
        if entry ~= "." and entry ~= ".." and Paths.safe(entry) then
            local manifest = self:_manifest(dir .. "/" .. entry)
            if manifest then
                manifests[#manifests + 1] = manifest
            end
        end
    end
    return manifests
end

function App:_remember_chapter(server_id, manifest, chapter)
    local entry = Library.index_entry_from_manifest(manifest, chapter)
    if not entry then
        return
    end
    local path = Paths.chapter_index(self.storage.cache_root, server_id)
    if not path then
        return
    end
    local parent = Paths.parent(path)
    if parent then
        self.storage:ensure_dir(parent)
    end
    local doc = Library.add_index_entry(Persist.read(path), entry)
    Persist.write(path, doc)
end

function App:_progress_map(server)
    if not server then
        return {}
    end
    return Progress.chapters(self.progress, server.id)
end

function App:_server_chapter(server_id, record)
    if not record then
        return nil
    end
    local bucket = self:_cached_library(server_id)
    local lists = bucket and bucket.chapter_lists or {}
    local mangas = bucket and bucket.mangas or {}
    return Library.server_snapshot(record, lists, mangas)
end

function App:_progress_hint(server, chapter)
    if not chapter then
        return nil
    end
    local snap = server and self:_server_chapter(server.id, {
        chapter_id = chapter.id,
        page_count = chapter.page_count,
    }) or nil
    return Library.apply_server_read(chapter, snap)
end

function App:_push_dirty()
    if not self:_is_online() then
        return 0
    end
    local server = Settings.active(self.settings)
    if not server then
        return 0, "no_server"
    end
    local chapters = Progress.chapters(self.progress, server.id)
    local pending = Progress.dirty_list(chapters)
    if #pending == 0 then
        return 0
    end
    local client, client_err, client_detail = self:_client()
    if not client then
        return 0, client_err, client_detail
    end
    local synced = 0
    for i = 1, #pending do
        local record = pending[i]
        local action, chosen = Progress.reconcile(
            record,
            self:_server_chapter(server.id, record),
            record.manga_id
        )
        local key = Paths.safe(record.chapter_id)
        if action == "adopt" and chosen and key then
            chapters[key] = chosen
        elseif action == "push" then
            local ack, err, detail = client:push_progress(chosen or record)
            if not ack then
                self.storage:save_progress(self.progress)
                return synced, err, detail
            end
            Progress.apply_sync(record, ack)
            synced = synced + 1
        end
    end
    self.storage:save_progress(self.progress)
    return synced
end

function App:_invalidate_library_request()
    self._library_request_id = (self._library_request_id or 0) + 1
end

function App:_library_refresh_current(request)
    local server = Settings.active(self.settings)
    return Exit.library_refresh_applies(
        request,
        server and server.id,
        self._library and self._library.menu,
        self._library_request_id
    )
end

function App:_close_open_library()
    if self.close_library then
        self.close_library()
        return
    end
    local menu = self._library and self._library.menu
    if menu and menu.onClose then
        menu:onClose()
    end
end

function App:_replace_open_library()
    if not (self._library and self._library.menu) then
        return false
    end
    local server = Settings.active(self.settings)
    if not server then
        self:_close_open_library()
        return "closed"
    end
    local cached = self:_cached_library(server.id)
    local online = self:_is_online()
    if cached then
        if not online then
            -- Drop any walk from the previous server. Resuming it here would
            -- fold this server's pages into that server's rows.
            self:_stop_library_fill()
            local alert = self:_show_library(server, cached, true)
            return alert and "prompt" or "ready"
        end
        -- Paint the saved shelf, then walk every server page. Progress and
        -- covers wait until that walk finishes so a later page is not stuck
        -- behind the cover download.
        self:_show_library(server, cached, true, { quiet = true, filling = true })
        return self:_fill_library({ followup = true })
    end
    -- The grid has to show this server before any fetch. A fetch that waits
    -- for Wi-Fi, or fails with no cache, must not leave the previous server up.
    self:_show_library(server, {
        mangas = {},
        categories = {},
        has_next = false,
    }, true, { quiet = true, filling = true })
    return self:_fill_library({ busy_first = true, followup = true })
end

function App:open_library()
    -- Drop any previous menu object. It may already have been closed.
    self._servers_after_library = nil
    self:_invalidate_library_request()
    self._library_fill = nil
    self._library = nil
    local server = Settings.active(self.settings)
    if not server then
        self:open_login({ after = "library" })
        return
    end
    local cached = self:_cached_library(server.id)
    if cached then
        local online = self:_is_online()
        -- Saved titles paint first. When the network is already up, the
        -- remaining server pages follow without another tap. Covers and
        -- progress sync run after the walk, so they do not hold the list back.
        self:_show_library(server, cached, true, {
            filling = online,
            quiet = online,
        })
        if online then
            self:_fill_library({ followup = true })
        end
        return
    end
    self:_show_library(server, {
        mangas = {},
        categories = {},
        has_next = false,
    }, true, { quiet = true, filling = true })
    self:_fill_library({ busy_first = true, followup = true })
end

function App:_library_covered()
    return Exit.shelf_is_covered({
        reader = self._reader_open == true,
        chapters = self._chapters_menu ~= nil,
        precache = self._precache_menu ~= nil,
        servers = self._servers_menu ~= nil,
        sources = self._sources_menu ~= nil or self._source_menu ~= nil,
    })
end

function App:_stop_library_fill()
    self:_invalidate_library_request()
    self._library_fill = nil
    self._library_fill_step = nil
    self._library_fill_paused = false
    self._library_finish_pending = nil
    self._library_error = nil
    self._library_paint_pending = nil
end

function App:_release_reader()
    self._reader_handoff = false
    if not self._reader_open then
        return
    end
    self._reader_open = false
    self.storage:prune_cache()
    self:_flush_library_paint()
end

function App:_settle_servers_after_fill(outcome)
    if not self._servers_after_library then
        return
    end
    self._servers_after_library = nil
    if Exit.reopen_servers(outcome, true) then
        self:open_servers()
    end
end

function App:_paint_library(opts)
    if self:_library_covered() then
        self._library_paint_pending = opts or { keep_place = true }
        return
    end
    self._library_paint_pending = nil
    self:_render_library(opts)
end

-- The shelf is marked dirty by render. Flush it before the next request so
-- the saved list is on screen while that request runs.
function App:_repaint_now()
    local UIManager = require("ui/uimanager")
    if UIManager.forceRePaint then
        UIManager:forceRePaint()
    end
end

function App:_flush_library_paint()
    if self:_library_covered() or not self._library or not self._library.menu then
        return
    end
    if self._library_error then
        local err = self._library_error
        self._library_error = nil
        Dialogs.error(err.code, err.detail)
        self:_settle_servers_after_fill("error")
    end
    if self._library_finish_pending then
        local followup = self._library_finish_pending == "followup"
        self._library_finish_pending = nil
        self._library_paint_pending = nil
        self:_finish_library_fill(followup)
    elseif self._library_paint_pending then
        local opts = self._library_paint_pending
        self._library_paint_pending = nil
        self:_render_library(opts)
    end
    if self._library_fill_paused and self._library.filling and self._library_fill_step then
        self._library_fill_paused = false
        local UIManager = require("ui/uimanager")
        UIManager:scheduleIn(0, self._library_fill_step)
    end
end

function App:_finish_library_fill()
    local state = self._library
    if not state then
        return
    end
    state.filling = false
    local fill = self._library_fill
    if self:_library_covered() then
        self._library_finish_pending = true
        self._library_paint_pending = { keep_place = true }
        return
    end
    self:_paint_library({ keep_place = true })
    self:_repaint_now()
    -- Delete asked for the server list. Open it before progress and covers,
    -- which wait until the shelf is in front again.
    if self._servers_after_library then
        self._library_finish_pending = true
        self:_settle_servers_after_fill("ready")
        return
    end
    if fill and fill.followup then
        fill.followup = false
        self:_after_library_shown()
        return
    end
    state.covers_warmed = false
    self:_warm_covers()
end

function App:_clear_missing_category(categories)
    local state = self._library
    if not state or state.category_id == nil or type(categories) ~= "table" then
        return
    end
    for i = 1, #categories do
        if categories[i].id == state.category_id then
            return
        end
    end
    Settings.set_library_category(self.settings, state.server.id, nil)
    self.storage:save_settings(self.settings)
    state.category_id = nil
end

-- Walk every library page. The shelf already showing stays up: each page is
-- folded in, and the saved list is dropped only when the server walk ends.
function App:_fill_library(opts)
    opts = opts or {}
    local server = Settings.active(self.settings)
    if not server or not self._library or not self._library.menu then
        return "stale"
    end
    if self._library.server and self._library.server.id ~= server.id then
        return "stale"
    end
    self:_invalidate_library_request()
    self._library_error = nil
    self._library_finish_pending = nil
    self._library_paint_pending = nil
    self._library_fill_paused = false
    if opts.resume and not Exit.fill_can_resume(self._library_fill, server.id) then
        opts.resume = false
    end
    if not opts.resume then
        self._library_fill = Library.begin_fill(self._library.mangas)
    end
    local fill = self._library_fill
    if not fill then
        return "stale"
    end
    if opts.resume and fill.stalled then
        fill.stalled = false
        fill.done = false
        fill.pages = 0
    end
    fill.server_id = server.id
    if opts.followup then
        fill.followup = true
    end
    local request = {
        id = self._library_request_id,
        server_id = server.id,
        menu = self._library.menu,
    }
    local already_filling = self._library.filling
    self._library.filling = true
    if not already_filling then
        self:_paint_library({ keep_place = true })
    end

    local function step()
        if not self:_library_refresh_current(request) or self._library_fill ~= fill then
            return
        end
        if self:_library_covered() then
            self._library_fill_paused = true
            return
        end
        if not self:_online(step) then
            if self._library and self._library_fill == fill then
                self._library.filling = false
                self:_paint_library({ keep_place = true })
            end
            return
        end
        if not self:_library_refresh_current(request) or self._library_fill ~= fill then
            return
        end
        local offset = Library.fill_offset(fill)
        local function fetch()
            local client, client_err = self:_client()
            if not client then
                return nil, client_err
            end
            return client:library(offset)
        end
        local shelf_empty = #(self._library.mangas or {}) == 0
        local page, err, detail
        if opts.busy_first and shelf_empty and offset == 0 then
            opts.busy_first = false
            page, err, detail = Dialogs.busy(_("Loading library…"), fetch)
        else
            local ok, a, b, c = pcall(fetch)
            if not ok then
                page, err, detail = nil, "error", tostring(a)
            else
                page, err, detail = a, b, c
            end
        end
        if not self:_library_refresh_current(request) or self._library_fill ~= fill then
            return
        end
        server = Settings.active(self.settings)
        if not page then
            if self._library then
                self._library.filling = false
                if not fill.done then
                    self._library.has_next = true
                end
            end
            if self:_library_covered() then
                self._library_error = { code = err, detail = detail }
                self._library_paint_pending = { keep_place = true }
                return
            end
            self:_paint_library({ keep_place = true })
            Dialogs.error(err, detail)
            self:_settle_servers_after_fill("error")
            return
        end
        if not server or not self._library or self._library.server.id ~= server.id then
            return
        end
        local folded = Library.accept_fill_page(fill, page)
        local stored = self:_store_library(server.id, folded, false)
        if not self:_library_refresh_current(request) or self._library_fill ~= fill then
            return
        end
        if not self._library or self._library.server.id ~= server.id then
            return
        end
        self._library.mangas = stored.mangas
        self._library.categories = stored.categories
        self._library.has_next = stored.has_next and true or false
        self._library.offline = false
        self._library.filling = not fill.done
        if fill.done then
            -- A failed or stalled walk cannot confirm that a saved category
            -- has been removed from the server.
            if not fill.stalled then
                self:_clear_missing_category(page.categories)
            end
            self:_finish_library_fill()
            return
        end
        self:_paint_library({ keep_place = true })
        self:_repaint_now()
        local UIManager = require("ui/uimanager")
        UIManager:scheduleIn(0, step)
    end

    self._library_fill_step = step
    local function start()
        if not self:_library_refresh_current(request) or self._library_fill ~= fill then
            return "stale"
        end
        self:_repaint_now()
        if not self:_online(start) then
            if self._library and self._library_fill == fill then
                self._library.filling = false
                self:_paint_library({ keep_place = true })
                self:_repaint_now()
            end
            return "deferred"
        end
        local UIManager = require("ui/uimanager")
        UIManager:scheduleIn(0, step)
        -- Not "ready": the walk has only been queued. Delete waits for it
        -- to finish before opening the server list.
        return "deferred"
    end
    return start()
end

function App:_refresh_library()
    if not (self._library and self._library.menu) then
        self:open_library()
        return
    end
    return self:_fill_library({ busy_first = true, followup = true })
end

function App:_library_more()
    local state = self._library
    if not state or not state.has_next or state.filling then
        return
    end
    local server_id = state.server and state.server.id
    if Exit.fill_can_resume(self._library_fill, server_id) then
        self:_fill_library({ resume = true, busy_first = true, followup = true })
        return
    end
    self:_fill_library({ busy_first = true, followup = true })
end

function App:_show_library(server, bucket, offline, opts)
    opts = opts or {}
    local previous = self._library
    self._library = {
        server = server,
        mangas = bucket.mangas or {},
        categories = bucket.categories or {},
        has_next = bucket.has_next and true or false,
        offline = offline and true or false,
        category_id = Settings.library_category(self.settings, server.id),
        menu = previous and previous.menu or nil,
        covers_warmed = false,
        filling = opts.filling and true or false,
    }
    self:_render_library()
    if opts.quiet then
        return false
    end
    return self:_after_library_shown()
end

function App:_after_library_shown()
    local state = self._library
    if not state or not self:_is_online() then
        return false
    end
    local alert = false
    local pending = Progress.dirty_list(self:_progress_map(state.server))
    if #pending > 0 then
        local _, err, detail = Dialogs.busy(_("Syncing progress…"), function()
            return self:_push_dirty()
        end)
        if err then
            Dialogs.error(err, detail)
            alert = true
        end
        -- Continue's page label is taken from progress, which sync may adopt.
        if self._library == state then
            self:_render_library({ keep_place = true })
        end
    end
    self:_warm_covers()
    return alert
end

function App:_warm_covers()
    local state = self._library
    if not state or state.covers_warmed or not self:_is_online() then
        return
    end
    state.covers_warmed = true
    local missing = Library.missing_cover_ids(state.mangas, function(id)
        return self:_cover_file(state.server.id, id) ~= nil
    end)
    if #missing == 0 then
        return
    end
    Dialogs.busy(_("Downloading covers…"), function()
        local client = self:_client()
        if not client then
            return
        end
        for i = 1, #state.mangas do
            local manga = state.mangas[i]
            if not self:_cover_file(state.server.id, manga.id) then
                self:_cache_cover(client, manga)
            end
        end
    end)
    if not self._reader_open then
        self.storage:prune_cache()
    end
    if self._library == state then
        self:_render_library({ keep_place = true })
    end
end

function App:_sort_label()
    local sort = self.settings.library and self.settings.library.sort or "title"
    if sort == "title_desc" then
        return _("Sort: Title (Z-A)")
    elseif sort == "unread" then
        return _("Sort: Unread")
    elseif sort == "last_read" then
        return _("Sort: Last read")
    end
    return _("Sort: Title")
end

function App:_cycle_sort()
    local current = self.settings.library and self.settings.library.sort or "title"
    self.settings.library = self.settings.library or Settings.library_defaults()
    self.settings.library.sort = Settings.cycle_library_sort(current)
    self.storage:save_settings(self.settings)
    self:_render_library()
end

function App:_toggle_unread_only()
    self.settings.library = self.settings.library or Settings.library_defaults()
    self.settings.library.unread_only = not self.settings.library.unread_only
    self.storage:save_settings(self.settings)
    self:_render_library()
end

function App:_continue_target()
    local server = Settings.active(self.settings)
    if not server then
        return nil
    end
    local bucket = self:_cached_library(server.id)
    local mangas = bucket and bucket.mangas or {}
    local progress = self:_progress_map(server)
    local target = Library.continue_target(progress, mangas)
    if not target or target.chapter_id == nil then
        return target
    end
    local chapters = self:_local_chapters(server, target.manga_id)
    local view
    for i = 1, #chapters do
        if chapters[i].id == target.chapter_id or tostring(chapters[i].id) == tostring(target.chapter_id) then
            view = self:_progress_hint(server, chapters[i])
            break
        end
    end
    if not view then
        view = self:_progress_hint(server, {
            id = target.chapter_id,
            last_page_read = target.index or 0,
            last_read_at = 0,
            is_read = false,
        })
    end
    local record = progress[tostring(target.chapter_id)]
    local state = Library.reading_state(view, record)
    if state.is_read then
        local nxt = Library.next_unread(chapters, target.chapter_id, progress)
        if nxt then
            return {
                manga_id = target.manga_id,
                manga_title = target.manga_title,
                chapter_id = nxt.id,
                chapter_title = Library.chapter_label(nxt),
                index = 0,
                source = target.source,
            }
        end
    elseif record and not record.is_read then
        -- A saved chapter row can be newer than the library summary. Stay on
        -- this chapter and use that page. A jump to the next unread stays at 0.
        target.index = state.index
    end
    return target
end

function App:_open_continue(target)
    if not target or not target.chapter_id then
        Dialogs.error("no_progress")
        return
    end
    local server = Settings.active(self.settings)
    if not server then
        Dialogs.error("no_server")
        return
    end
    local manga = {
        id = target.manga_id,
        title = target.manga_title or _("Manga"),
    }
    local chapters = self:_local_chapters(server, manga.id)
    local chapter
    for i = 1, #chapters do
        if chapters[i].id == target.chapter_id then
            chapter = chapters[i]
            break
        end
    end
    if not chapter then
        chapter = {
            id = target.chapter_id,
            manga_id = target.manga_id,
            name = target.chapter_title or "",
            last_page_read = target.index or 0,
            last_read_at = 0,
            is_read = false,
        }
        chapters = Library.merge_chapters(chapters, { chapter })
    end
    self:open_chapter(manga, chapter, chapters, {
        start_index = target.index,
    })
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

function App:_toolbar_button(text, callback, width)
    return {
        text = text,
        callback = callback,
        width = width,
    }
end

function App:_toggle_direction()
    if self.settings.reader.direction == "ltr" then
        self.settings.reader.direction = "rtl"
    else
        self.settings.reader.direction = "ltr"
    end
    self.storage:save_settings(self.settings)
end

function App:_toggle_chapter_order()
    if self.settings.reader.chapter_order == "asc" then
        self.settings.reader.chapter_order = "desc"
    else
        self.settings.reader.chapter_order = "asc"
    end
    self.storage:save_settings(self.settings)
end

function App:_checked(on, text)
    if on then
        return "✓ " .. text
    end
    return text
end

function App:_about_kosu()
    Dialogs.message(Dialogs.template(
        _("Kosu %1\nRead manga from a Suwayomi server. Pages are cached on this device, and reading progress is saved back to the server."),
        version
    ))
end

function App:_open_reader_settings()
    local ButtonDialog = require("ui/widget/buttondialog")
    local UIManager = require("ui/uimanager")
    local dialog
    local function row(text, callback)
        return {{
            text = text,
            callback = function()
                UIManager:close(dialog)
                callback()
            end,
        }}
    end
    dialog = ButtonDialog:new{
        title = _("Settings"),
        buttons = {
            row(self:_checked(self.settings.reader.direction ~= "ltr", _("Read right to left")), function()
                self:_toggle_direction()
                self:_open_reader_settings()
            end),
            row(self:_checked(self.settings.reader.chapter_order ~= "asc", _("Newest chapters first")), function()
                self:_toggle_chapter_order()
                self:_open_reader_settings()
            end),
            row(_("Delete downloaded pages and covers"), function()
                self:_confirm_clear_downloads()
            end),
            row(_("About Kosu"), function()
                self:_about_kosu()
            end),
        },
    }
    UIManager:show(dialog)
end

function App:_library_toolbar(view, state)
    local sort = self:_toolbar_button(self:_sort_label(), function()
        self:_cycle_sort()
    end)
    local unread = self:_toolbar_button(
        view.unread_only and _("Unread only") or _("All titles"),
        function()
            self:_toggle_unread_only()
        end
    )
    local category_label = _("Category: All")
    if state.category_id then
        category_label = Dialogs.template(_("Category: %1"), self:_category_name(state.category_id))
    end
    local category = self:_toolbar_button(category_label, function()
        self:_pick_category()
    end)
    local refresh = self:_toolbar_button(_("Refresh library"), function()
        self:_refresh_library()
    end)
    local browse = self:_toolbar_button(_("Browse sources"), function()
        self:open_sources()
    end)
    local sync = self:_toolbar_button(_("Sync progress"), function()
        self:sync_progress()
    end)
    local servers = self:_toolbar_button(_("Servers"), function()
        self:open_servers()
    end)
    local settings = self:_toolbar_button(_("Settings"), function()
        self:_open_reader_settings()
    end)
    local browse_actions = { browse, sync }
    local account_actions = { servers, settings }
    local continue = self:_continue_target()
    if not continue then
        return {
            { sort, unread },
            { category, refresh },
            browse_actions,
            account_actions,
        }
    end
    local page = (continue.index or 0) + 1
    local title = continue.manga_title or _("Manga")
    return {
        {
            self:_toolbar_button(
                Dialogs.template(_("Continue p.%1: %2"), page, title),
                function()
                    self:_open_continue(continue)
                end
            ),
            sort,
        },
        { unread, category, refresh },
        browse_actions,
        account_actions,
    }
end

function App:_browse_context()
    local server = Settings.active(self.settings)
    return {
        server_id = server and server.id,
        library_menu = self._library and self._library.menu,
        sources_menu = self._sources_menu,
        source_menu = self._source_menu,
        request_id = self._source_request_id,
    }
end

function App:_browse_context_current(context)
    local server = Settings.active(self.settings)
    return context and server and server.id == context.server_id
        and self._library and context.library_menu ~= nil
        and self._library.menu == context.library_menu
        and self._sources_menu == context.sources_menu
        and self._source_menu == context.source_menu
        and self._source_request_id == context.request_id
end

function App:open_sources()
    self._sources_request_id = (self._sources_request_id or 0) + 1
    local request_id = self._sources_request_id
    local context = self:_browse_context()
    local function current()
        return self._sources_request_id == request_id
            and self:_browse_context_current(context)
    end
    local function run()
        if not current() then
            return
        end
        if not self:_online(run) then
            return
        end
        if not current() then
            return
        end
        local client, client_err = self:_client()
        if not client then
            Dialogs.error(client_err)
            return
        end
        local sources, err, detail = Dialogs.busy(_("Loading sources…"), function()
            return client:sources()
        end)
        if not current() then
            return
        end
        if not sources then
            Dialogs.error(err, detail)
            return
        end
        local items = {}
        for i = 1, #sources do
            local source = sources[i]
            items[#items + 1] = {
                text = source.name,
                mandatory = source.lang,
                callback = function()
                    self:_browse_source(source, "POPULAR")
                end,
            }
        end
        if #items == 0 then
            items[1] = {
                text = _("No sources are installed on this server."),
                callback = function() end,
            }
        end
        if self._sources_menu and self._sources_menu.switchItemTable then
            self._sources_menu = self:_replace_menu(self._sources_menu, _("Sources"), items)
        else
            self._sources_menu = self:_menu(_("Sources"), items)
        end
    end
    run()
end

function App:_browse_source(source, kind, query)
    self._source_request_id = (self._source_request_id or 0) + 1
    -- Keep the visible page usable if this new mode fails or Wi-Fi is cancelled.
    local previous = self._source_browse
    if previous then
        previous.request_id = self._source_request_id
        previous.context = self:_browse_context()
    end
    local state = {
        source = source,
        kind = kind,
        query = query,
        page = 0,
        mangas = {},
        has_next = true,
        menu = self._source_menu,
        request_id = self._source_request_id,
        context = self:_browse_context(),
    }
    self:_fetch_source_page(state, true)
end

function App:_source_more()
    local state = self._source_browse
    if state and state.has_next then
        self:_fetch_source_page(state, false)
    end
end

function App:_fetch_source_page(state, first)
    local request_id = state.request_id
    local context = state.context
    local function current()
        return self._source_request_id == request_id
            and self:_browse_context_current(context)
            and (first or self._source_browse == state)
    end
    if not current() then
        return
    end
    local function run()
        if not current() then
            return
        end
        if not self:_online(run) then
            return
        end
        if not current() then
            return
        end
        local client, client_err = self:_client()
        if not client then
            Dialogs.error(client_err)
            return
        end
        local result, err, detail = Dialogs.busy(_("Loading manga…"), function()
            return client:source_manga(state.source.id, state.page + 1, state.kind, state.query)
        end)
        if not current() then
            return
        end
        if not result then
            Dialogs.error(err, detail)
            return
        end
        if first then
            self._source_browse = state
        end
        state.page = state.page + 1
        local seen = {}
        for i = 1, #state.mangas do
            seen[tostring(state.mangas[i].id)] = true
        end
        for i = 1, #result.mangas do
            local manga = result.mangas[i]
            if not seen[tostring(manga.id)] then
                state.mangas[#state.mangas + 1] = manga
                seen[tostring(manga.id)] = true
            end
        end
        state.has_next = result.has_next
        self:_render_source()
        state.context = self:_browse_context()
    end
    run()
end

function App:_render_source()
    local state = self._source_browse
    if not state then
        return
    end
    local items = {
        {
            text = _("Popular"),
            mandatory = state.kind == "POPULAR" and _("Selected") or nil,
            callback = function() self:_browse_source(state.source, "POPULAR") end,
        },
    }
    if state.source.supports_latest then
        items[#items + 1] = {
            text = _("Latest"),
            mandatory = state.kind == "LATEST" and _("Selected") or nil,
            callback = function() self:_browse_source(state.source, "LATEST") end,
        }
    end
    items[#items + 1] = {
        text = state.kind == "SEARCH" and Dialogs.template(_("Search: %1"), state.query) or _("Search"),
        callback = function()
            self:_login_field(_("Search this source"), state.query or "", false, function(entered)
                entered = entered:match("^%s*(.-)%s*$")
                if entered ~= "" then
                    self:_browse_source(state.source, "SEARCH", entered)
                end
            end)
        end,
    }
    for i = 1, #state.mangas do
        local manga = state.mangas[i]
        items[#items + 1] = {
            text = manga.title,
            mandatory = manga.in_library and _("Following") or nil,
            callback = function() self:_source_manga_actions(manga) end,
        }
    end
    if #state.mangas == 0 then
        items[#items + 1] = {
            text = _("No manga found."),
            callback = function() end,
        }
    end
    if state.has_next then
        items[#items + 1] = {
            text = _("More manga"),
            callback = function() self:_source_more() end,
        }
    end
    local title = state.source.name
    if state.menu and state.menu.switchItemTable then
        local page = state.menu.page
        state.menu = self:_replace_menu(state.menu, title, items)
        if page and page > 1 and state.menu.updateItems then
            state.menu.page = math.min(page, state.menu.page_num or page)
            state.menu:updateItems()
        end
    else
        state.menu = self:_menu(title, items)
    end
    self._source_menu = state.menu
end

function App:_source_manga_actions(manga)
    local ButtonDialog = require("ui/widget/buttondialog")
    local UIManager = require("ui/uimanager")
    local dialog
    local function row(text, callback)
        return {{
            text = text,
            callback = function()
                UIManager:close(dialog)
                callback()
            end,
        }}
    end
    dialog = ButtonDialog:new{
        title = manga.title,
        buttons = {
            row(manga.in_library and _("Add to category") or _("Follow in category"), function()
                self:_pick_follow_category(manga)
            end),
            row(_("Open chapters"), function()
                self:open_manga(manga)
            end),
        },
    }
    UIManager:show(dialog)
end

function App:_pick_follow_category(manga)
    local context = self:_browse_context()
    local function run()
        if not self:_browse_context_current(context) then
            return
        end
        if not self:_online(run) then
            return
        end
        if not self:_browse_context_current(context) then
            return
        end
        local client, client_err = self:_client()
        if not client then
            Dialogs.error(client_err)
            return
        end
        local categories, err, detail = Dialogs.busy(_("Loading categories…"), function()
            return client:categories()
        end)
        if not self:_browse_context_current(context) then
            return
        end
        if not categories then
            Dialogs.error(err, detail)
            return
        end
        local ButtonDialog = require("ui/widget/buttondialog")
        local UIManager = require("ui/uimanager")
        local dialog
        local function row(label, callback)
            return {{
                text = label,
                callback = function()
                    UIManager:close(dialog)
                    callback()
                end,
            }}
        end
        local clear_label = manga.in_library and _("Remove from all categories") or _("Uncategorized")
        local buttons = { row(clear_label, function()
            self:_follow_in_category(manga, nil)
        end) }
        for i = 1, #categories do
            local category = categories[i]
            if category.id ~= 0 then
                buttons[#buttons + 1] = row(category.name, function()
                    self:_follow_in_category(manga, category.id)
                end)
            end
        end
        buttons[#buttons + 1] = row(_("Create category…"), function()
            self:_login_field(_("New category name"), "", false, function(name)
                if not self:_browse_context_current(context) then
                    return
                end
                name = name:match("^%s*(.-)%s*$")
                if name == "" then
                    Dialogs.message(_("Enter a category name."))
                    return
                end
                local created, create_err, create_detail = Dialogs.busy(_("Creating category…"), function()
                    return client:create_category(name)
                end)
                if not created then
                    Dialogs.error(create_err, create_detail)
                    return
                end
                self:_follow_in_category(manga, created.id)
            end)
        end)
        dialog = ButtonDialog:new{ title = _("Choose category"), buttons = buttons }
        UIManager:show(dialog)
    end
    run()
end

function App:_follow_in_category(manga, category_id)
    local context = self:_browse_context()
    local function run()
        if not self:_browse_context_current(context) then
            return
        end
        if not self:_online(run) then
            return
        end
        if not self:_browse_context_current(context) then
            return
        end
        local client, client_err = self:_client()
        if not client then
            Dialogs.error(client_err)
            return
        end
        local newly_followed = false
        local updated, err, detail = Dialogs.busy(_("Saving subscription…"), function()
            if not manga.in_library then
                local followed, follow_err, follow_detail = client:follow_manga(manga.id)
                if not followed then
                    return nil, follow_err, follow_detail
                end
                manga.in_library = true
                newly_followed = true
            end
            return client:set_manga_category(manga.id, category_id)
        end)
        if not self:_browse_context_current(context) then
            return
        end
        if not updated then
            if newly_followed then
                if self._source_browse then
                    self:_render_source()
                end
                self:_refresh_library()
                Dialogs.message(_("Followed, but the category could not be saved. Choose a category to try again."))
            else
                Dialogs.error(err, detail)
            end
            return
        end
        manga.in_library = true
        manga.category_ids = updated.category_ids
        if self._source_browse then
            self:_render_source()
        end
        self:_refresh_library()
        Dialogs.message(_("Subscription saved in the library."))
    end
    run()
end

function App:_render_library(opts)
    opts = opts or {}
    local state = self._library
    local progress = self:_progress_map(state.server)
    local lists = {}
    local bucket = self:_cached_library(state.server.id)
    if bucket and type(bucket.chapter_lists) == "table" then
        lists = bucket.chapter_lists
    end
    local view = self.settings.library or Settings.library_defaults()
    local shown = Library.prepare_shelf(state.mangas, {
        category_id = state.category_id,
        unread_only = view.unread_only and true or false,
        sort = view.sort,
        progress = progress,
        chapters_for = function(manga_id)
            return lists[tostring(manga_id)]
        end,
    })
    local items = {}
    local toolbar = self:_library_toolbar(view, state)
    local sections = Library.group_by_category(shown, state.categories)
    local display = {}
    for s = 1, #sections do
        local section = sections[s]
        local label = section.name
        if type(label) ~= "string" or label == "" then
            label = _("Uncategorized")
        end
        local decorated = Library.decorate_covers(section.mangas, function(manga_id)
            return self:_cover_file(state.server.id, manga_id)
        end)
        local tiles = {}
        for i = 1, #decorated do
            local manga = decorated[i].manga
            tiles[i] = {
                text = manga.title,
                cover_file = decorated[i].cover_file,
                mandatory = manga.unread and manga.unread > 0 and tostring(manga.unread) or nil,
                callback = function()
                    self:open_manga(manga)
                end,
                hold_callback = function()
                    self:_manga_actions(manga)
                end,
            }
        end
        display[s] = {
            id = section.id,
            name = label,
            mangas = tiles,
        }
    end
    local columns = self:_cover_columns()
    local grid = Library.cover_rows(display, columns)
    for i = 1, #grid do
        items[#items + 1] = grid[i]
    end
    if #shown == 0 then
        local empty
        if state.filling then
            empty = _("Loading library…")
        elseif view.unread_only and state.category_id then
            empty = _("No unread manga in this category.")
        elseif view.unread_only then
            empty = _("No unread manga.")
        elseif state.offline then
            empty = _("No saved manga in this category.")
        else
            empty = _("No manga in the library yet.")
        end
        items[#items + 1] = {
            text = empty,
            callback = function() end,
        }
    end
    if state.has_next and not state.filling then
        items[#items + 1] = {
            text = _("More manga"),
            callback = function()
                self:_library_more()
            end,
        }
    end
    local title = state.offline and _("Library (saved)") or _("Library")
    local kept_page = nil
    if opts.keep_place and state.menu then
        kept_page = state.menu.page
    end
    if state.menu and state.menu.switchItemTable then
        state.menu.cover_grid = true
        state.menu.grid_columns = columns
        state.menu.library_toolbar = toolbar
        state.menu = self:_replace_menu(state.menu, title, items)
        if kept_page and kept_page > 1 and state.menu and state.menu.updateItems then
            local last = state.menu.page_num
            if type(last) ~= "number" or last < 1 then
                last = kept_page
            end
            if kept_page > last then
                kept_page = last
            end
            if kept_page > 1 then
                state.menu.page = kept_page
                state.menu:updateItems()
            end
        end
    else
        state.menu = self:_shelf(title, items, {
            cover_grid = true,
            grid_columns = columns,
            library_toolbar = toolbar,
        })
    end
end

function App:_select_category(category_id)
    local state = self._library
    Settings.set_library_category(self.settings, state.server.id, category_id)
    self.storage:save_settings(self.settings)
    state.category_id = category_id
    self:_render_library()
end

function App:_pick_category()
    local ButtonDialog = require("ui/widget/buttondialog")
    local UIManager = require("ui/uimanager")
    local buttons = {{
        {
            text = _("All"),
            callback = function()
                UIManager:close(self._category_dialog)
                self:_select_category(nil)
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
                self:_select_category(category.id)
            end,
        }}
    end
    self._category_dialog = ButtonDialog:new{
        title = _("Category"),
        buttons = buttons,
    }
    UIManager:show(self._category_dialog)
end

function App:_authorized_download(client, url, dest)
    return client:download(url, function(headers)
        return Http.download({
            url = url,
            headers = headers,
            dest = dest,
        })
    end)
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
    local ok, response_headers, err = self:_authorized_download(client, url, part)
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
    local server = Settings.active(self.settings)
    if not server then
        Dialogs.error("no_server")
        return
    end
    self._chapters_menu = nil
    self._chapter_manga = manga
    local chapters = self:_local_chapters(server, manga.id)
    if #chapters > 0 then
        self:_show_chapters(manga, chapters)
        return
    end
    if not self:_is_online() then
        Dialogs.error("not_cached_title")
        return
    end
    self:_load_chapters(manga)
end

function App:_load_chapters(manga, on_done)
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
        if not self._reader_open then
            self.storage:prune_cache()
        end
        local server = Settings.active(self.settings)
        if not listing then
            local saved = server and self:_local_chapters(server, manga.id) or {}
            if #saved > 0 then
                self:_show_chapters(manga, saved)
                if on_done then
                    on_done(saved)
                end
                return
            end
            Dialogs.error(err, detail)
            return
        end
        if listing.manga and listing.manga.title and listing.manga.title ~= "" then
            manga.title = listing.manga.title
        end
        if server then
            self:_store_chapters(server.id, manga.id, listing.chapters)
        end
        self:_show_chapters(manga, listing.chapters)
        if on_done then
            on_done(listing.chapters)
        end
    end
    run()
end

function App:_chapter_saved(server, chapter)
    if not server or not chapter then
        return false
    end
    local dir = Paths.chapter_dir(self.storage.cache_root, server.id, chapter.id)
    if not dir then
        return false
    end
    local manifest = self:_manifest(dir)
    if not manifest then
        return false
    end
    if manifest.offline_saved == false then
        return false
    end
    return Precache.is_complete(manifest, function(index)
        local entry = manifest.pages[index + 1]
        return entry and entry.file and Storage.file_ready(dir .. "/" .. entry.file)
    end)
end

function App:_chapter_toolbar(manga, chapters, resume, cover)
    local buttons = {}
    if resume then
        buttons[#buttons + 1] = self:_toolbar_button(
            Dialogs.template(_("Continue p.%1"), resume.index + 1),
            function()
                self:open_chapter(manga, resume.chapter, chapters, {
                    start_index = resume.index,
                })
            end
        )
    end
    buttons[#buttons + 1] = self:_toolbar_button(_("Save for offline"), function()
        self:_precache_dialog(manga, chapters)
    end)
    buttons[#buttons + 1] = self:_toolbar_button(_("Refresh chapters"), function()
        self:_load_chapters(manga)
    end)
    if cover then
        buttons[#buttons + 1] = self:_toolbar_button(_("View cover"), function()
            self:_show_local_image(cover, manga.title)
        end)
    end
    return Library.button_rows(buttons, Library.toolbar_columns(#buttons))
end

function App:_show_chapters(manga, chapters)
    local ordered = Library.sort_chapters(chapters, self.settings.reader.chapter_order)
    local server = Settings.active(self.settings)
    local progress = self:_progress_map(server)
    local shown = {}
    for i = 1, #ordered do
        shown[i] = self:_progress_hint(server, ordered[i])
    end
    local resume = Library.resume_for_manga(shown, progress)
    local cover = server and self:_cover_file(server.id, manga.id)
    local toolbar = self:_chapter_toolbar(manga, chapters, resume, cover)
    local items = {}
    local columns
    if #ordered == 0 then
        items[1] = {
            text = _("No chapters yet."),
            callback = function() end,
        }
    else
        local tiles = {}
        for i = 1, #ordered do
            local chapter = ordered[i]
            local view = shown[i]
            local record = progress[tostring(chapter.id)]
            local opened = Library.reading_state(view, record)
            local badge = Library.chapter_badge(view, record)
            local mark
            if badge == "read" then
                mark = _("Read")
            elseif badge == "started" then
                mark = Dialogs.template(_("p.%1"), (opened.index or 0) + 1)
            end
            if server and self:_chapter_saved(server, chapter) then
                mark = mark and (mark .. " · " .. _("Saved")) or _("Saved")
            end
            tiles[#tiles + 1] = {
                text = Library.chapter_label(chapter),
                mandatory = mark,
                dim = badge == "read" and true or nil,
                callback = function()
                    local state = Library.reading_state(view, self:_progress_map(server)[tostring(chapter.id)])
                    self:open_chapter(manga, chapter, chapters, {
                        start_index = state.index,
                    })
                end,
                hold_callback = function()
                    self:_precache_chapters(manga, { chapter })
                end,
            }
        end
        columns = self:_chapter_columns()
        items = Library.choice_rows(tiles, columns)
    end
    local title = manga.title or _("Chapters")
    local choice_grid = #ordered > 0
    if self._chapters_menu and self._chapters_menu.switchItemTable then
        self._chapters_menu.choice_grid = choice_grid
        self._chapters_menu.cover_grid = false
        self._chapters_menu.grid_columns = columns
        self._chapters_menu.library_toolbar = toolbar
        self._chapters_menu = self:_replace_menu(self._chapters_menu, title, items)
    else
        self._chapters_menu = self:_shelf(title, items, {
            choice_grid = choice_grid,
            grid_columns = columns,
            library_toolbar = toolbar,
        })
    end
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
        chapter_number = chapter and chapter.chapter_number or nil,
        source_order = chapter and chapter.source_order or nil,
        page_count = opened.page_count,
        pages = pages,
        offline_saved = previous and previous.offline_saved,
        last_access_at = os.time(),
    }
    if not previous then
        manifest.offline_saved = false
    end
    Persist.write(Paths.manifest(dir), manifest)
    local server = Settings.active(self.settings)
    if server then
        self:_remember_chapter(server.id, manifest, chapter)
    end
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
    local client = self:_client_for(server)
    local part = Paths.page_base(dir, index) .. ".part"
    local ok, response_headers, err = self:_authorized_download(client, entry.url, part)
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

function App:_touch(server, session, index, keep_saved)
    local key = Paths.safe(session.chapter_id)
    if not key then
        return nil
    end
    local chapters = Progress.chapters(self.progress, server.id)
    if keep_saved then
        index = Progress.retain_saved_page(chapters[key], index)
    end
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
    local server = Settings.active(self.settings)
    local action, chosen = Progress.reconcile(
        record,
        server and self:_server_chapter(server.id, record) or nil,
        record.manga_id
    )
    if action == "adopt" and chosen and server then
        local key = Paths.safe(record.chapter_id)
        if key then
            Progress.chapters(self.progress, server.id)[key] = chosen
            self.storage:save_progress(self.progress)
        end
        return
    end
    if action ~= "push" then
        return
    end
    local client = self:_client()
    if not client then
        return
    end
    local payload = chosen or record
    local ack = client:push_progress(payload)
    if not ack then
        return
    end
    Progress.apply_sync(payload, ack)
    self.storage:save_progress(self.progress)
end

function App:_save_chapter(server, dir, manifest)
    local previous = manifest.offline_saved
    manifest.offline_saved = true
    local marked, mark_err = Persist.write(Paths.manifest(dir), manifest)
    if not marked then
        manifest.offline_saved = previous
        Dialogs.message(tostring(mark_err))
        return
    end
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
    self._reader_attempt = (self._reader_attempt or 0) + 1
    local UIManager = require("ui/uimanager")
    local neighbors = Library.neighbors(chapters or {}, session.chapter_id)
    local reader
    local function after_close(other, opts)
        self._reader_handoff = true
        UIManager:close(reader)
        UIManager:nextTick(function()
            if not self:open_chapter(manga, other, chapters, opts) then
                self:_release_reader()
            end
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
        on_progress = function(index, opening)
            self:_touch(server, session, index, opening and true or false)
        end,
        on_close = function()
            local release = Exit.reader_close_releases_library(self._reader_handoff)
            self._reader_handoff = false
            if release then
                self._reader_open = false
            end
            local record = self:_touch(server, session, session.index, true)
            self:_push_one(record)
            if Library.has_manifest(manifest) then
                manifest.last_access_at = os.time()
                Persist.write(Paths.manifest(dir), manifest)
            end
            if release then
                self.storage:prune_cache()
            end
            -- The Continue button was built before this reading session.
            -- Rebuild it when the shelf is visible (or after its covering
            -- chapter menu closes) using the progress just saved above.
            if self._library and self._library.menu then
                self._library_paint_pending = { keep_place = true }
            end
            if release then
                self:_flush_library_paint()
            end
        end,
        on_finished = function()
            if not neighbors.next then
                Dialogs.message(_("End of this title."))
                return
            end
            after_close(neighbors.next, { start_at_first_page = true })
        end,
        on_before_start = function()
            if not neighbors.previous then
                return
            end
            Dialogs.confirm(_("Open the previous chapter?"), _("Previous chapter"), function()
                after_close(neighbors.previous)
            end)
        end,
        on_save = function()
            self:_save_chapter(server, dir, manifest)
        end,
        open_previous = function()
            if neighbors.previous then
                after_close(neighbors.previous)
            end
        end,
        open_next = function()
            if neighbors.next then
                after_close(neighbors.next)
            end
        end,
    }
    self._reader_open = true
    UIManager:show(reader)
end

function App:open_chapter(manga, chapter, chapters, opts)
    opts = opts or {}
    local server = Settings.active(self.settings)
    if not server then
        Dialogs.error("no_server")
        return false
    end
    local dir, dir_err = Paths.chapter_dir(self.storage.cache_root, server.id, chapter.id)
    if not dir then
        Dialogs.error(dir_err)
        return false
    end
    self.storage:ensure_dir(dir)
    local manifest = self:_manifest(dir)

    local function show(pages, progress_hint, source_manifest, trust_start)
        local key = Paths.safe(chapter.id)
        local chapters_map = Progress.chapters(self.progress, server.id)
        local local_record = key and chapters_map[key] or nil
        local merged = local_record
        if progress_hint then
            merged = Progress.merge(local_record, progress_hint, manga and manga.id or chapter.manga_id)
        end
        if not pages or #pages == 0 then
            Dialogs.error("no_pages")
            return false
        end
        local prefer_index = nil
        if trust_start then
            prefer_index = opts.start_index
        end
        -- An explicit page is the continue choice. Drop it when this device
        -- already has a page and the server read is strictly newer, so the
        -- session follows the merged page instead of re-saving the old one.
        if prefer_index ~= nil and type(local_record) == "table" and progress_hint then
            local server_time = tonumber(progress_hint.last_read_at or progress_hint.lastReadAt) or 0
            local local_time = tonumber(local_record.updated_at) or 0
            if server_time > local_time then
                prefer_index = nil
            end
        end
        local session = Session.new({
            chapter_id = chapter.id,
            manga_id = (manga and manga.id) or chapter.manga_id,
            manga_title = (manga and manga.title) or (merged and merged.manga_title),
            chapter_title = (merged and merged.chapter_title) or Library.chapter_label(chapter),
            pages = pages,
            index = Library.session_index(prefer_index, merged, #pages, opts.start_at_first_page),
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
        -- Only the page that will be on screen is fetched before the pager
        -- opens. Later pages stream as they are shown, and the next few are
        -- prefetched. The rest of the chapter stays on the server.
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
            return false
        end
        self:_show_reader(server, session, source_manifest, dir, manga, chapters)
        return true
    end

    local function from_manifest()
        if not Library.has_manifest(manifest) then
            return false
        end
        local pages = {}
        for i = 1, #manifest.pages do
            pages[i] = manifest.pages[i].url
        end
        manifest.last_access_at = os.time()
        Persist.write(Paths.manifest(dir), manifest)
        return show(pages, self:_progress_hint(server, chapter), manifest, true) == true
    end

    local function online()
        local opened, err, detail = Dialogs.busy(_("Fetching page list…"), function()
            local client, client_err = self:_client()
            if not client then
                return nil, client_err
            end
            return client:open_chapter(chapter.id)
        end)
        if not opened then
            if Library.has_manifest(manifest) then
                return from_manifest()
            end
            Dialogs.error(err, detail)
            return false
        end
        if #opened.pages == 0 then
            Dialogs.error("no_pages")
            return false
        end
        manifest = self:_write_manifest(dir, manifest, opened, manga, chapter)
        return show(opened.pages, opened.server_progress, manifest, false) == true
    end

    local plan = Library.open_plan(Library.has_manifest(manifest), self:_is_online())
    if plan == "cache" then
        return from_manifest()
    end
    if plan == "unavailable" then
        Dialogs.error("not_cached")
        return false
    end
    -- Wi-Fi is not the pager. Returning false lets a chapter-change hold
    -- drop if the prompt is cancelled; the callback still opens the chapter
    -- once the network is up. A newer pager wins over that callback.
    self._reader_attempt = (self._reader_attempt or 0) + 1
    local attempt = self._reader_attempt
    if not self:_online(function()
        if self._reader_attempt ~= attempt then
            return
        end
        if not online() then
            self:_release_reader()
        end
    end) then
        return false
    end
    return online()
end

function App:_chapters_for_precache(chapters)
    local server = Settings.active(self.settings)
    local progress = self:_progress_map(server)
    local copy = {}
    for i = 1, #(chapters or {}) do
        local chapter = chapters[i]
        local record = progress[tostring(chapter.id)]
        local state = Library.reading_state(self:_progress_hint(server, chapter), record)
        local clone = {}
        for key, value in pairs(chapter) do
            clone[key] = value
        end
        clone.is_read = state.is_read
        copy[i] = clone
    end
    return copy
end

function App:_report_failure(failed, detail)
    if type(failed) ~= "string" or failed == "" then
        Dialogs.error("network")
        return
    end
    if failed:find(" ", 1, true) then
        Dialogs.message(failed)
        return
    end
    Dialogs.error(failed, detail)
end

function App:_precache_chapters(manga, chapters)
    if not chapters or #chapters == 0 then
        Dialogs.message(_("Select at least one chapter."))
        return
    end
    local function run()
        if not self:_online(run) then
            return
        end
        local server = Settings.active(self.settings)
        if not server then
            Dialogs.error("no_server")
            return
        end
        local failed, failed_detail
        local saved = Dialogs.busy(_("Saving for offline…"), function()
            local client, err = self:_client()
            if not client then
                failed = err or "no_server"
                return 0
            end
            for i = 1, #chapters do
                local chapter = chapters[i]
                local dir, dir_err = Paths.chapter_dir(self.storage.cache_root, server.id, chapter.id)
                if not dir then
                    failed = dir_err
                    return i - 1
                end
                self.storage:ensure_dir(dir)
                local manifest = self:_manifest(dir)
                if not Library.has_manifest(manifest) then
                    local opened, open_err, open_detail = client:open_chapter(chapter.id)
                    if not opened or not opened.pages or #opened.pages == 0 then
                        failed = open_err or "no_pages"
                        failed_detail = open_detail
                        return i - 1
                    end
                    manifest = self:_write_manifest(dir, manifest, opened, manga, chapter)
                end
                local previous = manifest.offline_saved
                manifest.offline_saved = true
                local marked, mark_err = Persist.write(Paths.manifest(dir), manifest)
                if not marked then
                    manifest.offline_saved = previous
                    failed = mark_err or "write_failed"
                    return i - 1
                end
                local missing = Precache.missing_page_indexes(#manifest.pages, function(index)
                    local entry = manifest.pages[index + 1]
                    return entry and entry.file and Storage.file_ready(dir .. "/" .. entry.file)
                end)
                for j = 1, #missing do
                    local path, page_err = self:_ensure_page(server, dir, manifest, missing[j])
                    if not path then
                        failed = page_err or "missing_page"
                        return i - 1
                    end
                end
            end
            return #chapters
        end)
        if failed then
            self:_report_failure(failed, failed_detail)
            return
        end
        Dialogs.message(Dialogs.template(_("Saved %1 chapter(s) on this device."), saved or 0))
        if self._chapter_manga and manga and self._chapter_manga.id == manga.id then
            local fresh = self:_local_chapters(server, manga.id)
            if #fresh > 0 then
                self:_show_chapters(manga, fresh)
            end
        end
    end
    run()
end

function App:_precache_picker(manga, chapters)
    local selected = {}
    local ordered = Library.sort_chapters(chapters, self.settings.reader.chapter_order)
    local function selected_count()
        local count = 0
        for _, picked in pairs(selected) do
            if picked then
                count = count + 1
            end
        end
        return count
    end
    local function render()
        local items = {
            {
                text = _("Download selected"),
                mandatory = tostring(selected_count()),
                callback = function()
                    local chosen = Precache.select(ordered, {
                        mode = "selected",
                        ids = selected,
                    })
                    self:_precache_chapters(manga, chosen)
                end,
            },
        }
        for i = 1, #ordered do
            local chapter = ordered[i]
            items[#items + 1] = {
                text = Library.chapter_label(chapter),
                mandatory = selected[chapter.id] and _("Selected") or nil,
                callback = function()
                    if selected[chapter.id] then
                        selected[chapter.id] = nil
                    else
                        selected[chapter.id] = true
                    end
                    render()
                end,
            }
        end
        local title = _("Save for offline")
        if self._precache_menu and self._precache_menu.switchItemTable then
            self._precache_menu = self:_replace_menu(self._precache_menu, title, items)
        else
            self._precache_menu = self:_shelf(title, items)
        end
    end
    render()
end

function App:_precache_dialog(manga, chapters)
    local annotated = self:_chapters_for_precache(chapters)
    local ButtonDialog = require("ui/widget/buttondialog")
    local UIManager = require("ui/uimanager")
    local dialog
    local function close()
        UIManager:close(dialog)
    end
    dialog = ButtonDialog:new{
        title = _("Save for offline"),
        buttons = {
            {{
                text = _("All chapters"),
                callback = function()
                    close()
                    self:_precache_chapters(manga, Precache.select(annotated, { mode = "all" }))
                end,
            }},
            {{
                text = _("Unread chapters"),
                callback = function()
                    close()
                    local chosen = Precache.select(annotated, { mode = "unread" })
                    self:_precache_chapters(manga, chosen)
                end,
            }},
            {{
                text = _("Choose chapters"),
                callback = function()
                    close()
                    self._precache_menu = nil
                    self:_precache_picker(manga, annotated)
                end,
            }},
            {{
                text = _("Cancel"),
                callback = close,
            }},
        },
    }
    UIManager:show(dialog)
end

function App:_manga_actions(manga)
    local server = Settings.active(self.settings)
    if not server then
        Dialogs.error("no_server")
        return
    end
    local function show(chapters)
        local annotated = {}
        for i = 1, #(chapters or {}) do
            annotated[i] = self:_progress_hint(server, chapters[i])
        end
        local resume = Library.resume_for_manga(annotated, self:_progress_map(server))
        local ButtonDialog = require("ui/widget/buttondialog")
        local UIManager = require("ui/uimanager")
        local dialog
        local buttons = {}
        local function row(text, callback)
            buttons[#buttons + 1] = {{
                text = text,
                callback = function()
                    UIManager:close(dialog)
                    callback()
                end,
            }}
        end
        row(_("Open chapters"), function()
            self._chapters_menu = nil
            self._chapter_manga = manga
            if chapters and #chapters > 0 then
                self:_show_chapters(manga, chapters)
            else
                self:open_manga(manga)
            end
        end)
        if resume then
            row(Dialogs.template(_("Continue from p.%1"), resume.index + 1), function()
                self:open_chapter(manga, resume.chapter, chapters, {
                    start_index = resume.index,
                })
            end)
        end
        row(_("Save unread for offline"), function()
            local annotated = self:_chapters_for_precache(chapters)
            self:_precache_chapters(manga, Precache.select(annotated, { mode = "unread" }))
        end)
        row(_("Save all for offline"), function()
            self:_precache_chapters(manga, Precache.select(chapters, { mode = "all" }))
        end)
        dialog = ButtonDialog:new{
            title = manga.title or _("Manga"),
            buttons = buttons,
        }
        UIManager:show(dialog)
    end
    local chapters = self:_local_chapters(server, manga.id)
    if #chapters > 0 then
        show(chapters)
        return
    end
    self:_load_chapters(manga, show)
end

function App:continue_reading()
    local server = Settings.active(self.settings)
    if not server then
        self:open_login({ after = "continue" })
        return
    end
    if self:_is_online() then
        local pending = Progress.dirty_list(self:_progress_map(server))
        if #pending > 0 then
            local _, err, detail = Dialogs.busy(_("Syncing progress…"), function()
                return self:_push_dirty()
            end)
            if err then
                Dialogs.error(err, detail)
            end
        end
    end
    self:_open_continue(self:_continue_target())
end

function App:sync_progress()
    if not Settings.active(self.settings) then
        self:open_login({ after = "sync" })
        return
    end
    local function run()
        if not self:_online(run) then
            return
        end
        local server = Settings.active(self.settings)
        if not server then
            self:open_login({ after = "sync" })
            return
        end
        local list = Progress.dirty_list(Progress.chapters(self.progress, server.id))
        if #list == 0 then
            Dialogs.message(_("Reading progress is already saved on the server."))
            return
        end
        local synced, err, detail = Dialogs.busy(_("Syncing progress…"), function()
            return self:_push_dirty()
        end)
        if err then
            Dialogs.error(err, detail)
            return
        end
        if (synced or 0) == 0 then
            Dialogs.message(_("Reading progress is already saved on the server."))
            return
        end
        Dialogs.message(Dialogs.template(_("Synced %1 chapter(s)."), synced))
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
