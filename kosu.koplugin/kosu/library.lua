--[[--
Sorting and labeling for library and chapter lists.
]]

local Library = {}

function Library.chapter_label(chapter)
    local number = chapter.chapter_number
    local name = chapter.name or ""
    local number_text
    if type(number) == "number" then
        if number == math.floor(number) then
            number_text = string.format("%d", number)
        else
            number_text = tostring(number)
        end
    end
    if number_text and name ~= "" then
        return "#" .. number_text .. "  " .. name
    end
    if number_text then
        return "#" .. number_text
    end
    if name ~= "" then
        return name
    end
    return "Chapter " .. tostring(chapter.id)
end

function Library.sort_chapters(chapters, order)
    local copy = {}
    for i = 1, #chapters do
        copy[i] = chapters[i]
    end
    table.sort(copy, function(left, right)
        local left_order = left.source_order or 0
        local right_order = right.source_order or 0
        if left_order == right_order then
            return (left.id or 0) < (right.id or 0)
        end
        if order == "asc" then
            return left_order < right_order
        end
        return left_order > right_order
    end)
    return copy
end

function Library.neighbors(chapters, chapter_id)
    local ordered = Library.sort_chapters(chapters, "asc")
    local current
    for i = 1, #ordered do
        if ordered[i].id == chapter_id then
            current = i
            break
        end
    end
    if not current then
        return {}
    end
    return {
        previous = ordered[current - 1],
        next = ordered[current + 1],
    }
end

function Library.filter_category(mangas, category_id)
    if category_id == nil then
        return mangas
    end
    local filtered = {}
    for i = 1, #mangas do
        local ids = mangas[i].category_ids or {}
        for j = 1, #ids do
            if ids[j] == category_id then
                filtered[#filtered + 1] = mangas[i]
                break
            end
        end
    end
    return filtered
end

function Library.merge_page(existing, incoming)
    local seen = {}
    local merged = {}
    for i = 1, #existing do
        merged[i] = existing[i]
        seen[existing[i].id] = true
    end
    for i = 1, #incoming do
        if not seen[incoming[i].id] then
            merged[#merged + 1] = incoming[i]
            seen[incoming[i].id] = true
        end
    end
    return merged
end

return Library
