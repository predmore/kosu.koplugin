--[[--
Choose chapters and pages to store before the device goes offline.

Downloads still go through the existing page cache (`manifest.lua` and
`0000.jpg`). This module only decides which chapters and which missing
pages that pass should include.
]]

local Precache = {}

function Precache.select(chapters, spec)
    spec = spec or {}
    local mode = spec.mode or "all"
    local ids = spec.ids or {}
    local chosen = {}
    for i = 1, #(chapters or {}) do
        local chapter = chapters[i]
        local take = false
        if mode == "all" then
            take = true
        elseif mode == "unread" then
            take = not chapter.is_read
        elseif mode == "selected" then
            if ids[chapter.id] or ids[tostring(chapter.id)] then
                take = true
            end
        end
        if take then
            chosen[#chosen + 1] = chapter
        end
    end
    return chosen
end

function Precache.missing_page_indexes(page_count, has_page)
    local missing = {}
    local count = tonumber(page_count) or 0
    if count < 0 then
        count = 0
    end
    for index = 0, count - 1 do
        if not has_page(index) then
            missing[#missing + 1] = index
        end
    end
    return missing
end

function Precache.is_complete(manifest, has_page)
    if type(manifest) ~= "table" or type(manifest.pages) ~= "table" or #manifest.pages == 0 then
        return false
    end
    local missing = Precache.missing_page_indexes(#manifest.pages, has_page)
    return #missing == 0
end

return Precache
