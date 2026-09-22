#!/usr/bin/env lua
--[[
Pure-Lua checks for the Kosu protocol and cache modules.

KOReader widgets are not loaded here. Run with Lua 5.1 or LuaJIT:

    lua5.1 tests/run.lua
]]

package.path = "kosu.koplugin/?.lua;" .. package.path

local Auth = require("kosu.auth")
local Client = require("kosu.client")
local Images = require("kosu.images")
local Json = require("kosu.json")
local Library = require("kosu.library")
local Paths = require("kosu.paths")
local Persist = require("kosu.persist")
local Progress = require("kosu.progress")
local Session = require("kosu.session")
local Settings = require("kosu.settings")
local Url = require("kosu.url")

local failures = 0

local function fail(message)
    failures = failures + 1
    io.stderr:write("FAIL ", message, "\n")
end

local function check(cond, message)
    if not cond then
        fail(message)
    end
end

local function same(actual, expected, message)
    if actual ~= expected then
        fail(message .. " (got " .. tostring(actual) .. ", expected " .. tostring(expected) .. ")")
    end
end

local function deep_same(actual, expected, message, seen)
    local kind = type(expected)
    if kind ~= type(actual) then
        fail(message .. " (type " .. type(actual) .. " ~= " .. kind .. ")")
        return
    end
    if kind ~= "table" then
        if actual ~= expected then
            fail(message .. " (" .. tostring(actual) .. " ~= " .. tostring(expected) .. ")")
        end
        return
    end
    seen = seen or {}
    if seen[expected] then
        return
    end
    seen[expected] = true
    for key, value in pairs(expected) do
        deep_same(actual[key], value, message .. "." .. tostring(key), seen)
    end
    for key in pairs(actual) do
        if expected[key] == nil then
            fail(message .. " unexpected key " .. tostring(key))
        end
    end
end

local function round_trip(value, message)
    local encoded, encode_err = Json.encode(value)
    if not encoded then
        fail(message .. " encode: " .. tostring(encode_err))
        return
    end
    local decoded, decode_err = Json.decode(encoded)
    if decode_err then
        fail(message .. " decode: " .. tostring(decode_err))
        return
    end
    deep_same(decoded, value, message)
end

-- JSON
round_trip({ query = "q", variables = { id = 3, ok = false, name = "a\"b" } }, "json object")
local empty_array = Json.decode("[]")
same(Json.encode(empty_array), "[]", "empty array stays an array")
same(Json.encode({}), "{}", "empty table is an object")
local unicode = Json.decode([["caf\u00e9 \uD83D\uDE00"]])
same(unicode, "caf\195\169 \240\159\152\128", "unicode escapes")
local bad = Json.decode("{")
check(bad == nil, "truncated json fails")

-- URLs
local base = Url.normalize_base(" HTTP://Host.local:4567/suwayomi/ ")
same(base, "http://Host.local:4567/suwayomi", "normalize base")
check(Url.normalize_base("ftp://x") == nil, "reject non-http base")
same(Url.graphql(base), "http://Host.local:4567/suwayomi/api/graphql", "graphql endpoint")
same(
    Url.page(base, "/api/v1/manga/1/chapter/2/page/0?updateProgress=true&format=jpeg"),
    "http://Host.local:4567/suwayomi/api/v1/manga/1/chapter/2/page/0?format=jpeg",
    "strip updateProgress"
)
same(Url.page(base, "https://cdn.example/a.jpg?updateProgress=true"), "https://cdn.example/a.jpg", "absolute page url")
check(Url.same_origin(base, "http://host.local:4567/api/v1/x"), "same origin ignores case and subpath")
check(not Url.same_origin(base, "https://cdn.example/a.jpg"), "cdn is a different origin")
same(Url.form({ { "user", "a b" }, { "pass", "p&q" } }), "user=a%20b&pass=p%26q", "form encoding")

