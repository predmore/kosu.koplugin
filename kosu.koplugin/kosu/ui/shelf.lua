--[[--
Library shelf.

The library is a cover grid: category headers, then portrait tiles.
A missing cover is a letter tile until the file is downloaded.
Opening a manga lays chapter names in one or two columns, wider than the
cover grid, so the title stays readable next to Read, a page, or Saved.
Cells are one text row, not portrait tiles. Continue, save, refresh, and
the cover sit in a button grid under the title, the same way library
actions do.
The offline picker stays a text list, with a thumbnail when a cover file
is set.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local ImageWidget = require("ui/widget/imagewidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local LeftContainer = require("ui/widget/container/leftcontainer")
local Library = require("kosu.library")
local LineWidget = require("ui/widget/linewidget")
local Menu = require("ui/widget/menu")
local Size = require("ui/size")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local util = require("util")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local CenterContainer = require("ui/widget/container/centercontainer")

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
                file_do_cache = false,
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

local function first_char(text)
    if type(text) ~= "string" or text == "" then
        return "?"
    end
    local trimmed = text:match("^%s*(%S.*)$") or text
    local lead = trimmed:byte(1)
    if not lead then
        return "?"
    end
    if lead < 128 then
        return trimmed:sub(1, 1):upper()
    end
    local len = 1
    if lead >= 240 then
        len = 4
    elseif lead >= 224 then
        len = 3
    elseif lead >= 192 then
        len = 2
    end
    if len > #trimmed then
        len = #trimmed
    end
    return trimmed:sub(1, len)
end

local function scaled(n)
    if Device.screen and Device.screen.scaleBySize then
        return Device.screen:scaleBySize(n)
    end
    return n
end

local ShelfHeader = InputContainer:extend{
    menu = nil,
    entry = nil,
}

function ShelfHeader:init()
    local pad = Size.padding.fullscreen
    local face = Font:getFace("cfont", self.menu.font_size or 22)
    local label = TextWidget:new{
        text = self.entry.text or "",
        face = face,
        bold = true,
        max_width = math.max(20, self.dimen.w - (pad * 2)),
        padding = 0,
    }
    local label_h = label:getSize().h
    local rule_h = Size.line.medium
    local gap = math.max(0, self.dimen.h - label_h - rule_h)
    self[1] = FrameContainer:new{
        width = self.dimen.w,
        height = self.dimen.h,
        padding = 0,
        margin = 0,
        bordersize = 0,
        background = Blitbuffer.COLOR_WHITE,
        VerticalGroup:new{
            VerticalSpan:new{ width = gap },
            LeftContainer:new{
                dimen = Geom:new{ w = self.dimen.w, h = label_h },
                HorizontalGroup:new{
                    HorizontalSpan:new{ width = pad },
                    label,
                },
            },
            LineWidget:new{
                dimen = Geom:new{ w = self.dimen.w, h = rule_h },
                background = Blitbuffer.COLOR_BLACK,
            },
        },
    }
end

local CoverTile = InputContainer:extend{
    menu = nil,
    entry = nil,
}

function CoverTile:init()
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
    local cell_w = self.cell_w
    local image_h = self.image_h
    local image
    if self.entry.cover_file then
        local ok, widget = pcall(function()
            -- scale_factor 0 keeps the cover's aspect ratio, so ImageWidget
            -- decodes the file at its native size before fitting the tile.
            -- That bitmap must not go into the 8 MiB icon cache.
            return ImageWidget:new{
                file = self.entry.cover_file,
                file_do_cache = false,
                width = cell_w,
                height = image_h,
                scale_factor = 0,
            }
        end)
        if ok and widget then
            image = widget
        end
    end
    local picture
    if image then
        picture = CenterContainer:new{
            dimen = Geom:new{ w = cell_w, h = image_h },
            image,
        }
    else
        local letter_size = math.max(14, math.floor(image_h / 4))
        picture = FrameContainer:new{
            width = cell_w,
            height = image_h,
            padding = 0,
            margin = 0,
            bordersize = Size.line.medium,
            background = Blitbuffer.COLOR_LIGHT_GRAY,
            CenterContainer:new{
                dimen = Geom:new{ w = cell_w, h = image_h },
                TextWidget:new{
                    text = first_char(self.entry.text),
                    face = Font:getFace("cfont", letter_size),
                },
            },
        }
    end
    local face = Font:getFace("cfont", math.max(12, (self.menu.font_size or 22) - 4))
    local text_w = math.max(20, cell_w - 4)
    local caption = self.entry.text or ""
    local mandatory = self.entry.mandatory
    if mandatory and mandatory ~= "" then
        caption = caption .. "  " .. tostring(mandatory)
    end
    local widgets = {
        picture,
        TextWidget:new{
            text = caption,
            face = face,
            max_width = text_w,
            padding = 0,
        },
    }
    self._frame = FrameContainer:new{
        width = self.dimen.w,
        height = self.dimen.h,
        padding = 0,
        margin = 0,
        bordersize = 0,
        background = Blitbuffer.COLOR_WHITE,
        VerticalGroup:new(widgets),
    }
    self[1] = self._frame
end

function CoverTile:onTapSelect()
    self.menu:onMenuSelect(self.entry)
    return true
end

function CoverTile:onHoldSelect()
    self.menu:onMenuHold(self.entry)
    return true
end

function CoverTile:onFocus()
    if self._frame then
        self._frame.bordersize = Size.line.medium
        self._frame.color = Blitbuffer.COLOR_BLACK
    end
    return true
end

function CoverTile:onUnfocus()
    if self._frame then
        self._frame.bordersize = 0
    end
    return true
end

local ShelfCoverRow = InputContainer:extend{
    menu = nil,
    entry = nil,
}

function ShelfCoverRow:init()
    local entries = self.entry.tiles or {}
    local pad = self.pad
    local gap = self.gap
    local widgets = {
        align = "top",
        HorizontalSpan:new{ width = pad },
    }
    self.tiles = {}
    for i = 1, #entries do
        if i > 1 then
            widgets[#widgets + 1] = HorizontalSpan:new{ width = gap }
        end
        local tile = CoverTile:new{
            entry = entries[i],
            menu = self.menu,
            cell_w = self.cell_w,
            image_h = self.image_h,
            dimen = Geom:new{ w = self.cell_w, h = self.dimen.h },
            show_parent = self.show_parent,
        }
        self.tiles[#self.tiles + 1] = tile
        widgets[#widgets + 1] = tile
    end
    self[1] = FrameContainer:new{
        width = self.dimen.w,
        height = self.dimen.h,
        padding = 0,
        margin = 0,
        bordersize = 0,
        background = Blitbuffer.COLOR_WHITE,
        HorizontalGroup:new(widgets),
    }
end

-- One chapter name on a single text row. The title stays left and keeps
-- most of the cell; status stays on the right. A read chapter is dim.
-- Focus fills the cell so the border does not have to grow and push the row.
-- vertical_align is top: FrameContainer:getSize ignores the explicit
-- height, so centering would paint that full-height frame below the tile
-- and out of the tap target. VerticalSpan centers the label instead.
local ChoiceTile = InputContainer:extend{
    menu = nil,
    entry = nil,
    vertical_align = "top",
}

function ChoiceTile:init()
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
    local inset = Size.padding.small
    local gap = Size.span.horizontal_default
    local border = Size.line.medium
    local face = Font:getFace("cfont", self.menu.font_size or 22)
    local fg = self.entry.dim and Blitbuffer.COLOR_DARK_GRAY or nil
    -- Measure both at full width first. The 60% title floor applies only
    -- when they do not fit, so a short name does not ellipsize the status.
    local inner = self.dimen.w - (border * 2) - (inset * 2)
    if inner < 1 then
        inner = 1
    end
    local title_widget = TextWidget:new{
        text = self.entry.text or "",
        face = face,
        padding = 0,
        fgcolor = fg,
    }
    local mandatory = self.entry.mandatory
    local mandatory_widget
    local badge_natural = 0
    if mandatory and mandatory ~= "" then
        mandatory_widget = TextWidget:new{
            text = tostring(mandatory),
            face = Font:getFace("cfont", math.max(12, (self.menu.font_size or 22) - 4)),
            fgcolor = fg,
        }
        badge_natural = mandatory_widget:getSize().w
    end
    local text_limit, badge_limit = Library.split_choice_widths(
        inner,
        title_widget:getSize().w,
        badge_natural,
        gap
    )
    if text_limit < title_widget:getSize().w then
        title_widget:setMaxWidth(text_limit)
    end
    local title_w = title_widget:getSize().w
    if title_w > text_limit then
        title_w = text_limit
    end
    local badge_w = 0
    if mandatory_widget then
        if badge_limit < badge_natural then
            mandatory_widget:setMaxWidth(badge_limit)
        end
        badge_w = mandatory_widget:getSize().w
        if badge_w > badge_limit then
            badge_w = badge_limit
        end
    end
    local widgets = {
        align = "center",
        HorizontalSpan:new{ width = inset },
        title_widget,
    }
    if mandatory_widget then
        local between = gap
        if title_w <= 0 then
            between = 0
        end
        local spacer = inner - title_w - between - badge_w
        if spacer < 0 then
            spacer = 0
        end
        widgets[#widgets + 1] = HorizontalSpan:new{ width = between + spacer }
        widgets[#widgets + 1] = mandatory_widget
    end
    widgets[#widgets + 1] = HorizontalSpan:new{ width = inset }
    local label = HorizontalGroup:new(widgets)
    local inner_h = self.dimen.h - (border * 2)
    if inner_h < 1 then
        inner_h = 1
    end
    local pad = math.floor((inner_h - label:getSize().h) / 2)
    if pad < 0 then
        pad = 0
    end
    self._frame = FrameContainer:new{
        width = self.dimen.w,
        height = self.dimen.h,
        padding = 0,
        margin = 0,
        bordersize = border,
        color = Blitbuffer.COLOR_BLACK,
        background = Blitbuffer.COLOR_WHITE,
        VerticalGroup:new{
            VerticalSpan:new{ width = pad },
            label,
        },
    }
    self[1] = self._frame
end

function ChoiceTile:onTapSelect()
    self.menu:onMenuSelect(self.entry)
    return true
end

function ChoiceTile:onHoldSelect()
    self.menu:onMenuHold(self.entry)
    return true
end

function ChoiceTile:onFocus()
    if self._frame then
        self._frame.background = Blitbuffer.COLOR_LIGHT_GRAY
    end
    return true
end

function ChoiceTile:onUnfocus()
    if self._frame then
        self._frame.background = Blitbuffer.COLOR_WHITE
    end
    return true
end

local ShelfChoiceRow = InputContainer:extend{
    menu = nil,
    entry = nil,
}

function ShelfChoiceRow:init()
    local entries = self.entry.tiles or {}
    local pad = self.pad
    local gap = self.gap
    local widgets = {
        align = "center",
        HorizontalSpan:new{ width = pad },
    }
    self.tiles = {}
    for i = 1, #entries do
        if i > 1 then
            widgets[#widgets + 1] = HorizontalSpan:new{ width = gap }
        end
        -- row_h includes the gap, so the framed cell stays one text line
        -- and a white strip separates it from the row below.
        local tile_h = self.dimen.h
        if self.gap and self.gap > 0 and self.gap < tile_h then
            tile_h = tile_h - self.gap
        end
        local tile = ChoiceTile:new{
            entry = entries[i],
            menu = self.menu,
            dimen = Geom:new{ w = self.cell_w, h = tile_h },
            show_parent = self.show_parent,
        }
        self.tiles[#self.tiles + 1] = tile
        widgets[#widgets + 1] = tile
    end
    self[1] = FrameContainer:new{
        width = self.dimen.w,
        height = self.dimen.h,
        padding = 0,
        margin = 0,
        bordersize = 0,
        background = Blitbuffer.COLOR_WHITE,
        HorizontalGroup:new(widgets),
    }
end

local ShelfMenu = Menu:extend{
    name = "kosu_shelf",
}

local function toolbar_rule(width, color)
    return LineWidget:new{
        background = color,
        dimen = Geom:new{
            w = width,
            h = Size.line.medium,
        },
    }
end

-- One full-width row of KOReader buttons. A set width is kept; the rest share
-- whatever is left after the vertical rules.
local function toolbar_row(entries, width, show_parent)
    local sep = Size.line.medium
    local specified = 0
    local flexible = 0
    for i = 1, #entries do
        if entries[i].width then
            specified = specified + entries[i].width
        else
            flexible = flexible + 1
        end
    end
    local available = width - sep * math.max(0, #entries - 1) - specified
    local each = 1
    if flexible > 0 then
        each = math.floor(available / flexible)
        if each < 1 then
            each = 1
        end
    end
    local buttons = {}
    local height = 0
    for i = 1, #entries do
        local entry = entries[i]
        local button = Button:new{
            text = entry.text,
            callback = entry.callback,
            hold_callback = entry.hold_callback,
            enabled = entry.enabled,
            width = entry.width or each,
            bordersize = 0,
            margin = 0,
            padding = Size.padding.buttontable,
            padding_h = Size.padding.button,
            show_parent = show_parent,
        }
        local button_h = button:getSize().h
        if button_h > height then
            height = button_h
        end
        buttons[i] = button
    end
    local widgets = {}
    for i = 1, #buttons do
        if i > 1 then
            widgets[#widgets + 1] = LineWidget:new{
                background = Blitbuffer.COLOR_GRAY,
                dimen = Geom:new{ w = sep, h = height },
            }
        end
        widgets[#widgets + 1] = buttons[i]
    end
    return HorizontalGroup:new(widgets), buttons
end

-- Library actions used to be menu rows. Full-width button rows sit under
-- the title bar so the cover grid starts below them.
function ShelfMenu:_refresh_toolbar()
    if self._toolbar then
        local group = self.content_group
        if group then
            for i = #group, 1, -1 do
                if group[i] == self._toolbar then
                    table.remove(group, i)
                    break
                end
            end
        end
        self._toolbar:free()
        self._toolbar = nil
        self._toolbar_focus = nil
    end
    local rows = self.library_toolbar
    if type(rows) ~= "table" or #rows == 0 or not self.content_group or not self.inner_dimen then
        return
    end
    local width = self.inner_dimen.w
    local blocks = {
        align = "left",
        toolbar_rule(width, Blitbuffer.COLOR_GRAY),
    }
    local focus = {}
    for i = 1, #rows do
        local row_entries = rows[i]
        if type(row_entries) == "table" and #row_entries > 0 then
            local row, buttons = toolbar_row(row_entries, width, self.show_parent)
            blocks[#blocks + 1] = row
            focus[#focus + 1] = buttons
            local color = i == #rows and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_GRAY
            blocks[#blocks + 1] = toolbar_rule(width, color)
        end
    end
    self._toolbar_focus = focus
    self._toolbar = VerticalGroup:new(blocks)
    local at = 1
    if self.content_group[1] and self.content_group[1] ~= self.item_group then
        at = 2
    end
    table.insert(self.content_group, at, self._toolbar)
    self.content_group:resetLayout()
end

function ShelfMenu:_recalculateDimen(no_recalculate_dimen)
    Menu._recalculateDimen(self, no_recalculate_dimen)
    if no_recalculate_dimen then
        return
    end
    local extra = 0
    if self._toolbar then
        local size = self._toolbar:getSize()
        extra = size and size.h or 0
    end
    if extra > 0 and self.available_height then
        self.available_height = math.max(1, self.available_height - extra)
    end
end

-- Title-bar buttons already have key bindings on a Kindle, so Menu skips
-- them. The action buttons do not, and a Kindle 4 has no touch screen.
-- Few-key devices cannot move focus sideways, so each button is its own row.
function ShelfMenu:_toolbar_focus_rows()
    local rows = self._toolbar_focus
    if type(rows) ~= "table" then
        return {}
    end
    if not Device:hasFewKeys() then
        return rows
    end
    local vertical = {}
    for i = 1, #rows do
        local buttons = rows[i]
        if type(buttons) == "table" then
            for j = 1, #buttons do
                vertical[#vertical + 1] = { buttons[j] }
            end
        end
    end
    return vertical
end

function ShelfMenu:mergeTitleBarIntoLayout()
    local before = #self.layout
    Menu.mergeTitleBarIntoLayout(self)
    local rows = self:_toolbar_focus_rows()
    if #rows == 0 then
        return
    end
    local added = #self.layout - before
    for i = 1, #rows do
        table.insert(self.layout, added + i, rows[i])
    end
    if self.selected then
        self.selected.y = self.selected.y + #rows
    end
end

function ShelfMenu:_packed_grid()
    return self.cover_grid or self.choice_grid
end

function ShelfMenu:_choice_metrics()
    local width = self.inner_dimen and self.inner_dimen.w or self.dimen.w
    local text_h = self.item_dimen and self.item_dimen.h or scaled(46)
    local gap = scaled(12)
    return Library.choice_metrics(width, {
        columns = self.grid_columns,
        pad = scaled(12),
        gap = gap,
        text_h = text_h,
        row_h = text_h + gap,
    })
end

function ShelfMenu:_grid_metrics()
    local width = self.inner_dimen and self.inner_dimen.w or self.dimen.w
    local available = self.available_height or 0
    local text_h = self.item_dimen and self.item_dimen.h or scaled(46)
    if text_h > scaled(48) then
        text_h = scaled(48)
    end
    return Library.grid_metrics(width, available, {
        columns = self.grid_columns,
        pad = scaled(10),
        gap = scaled(8),
        row_gap = scaled(4),
        title_h = scaled(36),
        header_h = scaled(34),
        text_h = text_h,
    })
end

function ShelfMenu:_assign_heights(metrics)
    local heights = {}
    local keep_with_next = {}
    for i = 1, #self.item_table do
        local item = self.item_table[i]
        local height = metrics.text_h
        if item.kind == "header" then
            height = metrics.header_h
            keep_with_next[i] = self.item_table[i + 1] and self.item_table[i + 1].kind == "covers"
        elseif item.kind == "covers" or item.kind == "choices" then
            height = metrics.row_h
        end
        item.height = height
        heights[i] = height
    end
    return heights, keep_with_next
end

function ShelfMenu:getPageNumber(item_number)
    if self:_packed_grid() and type(self.page_items) == "table" and #self.page_items > 0 then
        if not item_number or item_number == 0 or #self.item_table == 0 then
            return 1
        end
        for page, items in ipairs(self.page_items) do
            if #items > 0 and item_number <= items[#items] then
                return page
            end
        end
        return #self.page_items
    end
    return Menu.getPageNumber(self, item_number)
end

local function lower_text(value)
    if type(value) ~= "string" then
        return ""
    end
    local lowered = util.stringLower(value)
    if type(lowered) ~= "string" then
        return value:lower()
    end
    return lowered
end

-- Stock search assumes every row has .text. A grid row does not, and
-- stringLower(nil) throws. Match a header or any tile, then focus that cell.
function ShelfMenu:goToMenuItemMatching(search_string, goto_letter)
    if not self:_packed_grid() then
        return Menu.goToMenuItemMatching(self, search_string, goto_letter)
    end
    local lowered = lower_text(search_string)
    local start_index = 1
    local start_tile = 1
    if self.search_index and self.search_string == lowered then
        start_index = self.search_index
        start_tile = (self.search_tile or 1) + 1
    end
    local index, tile = Library.find_labeled_item(self.item_table, lowered, {
        start_index = start_index,
        start_tile = start_tile,
        goto_letter = goto_letter,
        lower = lower_text,
    })
    if not index then
        return
    end
    if not goto_letter then
        self.search_string = lowered
        self.search_index = index
        self.search_tile = tile
    end
    self.itemnumber = index
    self._focus_tile = tile
    self:onGotoPage(self:getPageNumber(index))
end

-- Q/W/E used to open the nth menu row. On a grid that index is a whole
-- row with no callback, so the key was consumed and did nothing.
function ShelfMenu:onSelectByShortCut(_, keyevent)
    if not self:_packed_grid() then
        return Menu.onSelectByShortCut(self, _, keyevent)
    end
    local indexes = self.page_items and self.page_items[self.page] or {}
    local targets = Library.shortcut_targets(indexes, self.item_table)
    for k, shortcut in ipairs(self.item_shortcuts or {}) do
        if shortcut == keyevent.key then
            local target = targets[k]
            if target then
                local item = self.item_table[target.index]
                local entry = item
                if item and (item.kind == "covers" or item.kind == "choices") then
                    entry = item.tiles and item.tiles[target.tile]
                end
                if entry then
                    self:onMenuSelect(entry)
                end
            end
            break
        end
    end
    return true
end

-- select_number is a row on this page, not a flat cell. Stock mosaic math
-- uses the first row's column count for every row, which highlights the
-- wrong chapter after a search.
function ShelfMenu:updatePageInfo(select_number)
    if not self:_packed_grid() then
        self._focus_tile = nil
        return Menu.updatePageInfo(self, select_number)
    end
    local focused = self.itemnumber and self.itemnumber > 0
    local tile = 1
    if focused then
        tile = self._focus_tile or 1
    end
    self._focus_tile = nil
    local saved_rows = {}
    for i = 1, #self.layout do
        saved_rows[i] = self.layout[i]
        self.layout[i] = { saved_rows[i][1] }
    end
    Menu.updatePageInfo(self, select_number)
    for i = 1, #saved_rows do
        self.layout[i] = saved_rows[i]
    end
    if tile <= 1 or not self.selected then
        return
    end
    local row = self.layout[self.selected.y]
    if not row then
        return
    end
    if tile > #row then
        tile = #row
    end
    local FocusManager = require("ui/widget/focusmanager")
    local flags = focused and FocusManager.FORCED_FOCUS or FocusManager.FOCUS_ONLY_ON_NT
    self:moveFocusTo(tile, self.selected.y, flags)
end

function ShelfMenu:_append_row(row, focus_widgets)
    table.insert(self.item_group, row)
    table.insert(self.layout, focus_widgets)
end

function ShelfMenu:_draw_indexed(index, item, metrics)
    item.idx = index
    if item.kind == "header" then
        local row = ShelfHeader:new{
            entry = item,
            menu = self,
            dimen = Geom:new{ w = self.item_dimen.w, h = item.height },
            show_parent = self.show_parent,
        }
        self:_append_row(row, { row })
        return
    end
    if item.kind == "covers" then
        local columns = metrics.columns
        local count = #(item.tiles or {})
        local cell_w = metrics.cell_w
        if count > columns then
            columns = count
            local inner = self.item_dimen.w - (metrics.pad * 2)
            cell_w = math.floor((inner - metrics.gap * (count - 1)) / count)
            if cell_w < 1 then
                cell_w = 1
            end
        end
        local row = ShelfCoverRow:new{
            entry = item,
            menu = self,
            columns = columns,
            pad = metrics.pad,
            gap = metrics.gap,
            cell_w = cell_w,
            image_h = metrics.image_h,
            dimen = Geom:new{ w = self.item_dimen.w, h = item.height },
            show_parent = self.show_parent,
        }
        self:_append_row(row, row.tiles)
        return
    end
    if item.kind == "choices" then
        local columns = metrics.columns
        local count = #(item.tiles or {})
        local cell_w = metrics.cell_w
        if count > columns then
            columns = count
            local inner = self.item_dimen.w - (metrics.pad * 2)
            cell_w = math.floor((inner - metrics.gap * (count - 1)) / count)
            if cell_w < 1 then
                cell_w = 1
            end
        end
        local row = ShelfChoiceRow:new{
            entry = item,
            menu = self,
            columns = columns,
            pad = metrics.pad,
            gap = metrics.gap,
            cell_w = cell_w,
            dimen = Geom:new{ w = self.item_dimen.w, h = item.height },
            show_parent = self.show_parent,
        }
        self:_append_row(row, row.tiles)
        return
    end
    local row = ShelfRow:new{
        entry = item,
        menu = self,
        dimen = Geom:new{ w = self.item_dimen.w, h = item.height or self.item_dimen.h },
        show_parent = self.show_parent,
    }
    self:_append_row(row, { row })
end

function ShelfMenu:updateItems(select_number, no_recalculate_dimen)
    local old_dimen = self.dimen and self.dimen:copy()
    self.layout = {}
    self.item_group:clear()
    self.page_info:resetLayout()
    self.return_button:resetLayout()
    self.content_group:resetLayout()
    self:_refresh_toolbar()
    if self._toolbar then
        no_recalculate_dimen = false
    end
    self:_recalculateDimen(no_recalculate_dimen)

    if self:_packed_grid() then
        local metrics = self.cover_grid and self:_grid_metrics() or self:_choice_metrics()
        local heights, keep_with_next = self:_assign_heights(metrics)
        self.page_items = Library.pack_pages(heights, self.available_height or metrics.row_h, keep_with_next)
        self.page_num = #self.page_items
        if self.page > self.page_num then
            self.page = self.page_num
        end
        if self.page < 1 then
            self.page = 1
        end
        local indexes = self.page_items[self.page] or {}
        for idx = 1, #indexes do
            local index = indexes[idx]
            local item = self.item_table[index]
            if item == nil then
                break
            end
            if index == self.itemnumber then
                select_number = idx
            end
            self:_draw_indexed(index, item, metrics)
        end
    else
        local perpage = self.perpage
        local offset = (self.page - 1) * perpage
        for idx = 1, perpage do
            local index = offset + idx
            local item = self.item_table[index]
            if item == nil then
                break
            end
            if index == self.itemnumber then
                select_number = idx
            end
            self:_draw_indexed(index, item)
        end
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
