--[[
Reader overlay bar. Loaded by tests/run.lua. Does not construct KOReader widgets.
]]

local Bar = require("kosu.reader_bar")

local function identity(px)
    return px
end

local function times(factor)
    return function(px)
        return px * factor
    end
end

local function device_scale(width, height)
    local size_scale = math.min(width, height) / 600
    return function(px)
        return math.ceil(px * size_scale)
    end
end

local function invariants(check, same, layout, width, height)
    same(layout.width, width, "layout keeps the screen width")
    same(layout.height, height, "layout keeps the screen height")
    same(layout.top + layout.bar_h, height, "bar sits on the bottom edge")
    same(layout.pad * 2 + layout.close.h, layout.bar_h, "button row plus padding is the bar")
    check(layout.bar_h >= 1 and layout.bar_h <= height, "bar stays on screen")
    check(layout.rule <= layout.pad, "top rule fits in the padding")
    check(layout.border * 2 < layout.close.w, "close border fits the button width")
    check(layout.border * 2 < layout.close.h, "close border fits the button height")
    check(layout.close.x >= layout.close_zone.x, "close button starts inside its hit zone")
    check(layout.close.y >= layout.close_zone.y, "close button top is inside its hit zone")
    check(layout.close.x + layout.close.w <= layout.close_zone.x + layout.close_zone.w,
        "close button ends inside its hit zone")
    check(layout.close.y + layout.close.h <= layout.close_zone.y + layout.close_zone.h,
        "close button bottom is inside its hit zone")
    check(layout.page.x >= layout.close_zone.x + layout.close_zone.w,
        "page count sits outside the close hit zone")
    if width >= 2 then
        same(layout.pad * 2 + layout.gap + layout.close.w + layout.page.w, width,
            "close, page count, and padding tile the screen")
    end
    check(layout.close_zone.x + layout.close_zone.w <= width, "close zone stays on screen")
    check(layout.page.x + layout.page.w <= width, "page count stays on screen")
end

return function(check, same)
    check(Bar.nominal.bar_h >= 80, "overlay bar is tall at the 600px baseline")
    check(Bar.nominal.close_font >= 28, "close label uses a large face")
    check(Bar.nominal.page_font > Bar.nominal.close_font, "page count uses the larger face")
    check(Bar.nominal.close_ratio >= 0.40, "close button takes a wide share of the bar")

    local layout = Bar.layout(600, 800, identity)
    invariants(check, same, layout, 600, 800)
    same(layout.bar_h, 96, "baseline bar is 96px, covering the bottom edge")
    same(layout.pad, 14, "baseline bar has room around the controls")
    same(layout.close.w, 276, "baseline close button is a wide target")
    same(layout.close.h, 68, "baseline close button fills the bar")
    same(layout.page.w, 278, "baseline page count gets the rest of the row")
    same(Bar.hit(layout, 14 + 138, 718 + 34), "close", "a tap on the close button closes")
    same(Bar.hit(layout, 0, 704), "close", "padding beside close still closes")
    same(Bar.hit(layout, 308 + 100, 718 + 34), "bar", "a tap on the page count hides the bar")
    same(Bar.hit(layout, 300, 760), "bar", "the gutter between close and the count hides the bar")
    same(Bar.hit(layout, 300, 703), nil, "a tap above the bar is a page tap")
    same(Bar.hit(layout, 300, 800), nil, "a tap past the bottom edge is outside the bar")

    local kindle = Bar.layout(1236, 1648, device_scale(1236, 1648))
    invariants(check, same, kindle, 1236, 1648)
    check(kindle.bar_h >= 160, "a reader screen gets a tall overlay")
    check(kindle.close.w >= math.floor(1236 * 0.40), "close stays wide on a reader screen")
    check(kindle.close.h >= 100, "close stays tall on a reader screen")
    same(Bar.hit(kindle, kindle.close.x + 4, kindle.close.y + 4), "close",
        "the scaled close button is the close target")
    same(Bar.hit(kindle, kindle.page.x + 4, kindle.page.y + 4), "bar",
        "the scaled page count hides the bar")

    local doubled = Bar.layout(1200, 1600, times(2))
    invariants(check, same, doubled, 1200, 1600)
    same(doubled.bar_h, 192, "bar height follows screen scale")
    same(doubled.close.w, math.floor(1200 * Bar.nominal.close_ratio), "close width follows screen scale")

    local narrow = Bar.layout(80, 200, identity)
    invariants(check, same, narrow, 80, 200)
    check(narrow.page.w >= 1 and narrow.close.w >= 1, "a narrow screen still shows both controls")

    local short = Bar.layout(800, 300, times(8))
    invariants(check, same, short, 800, 300)
    same(short.bar_h, 90, "a short screen caps the bar at the bottom edge")

    local tiny = Bar.layout(1, 1, nil)
    check(tiny.bar_h >= 1 and tiny.bar_h <= 1, "a 1px screen still has a bar")
    check(Bar.hit(tiny, 0, 0) ~= nil, "a tap on a 1px bar hits the bar")
    same(Bar.hit(nil, 0, 0), nil, "a missing layout is not a hit")
    same(Bar.hit(layout, nil, 10), nil, "a tap without a position is not a hit")

    local wide = Bar.layout(2000, 1200, identity)
    invariants(check, same, wide, 2000, 1200)
    check(wide.close.w > 700, "a wide screen keeps a large close button")
end
