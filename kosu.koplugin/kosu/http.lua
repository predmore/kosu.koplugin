--[[--
LuaSocket transport used by the Suwayomi client on device.

GraphQL and image downloads both come through here. Callers pass absolute
URLs and already-built headers.

LuaSocket starts its total timer over on every receive, so a long body never
accumulates toward `total_timeout` while chunks keep arriving. The block
timeout is the one that comes back as "timeout": it bounds connect and each
read, including the wait before Suwayomi writes the status line of a large
chapter list, library page, or page-list fetch. A server that stays silent
still fails at that bound. The KOReader sinks apply `total_timeout` across
the whole call, so a body that keeps trickling stops too.
]]

local ltn12 = require("ltn12")
local logger = require("logger")
local socketutil = require("socketutil")
local version = require("kosu.version")

local Http = {}

local USER_AGENT = "Kosu/" .. version .. " KOReader"

-- KOReader's own default block timeout. The previous 10s (20s for images)
-- is what the UI shows as "timeout" when a heavy response has not sent a
-- byte yet. A server that stays silent still fails at this bound.
Http.REQUEST_BLOCK_TIMEOUT = 60
Http.DOWNLOAD_BLOCK_TIMEOUT = 60
-- Wall-clock cap, enforced by the sinks below. Longer than the block
-- timeout so a response that starts within the silent bound can finish
-- transferring. Images are one file each and can be several megabytes.
Http.REQUEST_TOTAL_TIMEOUT = 180
Http.DOWNLOAD_TOTAL_TIMEOUT = 300

local function implementation(url)
    if type(url) == "string" and url:match("^https://") then
        return require("ssl.https")
    end
    return require("socket.http")
end

local function merged_headers(headers, extra)
    local out = {
        ["User-Agent"] = USER_AGENT,
    }
    for key, value in pairs(headers or {}) do
        if value ~= nil and value ~= "" then
            out[key] = value
        end
    end
    for key, value in pairs(extra or {}) do
        out[key] = value
    end
    return out
end

-- Exported so tests can check the redirect rule without opening a socket.
function Http.request_table(req, sink)
    local body = req.body
    local headers = merged_headers(req.headers)
    if body then
        headers["Content-Length"] = #body
    end
    local request = {
        url = req.url,
        method = req.method or "GET",
        headers = headers,
        sink = sink,
        source = body and ltn12.source.string(body) or nil,
    }
    -- ssl.https returns nil, "redirect not supported" when this field is
    -- truthy, and it does that before connecting. socket.http follows
    -- redirects when the field is absent. false keeps a 303 visible, which
    -- is how simple login reads the session cookie.
    if req.redirect == false then
        request.redirect = false
    end
    return request
end

function Http.request(req)
    local url = req.url
    local chunks = {}
    -- The sink reads total_timeout when it is built, so arm it first.
    socketutil:set_timeout(
        req.block_timeout or Http.REQUEST_BLOCK_TIMEOUT,
        req.total_timeout or Http.REQUEST_TOTAL_TIMEOUT
    )
    local request = Http.request_table(req, socketutil.table_sink(chunks))
    local ok, result, code, response_headers = pcall(implementation(url).request, request)
    socketutil:reset_timeout()
    if not ok then
        logger.warn("kosu: request failed", url, result)
        return nil, tostring(result)
    end
    if result == nil then
        logger.warn("kosu: network error", url, code)
        return nil, tostring(code or "network")
    end
    logger.dbg("kosu:", request.method, url, code)
    return code, table.concat(chunks), response_headers
end

function Http.download(req)
    local file, open_err = io.open(req.dest, "wb")
    if not file then
        return nil, open_err
    end
    socketutil:set_timeout(
        req.block_timeout or Http.DOWNLOAD_BLOCK_TIMEOUT,
        req.total_timeout or Http.DOWNLOAD_TOTAL_TIMEOUT
    )
    local request = Http.request_table({
        url = req.url,
        method = "GET",
        headers = req.headers,
        redirect = req.redirect,
    }, socketutil.file_sink(file))
    local ok, result, code, response_headers = pcall(implementation(req.url).request, request)
    socketutil:reset_timeout()
    if not ok or result == nil or code ~= 200 then
        os.remove(req.dest)
        if not ok then
            logger.warn("kosu: download failed", req.url, result)
            return nil, "network", tostring(result)
        end
        if result == nil then
            logger.warn("kosu: download network error", req.url, code)
            return nil, "network", tostring(code or "network")
        end
        logger.warn("kosu: download status", req.url, code)
        -- The client reads WWW-Authenticate from these to spot a rejection.
        return nil, "http", tostring(code), response_headers
    end
    logger.dbg("kosu: downloaded", req.url, code)
    return true, response_headers
end

return Http