-- Auth
same(Auth.basic_token("Aladdin", "open sesame"), "QWxhZGRpbjpvcGVuIHNlc2FtZQ==", "basic token")
local function b64url(data)
    return Auth.base64_encode(data):gsub("+", "-"):gsub("/", "_"):gsub("=", "")
end
local token = b64url('{"alg":"none"}') .. "." .. b64url('{"exp":2000000000}') .. ".sig"
same(Auth.jwt_expiry(token), 2000000000, "jwt exp")
local cookie = Auth.cookie_from_headers({
    ["Set-Cookie"] = "JSESSIONID=abc; Path=/; HttpOnly",
})
same(cookie, "JSESSIONID=abc", "session cookie")
local basic_headers = Auth.request_headers({
    auth_mode = "basic_auth",
    username = "Aladdin",
    password = "open sesame",
})
same(basic_headers.Authorization, "Basic QWxhZGRpbjpvcGVuIHNlc2FtZQ==", "basic header")
check(Auth.access_token_fresh({
    auth_mode = "ui_login",
    access_token = "t",
    access_expires_at = 130,
}, 60), "token outside the skew window is fresh")
check(not Auth.access_token_fresh({
    auth_mode = "ui_login",
    access_token = "t",
    access_expires_at = 100,
}, 50), "token inside the skew window is stale")

-- Images
local jpeg = string.char(255, 216, 255, 0)
same(Images.extension_for(jpeg, "image/png", "http://x/a.png"), ".jpg", "magic bytes win")
same(Images.extension_for("nope", "image/webp; charset=binary", nil), ".webp", "content type")
local cdn_headers = Images.headers_for(base, "https://cdn.example/a.jpg", { Authorization = "Bearer secret" })
check(next(cdn_headers) == nil, "cdn download gets no credentials")
local origin_headers = Images.headers_for(base, base .. "/api/v1/manga/1/thumbnail", { Authorization = "Bearer secret" })
same(origin_headers.Authorization, "Bearer secret", "origin download keeps credentials")
local pages = Images.page_urls(base, {
    "/api/v1/manga/1/chapter/2/page/0?updateProgress=true",
    "https://cdn.example/p.jpg",
})
same(pages[1], "http://Host.local:4567/suwayomi/api/v1/manga/1/chapter/2/page/0", "relative page")
same(pages[2], "https://cdn.example/p.jpg", "cdn page")

-- Paths
same(Paths.safe(12), "12", "numeric id")
check(Paths.safe("../etc") == nil, "reject path escape")
same(Paths.chapter_dir("/data/cache/kosu", "s1", 9), "/data/cache/kosu/pages/s1/9", "chapter dir")
local parsed = Paths.parse_native("/data/cache/kosu", "/data/cache/kosu/native/s1/9/chapter.cbz")
deep_same(parsed, { server_id = "s1", chapter_id = "9" }, "native path")
check(Paths.parse_native("/data/cache/kosu", "/data/cache/kosu/pages/s1/9/0000.jpg") == nil, "page cache is not native")

-- Progress
local remote_only = Progress.merge(nil, {
    id = 9,
    lastPageRead = 2,
    lastReadAt = 100,
    isRead = false,
    pageCount = 10,
}, 4)
same(remote_only.last_page_read, 2, "server page is used when nothing is local")
same(remote_only.synced_at, 100, "server record starts clean")
local dirty = {
    chapter_id = 9,
    manga_id = 4,
    last_page_read = 5,
    page_count = 10,
    is_read = false,
    updated_at = 200,
    synced_at = nil,
}
local kept, needs_push = Progress.merge(dirty, {
    id = 9,
    lastPageRead = 2,
    lastReadAt = 100,
    isRead = false,
    pageCount = 10,
}, 4)
same(kept.last_page_read, 5, "newer dirty local page wins")
check(needs_push, "dirty local page should be pushed")
local server_wins = Progress.merge(dirty, {
    id = 9,
    lastPageRead = 8,
    lastReadAt = 300,
    isRead = true,
    pageCount = 10,
}, 4)
same(server_wins.last_page_read, 8, "later server read wins")
check(server_wins.is_read, "server read flag is kept")
local sticky = Progress.touch({
    is_read = true,
    page_count = 10,
}, { chapter_id = 9, manga_id = 4 }, 1, 10, 50)
check(sticky.is_read, "read stays read when paging backward")
same(sticky.last_page_read, 1, "touch stores the open page")
check(Progress.is_dirty(sticky), "a page turn is dirty")
Progress.mark_synced(sticky)
check(not Progress.is_dirty(sticky), "synced record is clean")
local index, is_read = Progress.from_koreader_page(10, 10)
same(index, 9, "koreader pages are 1-based")
check(is_read, "last koreader page marks the chapter read")
local continued = Progress.continue_from({
    a = { updated_at = 10, is_read = true },
    b = { updated_at = 5, is_read = false },
    c = { updated_at = 7, is_read = false },
})
same(continued.updated_at, 7, "continue prefers the newest unread chapter")

