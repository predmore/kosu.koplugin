--[[--
Cache layout under KOReader's data directory:

    cache/kosu/covers/<server>/<manga>.<ext>
    cache/kosu/pages/<server>/<chapter>/manifest.lua
    cache/kosu/pages/<server>/<chapter>/0000.jpg
    cache/kosu/native/<server>/<chapter>/...

Ids are restricted to letters, digits, `_`, and `-` so a bad id cannot escape
the cache root. Page files are 0-based, matching Suwayomi's `lastPageRead`.
]]

local Paths = {}

local COVER_EXTS = { ".jpg", ".png", ".webp", ".gif" }

function Paths.safe(segment)
    if type(segment) == "number" and segment == math.floor(segment) and math.abs(segment) < 1e15 then
        segment = string.format("%d", segment)
    else
        segment = tostring(segment or "")
    end
    if not segment:match("^[%w%-_]+$") then
        return nil, "bad_id"
    end
    return segment
end

local function root_of(root)
    return tostring(root or ""):gsub("/+$", "")
end

function Paths.pages_dir(root, server_id)
    local server, server_err = Paths.safe(server_id)
    if not server then
        return nil, server_err
    end
    return root_of(root) .. "/pages/" .. server
end

function Paths.chapter_index(root, server_id)
    local dir, err = Paths.pages_dir(root, server_id)
    if not dir then
        return nil, err
    end
    return dir .. "/chapters.lua"
end

function Paths.chapter_dir(root, server_id, chapter_id)
    local server, server_err = Paths.safe(server_id)
    if not server then
        return nil, server_err
    end
    local chapter, chapter_err = Paths.safe(chapter_id)
    if not chapter then
        return nil, chapter_err
    end
    return root_of(root) .. "/pages/" .. server .. "/" .. chapter
end

function Paths.manifest(chapter_dir)
    return chapter_dir .. "/manifest.lua"
end

function Paths.page_base(chapter_dir, index)
    return string.format("%s/%04d", chapter_dir, index)
end

function Paths.cover_base(root, server_id, manga_id)
    local server, server_err = Paths.safe(server_id)
    if not server then
        return nil, server_err
    end
    local manga, manga_err = Paths.safe(manga_id)
    if not manga then
        return nil, manga_err
    end
    return root_of(root) .. "/covers/" .. server .. "/" .. manga
end

function Paths.cover_candidates(root, server_id, manga_id)
    local base, err = Paths.cover_base(root, server_id, manga_id)
    if not base then
        return nil, err
    end
    local candidates = {}
    for i = 1, #COVER_EXTS do
        candidates[i] = base .. COVER_EXTS[i]
    end
    return candidates
end

function Paths.find_cover(root, server_id, manga_id, exists)
    local candidates, err = Paths.cover_candidates(root, server_id, manga_id)
    if not candidates then
        return nil, err
    end
    for i = 1, #candidates do
        if exists(candidates[i]) then
            return candidates[i]
        end
    end
end

function Paths.native_dir(root, server_id, chapter_id)
    local server, server_err = Paths.safe(server_id)
    if not server then
        return nil, server_err
    end
    local chapter, chapter_err = Paths.safe(chapter_id)
    if not chapter then
        return nil, chapter_err
    end
    return root_of(root) .. "/native/" .. server .. "/" .. chapter
end

function Paths.under(root, file)
    if type(root) ~= "string" or type(file) ~= "string" then
        return false
    end
    local prefix = root_of(root) .. "/"
    return file:sub(1, #prefix) == prefix
end

function Paths.parse_native(root, file)
    if not Paths.under(root_of(root) .. "/native", file) then
        return nil
    end
    local prefix = root_of(root) .. "/native/"
    local rest = file:sub(#prefix + 1)
    local server, chapter = rest:match("^([^/]+)/([^/]+)")
    if not Paths.safe(server) or not Paths.safe(chapter) then
        return nil
    end
    return {
        server_id = server,
        chapter_id = chapter,
    }
end

function Paths.parent(path)
    return path:match("^(.*)/[^/]+$")
end

function Paths.basename(path)
    return path:match("([^/]+)$")
end

return Paths
