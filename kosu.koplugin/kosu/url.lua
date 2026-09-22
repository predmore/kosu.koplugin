--[[--
Server URL helpers.

`base_url` includes the scheme, host, port, and any Suwayomi subpath, with
no trailing slash: `http://192.168.1.20:4567` or `https://example.com/suwayomi`.
]]

local Url = {}

function Url.trim(value)
    return (tostring(value or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

function Url.normalize_base(value)
    local url = Url.trim(value)
    url = url:gsub("/+$", "")
    local scheme, rest = url:match("^([Hh][Tt][Tt][Pp][Ss]?)://(.+)$")
    if not scheme or rest == "" or rest:find("%s") or not rest:match("^[^/%s]+") then
        return nil, "invalid_url"
    end
    return scheme:lower() .. "://" .. rest
end

function Url.host_label(base)
    return base:match("^https?://([^/]+)") or base
end

function Url.origin(url)
    return url and url:match("^(https?://[^/%?#]+)")
end

function Url.same_origin(base, absolute)
    local left = Url.origin(base)
    local right = Url.origin(absolute)
    if not left or not right then
        return false
    end
    return left:lower() == right:lower()
end

function Url.join(base, path)
    if type(path) ~= "string" or path == "" then
        return nil, "bad_url"
    end
    if path:match("^https?://") then
        return path
    end
    local root, err = Url.normalize_base(base)
    if not root then
        return nil, err
    end
    if path:sub(1, 1) ~= "/" then
        path = "/" .. path
    end
    return root .. path
end

function Url.graphql(base)
    return Url.join(base, "/api/graphql")
end

function Url.login(base)
    return Url.join(base, "/login.html")
end

function Url.cover(base, manga_id)
    return Url.join(base, "/api/v1/manga/" .. tostring(manga_id) .. "/thumbnail")
end

function Url.escape(value)
    return (tostring(value):gsub("([^%w%-_%.~])", function(char)
        return string.format("%%%02X", string.byte(char))
    end))
end

function Url.form(fields)
    local parts = {}
    for i = 1, #fields do
        parts[i] = Url.escape(fields[i][1]) .. "=" .. Url.escape(fields[i][2] or "")
    end
    return table.concat(parts, "&")
end

-- Page downloads must not carry `updateProgress`. Suwayomi treats that query
-- flag as "mark this page read", which would advance progress during prefetch.
function Url.strip_query_param(url, name)
    if type(url) ~= "string" then
        return url
    end
    local hash = ""
    local bare = url
    local hash_at = bare:find("#", 1, true)
    if hash_at then
        hash = bare:sub(hash_at)
        bare = bare:sub(1, hash_at - 1)
    end
    local query_at = bare:find("?", 1, true)
    if not query_at then
        return url
    end
    local path = bare:sub(1, query_at - 1)
    local query = bare:sub(query_at + 1)
    local kept = {}
    for part in query:gmatch("[^&]+") do
        local key = part:match("^([^=]*)")
        if key ~= name then
            kept[#kept + 1] = part
        end
    end
    if #kept == 0 then
        return path .. hash
    end
    return path .. "?" .. table.concat(kept, "&") .. hash
end

function Url.page(base, raw)
    local absolute, err = Url.join(base, raw)
    if not absolute then
        return nil, err
    end
    return Url.strip_query_param(absolute, "updateProgress")
end

return Url
