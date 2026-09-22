--[[
HTTP timeout policy and the LuaSec redirect rule. Stubs KOReader's
socketutil so kosu.http can load under stock Lua 5.1. Loaded by tests/run.lua.
]]

return function(check, same)
    local events = {}
    local requests = {}
    local armed = {}
    local next_result

    local socketutil = {
        total_timeout = -1,
    }

    function socketutil:set_timeout(block_timeout, total_timeout)
        self.block_timeout = block_timeout
        self.total_timeout = total_timeout
        armed.block = block_timeout
        armed.total = total_timeout
        events[#events + 1] = "set"
    end

    function socketutil:reset_timeout()
        self.block_timeout = nil
        self.total_timeout = -1
        events[#events + 1] = "reset"
    end

    function socketutil.table_sink(chunks)
        events[#events + 1] = "table_sink"
        events.table_total = socketutil.total_timeout
        return function(chunk)
            if chunk then
                chunks[#chunks + 1] = chunk
            end
            return 1
        end
    end

    function socketutil.file_sink(handle)
        events[#events + 1] = "file_sink"
        events.file_total = socketutil.total_timeout
        return function(chunk)
            if not chunk then
                handle:close()
                return 1
            end
            handle:write(chunk)
            return 1
        end
    end

    package.loaded["ltn12"] = {
        sink = {
            table = function()
                error("plain ltn12 table sink does not enforce total_timeout")
            end,
            file = function()
                error("plain ltn12 file sink does not enforce total_timeout")
            end,
        },
        source = {
            string = function(body)
                return body
            end,
        },
    }
    package.loaded["logger"] = {
        warn = function() end,
        dbg = function() end,
    }
    package.loaded["socketutil"] = socketutil
    package.loaded["socket.http"] = {
        request = function(req)
            events[#events + 1] = "request"
            requests[#requests + 1] = req
            if req.sink and next_result == nil then
                req.sink("{\"ok\":true}")
                req.sink(nil)
            end
            if next_result then
                local result = next_result
                next_result = nil
                return result[1], result[2], result[3]
            end
            return 1, 200, { ["content-type"] = "application/json" }
        end,
    }

    package.loaded["kosu.http"] = nil
    local Http = require("kosu.http")

    same(Http.REQUEST_BLOCK_TIMEOUT, 60, "graphql block timeout is one minute")
    same(Http.REQUEST_TOTAL_TIMEOUT, 180, "graphql total timeout is three minutes")
    same(Http.DOWNLOAD_BLOCK_TIMEOUT, 60, "download block timeout is one minute")
    same(Http.DOWNLOAD_TOTAL_TIMEOUT, 300, "download total timeout is five minutes")

    local payload = "{\"query\":\"{ aboutServer { name } }\"}"
    local code, body, headers = Http.request({
        url = "http://192.168.1.20:4567/api/graphql",
        method = "POST",
        headers = { ["Content-Type"] = "application/json" },
        body = payload,
    })
    same(code, 200, "graphql status is the HTTP code")
    same(body, "{\"ok\":true}", "graphql body is collected from the timeout sink")
    same(headers["content-type"], "application/json", "graphql headers pass through")
    same(armed.block, Http.REQUEST_BLOCK_TIMEOUT, "graphql uses the block timeout")
    same(armed.total, Http.REQUEST_TOTAL_TIMEOUT, "graphql uses the total timeout")
    same(events[1], "set", "timeout is armed before the sink is built")
    same(events[2], "table_sink", "graphql uses the total-timeout sink")
    same(events.table_total, Http.REQUEST_TOTAL_TIMEOUT, "table sink is built after set_timeout")
    same(events[3], "request", "the socket call follows the sink")
    same(events[4], "reset", "timeouts are restored after the call")
    same(socketutil.total_timeout, -1, "reset clears the total timeout")
    same(requests[1].method, "POST", "graphql method is kept")
    check(requests[1].source ~= nil, "graphql body is sent")
    same(requests[1].headers["Content-Length"], #payload, "graphql body length is set")
    check(requests[1].redirect == nil, "graphql does not set redirect")

    Http.request({
        url = "http://192.168.1.20:4567/api/graphql",
        block_timeout = 15,
        total_timeout = 40,
    })
    same(armed.block, 15, "callers can still override the block timeout")
    same(armed.total, 40, "callers can still override the total timeout")
    same(events.table_total, 40, "override is visible when the sink is built")
    same(socketutil.total_timeout, -1, "override is cleared by reset")

    next_result = { nil, "timeout" }
    local failed, detail = Http.request({
        url = "http://192.168.1.20:4567/api/graphql",
    })
    check(failed == nil, "a socket timeout fails the request")
    same(detail, "timeout", "the UI detail is LuaSocket's timeout string")
    same(socketutil.total_timeout, -1, "timeouts are restored after a failure")

    local dest = os.tmpname()
    events = {}
    local ok, download_headers = Http.download({
        url = "http://192.168.1.20:4567/api/v1/manga/1/chapter/2/page/0",
        dest = dest,
    })
    check(ok, "page download succeeds")
    same(download_headers["content-type"], "application/json", "download headers pass through")
    same(events[1], "set", "download arms the timeout first")
    same(events[2], "file_sink", "page bytes use the total-timeout file sink")
    same(events.file_total, Http.DOWNLOAD_TOTAL_TIMEOUT, "file sink sees the download total")
    check(requests[#requests].redirect == nil, "a download omits redirect")
    same(events[4], "reset", "download restores timeouts")
    local saved = io.open(dest, "rb")
    local contents = saved:read("*a")
    saved:close()
    same(contents, "{\"ok\":true}", "page bytes were written")
    os.remove(dest)

    dest = os.tmpname()
    next_result = { nil, "timeout" }
    local download_ok, kind, download_detail = Http.download({
        url = "http://192.168.1.20:4567/api/v1/manga/1/chapter/2/page/1",
        dest = dest,
    })
    check(not download_ok, "a stalled page download fails")
    same(kind, "network", "page timeout is a network failure")
    same(download_detail, "timeout", "page timeout keeps LuaSocket's timeout string")
    check(not io.open(dest, "rb"), "failed page download removes the partial file")

    local followed = Http.request_table({
        url = "https://suwayomi.example/api/graphql",
        method = "POST",
        headers = { ["Content-Type"] = "application/json" },
        body = "{}",
        redirect = true,
    }, {})
    check(followed.redirect == nil, "a truthy redirect is omitted")

    local login = Http.request_table({
        url = "https://suwayomi.example/login.html",
        method = "POST",
        body = "user=a&pass=b",
        redirect = false,
    }, {})
    same(login.redirect, false, "simple login still disables redirects")
end
