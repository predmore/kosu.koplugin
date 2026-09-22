--[[--
Kosu, a Suwayomi client for KOReader.

The plugin directory is `kosu.koplugin`. PluginLoader uses that name, loads
this file, and puts the directory on `package.path` so `require("kosu....")`
resolves inside the plugin without shadowing KOReader modules such as `util`.

The same class is constructed for FileManager and for ReaderUI (`is_doc_only`
is false). The library menu is registered in both. ReaderUI also watches
documents opened from `cache/kosu/native` so a later handoff into KOReader's
own reader can keep saving progress.

@module koplugin.kosu
]]

local WidgetContainer = require("ui/widget/container/widgetcontainer")
local App = require("kosu.ui.app")

local Kosu = WidgetContainer:extend{
    name = "kosu",
    is_doc_only = false,
}

function Kosu:init()
    self.app = App:new()
    self.app:load()
    if self.ui.menu then
        self.ui.menu:registerToMainMenu(self)
    end
    if self.ui.name == "ReaderUI" and self.ui.registerPostInitCallback then
        self.ui:registerPostInitCallback(function()
            self.app:attach_native_reader(self.ui)
        end)
    end
end

function Kosu:addToMainMenu(menu_items)
    self.app:add_menu(menu_items)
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
