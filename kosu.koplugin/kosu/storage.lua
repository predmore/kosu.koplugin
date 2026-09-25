--[[--
KOReader settings and on-disk cache.

Settings and progress live in the settings directory so clearing downloads
does not drop reading position. Page and cover bytes live under
`<data>/cache/kosu`. The data directory is KOReader's own when that path
exists and is writable. Otherwise the next writable directory is used.
]]

local DataStorage = require("datastorage")
local LuaSettings = require("luasettings")
local lfs = require("libs/libkoreader-lfs")
local Cache = require("kosu.cache")
local Paths = require("kosu.paths")
local Persist = require("kosu.persist")
local Progress = require("kosu.progress")
local Settings = require("kosu.settings")

local Storage = {}
Storage.__index = Storage

local function mkdir_p(path)
    if path == nil or path == "" then
        return nil, "bad path"
    end
    if lfs.attributes(path, "mode") == "directory" then
        return true
    end
    local parent = path:match("^(.*)/[^/]+$")
    if parent and parent ~= "" and parent ~= path then
        local ok, err = mkdir_p(parent)
        if not ok then
            return nil, err
        end
    end
    local created, err = lfs.mkdir(path)
    if not created and lfs.attributes(path, "mode") ~= "directory" then
        return nil, err
    end
    return true
end

local function remove_tree(path)
    local mode = lfs.attributes(path, "mode")
    if not mode then
        return true
    end
    if mode ~= "directory" then
        return os.remove(path)
    end
    for entry in lfs.dir(path) do
        if entry ~= "." and entry ~= ".." then
            local ok, err = remove_tree(path .. "/" .. entry)
            if not ok then
                return nil, err
            end
        end
    end
    return lfs.rmdir(path)
end

local function tree_size(path)
    local attributes = lfs.attributes(path)
    if not attributes then
        return 0
    end
    if attributes.mode ~= "directory" then
        return attributes.size or 0
    end
    local size = 0
    for entry in lfs.dir(path) do
        if entry ~= "." and entry ~= ".." then
            size = size + tree_size(path .. "/" .. entry)
        end
    end
    return size
end

function Storage.open()
    local settings_dir = DataStorage:getSettingsDir()
    local data_dir = DataStorage:getFullDataDir()
    local candidates = Paths.cache_data_dirs(data_dir, {
        HOME = os.getenv("HOME"),
        TMPDIR = os.getenv("TMPDIR"),
    })
    local cache_root = Paths.choose_cache_root(candidates, Paths.directory_writable)
    if not cache_root then
        local root = type(data_dir) == "string" and data_dir:gsub("/+$", "") or ""
        if root == "" then
            root = "."
        end
        cache_root = root .. "/cache/kosu"
    end
    local storage = setmetatable({
        settings_path = settings_dir .. "/kosu.lua",
        progress_path = settings_dir .. "/kosu_progress.lua",
        library_path = settings_dir .. "/kosu_library.lua",
        cache_root = cache_root,
    }, Storage)
    mkdir_p(cache_root)
    storage._settings = LuaSettings:open(storage.settings_path)
    return storage
end

function Storage:load_settings()
    return Settings.normalize(self._settings:readSetting("kosu"))
end

function Storage:save_settings(settings)
    self._settings:saveSetting("kosu", settings)
    self._settings:flush()
    return true
end

function Storage:load_progress()
    local loaded = Persist.read(self.progress_path)
    return Progress.normalize(loaded)
end

function Storage:save_progress(progress)
    return Persist.write(self.progress_path, progress)
end

function Storage:load_library()
    local loaded = Persist.read(self.library_path)
    if type(loaded) ~= "table" then
        return { version = 1, servers = {} }
    end
    loaded.version = 1
    loaded.servers = type(loaded.servers) == "table" and loaded.servers or {}
    return loaded
end

function Storage:save_library(library)
    return Persist.write(self.library_path, library)
end

function Storage:ensure_dir(path)
    return mkdir_p(path)
end

function Storage:clear_downloads()
    local ok, err = remove_tree(self.cache_root)
    if not ok then
        return nil, err
    end
    return mkdir_p(self.cache_root)
end

-- Legacy manifests have no offline marker. Keep them, because the old format
-- cannot tell an explicitly saved chapter from one completed by reading.
function Storage:prune_cache()
    local entries = {}
    local pinned_covers = {}
    local pages_root = self.cache_root .. "/pages"
    if lfs.attributes(pages_root, "mode") == "directory" then
        for server in lfs.dir(pages_root) do
            local server_dir = pages_root .. "/" .. server
            if server ~= "." and server ~= ".." and lfs.attributes(server_dir, "mode") == "directory" then
                for chapter in lfs.dir(server_dir) do
                    local dir = server_dir .. "/" .. chapter
                    if chapter ~= "." and chapter ~= ".." and lfs.attributes(dir, "mode") == "directory" then
                        local manifest = Persist.read(Paths.manifest(dir))
                        local protected = type(manifest) == "table" and manifest.offline_saved ~= false
                        if protected and manifest.manga_id ~= nil then
                            local manga = Paths.safe(manifest.manga_id)
                            if manga then
                                pinned_covers[server .. "/" .. manga] = true
                            end
                        end
                        if not protected then
                            local attributes = lfs.attributes(Paths.manifest(dir)) or lfs.attributes(dir) or {}
                            entries[#entries + 1] = {
                                path = dir,
                                size = tree_size(dir),
                                used_at = (type(manifest) == "table" and tonumber(manifest.last_access_at))
                                    or attributes.modification or 0,
                            }
                        end
                    end
                end
            end
        end
    end
    local covers_root = self.cache_root .. "/covers"
    if lfs.attributes(covers_root, "mode") == "directory" then
        for server in lfs.dir(covers_root) do
            local server_dir = covers_root .. "/" .. server
            if server ~= "." and server ~= ".." and lfs.attributes(server_dir, "mode") == "directory" then
                for file in lfs.dir(server_dir) do
                    local path = server_dir .. "/" .. file
                    local attributes = lfs.attributes(path)
                    if file ~= "." and file ~= ".." and attributes and attributes.mode == "file" then
                        local manga = file:match("^(.-)%.[^.]+$")
                        entries[#entries + 1] = {
                            path = path,
                            size = attributes.size or 0,
                            used_at = attributes.modification or 0,
                            protected = manga and pinned_covers[server .. "/" .. manga] or false,
                        }
                    end
                end
            end
        end
    end
    local remove = Cache.prune_plan(entries)
    for i = 1, #remove do
        local ok, err = remove_tree(remove[i])
        if not ok then
            return nil, err
        end
    end
    return #remove
end

function Storage.file_ready(path)
    local file = io.open(path, "rb")
    if not file then
        return false
    end
    local size = file:seek("end")
    file:close()
    return size ~= nil and size > 0
end

function Storage.prefix(path, count)
    local file = io.open(path, "rb")
    if not file then
        return nil
    end
    local bytes = file:read(count or 16)
    file:close()
    return bytes
end

return Storage