-- Library and session
local chapters = {
    { id = 2, source_order = 2, name = "Two", chapter_number = 2 },
    { id = 1, source_order = 1, name = "One", chapter_number = 1.5 },
}
same(Library.chapter_label(chapters[2]), "#1.5  One", "chapter label")
local neighbors = Library.neighbors(chapters, 1)
same(neighbors.next.id, 2, "next chapter follows source order")
check(neighbors.previous == nil, "first chapter has no previous")
local filtered = Library.filter_category({
    { id = 1, category_ids = { 7 } },
    { id = 2, category_ids = { 8 } },
}, 8)
same(#filtered, 1, "category filter")
same(filtered[1].id, 2, "category filter keeps the match")
local session = Session.new({ pages = { "a", "b", "c" }, index = 5 })
same(session.index, 2, "session clamps the start page")
same(Session.turn(session, 1), nil, "cannot turn past the end")
same(Session.url(session), "c", "url follows the clamped page")
Session.turn(session, -1)
deep_same(Session.prefetch_indexes(session, 2), { 2 }, "prefetch does not pass the end")

-- Settings
local settings = Settings.normalize(nil)
local server = Settings.add_server(settings, {
    name = "",
    base_url = "http://192.168.1.20:4567/",
    auth_mode = "ui_login",
    username = "reader",
    password = "secret",
})
same(server.id, "s1", "first server id")
same(server.base_url, "http://192.168.1.20:4567", "server url trimmed")
same(server.name, "192.168.1.20:4567", "name falls back to the host")
same(settings.active_server_id, "s1", "first server becomes active")
server.access_token = "keep"
Settings.update_server(settings, "s1", { password = "next" })
check(server.access_token == nil, "password change clears the session")
local rejected = Settings.add_server(settings, { base_url = "not a url", auth_mode = "none" })
check(rejected == nil, "bad url is rejected")
same(#settings.servers, 1, "rejected server is not stored")

-- Persist
local dumped = Persist.dump({
    version = 1,
    pages = { { index = 0, url = "http://x/a.jpg", file = "0000.jpg" } },
    note = 'say "hi"',
})
local loaded = Persist.load(dumped)
deep_same(loaded, {
    version = 1,
    pages = { { index = 0, url = "http://x/a.jpg", file = "0000.jpg" } },
    note = 'say "hi"',
}, "persist round trip")
local tmp = os.tmpname()
check(Persist.write(tmp, loaded), "persist write")
deep_same(Persist.read(tmp), loaded, "persist read")
os.remove(tmp)
check(Persist.dump({ loop = nil }) ~= nil, "nil values are omitted")
local loop = {}
loop.self = loop
check(Persist.dump(loop) == nil, "cycles are rejected")

-- Client
local function scripted(handler)
    local calls = {}
    local function transport(req)
        calls[#calls + 1] = req
        return handler(req, calls)
    end
    return transport, calls
end

local function gql(req)
    return Json.decode(req.body)
end

local access = b64url('{"alg":"none"}') .. "." .. b64url('{"exp":5000}') .. ".sig"
local refreshed = b64url('{"alg":"none"}') .. "." .. b64url('{"exp":9000}') .. ".sig"

local transport, calls = scripted(function(req)
    if req.url:find("login.html", 1, true) then
        return 303, "", { ["Set-Cookie"] = "JSESSIONID=abc; Path=/; HttpOnly" }
    end
    local body = gql(req)
    local query = body.query or ""
    if query:find("KosuRefresh", 1, true) then
        check(req.headers.Authorization == nil, "refresh does not send the expired bearer")
        return 200, Json.encode({ data = { refreshToken = { accessToken = refreshed } } }), {}
    end
    if query:find("KosuLogin", 1, true) then
        check(req.headers.Authorization == nil, "login is anonymous")
        return 200, Json.encode({
            data = { login = { accessToken = access, refreshToken = "refresh-1" } },
        }), {}
    end
    if query:find("KosuAbout", 1, true) then
        if req.headers.Authorization == "Bearer old" then
            return 401, "", {}
        end
        return 200, Json.encode({
            data = { aboutServer = { name = "Suwayomi", version = "2.2", revision = "abc" } },
        }), {}
    end
    if query:find("KosuFetchPages", 1, true) then
        return 200, Json.encode({
            data = {
                fetchChapterPages = {
                    pages = {
                        "/api/v1/manga/4/chapter/1/page/0?updateProgress=true",
                        "https://cdn.example/p2.jpg",
                    },
                    chapter = {
                        id = 9,
                        mangaId = 4,
                        pageCount = 2,
                        lastPageRead = 0,
                        lastReadAt = "100",
                        isRead = false,
                    },
                },
            },
        }), {}
    end
    if query:find("KosuUpdateProgress", 1, true) then
        check(body.variables.ids[1] == 9, "progress id")
        check(body.variables.isRead == false, "progress sends false")
        return 200, Json.encode({
            data = {
                updateChapters = {
                    chapters = { { id = 9, lastPageRead = 1, lastReadAt = 250, isRead = false, pageCount = 2 } },
                },
            },
        }), {}
    end
    return 500, "", {}
end)

local ui_server = {
    base_url = "http://192.168.1.20:4567",
    auth_mode = "ui_login",
    username = "reader",
    password = "secret",
    access_token = "old",
    refresh_token = "refresh-1",
    access_expires_at = 5000,
}
local client = Client.new(ui_server, transport, { now = function() return 1000 end })
local about = client:about()
same(about.name, "Suwayomi", "about after refreshing a rejected token")
same(ui_server.access_token, refreshed, "refresh stores the new access token")
check(#calls >= 2, "rejected token is retried")

local opened = client:open_chapter(9)
same(opened.pages[1], "http://192.168.1.20:4567/api/v1/manga/4/chapter/1/page/0", "client strips updateProgress")
same(opened.pages[2], "https://cdn.example/p2.jpg", "client keeps cdn pages")
same(opened.server_progress.last_read_at, 100, "long timestamps may arrive as strings")
local pushed = client:push_progress({
    chapter_id = 9,
    last_page_read = 1,
    is_read = false,
})
same(pushed.last_page_read, 1, "push progress")

local simple = {
    base_url = "http://192.168.1.20:4567",
    auth_mode = "simple_login",
    username = "reader",
    password = "secret",
}
local simple_client = Client.new(simple, transport, { now = function() return 1000 end })
local simple_about = simple_client:connect()
same(simple.cookie, "JSESSIONID=abc", "simple login stores the session cookie")
same(simple_about.version, "2.2", "simple login can query about")
local saw_cookie = false
for i = 1, #calls do
    if calls[i].headers and calls[i].headers.Cookie == "JSESSIONID=abc" then
        saw_cookie = true
    end
end
check(saw_cookie, "later requests send the session cookie")

if failures == 0 then
    print("ok")
else
    io.stderr:write(failures, " failed\n")
    os.exit(1)
end
