--[[--
Kosu, a Suwayomi client for KOReader.

The plugin directory is `kosu.koplugin`. PluginLoader uses that name, loads
this file, and puts the directory on `package.path` so `require("kosu....")`
resolves inside the plugin without shadowing KOReader modules such as `util`.

The same class is constructed for FileManager and for ReaderUI (`is_doc_only`
is false). The library menu is registered in both. ReaderUI also watches
documents opened from `cache/kosu/native` so a later handoff into KOReader's
own reader can keep saving progress.

Close on the library, and Close in the Kosu menu, leave every Kosu widget
and KOReader's menu. That returns to the file manager or to the book that
was already open. Cached pages and reading progress stay on disk.

@module koplugin.kosu
]]

local WidgetContainer = require("ui/widget/container/widgetcontainer")
local App = require("kosu.ui.app")
local Exit = require("kosu.exit")
local _ = require("gettext")

local Kosu = WidgetContainer:extend{
    name = "kosu",
    is_doc_only = false,
}

function Kosu:init()
    self.app = App:new()
    self.app:load()
    self:_install_exit()
    if self.ui.menu then
        self.ui.menu:registerToMainMenu(self)
    end
    if self.ui.name == "ReaderUI" and self.ui.registerPostInitCallback then
        self.ui:registerPostInitCallback(function()
            self.app:attach_native_reader(self.ui)
        end)
    end
end

function Kosu:_host()
    if self.ui and self.ui.name == "ReaderUI" then
        return "book"
    end
    return "filemanager"
end

function Kosu:_menu_kind(menu)
    local app = self.app
    if not app or not menu then
        return "other"
    end
    if app._library and app._library.menu == menu then
        return "library"
    end
    if app._chapters_menu == menu then
        return "chapters"
    end
    if app._precache_menu == menu then
        return "precache"
    end
    if app._servers_menu == menu then
        return "servers"
    end
    return "other"
end

function Kosu:_clear_menu_ref(kind, menu)
    local app = self.app
    if not app then
        return
    end
    if kind == "library" and app._library and app._library.menu == menu then
        app._library.menu = nil
    elseif kind == "chapters" and app._chapters_menu == menu then
        app._chapters_menu = nil
    elseif kind == "precache" and app._precache_menu == menu then
        app._precache_menu = nil
    elseif kind == "servers" and app._servers_menu == menu then
        app._servers_menu = nil
    end
end

function Kosu:_dismiss_koreader_menu(touch_menu)
    if touch_menu and touch_menu.closeMenu then
        touch_menu:closeMenu()
    end
    local menu = self.ui and self.ui.menu
    if not menu then
        return
    end
    -- Close the menu widget only. FileManager and the open book stay.
    if menu.onCloseFileManagerMenu then
        menu:onCloseFileManagerMenu()
    end
    if menu.onTapCloseMenu then
        menu:onTapCloseMenu()
    elseif menu.onCloseReaderMenu then
        menu:onCloseReaderMenu()
    end
end

function Kosu:_leave_koreader_menu(touch_menu)
    local plan = Exit.menu_close_action("menu", self:_host())
    if plan.delete_cache or plan.delete_progress or not plan.dismiss_koreader_menu then
        return
    end
    self:_dismiss_koreader_menu(touch_menu)
end

function Kosu:on_kosu_menu_close(menu)
    local kind = self:_menu_kind(menu)
    local plan = Exit.menu_close_action(kind, self:_host())
    if plan.delete_cache or plan.delete_progress then
        return true
    end
    local UIManager = require("ui/uimanager")
    UIManager:close(menu)
    self:_clear_menu_ref(kind, menu)
    if plan.dismiss_koreader_menu then
        self:_dismiss_koreader_menu()
    end
    return true
end

function Kosu:_arm_kosu_menu(widget)
    if not widget or widget._kosu_exit_armed then
        return
    end
    widget._kosu_exit_armed = true
    local kosu = self
    widget.onClose = function(menu)
        return kosu:on_kosu_menu_close(menu)
    end
end

function Kosu:_install_exit()
    local app = self.app
    local kosu = self
    local render = app._render_library

    -- Close is a toolbar button, not a stacked menu row. It still runs the
    -- armed menu close, which leaves Kosu and KOReader's menu.
    app.close_library = function()
        local menu = app._library and app._library.menu
        if menu and menu.onClose then
            menu:onClose()
        end
    end

    app._render_library = function(app_self)
        local ok, err = pcall(render, app_self)
        if not ok then
            error(err, 0)
        end
        kosu:_arm_kosu_menu(app_self._library and app_self._library.menu)
    end
end

function Kosu:addToMainMenu(menu_items)
    self.app:add_menu(menu_items)
    local item = menu_items.kosu
    local rows = item and item.sub_item_table
    if not rows or (rows[1] and rows[1].kosu_close) then
        return
    end
    table.insert(rows, 1, {
        text = _("Close"),
        kosu_close = true,
        keep_menu_open = false,
        callback = function(touch_menu)
            self:_leave_koreader_menu(touch_menu)
        end,
    })
end

function Kosu:onPageUpdate(page)
    if self.app then
        self.app:on_native_page(page)
    end
end

function Kosu:onCloseDocument()
    if self.app then
        self.app:on_native_close()
    end
end

return Kosu
