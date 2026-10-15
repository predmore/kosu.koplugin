--[[--
Suwayomi authentication headers.

Modes match `server.authMode`:

* `none` — no credential header.
* `basic_auth` — `Authorization: Basic ...` on every request.
* `ui_login` — GraphQL `login` / `refreshToken`. Send `Authorization: Bearer`.
  Access tokens are short (often five minutes); refresh tokens last much longer.
* `simple_login` — `POST /login.html` with form fields `user` and `pass`.
  The server answers 303 and a session cookie (Jetty's `JSESSIONID`). The
  session is in memory and lasts about 30 minutes, or until the server restarts.

Image bytes are downloaded by this client, not by an `<img>` tag, so a Bearer
header is enough for `ui_login`. Headers are attached only when the image URL
is on the server origin. See `kosu.images`.
]]

local Json = require("kosu.json")

local Auth = {}

local ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local DECODE = {}
for index = 1, #ALPHABET do
    DECODE[ALPHABET:sub(index, index)] = index - 1
end

function Auth.base64_encode(data)
    local parts = {}
    local index = 1
    while index <= #data do
        local b0 = data:byte(index)
        local b1 = data:byte(index + 1)
        local b2 = data:byte(index + 2)
        local packed = b0 * 65536
        if b1 then
            packed = packed + b1 * 256
        end
        if b2 then
            packed = packed + b2
        end
        local c1 = math.floor(packed / 262144) % 64
        local c2 = math.floor(packed / 4096) % 64
        local c3 = math.floor(packed / 64) % 64
        local c4 = packed % 64
        parts[#parts + 1] = ALPHABET:sub(c1 + 1, c1 + 1)
        parts[#parts + 1] = ALPHABET:sub(c2 + 1, c2 + 1)
        parts[#parts + 1] = b1 and ALPHABET:sub(c3 + 1, c3 + 1) or "="
        parts[#parts + 1] = b2 and ALPHABET:sub(c4 + 1, c4 + 1) or "="
        index = index + 3
    end
    return table.concat(parts)
end

function Auth.base64_decode(data)
    if type(data) ~= "string" then
        return nil
    end
    data = data:gsub("%s", "")
    data = data:gsub("=", "")
    local bytes = {}
    local accumulator = 0
    local bits = 0
    for index = 1, #data do
        local value = DECODE[data:sub(index, index)]
        if not value then
            return nil
        end
        accumulator = accumulator * 64 + value
        bits = bits + 6
        if bits >= 8 then
            bits = bits - 8
            local shift = 2 ^ bits
            bytes[#bytes + 1] = string.char(math.floor(accumulator / shift) % 256)
            accumulator = accumulator % shift
        end
    end
    return table.concat(bytes)
end

function Auth.base64url_decode(data)
    if type(data) ~= "string" or data == "" then
        return nil
    end
    data = data:gsub("-", "+"):gsub("_", "/")
    local remainder = #data % 4
    if remainder == 2 then
        data = data .. "=="
    elseif remainder == 3 then
        data = data .. "="
    elseif remainder == 1 then
        return nil
    end
    return Auth.base64_decode(data)
end

function Auth.basic_token(username, password)
    return Auth.base64_encode((username or "") .. ":" .. (password or ""))
end

function Auth.jwt_expiry(token)
    if type(token) ~= "string" then
        return nil
    end
    local payload = token:match("^[^.]+%.([^.]+)%.")
    if not payload then
        return nil
    end
    local decoded = Auth.base64url_decode(payload)
    if not decoded then
        return nil
    end
    local data = Json.decode(decoded)
    if type(data) ~= "table" then
        return nil
    end
    return tonumber(data.exp)
end

function Auth.header(headers, name)
    if type(headers) ~= "table" then
        return nil
    end
    local want = name:lower()
    for key, value in pairs(headers) do
        if type(key) == "string" and key:lower() == want then
            return value
        end
    end
end

-- Suwayomi 2.4 answers a refused credential under /api/ with 404: the API's
-- unmatched-route hook overwrites the 401. The `WWW-Authenticate` challenge
-- survives, so a challenge on any status is a rejection.
function Auth.rejected(status, headers)
    local code = tonumber(status)
    if code == 401 or code == 403 then
        return true
    end
    return Auth.header(headers, "www-authenticate") ~= nil
end

function Auth.cookie_pair(value)
    if type(value) ~= "string" then
        return nil
    end
    local name, cookie = value:match("^%s*([^=;%s,]+)=([^;%s,]+)")
    if not name or not cookie then
        return nil
    end
    return name .. "=" .. cookie
end

function Auth.cookie_from_headers(headers)
    local value = Auth.header(headers, "set-cookie")
    if type(value) == "table" then
        local pairs = {}
        for i = 1, #value do
            local pair = Auth.cookie_pair(value[i])
            if pair then
                pairs[#pairs + 1] = pair
            end
        end
        if #pairs == 0 then
            return nil
        end
        return table.concat(pairs, "; ")
    end
    return Auth.cookie_pair(value)
end

function Auth.request_headers(server)
    local headers = {}
    local mode = server and server.auth_mode or "none"
    if mode == "basic_auth" then
        headers.Authorization = "Basic " .. Auth.basic_token(server.username, server.password)
    elseif mode == "ui_login" then
        if server.access_token and server.access_token ~= "" then
            headers.Authorization = "Bearer " .. server.access_token
        end
    elseif mode == "simple_login" then
        if server.cookie and server.cookie ~= "" then
            headers.Cookie = server.cookie
        end
    end
    return headers
end

-- Refresh a little early. Suwayomi's default access-token lifetime is short.
Auth.REFRESH_SKEW_SECONDS = 60

function Auth.access_token_fresh(server, now)
    if not server or server.auth_mode ~= "ui_login" then
        return true
    end
    if not server.access_token or server.access_token == "" then
        return false
    end
    if not server.access_expires_at then
        return true
    end
    return server.access_expires_at - now > Auth.REFRESH_SKEW_SECONDS
end

return Auth
