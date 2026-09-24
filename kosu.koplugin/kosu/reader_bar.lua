--[[--
Overlay bar for the streaming pager.

A center tap shows the bar on top of the page and another tap hides it, so
the bar is allowed to cover the bottom edge. Sizes are nominal pixels at
KOReader's 600px baseline; the reader passes Device.screen:scaleBySize.
The close control is a wide button, and the page count gets the rest of
the row in a larger face.
]]

local Bar = {}

Bar.nominal = {
    bar_h = 96,
    pad = 14,
    gap = 18,
    rule = 4,
    border = 4,
    close_ratio = 0.46,
    min_close = 156,
    min_page = 96,
    max_screen_ratio = 0.30,
    close_font = 36,
    page_font = 48,
}

local function positive_int(value, fallback)
    local n = tonumber(value)
    if not n then
        return fallback
    end
    n = math.floor(n)
    if n < 1 then
        return fallback
    end
    return n
end

local function scaled(scale, px)
    local n = px
    if type(scale) == "function" then
        n = scale(px)
    end
    n = tonumber(n)
    if not n or n < 0 then
        n = 0
    end
    return math.ceil(n)
end

-- Geometry for one screen. Coordinates are screen pixels, origin top-left.
-- Hit ranges are half-open: x in [left, right) and y in [top, bottom).
function Bar.layout(width, height, scale)
    width = positive_int(width, 1)
    height = positive_int(height, 1)

    local pad = scaled(scale, Bar.nominal.pad)
    local gap = scaled(scale, Bar.nominal.gap)
    local rule = scaled(scale, Bar.nominal.rule)
    local border = scaled(scale, Bar.nominal.border)
    local bar_h = scaled(scale, Bar.nominal.bar_h)
    if bar_h < 1 then
        bar_h = 1
    end
    local limit = math.floor(height * Bar.nominal.max_screen_ratio)
    if limit < 1 then
        limit = 1
    end
    if bar_h > limit then
        bar_h = limit
    end
    if bar_h > height then
        bar_h = height
    end

    -- Keep a real row inside the bar. A screen that cannot hold the chrome
    -- drops the padding and keeps the buttons.
    if pad * 2 + 1 > bar_h then
        pad = math.max(0, math.floor((bar_h - 1) / 2))
    end
    if rule > pad then
        rule = pad
    end
    if pad * 2 + gap + 2 > width then
        pad = 0
        gap = 0
        rule = 0
    end

    local close_h = bar_h - pad * 2
    if close_h < 1 then
        close_h = bar_h
        pad = 0
        rule = 0
    end

    local usable = width - pad * 2 - gap
    if usable < 2 then
        pad = 0
        gap = 0
        rule = 0
        usable = width
        close_h = bar_h
    end

    local close_w = math.floor(width * Bar.nominal.close_ratio)
    local min_close = scaled(scale, Bar.nominal.min_close)
    local min_page = scaled(scale, Bar.nominal.min_page)
    if close_w < min_close then
        close_w = min_close
    end
    local max_close = usable - min_page
    if max_close < 1 then
        close_w = math.max(1, math.floor(usable * Bar.nominal.close_ratio))
    elseif close_w > max_close then
        close_w = max_close
    end
    if close_w >= usable then
        close_w = math.max(1, usable - 1)
    end
    if close_w < 1 then
        close_w = 1
    end
    local page_w = usable - close_w
    if page_w < 1 then
        page_w = 1
        close_w = math.max(1, usable - page_w)
    end

    if border < 0 then
        border = 0
    end
    if border * 2 + 1 > close_h then
        border = math.max(0, math.floor((close_h - 1) / 2))
    end
    if border * 2 + 1 > close_w then
        border = math.max(0, math.floor((close_w - 1) / 2))
    end

    local top = height - bar_h
    local zone_w = pad + close_w + math.floor(gap / 2)
    if zone_w > width then
        zone_w = width
    end
    if zone_w < 1 then
        zone_w = 1
    end

    return {
        width = width,
        height = height,
        bar_h = bar_h,
        pad = pad,
        gap = gap,
        rule = rule,
        border = border,
        top = top,
        close = {
            x = pad,
            y = top + pad,
            w = close_w,
            h = close_h,
        },
        page = {
            x = pad + close_w + gap,
            y = top + pad,
            w = page_w,
            h = close_h,
        },
        -- Padding around the button still closes. The page count does not.
        close_zone = {
            x = 0,
            y = top,
            w = zone_w,
            h = bar_h,
        },
    }
end

function Bar.hit(layout, x, y)
    if type(layout) ~= "table" or type(x) ~= "number" or type(y) ~= "number" then
        return nil
    end
    if y < layout.top or y >= layout.top + layout.bar_h then
        return nil
    end
    if x < 0 or x >= layout.width then
        return nil
    end
    local zone = layout.close_zone
    if x >= zone.x and y >= zone.y and x < zone.x + zone.w and y < zone.y + zone.h then
        return "close"
    end
    return "bar"
end

return Bar
