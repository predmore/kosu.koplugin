-- Exercise the real cache walk with a small in-memory filesystem. No KOReader
-- device modules or on-disk test files are needed.
return function(check, same)
    local Cache = require("kosu.cache")
    local names = { "datastorage", "luasettings", "libs/libkoreader-lfs", "kosu.persist", "kosu.storage" }
    local prior = {}
    for i = 1, #names do
        prior[names[i]] = package.loaded[names[i]]
    end
    local original_remove = os.remove
    local original_limit = Cache.AUTO_LIMIT_BYTES

    local nodes = {}
    local manifests = {}
    local function dir(path)
        nodes[path] = { mode = "directory", modification = 1 }
    end
    local function file(path, size, modified)
        nodes[path] = { mode = "file", size = size, modification = modified or 1 }
    end
    dir("/cache")
    dir("/cache/pages")
    dir("/cache/pages/s")
    dir("/cache/covers")
    dir("/cache/covers/s")
    local chapters = {
        { id = "old", size = 80, used = 1, offline = false, manga = "old" },
        { id = "new", size = 50, used = 2, offline = false, manga = "new" },
        { id = "saved", size = 500, used = 0, offline = true, manga = "saved" },
        { id = "legacy", size = 500, used = 0, manga = "legacy" },
    }
    for i = 1, #chapters do
        local chapter = chapters[i]
        local path = "/cache/pages/s/" .. chapter.id
        dir(path)
        file(path .. "/manifest.lua", 1)
        file(path .. "/0000.jpg", chapter.size)
        manifests[path .. "/manifest.lua"] = {
            manga_id = chapter.manga,
            offline_saved = chapter.offline,
            last_access_at = chapter.used,
        }
        file("/cache/covers/s/" .. chapter.manga .. ".jpg", 10, chapter.used)
    end

    local fake_lfs = {}
    function fake_lfs.attributes(path, key)
        local item = nodes[path]
        return key and item and item[key] or item
    end
    function fake_lfs.dir(path)
        local children = { ".", ".." }
        for name in pairs(nodes) do
            if name:sub(1, #path + 1) == path .. "/" then
                local rest = name:sub(#path + 2)
                if not rest:find("/", 1, true) then
                    children[#children + 1] = rest
                end
            end
        end
        local index = 0
        return function()
            index = index + 1
            return children[index]
        end
    end
    function fake_lfs.rmdir(path)
        for name in pairs(nodes) do
            if name:sub(1, #path + 1) == path .. "/" then
                return nil, "not empty"
            end
        end
        nodes[path] = nil
        return true
    end

    package.loaded["datastorage"] = {}
    package.loaded["luasettings"] = {}
    package.loaded["libs/libkoreader-lfs"] = fake_lfs
    package.loaded["kosu.persist"] = { read = function(path) return manifests[path] end }
    package.loaded["kosu.storage"] = nil
    os.remove = function(path)
        if nodes[path] then
            nodes[path] = nil
            return true
        end
        return original_remove(path)
    end
    Cache.AUTO_LIMIT_BYTES = 100

    local ok, result = pcall(function()
        local Storage = require("kosu.storage")
        local removed = Storage.prune_cache({ cache_root = "/cache" })
        same(removed, 2, "cache walk removes old automatic files to fit")
        check(nodes["/cache/pages/s/old"] == nil, "old reading cache is deleted")
        check(nodes["/cache/covers/s/old.jpg"] == nil, "old automatic cover is deleted")
        check(nodes["/cache/pages/s/new"] ~= nil, "recent reading cache remains")
        check(nodes["/cache/pages/s/saved"] ~= nil, "explicit offline chapter remains")
        check(nodes["/cache/pages/s/legacy"] ~= nil, "legacy chapter remains protected")
        check(nodes["/cache/covers/s/saved.jpg"] ~= nil, "offline cover remains protected")
        check(nodes["/cache/covers/s/legacy.jpg"] ~= nil, "legacy cover remains protected")
    end)

    Cache.AUTO_LIMIT_BYTES = original_limit
    os.remove = original_remove
    for i = 1, #names do
        package.loaded[names[i]] = prior[names[i]]
    end
    if not ok then
        error(result)
    end
end
