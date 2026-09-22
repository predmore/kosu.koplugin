--[[--
Streaming page viewer.

KOReader's document reader fixes the page count when a file opens, so a chapter
that is still downloading cannot grow inside ReaderUI. This pager owns the page
list: it asks for one image at a time, caches the file, and draws it with
ImageWidget (the same renderer the rest of KOReader uses for covers and pictures).

Manga defaults to right-to-left. The left side of the screen moves forward.
Left-to-right comics use the opposite sides, matching KOReader books.
A west swipe moves forward for left-to-right and backward for manga.

The page is drawn on the full screen. Close and the page position sit in a
bottom bar that is not in the layout until the center of the page is tapped.
That tap shows the bar; the center again, or a tap on the bar outside Close,
hides it. A hold in the center opens chapter navigation. Close, from the bar
or from that menu, leaves this pager only. The chapter list or the library
underneath stays. Progress is pushed from onCloseWidget; cached pages are
left on disk.
]]

local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local ImageWidget = require("ui/widget/imagewidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local OverlapGroup = require("ui/widget/overlapgroup")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local Exit = require("kosu.exit")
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
    self.ges_events.HoldKosuChrome = {
        GestureRange:new{
            ges = "hold",
            range = self.dimen,
        },
    }
    -- Hidden until a center tap. While hidden it is not in the widget tree,
    -- so the page is not shortened by a footer strip.
    self._footer_shown = false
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
        -- Opening is not a page turn. App keeps a saved later page
        -- instead of recording 0 just because this session started there.
        self.on_progress(self.session.index, true)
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

function Reader:_footer_height()
    return 32
end

function Reader:paint()
    local width = self.dimen.w
    local height = self.dimen.h
    -- The image always gets the screen. The bar is painted on top of the
    -- bottom edge only while it is open, and it is omitted otherwise.
    local image_h = math.max(1, height)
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
    local page = CenterContainer:new{
        dimen = Geom:new{ w = width, h = image_h },
        page_widget,
    }
    local layers = {
        dimen = Geom:new{ w = width, h = height },
        allow_mirroring = false,
        page,
    }
    self._close_zone = nil
    if self._footer_shown then
        local footer_h = self:_footer_height()
        local footer = TextWidget:new{
            text = self:_footer_text(),
            face = Font:getFace("cfont", 16),
            max_width = math.max(20, width - math.floor(width / 4)),
        }
        local close_label = TextWidget:new{
            text = _("Close"),
            face = Font:getFace("cfont", 16),
            max_width = math.max(20, math.floor(width / 4) - 8),
        }
        local close_w = close_label:getSize().w + 16
        if close_w < 48 then
            close_w = 48
        end
        local close_limit = math.max(1, math.floor(width / 4))
        if close_w > close_limit then
            close_w = close_limit
        end
        self._close_zone = {
            x = 0,
            y = height - footer_h,
            w = close_w,
            h = footer_h,
        }
        local footer_row = HorizontalGroup:new{
            align = "center",
            allow_mirroring = false,
            CenterContainer:new{
                dimen = Geom:new{ w = close_w, h = footer_h },
                close_label,
            },
            CenterContainer:new{
                dimen = Geom:new{ w = math.max(1, width - close_w), h = footer_h },
                footer,
            },
        }
        layers[#layers + 1] = FrameContainer:new{
            width = width,
            height = footer_h,
            padding = 0,
            margin = 0,
            bordersize = 0,
            background = Blitbuffer.COLOR_WHITE,
            overlap_offset = { 0, height - footer_h },
            allow_mirroring = false,
            footer_row,
        }
    end
    self[1] = FrameContainer:new{
        width = width,
        height = height,
        padding = 0,
        margin = 0,
        bordersize = 0,
        background = Blitbuffer.COLOR_WHITE,
        OverlapGroup:new(layers),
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

function Reader:_tap_hits_close(pos)
    local zone = self._close_zone
    if not zone or not pos then
        return false
    end
    return pos.x >= zone.x and pos.y >= zone.y
        and pos.x < zone.x + zone.w and pos.y < zone.y + zone.h
end

function Reader:close()
    if self._closed then
        return true
    end
    -- Only this pager closes. The screen under it stays, and onCloseWidget
    -- still runs on_close (App:_touch and App:_push_one).
    local plan = Exit.reader_close_plan(self.under)
    if plan.delete_cache or plan.delete_progress or plan.dismiss_under or not plan.push_progress then
        return true
    end
    UIManager:close(self)
    return true
end

function Reader:_tap_on_footer(pos)
    if not self._footer_shown or not pos then
        return false
    end
    local top = self.dimen.h - self:_footer_height()
    return pos.y >= top
end

function Reader:_toggle_footer()
    self._footer_shown = not self._footer_shown
    self:paint()
end

function Reader:onTap(arg, ges)
    local pos = self:_position(arg, ges)
    if not pos then
        return true
    end
    if self:_tap_hits_close(pos) then
        return self:close()
    end
    -- A tap on the open bar, outside Close, dismisses it.
    if self:_tap_on_footer(pos) then
        self:_toggle_footer()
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
        self:_toggle_footer()
    end
    return true
end

function Reader:onHoldKosuChrome(arg, ges)
    local pos = self:_position(arg, ges)
    if not pos then
        return true
    end
    local x = pos.x
    local width = self.dimen.w
    if x >= width / 3 and x <= width * 2 / 3 then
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
    return self:close()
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
        self:close()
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
