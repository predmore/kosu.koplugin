--[[--
Plugin settings document.

Passwords and tokens are stored in KOReader's settings file, the same way
KOSync stores its password. The file is local to the device.
]]

local Url = require("kosu.url")

local Settings = {}

Settings.AUTH_MODES = {
    none = true,
    basic_auth = true,
    ui_login = true,
    simple_login = true,
}

-- Row order on the login list. Tap cycles to the next mode.
local AUTH_MODE_ORDER = { "none", "basic_auth", "ui_login", "simple_login" }

function Settings.cycle_auth_mode(mode)
    for i = 1, #AUTH_MODE_ORDER do
        if AUTH_MODE_ORDER[i] == mode then
            return AUTH_MODE_ORDER[(i % #AUTH_MODE_ORDER) + 1]
        end
    end
    return AUTH_MODE_ORDER[1]
end

function Settings.login_needs_credentials(mode)
    return mode == "basic_auth" or mode == "ui_login" or mode == "simple_login"
end

local function blank(value)
    return (tostring(value or ""):gsub("^%s+", ""):gsub("%s+$", "")) == ""
end

-- Fields for the login list: server URL, auth mode, and credentials.
-- `none` does not require a username or password. The other modes do.
-- A password is kept as typed, including surrounding spaces.
function Settings.validate_login(fields)
    if type(fields) ~= "table" then
        return nil, "bad_server"
    end
    local base, err = Url.normalize_base(fields.base_url)
    if not base then
        return nil, err
    end
    local mode = fields.auth_mode or "none"
    if not Settings.AUTH_MODES[mode] then
        return nil, "bad_auth_mode"
    end
    local username = Url.trim(fields.username)
    local password = fields.password
    if type(password) ~= "string" then
        password = ""
    end
    if Settings.login_needs_credentials(mode) then
        if username == "" then
            return nil, "missing_username"
        end
        if blank(password) then
            return nil, "missing_password"
        end
    else
        username = ""
        password = ""
    end
    local name = Url.trim(fields.name)
    if name == "" then
        name = Url.host_label(base)
    end
    return {
        name = name,
        base_url = base,
        auth_mode = mode,
        username = username,
        password = password,
    }
end

local LIBRARY_SORTS = {
    title = true,
    title_desc = true,
    unread = true,
    last_read = true,
}

function Settings.library_defaults()
    return {
        sort = "title",
        unread_only = false,
        category_by_server = {},
    }
end

function Settings.normalize_library(saved)
    saved = type(saved) == "table" and saved or {}
    local sort = saved.sort
    if not LIBRARY_SORTS[sort] then
        sort = "title"
    end
    local categories = {}
    if type(saved.category_by_server) == "table" then
        for server_id, category_id in pairs(saved.category_by_server) do
            if type(server_id) == "string" and server_id ~= ""
                and (type(category_id) == "number" or type(category_id) == "string")
                and category_id ~= "" then
                categories[server_id] = category_id
            end
        end
    end
    return {
        sort = sort,
        unread_only = saved.unread_only and true or false,
        category_by_server = categories,
    }
end

function Settings.library_category(settings, server_id)
    local library = settings.library or {}
    local categories = library.category_by_server or {}
    return categories[server_id]
end

function Settings.set_library_category(settings, server_id, category_id)
    settings.library = settings.library or Settings.library_defaults()
    settings.library.category_by_server = settings.library.category_by_server or {}
    settings.library.category_by_server[server_id] = category_id
end

function Settings.cycle_library_sort(sort)
    local order = { "title", "title_desc", "unread", "last_read" }
    for i = 1, #order do
        if order[i] == sort then
            return order[(i % #order) + 1]
        end
    end
    return order[1]
end

function Settings.defaults()
    return {
        version = 1,
        active_server_id = nil,
        next_server_id = 1,
        servers = {},
        reader = {
            direction = "rtl",
            prefetch = 2,
            full_refresh_every = 6,
            chapter_order = "desc",
        },
        library = Settings.library_defaults(),
    }
end

local function copy_reader(saved)
    local defaults = Settings.defaults().reader
    saved = type(saved) == "table" and saved or {}
    local direction = saved.direction == "ltr" and "ltr" or defaults.direction
    local prefetch = tonumber(saved.prefetch) or defaults.prefetch
    if prefetch < 0 then
        prefetch = 0
    elseif prefetch > 8 then
        prefetch = 8
    end
    local refresh = tonumber(saved.full_refresh_every) or defaults.full_refresh_every
    if refresh < 0 then
        refresh = 0
    end
    local order = saved.chapter_order == "asc" and "asc" or "desc"
    return {
        direction = direction,
        prefetch = prefetch,
        full_refresh_every = refresh,
        chapter_order = order,
    }
end

function Settings.normalize_server(server)
    if type(server) ~= "table" then
        return nil, "bad_server"
    end
    local base, err = Url.normalize_base(server.base_url)
    if not base then
        return nil, err
    end
    local mode = server.auth_mode or "none"
    if not Settings.AUTH_MODES[mode] then
        return nil, "bad_auth_mode"
    end
    local id = tostring(server.id or "")
    if not id:match("^[%w%-_]+$") then
        return nil, "bad_id"
    end
    local name = Url.trim(server.name)
    if name == "" then
        name = Url.host_label(base)
    end
    local expires = tonumber(server.access_expires_at)
    return {
        id = id,
        name = name,
        base_url = base,
        auth_mode = mode,
        username = server.username or "",
        password = server.password or "",
        access_token = server.access_token,
        refresh_token = server.refresh_token,
        access_expires_at = expires,
        cookie = server.cookie,
    }
end

function Settings.find(settings, id)
    for i = 1, #(settings.servers or {}) do
        if settings.servers[i].id == id then
            return settings.servers[i], i
        end
    end
end

function Settings.normalize(saved)
    local clean = Settings.defaults()
    if type(saved) ~= "table" then
        return clean
    end
    clean.next_server_id = tonumber(saved.next_server_id) or 1
    if clean.next_server_id < 1 then
        clean.next_server_id = 1
    end
    for i = 1, #(saved.servers or {}) do
        local server = Settings.normalize_server(saved.servers[i])
        if server and not Settings.find(clean, server.id) then
            clean.servers[#clean.servers + 1] = server
        end
    end
    clean.active_server_id = saved.active_server_id
    if not Settings.find(clean, clean.active_server_id) then
        clean.active_server_id = nil
    end
    clean.reader = copy_reader(saved.reader)
    clean.library = Settings.normalize_library(saved.library)
    return clean
end

function Settings.active(settings)
    return Settings.find(settings, settings.active_server_id)
end

local function clear_session(server)
    server.access_token = nil
    server.refresh_token = nil
    server.access_expires_at = nil
    server.cookie = nil
end

function Settings.add_server(settings, fields)
    local id = "s" .. tostring(settings.next_server_id or 1)
    local server, err = Settings.normalize_server({
        id = id,
        name = fields.name,
        base_url = fields.base_url,
        auth_mode = fields.auth_mode,
        username = fields.username,
        password = fields.password,
    })
    if not server then
        return nil, err
    end
    settings.next_server_id = (settings.next_server_id or 1) + 1
    settings.servers[#settings.servers + 1] = server
    if not settings.active_server_id then
        settings.active_server_id = server.id
    end
    return server
end

function Settings.update_server(settings, id, fields)
    local server = Settings.find(settings, id)
    if not server then
        return nil, "no_server"
    end
    local replacement, err = Settings.normalize_server({
        id = server.id,
        name = fields.name ~= nil and fields.name or server.name,
        base_url = fields.base_url or server.base_url,
        auth_mode = fields.auth_mode or server.auth_mode,
        username = fields.username ~= nil and fields.username or server.username,
        password = fields.password ~= nil and fields.password or server.password,
    })
    if not replacement then
        return nil, err
    end
    local credentials_changed = replacement.base_url ~= server.base_url
        or replacement.auth_mode ~= server.auth_mode
        or replacement.username ~= server.username
        or replacement.password ~= server.password
    server.name = replacement.name
    server.base_url = replacement.base_url
    server.auth_mode = replacement.auth_mode
    server.username = replacement.username
    server.password = replacement.password
    if credentials_changed then
        clear_session(server)
    end
    return server
end

function Settings.delete_server(settings, id)
    local kept = {}
    for i = 1, #settings.servers do
        if settings.servers[i].id ~= id then
            kept[#kept + 1] = settings.servers[i]
        end
    end
    settings.servers = kept
    if settings.active_server_id == id then
        settings.active_server_id = kept[1] and kept[1].id or nil
    end
    if settings.library and settings.library.category_by_server then
        settings.library.category_by_server[id] = nil
    end
end

function Settings.activate(settings, id)
    if not Settings.find(settings, id) then
        return nil, "no_server"
    end
    settings.active_server_id = id
    return true
end

return Settings
