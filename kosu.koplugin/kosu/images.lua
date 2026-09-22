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

return Images
