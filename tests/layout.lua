--[[
Install layout. Loaded by tests/run.lua.

Storefront and the KOReader App Store unpack a GitHub archive, find
`_meta.lua`, and copy only that directory into plugins/. The plugin has to
live at `kosu.koplugin/` inside this repository so a source zipball does not
install the README, tests, or workflows onto the device. The release zip is
the same directory with no wrapper.
]]

local Version = require("kosu.version")

local function read_file(path)
    local handle = assert(io.open(path, "rb"))
    local body = handle:read("*a")
    handle:close()
    return body
end

local function list_repo_files()
    local found = {}
    local pipe = io.popen("find . -type f -not -path './.git/*' -not -path './dist/*'")
    if not pipe then
        return nil
    end
    for line in pipe:lines() do
        local path = line:gsub("^%./", "")
        if path ~= "" then
            found[#found + 1] = path
        end
    end
    pipe:close()
    return found
end

-- Mirrors storefront.koplugin storefront_installer.detectPluginFromArchive.
local function storefront_detect(paths, repo_name)
    local meta_entry = nil
    local root_dirs = {}
    for _, path in ipairs(paths) do
        local root = path:match("^([^/]+)/")
        if root then
            root_dirs[root] = true
        end
        if path:match("_meta%.lua$") then
            meta_entry = path
        end
    end

    local plugin_dirname = nil
    if meta_entry then
        plugin_dirname = meta_entry:match("([^/]+%.koplugin)/_meta%.lua$")
            or meta_entry:match("([^/]+)/_meta%.lua$")
    end
    if not plugin_dirname then
        for root in pairs(root_dirs) do
            if root:match("%.koplugin$") then
                plugin_dirname = root
                break
            end
        end
    end
    if not plugin_dirname then
        local fallback = repo_name or "plugin"
        plugin_dirname = fallback:match("%.koplugin$") and fallback or (fallback .. ".koplugin")
    end

    local prefix
    if meta_entry then
        prefix = meta_entry:gsub("_meta%.lua$", "")
    else
        prefix = plugin_dirname .. "/"
    end

    if repo_name and repo_name ~= "" then
        local repo_dirname = repo_name:match("%.koplugin$") and repo_name or (repo_name .. ".koplugin")
        local clean_repo_base = repo_name:gsub("%.koplugin$", "")
        if plugin_dirname:find(clean_repo_base, 1, true) then
            plugin_dirname = repo_dirname
        end
    end

    local koplugin_match = plugin_dirname:match("(.*%.koplugin)")
    if koplugin_match then
        plugin_dirname = koplugin_match
    else
        plugin_dirname = plugin_dirname:gsub("%-[%w_%-]+$", "")
        if not plugin_dirname:match("%.koplugin$") then
            plugin_dirname = plugin_dirname .. ".koplugin"
        end
    end

    return plugin_dirname, prefix
end

-- Mirrors appstore.koplugin detectPluginFromArchive, plus the repo-relative
-- meta path recorded for later update checks.
local function appstore_detect(paths, repo_name)
    local plugin_root
    local plugin_dirname
    local meta_entry_path

    for _, path in ipairs(paths) do
        if path:match("^_meta%.lua$") then
            meta_entry_path = path
            plugin_root = ""
        elseif path:match("%.koplugin/_meta%.lua$") then
            meta_entry_path = path
            plugin_root = path:match("(.+%.koplugin)/_meta%.lua$")
            if plugin_root then
                plugin_dirname = plugin_root:match("([^/]+%.koplugin)$")
            end
            break
        elseif not meta_entry_path and path:match("/_meta%.lua$") then
            meta_entry_path = path
            plugin_root = path:match("(.+)/_meta%.lua$")
        end
    end

    if not plugin_root or not meta_entry_path then
        return nil, nil, nil
    end

    if not plugin_dirname then
        local repo_is_plugin_dir = repo_name and repo_name:match("^[%w_%-%.]+%.koplugin$") ~= nil
        if repo_is_plugin_dir then
            plugin_dirname = repo_name
        end
    end

    local repo_meta = nil
    if plugin_root then
        local without_root = plugin_root
        local slash = without_root:find("/", 1, true)
        if slash then
            without_root = without_root:sub(slash + 1)
        end
        if without_root ~= "" then
            repo_meta = without_root .. "/_meta.lua"
        else
            repo_meta = "_meta.lua"
        end
    end

    return plugin_dirname, plugin_root, repo_meta
end

local function covered(path, prefix)
    return prefix ~= "" and path:sub(1, #prefix) == prefix
end

return function(check, same)
    local files = list_repo_files()
    check(files ~= nil, "can list the repository")
    if not files then
        return
    end

    local meta_paths = {}
    local has_main = false
    for _, path in ipairs(files) do
        if path:match("_meta%.lua$") then
            meta_paths[#meta_paths + 1] = path
        end
        if path == "kosu.koplugin/main.lua" then
            has_main = true
        end
        check(path ~= "main.lua" and path ~= "_meta.lua", "git root is not itself a plugin (" .. path .. ")")
    end
    same(#meta_paths, 1, "one _meta.lua so archive detection cannot pick the wrong file")
    if meta_paths[1] then
        same(meta_paths[1], "kosu.koplugin/_meta.lua", "_meta.lua lives in the installable directory")
    end
    check(has_main, "kosu.koplugin/main.lua exists")

    local root_license = read_file("LICENSE")
    local plugin_license = read_file("kosu.koplugin/LICENSE")
    check(root_license == plugin_license, "plugin LICENSE matches the repository LICENSE")
    check(root_license:find("MIT License", 1, true) ~= nil, "LICENSE is the MIT License")
    check(root_license:find("Copyright (c) 2026 Caleb Predmore", 1, true) ~= nil, "LICENSE copyright is Caleb Predmore")
    local readme = read_file("README.md")
    check(readme:find("MIT License", 1, true) ~= nil, "README names the MIT License")
    check(readme:find("Copyright (c) 2026 Caleb Predmore", 1, true) ~= nil, "README copyright matches LICENSE")

    local meta = read_file("kosu.koplugin/_meta.lua")
    local quoted = meta:match('\n%s*version%s*=%s*"([^"]+)"')
    same(quoted, Version, "_meta.lua version literal matches kosu.version")
    check(not meta:match("\n%s*name%s*="), "_meta.lua does not set name")

    local repo = "kosu.koplugin"
    local wrapper = "kosu.koplugin-1a2b3c4/"
    local zipball = {}
    for _, path in ipairs(files) do
        zipball[#zipball + 1] = wrapper .. path
    end

    local dirname, prefix = storefront_detect(zipball, repo)
    same(dirname, "kosu.koplugin", "storefront installs the source zipball as kosu.koplugin")
    same(prefix, wrapper .. "kosu.koplugin/", "storefront copies only the inner plugin directory")
    check(not covered(wrapper .. "README.md", prefix), "storefront source install skips the README")
    check(not covered(wrapper .. "tests/run.lua", prefix), "storefront source install skips tests")
    check(covered(wrapper .. "kosu.koplugin/main.lua", prefix), "storefront source install includes main.lua")
    check(covered(wrapper .. "kosu.koplugin/LICENSE", prefix), "storefront source install includes the plugin license")
    check(not covered(wrapper .. "LICENSE", prefix), "storefront source install does not need the root license copy")

    local release = {
        "kosu.koplugin/_meta.lua",
        "kosu.koplugin/main.lua",
        "kosu.koplugin/kosu/version.lua",
    }
    dirname, prefix = storefront_detect(release, repo)
    same(dirname, "kosu.koplugin", "storefront installs the release zip as kosu.koplugin")
    same(prefix, "kosu.koplugin/", "storefront release prefix is the plugin directory")

    local app_dirname, app_root, app_meta = appstore_detect(zipball, repo)
    same(app_dirname, "kosu.koplugin", "app store installs the source zipball as kosu.koplugin")
    same(app_root, wrapper .. "kosu.koplugin", "app store plugin root is the inner directory")
    same(app_meta, "kosu.koplugin/_meta.lua", "app store update check reads the nested _meta.lua")

    app_dirname, app_root, app_meta = appstore_detect(release, repo)
    same(app_dirname, "kosu.koplugin", "app store installs the release zip as kosu.koplugin")
    same(app_root, "kosu.koplugin", "app store release root is kosu.koplugin")
    same(app_meta, "kosu.koplugin/_meta.lua", "app store release still tracks kosu.koplugin/_meta.lua")
end
