--[[--
LuaSocket transport used by the Suwayomi client on device.

GraphQL and image downloads both come through here. Callers pass absolute
URLs and already-built headers. This file is not loaded by the unit tests.
]]

local ltn12 = require("ltn12")
local logger = require("logger")
local socketutil = require("socketutil")
local version = require("kosu.version")

local Http = {}

local USER_AGENT = "Kosu/" .. version .. " KOReader"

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

function Http.request(req)
    local url = req.url
    local body = req.body
    local headers = merged_headers(req.headers)
    if body then
        headers["Content-Length"] = #body
    end
    local sink = {}
    local request = {
        url = url,
        method = req.method or "GET",
        headers = headers,
        sink = ltn12.sink.table(sink),
        redirect = req.redirect ~= false,
        source = body and ltn12.source.string(body) or nil,
    }
    socketutil:set_timeout(req.block_timeout or 10, req.total_timeout or 45)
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
    return code, table.concat(sink), response_headers
end

function Http.download(req)
    local file, open_err = io.open(req.dest, "wb")
    if not file then
        return nil, open_err
    end
    local request = {
        url = req.url,
        method = "GET",
        headers = merged_headers(req.headers),
        sink = ltn12.sink.file(file),
        redirect = req.redirect ~= false,
    }
    socketutil:set_timeout(req.block_timeout or 20, req.total_timeout or 120)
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
        return nil, "http", tostring(code)
    end
    logger.dbg("kosu: downloaded", req.url, code)
    return true, response_headers
end

return Http
