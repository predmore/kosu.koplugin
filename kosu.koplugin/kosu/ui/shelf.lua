--[[--
Library list with a cover icon on each row.

KOReader's Menu is text plus a mandatory column. This subclass keeps that
list (paging, hold, keyboard shortcuts) and draws a thumbnail when a cover
file exists. A missing or unreadable file stays a text row.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local ImageWidget = require("ui/widget/imagewidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local Menu = require("ui/widget/menu")
local Size = require("ui/size")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")

local ShelfRow = InputContainer:extend{
    menu = nil,
    entry = nil,
}

function ShelfRow:init()
    self.ges_events = {
        TapSelect = {
            GestureRange:new{
                ges = "tap",
                range = self.dimen,
            },
        },
        HoldSelect = {
            GestureRange:new{
                ges = "hold",
                range = self.dimen,
            },
        },
    }

    local pad = Size.padding.fullscreen
    local gap = Size.span.horizontal_default
    local height = self.dimen.h
    local cover_side = 0
    local cover_widget
    if self.entry.cover_file then
        cover_side = math.max(1, height - (Size.padding.small * 2))
        local ok, image = pcall(function()
            return ImageWidget:new{
                file = self.entry.cover_file,
                width = cover_side,
                height = cover_side,
            }
        end)
        if ok and image then
            cover_widget = image
        else
            cover_side = 0
        end
    end

    local face = Font:getFace("cfont", self.menu.font_size or 22)
    local mandatory = self.entry.mandatory
    local mandatory_widget
    local mandatory_w = 0
    if mandatory and mandatory ~= "" then
        mandatory_widget = TextWidget:new{
            text = tostring(mandatory),
            face = Font:getFace("cfont", math.max(12, (self.menu.font_size or 22) - 4)),
            fgcolor = self.entry.dim and Blitbuffer.COLOR_DARK_GRAY or nil,
        }
        mandatory_w = mandatory_widget:getSize().w
    end

    local text_w = self.dimen.w - (pad * 2) - mandatory_w
    if cover_widget then
        text_w = text_w - cover_side - gap
    end
    if mandatory_widget then
        text_w = text_w - gap
    end
    if text_w < 20 then
        text_w = 20
    end

    local text_widget = TextWidget:new{
        text = self.entry.text or "",
        face = face,
        max_width = text_w,
        bold = self.entry.bold and true or false,
        padding = 0,
    }

    local widgets = {
        align = "center",
        HorizontalSpan:new{ width = pad },
    }
    if cover_widget then
        widgets[#widgets + 1] = cover_widget
        widgets[#widgets + 1] = HorizontalSpan:new{ width = gap }
    end
    widgets[#widgets + 1] = text_widget
    if mandatory_widget then
        widgets[#widgets + 1] = HorizontalSpan:new{ width = gap }
        widgets[#widgets + 1] = mandatory_widget
    end

    self._frame = FrameContainer:new{
        width = self.dimen.w,
        height = height,
        padding = 0,
        margin = 0,
        bordersize = 0,
        background = Blitbuffer.COLOR_WHITE,
        HorizontalGroup:new(widgets),
    }
    self[1] = self._frame
end

function ShelfRow:onTapSelect()
    self.menu:onMenuSelect(self.entry)
    return true
end

function ShelfRow:onHoldSelect()
    self.menu:onMenuHold(self.entry)
    return true
end

function ShelfRow:onFocus()
    if self._frame then
        self._frame.bordersize = Size.line.medium
        self._frame.color = Blitbuffer.COLOR_BLACK
    end
    return true
end

function ShelfRow:onUnfocus()
    if self._frame then
        self._frame.bordersize = 0
    end
    return true
end

local ShelfMenu = Menu:extend{
    name = "kosu_shelf",
}

function ShelfMenu:updateItems(select_number, no_recalculate_dimen)
    local old_dimen = self.dimen and self.dimen:copy()
    self.layout = {}
    self.item_group:clear()
    self.page_info:resetLayout()
    self.return_button:resetLayout()
    self.content_group:resetLayout()
    self:_recalculateDimen(no_recalculate_dimen)

    local perpage = self.perpage
    local offset = (self.page - 1) * perpage
    for idx = 1, perpage do
        local index = offset + idx
        local item = self.item_table[index]
        if item == nil then
            break
        end
        item.idx = index
        if index == self.itemnumber then
            select_number = idx
        end
        local row = ShelfRow:new{
            entry = item,
            menu = self,
            dimen = self.item_dimen:copy(),
            show_parent = self.show_parent,
        }
        table.insert(self.item_group, row)
        table.insert(self.layout, { row })
    end

    self:updatePageInfo(select_number)
    self:mergeTitleBarIntoLayout()
    UIManager:setDirty(self.show_parent, function()
        local refresh_dimen = old_dimen and old_dimen:combine(self.dimen) or self.dimen
        return "ui", refresh_dimen
    end)
end

function ShelfMenu:onMenuHold(item)
    if item and item.hold_callback then
        item.hold_callback()
    end
    return true
end

return ShelfMenu
