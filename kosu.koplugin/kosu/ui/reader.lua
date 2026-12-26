--[[--
Streaming page viewer.

KOReader's document reader fixes the page count when a file opens, so a chapter
that is still downloading cannot grow inside ReaderUI. This pager owns the page
list: it asks for one image at a time, caches the file, and draws it with
ImageWidget (the same renderer the rest of KOReader uses for covers and pictures).
The current page is decoded once, at screen size, and that bitmap is freed
before the next page is decoded. Prefetch only stores files; it does not keep
decoded pages in memory.

Manga defaults to right-to-left. The left side of the screen moves forward.
Left-to-right comics use the opposite sides, matching KOReader books.
A west swipe moves forward for left-to-right and backward for manga.

The page is drawn on the full screen. A center tap shows a tall bottom bar
over the page: a large Close button and a large page position. The bar
covers that edge on purpose. The center again, or a tap on the bar outside
Close, hides it. A hold in the center opens chapter navigation. Close, from
the bar or from that menu, leaves this pager only. The chapter list or the
library underneath stays. Progress is pushed from onCloseWidget; cached
pages are left on disk.
]]

local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local ImageWidget = require("ui/widget/imagewidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local LineWidget = require("ui/widget/linewidget")
local OverlapGroup = require("ui/widget/overlapgroup")
local RenderImage = require("ui/renderimage")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Exit = require("kosu.exit")
local Bar = require("kosu.reader_bar")
local Images = require("kosu.images")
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
    -- ImageWidget must be freed when it is replaced. Container free walks
    -- children, and an explicit free covers a tree that never reached paint.
    if self.image_widget and self.image_widget.free then
        self.image_widget:free()
    end
    local body = self[1]
    if body and body.free then
        body:free()
    end
    self[1] = nil
    self.image_widget = nil
end

function Reader:_free_page_bitmap()
    if self._page_bitmap then
        self._page_bitmap:free()
        self._page_bitmap = nil
    end
    self._page_bitmap_path = nil
    self._page_bitmap_width = nil
    self._page_bitmap_height = nil
end

function Reader:_footer_text()
    local count = Session.page_count(self.session)
    if count < 1 then
        return _("No pages")
    end
    return string.format("%d / %d", self.session.index + 1, count)
end

function Reader:_scale(px)
    local screen = Device.screen
    if screen and screen.scaleBySize then
        return screen:scaleBySize(px)
    end
    return px
end

function Reader:_footer_layout()
    return Bar.layout(self.dimen.w, self.dimen.h, function(px)
        return self:_scale(px)
    end)
end

function Reader:_bar_nominal(base, layout)
    local full = self:_scale(Bar.nominal.bar_h)
    local size = base
    if full > layout.bar_h and full > 0 then
        size = math.floor(base * layout.bar_h / full + 0.5)
    end
    if size < 14 then
        size = 14
    end
    return size
end

function Reader:_bar_label(text, nominal, max_width, max_height)
    local size = nominal
    if size < 14 then
        size = 14
    end
    if max_width < 1 then
        max_width = 1
    end
    if max_height < 1 then
        max_height = 1
    end
    local widget
    while true do
        widget = TextWidget:new{
            text = text,
            face = Font:getFace("cfont", size),
            bold = true,
            padding = 0,
            max_width = max_width,
        }
        if widget:getSize().h <= max_height or size <= 14 then
            return widget
        end
        widget:free()
        size = size - 2
    end
end

function Reader:_overlay_bar(width, layout)
    local border = layout.border
    local inner_w = math.max(1, layout.close.w - border * 2)
    local inner_h = math.max(1, layout.close.h - border * 2)
    local inset = self:_scale(12)
    local close_text_w = inner_w - inset
    if close_text_w < 1 then
        close_text_w = inner_w
    end
    local page_inset = self:_scale(8)
    local page_text_w = layout.page.w - page_inset
    if page_text_w < 1 then
        page_text_w = layout.page.w
    end
    local close_label = self:_bar_label(
        _("Close"),
        self:_bar_nominal(Bar.nominal.close_font, layout),
        close_text_w,
        inner_h
    )
    local page_label = self:_bar_label(
        self:_footer_text(),
        self:_bar_nominal(Bar.nominal.page_font, layout),
        page_text_w,
        layout.close.h
    )
    local close_button = FrameContainer:new{
        padding = 0,
        margin = 0,
        bordersize = border,
        radius = Size.radius.button,
        background = Blitbuffer.COLOR_WHITE,
        color = Blitbuffer.COLOR_BLACK,
        allow_mirroring = false,
        CenterContainer:new{
            dimen = Geom:new{ w = inner_w, h = inner_h },
            close_label,
        },
    }
    local row = HorizontalGroup:new{
        align = "center",
        allow_mirroring = false,
        HorizontalSpan:new{ width = layout.pad },
        close_button,
        HorizontalSpan:new{ width = layout.gap },
        CenterContainer:new{
            dimen = Geom:new{ w = layout.page.w, h = layout.close.h },
            page_label,
        },
        HorizontalSpan:new{ width = layout.pad },
    }
    local body = {
        align = "left",
        allow_mirroring = false,
    }
    if layout.rule > 0 then
        body[#body + 1] = LineWidget:new{
            background = Blitbuffer.COLOR_BLACK,
            dimen = Geom:new{ w = width, h = layout.rule },
        }
    end
    local lead = layout.pad - layout.rule
    if lead > 0 then
        body[#body + 1] = VerticalSpan:new{ width = lead }
    end
    body[#body + 1] = row
    if layout.pad > 0 then
        body[#body + 1] = VerticalSpan:new{ width = layout.pad }
    end
    return VerticalGroup:new(body)
end

function Reader:_page_widget(path, width, image_h)
    local page_w, page_h = Images.dimensions_for_file(path)
    local angle = Images.rotation_angle(page_w, page_h, width, image_h)
    local decode_w, decode_h = width, image_h
    if angle ~= 0 then
        decode_w, decode_h = image_h, width
    end
    if not self._page_bitmap then
        -- Decode at screen size (swapped when the page will rotate). The
        -- reader owns this bitmap and frees it on the next page. ImageWidget
        -- must not take a file here: its 8 MiB icon cache cannot hold a color
        -- page, and a file decode would happen later in paintTo, outside this
        -- protected call.
        local bitmap = RenderImage:renderImageFile(path, false, decode_w, decode_h)
        if not bitmap then
            error("Could not decode page image")
        end
        self._page_bitmap = bitmap
        self._page_bitmap_path = path
        self._page_bitmap_width = width
        self._page_bitmap_height = image_h
    end
    local widget = ImageWidget:new{
        image = self._page_bitmap,
        image_disposable = false,
        width = width,
        height = image_h,
        rotation_angle = angle,
    }
    -- Rotate and scale now. A failure here used to surface on the next
    -- repaint and close the chapter.
    widget:getSize()
    return widget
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
    if self._page_bitmap and (path ~= self._page_bitmap_path
        or width ~= self._page_bitmap_width or image_h ~= self._page_bitmap_height) then
        self:_free_page_bitmap()
    end
    local page_widget
    local image_ok = false
    if path then
        local widget
        local ok, image = pcall(function()
            widget = self:_page_widget(path, width, image_h)
            return widget
        end)
        if ok then
            self.image_widget = image
            page_widget = image
            image_ok = true
            self._page_shown = true
        else
            if widget and widget.free then
                widget:free()
            end
            self:_free_page_bitmap()
            err = _("That image could not be opened.")
        end
    else
        self:_free_page_bitmap()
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
    if self._footer_shown then
        local layout = self:_footer_layout()
        layers[#layers + 1] = FrameContainer:new{
            width = width,
            height = layout.bar_h,
            padding = 0,
            margin = 0,
            bordersize = 0,
            background = Blitbuffer.COLOR_WHITE,
            overlap_offset = { 0, layout.top },
            allow_mirroring = false,
            self:_overlay_bar(width, layout),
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

function Reader:_toggle_footer()
    self._footer_shown = not self._footer_shown
    self:paint()
end

function Reader:onTap(arg, ges)
    local pos = self:_position(arg, ges)
    if not pos then
        return true
    end
    if self._footer_shown then
        local hit = Bar.hit(self:_footer_layout(), pos.x, pos.y)
        if hit == "close" then
            return self:close()
        end
        -- A tap on the open bar, outside Close, dismisses it.
        if hit == "bar" then
            self:_toggle_footer()
            return true
        end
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
    self:_free_page_bitmap()
    if not already_closed and self.on_close then
        self.on_close()
    end
end

return Reader
