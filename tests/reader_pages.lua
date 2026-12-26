-- Reader page lifetime and a long chapter's page index.
-- KOReader widgets are stubbed so lua5.1 can turn pages without a device.

return function(check, same)
    local live = {}
    local live_count = 0
    local peak = 0
    local decode_fail = false

    local function Bitmap(tag)
        live_count = live_count + 1
        if live_count > peak then
            peak = live_count
        end
        local bb = { tag = tag, freed = false }
        live[bb] = true
        function bb:free()
            if self.freed then
                return
            end
            self.freed = true
            live[self] = nil
            live_count = live_count - 1
        end
        function bb:getWidth()
            return 100
        end
        function bb:getHeight()
            return 100
        end
        function bb:rotatedCopy()
            return Bitmap((tag or "?") .. "-rot")
        end
        return bb
    end

    local function class()
        local c = {}
        c.__index = c
        function c:extend(proto)
            proto = proto or {}
            setmetatable(proto, self)
            self.__index = self
            return proto
        end
        function c:new(o)
            o = self:extend(o)
            if o._init then
                o:_init()
            end
            if o.init then
                o:init()
            end
            return o
        end
        return c
    end

    local Widget = class()
    function Widget:getSize()
        return self.dimen or { w = 0, h = 0 }
    end
    function Widget:paintTo() end
    function Widget:handleEvent() end

    local WidgetContainer = Widget:extend{}
    function WidgetContainer:getSize()
        if self.dimen then
            return self.dimen
        end
        if self[1] then
            return self[1]:getSize()
        end
        return { w = 0, h = 0 }
    end
    function WidgetContainer:free()
        for _, widget in ipairs(self) do
            if widget.free then
                widget:free()
            end
        end
    end

    local function container()
        return WidgetContainer:extend{}
    end

    local SCREEN_W, SCREEN_H = 600, 800
    local scheduled = {}

    package.loaded["ffi/blitbuffer"] = { COLOR_WHITE = 1, COLOR_BLACK = 0 }
    package.loaded["ui/geometry"] = {
        new = function(_, o)
            return o or {}
        end,
    }
    package.loaded["ui/gesturerange"] = {
        new = function(_, o)
            return o
        end,
    }
    package.loaded["ui/font"] = {
        getFace = function()
            return {}
        end,
    }
    package.loaded["ui/size"] = {
        radius = { button = 0 },
        padding = { default = 0 },
        border = { window = 0 },
    }
    package.loaded["gettext"] = function(text)
        return text
    end
    package.loaded["device"] = {
        screen = {
            getWidth = function()
                return SCREEN_W
            end,
            getHeight = function()
                return SCREEN_H
            end,
            scaleBySize = function(_, px)
                return px
            end,
        },
    }
    package.loaded["ui/uimanager"] = {
        setDirty = function() end,
        scheduleIn = function(_, _, callback)
            scheduled[#scheduled + 1] = callback
        end,
        close = function(_, widget)
            if widget and widget.onCloseWidget then
                widget:onCloseWidget()
            end
        end,
        show = function() end,
    }

    local FrameContainer = container()
    function FrameContainer:getSize()
        if self[1] then
            self[1]:getSize()
        end
        return { w = self.width or SCREEN_W, h = self.height or SCREEN_H }
    end
    package.loaded["ui/widget/container/framecontainer"] = FrameContainer
    package.loaded["ui/widget/container/centercontainer"] = container()
    local OverlapGroup = container()
    function OverlapGroup:init()
        for _, widget in ipairs(self) do
            if widget.getSize then
                widget:getSize()
            end
        end
    end
    package.loaded["ui/widget/overlapgroup"] = OverlapGroup
    package.loaded["ui/widget/horizontalgroup"] = container()
    package.loaded["ui/widget/verticalgroup"] = container()
    package.loaded["ui/widget/horizontalspan"] = Widget:extend{
        init = function(self)
            self.dimen = { w = self.width or 0, h = 0 }
        end,
    }
    package.loaded["ui/widget/verticalspan"] = Widget:extend{
        init = function(self)
            self.dimen = { w = 0, h = self.width or 0 }
        end,
    }
    package.loaded["ui/widget/linewidget"] = Widget:extend{
        init = function(self)
            self.dimen = self.dimen or { w = 1, h = 1 }
        end,
    }
    package.loaded["ui/widget/textboxwidget"] = Widget:extend{
        init = function(self)
            self.dimen = { w = self.width or 10, h = 10 }
        end,
        free = function() end,
    }
    package.loaded["ui/widget/textwidget"] = Widget:extend{
        init = function(self)
            self.dimen = { w = 10, h = 10 }
        end,
        getSize = function(self)
            return self.dimen
        end,
        free = function() end,
    }
    local InputContainer = WidgetContainer:extend{}
    function InputContainer:_init()
        self.key_events = self.key_events or {}
        self.ges_events = self.ges_events or {}
    end
    package.loaded["ui/widget/container/inputcontainer"] = InputContainer

    local ImageWidget = Widget:extend{
        image_disposable = true,
    }
    function ImageWidget:_render()
        if self._bb then
            return
        end
        if self.file then
            error("reader pages must not decode through ImageWidget files")
        end
        self._bb = self.image
        self._bb_disposable = self.image_disposable
        if self.rotation_angle and self.rotation_angle ~= 0 then
            local rotated = self._bb:rotatedCopy(self.rotation_angle)
            if self._bb_disposable then
                self._bb:free()
            end
            self._bb = rotated
            self._bb_disposable = true
        end
    end
    function ImageWidget:getSize()
        self:_render()
        return { w = self.width or 1, h = self.height or 1 }
    end
    function ImageWidget:free()
        if self._bb then
            if self._bb_disposable and self._bb.free then
                self._bb:free()
            end
            self._bb = nil
        end
    end
    package.loaded["ui/widget/imagewidget"] = ImageWidget
    package.loaded["ui/renderimage"] = {
        renderImageFile = function(_, path, _, width, height)
            if decode_fail then
                error("decode failed")
            end
            local bitmap = Bitmap(path)
            bitmap.decode_w = width
            bitmap.decode_h = height
            return bitmap
        end,
    }

    package.loaded["kosu.ui.reader"] = nil
    local Session = require("kosu.session")
    local Reader = require("kosu.ui.reader")

    local function write_jpeg(path, width, height)
        local function be16(value)
            return string.char(math.floor(value / 256), value % 256)
        end
        local sof = string.char(255, 192) .. be16(8) .. string.char(8) .. be16(height) .. be16(width) .. string.char(1)
        local handle = assert(io.open(path, "wb"))
        handle:write(string.char(255, 216) .. sof)
        handle:close()
    end

    local dir = "/tmp/kosu-reader-pages"
    os.execute('mkdir -p "' .. dir .. '"')

    local pages = {}
    for index = 0, 290 do
        local path = string.format("%s/%04d.jpg", dir, index)
        write_jpeg(path, 400, 600)
        pages[index + 1] = path
    end

    local session = Session.new({ pages = pages, index = 0, chapter_title = "Color" })
    local progress = {}
    local fetched = {}
    local reader = Reader:new{
        session = session,
        direction = "rtl",
        prefetch = 2,
        ensure_page = function(index)
            fetched[index] = true
            return pages[index + 1]
        end,
        on_progress = function(index)
            progress[#progress + 1] = index
        end,
    }

    same(session.index, 0, "a long chapter opens on the first page")
    same(live_count, 1, "opening keeps one decoded page bitmap")
    same(peak, 1, "opening does not keep extra decoded pages")
    same(reader._page_bitmap.decode_w, SCREEN_W, "an upright page is decoded at screen width")
    same(reader._page_bitmap.decode_h, SCREEN_H, "an upright page is decoded at screen height")

    for i = 1, #scheduled do
        scheduled[i]()
    end
    scheduled = {}
    check(fetched[1] and fetched[2], "opening prefetches the next page files")
    same(live_count, 1, "prefetch does not decode the next pages")

    for step = 1, 290 do
        reader:turn(1)
        same(session.index, step, "page turn " .. step .. " advances one page")
        check(live_count <= 1, "page turn " .. step .. " frees the previous decoded page")
        same(progress[#progress], step, "page turn " .. step .. " records that page")
    end
    same(session.index, 290, "a 291-page chapter ends on the last page")
    reader:turn(1)
    same(session.index, 290, "the last page does not wrap to the start")

    check(live_count <= 1, "the last page still holds only its own bitmap")

    reader:_toggle_footer()
    same(live_count, 1, "showing the footer reuses the current page bitmap")
    reader:onCloseWidget()
    same(live_count, 0, "closing the reader frees the last page bitmap")

    live_count = 0
    peak = 0
    live = {}
    local landscape = {}
    for index = 0, 4 do
        local path = string.format("%s/L%04d.jpg", dir, index)
        write_jpeg(path, 800, 400)
        landscape[index + 1] = path
    end
    local rotated = Reader:new{
        session = Session.new({ pages = landscape, index = 0 }),
        prefetch = 0,
        ensure_page = function(index)
            return landscape[index + 1]
        end,
    }
    same(peak, 2, "a rotated page keeps the source bitmap and the rotated copy")
    rotated:turn(1)
    check(live_count <= 2, "turning a rotated page frees the previous bitmaps")
    rotated:onCloseWidget()
    same(live_count, 0, "closing a rotated chapter frees both bitmaps")

    decode_fail = true
    local failed = Reader:new{
        session = Session.new({ pages = { pages[1] }, index = 0 }),
        prefetch = 0,
        ensure_page = function()
            return pages[1]
        end,
    }
    check(failed._page_shown ~= true, "a decode failure does not count as a shown page")
    check(failed[1] ~= nil, "a decode failure leaves the reader open")
    failed:onCloseWidget()
    decode_fail = false

    local long_pages = {}
    for i = 1, 291 do
        long_pages[i] = "p" .. i
    end
    local walk = Session.new({ pages = long_pages, index = 0 })
    local seen = { [0] = true }
    for step = 1, 290 do
        local index = Session.turn(walk, 1)
        check(index == step, "session turn " .. step .. " does not skip or repeat")
        check(not seen[index], "session index " .. tostring(index) .. " is not revisited")
        seen[index] = true
    end
    same(Session.turn(walk, 1), nil, "session turn stops at the end of 291 pages")

    os.execute('rm -rf "' .. dir .. '"')
end
