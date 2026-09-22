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
