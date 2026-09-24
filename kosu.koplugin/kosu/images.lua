--[[--
Cover and page image decisions.

Covers are read through Suwayomi's thumbnail endpoint so the server cache and
the auth check apply. Chapter pages use the URLs from `fetchChapterPages`.
Those URLs are sometimes relative (`/api/v1/manga/.../page/0`) and sometimes
an upstream CDN. Credentials go only to the Suwayomi origin.
]]

local Url = require("kosu.url")

local Images = {}

local JPEG = string.char(255, 216, 255)
local PNG = string.char(137, 80, 78, 71, 13, 10, 26, 10)

local function u16be(bytes, index)
    local a, b = bytes:byte(index, index + 1)
    return a and b and a * 256 + b
end

local function u16le(bytes, index)
    local a, b = bytes:byte(index, index + 1)
    return a and b and a + b * 256
end

local function u32be(bytes, index)
    local high = u16be(bytes, index)
    local low = u16be(bytes, index + 2)
    return high and low and high * 65536 + low
end

local function positive_dimensions(width, height)
    if width and height and width > 0 and height > 0 then
        return width, height
    end
end

local function jpeg_dimensions(file)
    while true do
        if file:read(1) ~= string.char(255) then
            return nil
        end
        local marker = file:read(1)
        while marker == string.char(255) do
            marker = file:read(1)
        end
        if not marker then
            return nil
        end
        local code = marker:byte()
        if code == 0xD9 or code == 0xDA then
            return nil
        end
        if code ~= 0x01 and (code < 0xD0 or code > 0xD8) then
            local length = u16be(file:read(2) or "", 1)
            if not length or length < 2 then
                return nil
            end
            if code >= 0xC0 and code <= 0xCF
                and code ~= 0xC4 and code ~= 0xC8 and code ~= 0xCC then
                if length < 7 then
                    return nil
                end
                local frame = file:read(5) or ""
                return positive_dimensions(u16be(frame, 4), u16be(frame, 2))
            end
            if not file:seek("cur", length - 2) then
                return nil
            end
        end
    end
end

local function webp_dimensions(header)
    if header:sub(1, 4) ~= "RIFF" or header:sub(9, 12) ~= "WEBP" then
        return nil
    end
    local kind = header:sub(13, 16)
    if kind == "VP8X" then
        local w0, w1, w2 = header:byte(25, 27)
        local h0, h1, h2 = header:byte(28, 30)
        if w0 and h2 then
            return positive_dimensions(1 + w0 + w1 * 256 + w2 * 65536,
                1 + h0 + h1 * 256 + h2 * 65536)
        end
    elseif kind == "VP8L" and header:byte(21) == 0x2F then
        local b0, b1, b2, b3 = header:byte(22, 25)
        if b3 then
            return positive_dimensions(1 + b0 + (b1 % 64) * 256,
                1 + math.floor(b1 / 64) + b2 * 4 + (b3 % 16) * 1024)
        end
    elseif kind == "VP8 " and header:sub(24, 26) == string.char(0x9D, 0x01, 0x2A) then
        local width = u16le(header, 27)
        local height = u16le(header, 29)
        return positive_dimensions(width and width % 16384, height and height % 16384)
    end
end

-- Read only image headers; decoding a full manga page just to learn its
-- orientation can exhaust memory on small devices.
function Images.dimensions(file)
    local header = file:read(30) or ""
    if header:sub(1, 3) == JPEG then
        file:seek("set", 2)
        return jpeg_dimensions(file)
    elseif header:sub(1, 8) == PNG and header:sub(13, 16) == "IHDR"
        and (u32be(header, 9) or 0) >= 13 then
        return positive_dimensions(u32be(header, 17), u32be(header, 21))
    elseif header:sub(1, 6) == "GIF87a" or header:sub(1, 6) == "GIF89a" then
        return positive_dimensions(u16le(header, 7), u16le(header, 9))
    end
    return webp_dimensions(header)
end

function Images.dimensions_for_file(path)
    local file = io.open(path, "rb")
    if not file then
        return nil
    end
    local width, height = Images.dimensions(file)
    file:close()
    return width, height
end

function Images.sniff(prefix)
    if type(prefix) ~= "string" or #prefix < 3 then
        return nil
    end
    if prefix:sub(1, 3) == JPEG then
        return ".jpg"
    end
    if #prefix >= 8 and prefix:sub(1, 8) == PNG then
        return ".png"
    end
    if prefix:sub(1, 4) == "GIF8" then
        return ".gif"
    end
    if #prefix >= 12 and prefix:sub(1, 4) == "RIFF" and prefix:sub(9, 12) == "WEBP" then
        return ".webp"
    end
end

local CONTENT_TYPES = {
    ["image/jpeg"] = ".jpg",
    ["image/jpg"] = ".jpg",
    ["image/png"] = ".png",
    ["image/gif"] = ".gif",
    ["image/webp"] = ".webp",
}

local function extension_from_type(content_type)
    if type(content_type) ~= "string" then
        return nil
    end
    local mime = content_type:lower():match("^%s*([^;]+)")
    return mime and CONTENT_TYPES[mime]
end

local function extension_from_url(url)
    if type(url) ~= "string" then
        return nil
    end
    local path = url:match("^[^?#]+") or url
    local ext = path:match("%.([%a%d]+)$")
    if not ext then
        return nil
    end
    ext = ext:lower()
    if ext == "jpeg" or ext == "jpg" then
        return ".jpg"
    elseif ext == "png" then
        return ".png"
    elseif ext == "gif" then
        return ".gif"
    elseif ext == "webp" then
        return ".webp"
    end
end

function Images.extension_for(prefix, content_type, url)
    return Images.sniff(prefix)
        or extension_from_type(content_type)
        or extension_from_url(url)
        or ".jpg"
end

function Images.cover_url(base, manga_id)
    return Url.cover(base, manga_id)
end

function Images.headers_for(base, url, headers)
    if Url.same_origin(base, url) then
        local copy = {}
        for key, value in pairs(headers or {}) do
            copy[key] = value
        end
        return copy
    end
    return {}
end

function Images.page_urls(base, raw_pages)
    local urls = {}
    for i = 1, #(raw_pages or {}) do
        local page = raw_pages[i]
        if type(page) == "string" and page ~= "" then
            local absolute, err = Url.page(base, page)
            if not absolute then
                return nil, err
            end
            urls[#urls + 1] = absolute
        end
    end
    return urls
end

function Images.rotation_angle(page_w, page_h, screen_w, screen_h)
    if not page_w or not page_h then
        return 0
    end
    if (page_w > page_h and screen_w < screen_h)
        or (page_w < page_h and screen_w > screen_h) then
        return 90
    end
    return 0
end

return Images
