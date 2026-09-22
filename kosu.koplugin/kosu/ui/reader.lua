--[[--
Streaming page viewer.

KOReader's document reader fixes the page count when a file opens, so a chapter
that is still downloading cannot grow inside ReaderUI. This pager owns the page
list: it asks for one image at a time, caches the file, and draws it with
ImageWidget (the same renderer the rest of KOReader uses for covers and pictures).

Manga defaults to right-to-left. The left side of the screen moves forward.
Left-to-right comics use the opposite sides, matching KOReader books.
A west swipe moves forward for left-to-right and backward for manga.
]]

local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local ImageWidget = require("ui/widget/imagewidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local Session = require("kosu.session")
local _ = require("gettext")

local Reader = InputContainer:extend{
    name = "kosu_reader",
    modal = true,
    covers_fullscreen = true,
}

function Reader:init()
    -- InputContainer:init is not chained. Gesture tables have to exist here.
    self.ges_events = self.ges_events or {}
    self.key_events = self.key_events or {}
    self.direction = self.direction == "ltr" and "ltr" or "rtl"
    if self.prefetch == nil then
        self.prefetch = 2
    end
    if self.full_refresh_every == nil then
        self.full_refresh_every = 6
    end
    self.turns = 0
    self._closed = false
    local width = Device.screen:getWidth()
    local height = Device.screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = width, h = height }
    self.ges_events.Tap = {
        GestureRange:new{
            ges = "tap",
            range = self.dimen,
        },
    }
    self.ges_events.Swipe = {
        GestureRange:new{
            ges = "swipe",
            range = self.dimen,
        },
    }
    local group = Device.input and Device.input.group
    if group then
        if group.Back then
            self.key_events.CloseKosuReader = {
                { group.Back },
                event = "CloseKosuReader",
            }
        end
        if group.PgFwd then
            self.key_events.KosuForward = {
                { group.PgFwd },
                event = "KosuDelta",
                args = 1,
            }
        end
        if group.PgBack then
            self.key_events.KosuBackward = {
                { group.PgBack },
                event = "KosuDelta",
                args = -1,
            }
        end
    end
    self:paint()
    -- Record the page that is actually on screen, including the first one.
    -- A later continue opens this index; waiting for a tap would resume at
    -- the start after the app is left on this page.
    if self._page_shown and self.on_progress and self.session then
        self.on_progress(self.session.index)
    end
    self:_schedule_prefetch()
end

function Reader:_free_body()
    local body = self[1]
    if body and body.free then
        body:free()
    end
    self[1] = nil
    self.image_widget = nil
end

function Reader:_footer_text()
    local count = Session.page_count(self.session)
    if count < 1 then
        return _("No pages")
    end
    return string.format("%d / %d", self.session.index + 1, count)
end

function Reader:paint()
    local width = self.dimen.w
    local height = self.dimen.h
    local footer_h = 32
    local image_h = math.max(1, height - footer_h)
    local path, err
    if self.ensure_page then
        path, err = self.ensure_page(self.session.index)
    else
        err = _("Page unavailable")
    end
    self:_free_body()
    local page_widget
    local image_ok = false
    if path then
        local ok, image = pcall(function()
            return ImageWidget:new{
                file = path,
                width = width,
                height = image_h,
            }
        end)
        if ok then
            self.image_widget = image
            page_widget = image
            image_ok = true
            self._page_shown = true
        else
            err = _("That image could not be opened.")
        end
    end
    if not image_ok then
        page_widget = TextBoxWidget:new{
            text = err or _("Page unavailable"),
            width = math.max(20, width - 40),
            face = Font:getFace("cfont", 18),
        }
    end
    local footer = TextWidget:new{
        text = self:_footer_text(),
        face = Font:getFace("cfont", 16),
        max_width = width,
    }
    self[1] = FrameContainer:new{
        width = width,
        height = height,
        padding = 0,
        margin = 0,
        bordersize = 0,
        background = Blitbuffer.COLOR_WHITE,
        VerticalGroup:new{
            CenterContainer:new{
                dimen = Geom:new{ w = width, h = image_h },
                page_widget,
            },
            CenterContainer:new{
                dimen = Geom:new{ w = width, h = footer_h },
                footer,
            },
        },
    }
    self.turns = self.turns + 1
    local mode = "partial"
    local every = self.full_refresh_every or 0
    if self.turns == 1 or (every > 0 and self.turns % every == 0) then
        mode = "full"
    end
    UIManager:setDirty(self, mode)
end

function Reader:_schedule_prefetch()
    if self._prefetch_scheduled or self._closed then
        return
    end
    self._prefetch_scheduled = true
    UIManager:scheduleIn(0.05, function()
        self._prefetch_scheduled = false
        if self._closed or not self.ensure_page then
            return
        end
        local indexes = Session.prefetch_indexes(self.session, self.prefetch or 0)
        for i = 1, #indexes do
            if self._closed then
                return
            end
            self.ensure_page(indexes[i])
        end
    end)
end

function Reader:turn(delta)
    local index, err = Session.turn(self.session, delta)
    if not index then
        if err == "past_end" and self.on_finished then
            self.on_finished()
        elseif err == "before_start" and self.on_before_start then
            self.on_before_start()
        end
        return
    end
    if self.on_progress then
        self.on_progress(self.session.index)
    end
    self:paint()
    self:_schedule_prefetch()
end

function Reader:_position(arg, ges)
    local event = ges or arg
    return event and event.pos
end

function Reader:onTap(arg, ges)
    local pos = self:_position(arg, ges)
    if not pos then
        return true
    end
    local x = pos.x
    local width = self.dimen.w
    local forward_on_left = self.direction ~= "ltr"
    if x < width / 3 then
        self:turn(forward_on_left and 1 or -1)
    elseif x > width * 2 / 3 then
        self:turn(forward_on_left and -1 or 1)
    else
        self:_chrome()
    end
    return true
end

function Reader:onSwipe(arg, ges)
    local event = ges or arg
    local direction = event and event.direction
    if direction == "west" then
        self:turn(self.direction == "ltr" and 1 or -1)
    elseif direction == "east" then
        self:turn(self.direction == "ltr" and -1 or 1)
    end
    return true
end

function Reader:onKosuDelta(delta)
    self:turn(delta or 1)
    return true
end

function Reader:onCloseKosuReader()
    UIManager:close(self)
    return true
end

function Reader:_chrome()
    if self._chrome_dialog then
        return
    end
    local ButtonDialog = require("ui/widget/buttondialog")
    local buttons = {}
    local function row(text, callback)
        buttons[#buttons + 1] = {{
            text = text,
            callback = function()
                local dialog = self._chrome_dialog
                self._chrome_dialog = nil
                if dialog then
                    UIManager:close(dialog)
                end
                callback()
            end,
        }}
    end
    row(_("Close"), function()
        UIManager:close(self)
    end)
    if self.has_previous and self.open_previous then
        row(_("Previous chapter"), self.open_previous)
    end
    if self.has_next and self.open_next then
        row(_("Next chapter"), self.open_next)
    end
    if self.on_save then
        row(_("Save chapter offline"), self.on_save)
    end
    self._chrome_dialog = ButtonDialog:new{
        title = self.session.chapter_title or _("Chapter"),
        buttons = buttons,
    }
    UIManager:show(self._chrome_dialog)
end

function Reader:onCloseWidget()
    local already_closed = self._closed
    self._closed = true
    if self._chrome_dialog then
        UIManager:close(self._chrome_dialog)
        self._chrome_dialog = nil
    end
    self:_free_body()
    if not already_closed and self.on_close then
        self.on_close()
    end
end

return Reader
