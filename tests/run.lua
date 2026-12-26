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
local Precache = require("kosu.precache")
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
same(Images.rotation_angle(1200, 800, 600, 900), 90, "landscape page on portrait screen rotates")
same(Images.rotation_angle(800, 1200, 900, 600), 90, "portrait page on landscape screen rotates")
same(Images.rotation_angle(800, 1200, 600, 900), 0, "matching orientation stays upright")
same(Images.rotation_angle(1000, 1000, 600, 900), 0, "square page stays upright")
same(Images.rotation_angle(1200, 800, 1000, 1000), 0, "square screen leaves page upright")
same(Images.rotation_angle(nil, nil, 600, 900), 0, "unknown dimensions leave page upright")
dofile("tests/image_dimensions.lua")(same)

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
local unknown_pages = Progress.from_server({
    id = 9,
    lastPageRead = 4,
    lastReadAt = 10,
    isRead = false,
    pageCount = -1,
}, 4)
same(unknown_pages.page_count, -1, "unknown pageCount stays unknown")
same(unknown_pages.last_page_read, 4, "unknown pageCount keeps the page")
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
local saved_page = {
    chapter_id = 10,
    manga_id = 1,
    last_page_read = 2,
    page_count = 3,
    is_read = true,
    updated_at = 1790049694,
    synced_at = nil,
}
local close_index = Progress.retain_saved_page(saved_page, 0)
same(close_index, 2, "close does not replace a saved page with 0")
local closed = Progress.touch(saved_page, {
    chapter_id = 10,
    manga_id = 1,
}, close_index, 3, 1790049733)
same(closed.last_page_read, 2, "close does not write page 0 over the saved page")
local sync_action, sync_payload = Progress.reconcile(closed, {
    id = 10,
    lastPageRead = 0,
    lastReadAt = 1,
    isRead = true,
    pageCount = 3,
}, 1)
same(sync_action, "push", "sync still uploads the saved chapter")
same(sync_payload.last_page_read, 2, "sync does not upload page 0 over a newer local page")
Progress.apply_sync(sync_payload, { last_page_read = 0, is_read = true })
same(sync_payload.last_page_read, 2, "sync does not write page 0 back over the saved page")
check(not Progress.is_dirty(sync_payload), "the kept page is what gets marked synced")
same(Progress.retain_saved_page(nil, 0), 0, "a chapter opened at the first page stays on page 0")
local chapter_11 = Progress.touch(nil, {
    chapter_id = 11,
    manga_id = 1,
}, 0, 2, 1790049826)
same(chapter_11.last_page_read, 0, "page 0 is stored when nothing newer is saved")
local turned_back = Progress.touch(saved_page, {
    chapter_id = 10,
    manga_id = 1,
}, 0, 3, 60)
same(turned_back.last_page_read, 0, "a page turn to the first page is stored")
local index, is_read = Progress.from_koreader_page(10, 10)
same(index, 9, "koreader pages are 1-based")
check(is_read, "last koreader page marks the chapter read")
local continued = Progress.continue_from({
    a = { updated_at = 10, is_read = true },
    b = { updated_at = 5, is_read = false },
    c = { updated_at = 7, is_read = false },
})
same(continued.updated_at, 7, "continue prefers the newest unread chapter")
local continued_at = Progress.continue_target({
    a = { chapter_id = 1, updated_at = 10, is_read = true, last_page_read = 9, page_count = 10 },
    b = { chapter_id = 2, updated_at = 7, is_read = false, last_page_read = 4, page_count = 20 },
})
same(continued_at.record.chapter_id, 2, "continue stays on the unread chapter")
same(continued_at.index, 4, "continue resumes at the page last read")

-- Offline page turns stay on disk until a push succeeds.
local offline_chapters = {}
local offline_meta = {
    chapter_id = 9,
    manga_id = 4,
    manga_title = "One",
    chapter_title = "Mid",
}
local function visit(index, now)
    local record = Progress.touch(offline_chapters["9"], offline_meta, index, 12, now)
    offline_chapters["9"] = record
    return record
end
visit(1, 10)
visit(2, 11)
local offline_record = visit(4, 12)
check(Progress.is_dirty(offline_record), "offline page turns stay dirty")
same(offline_record.synced_at, nil, "offline page turns are not marked synced")
same(Progress.continue_target(offline_chapters).index, 4, "offline continue uses the last opened page")
local push_action, push_record = Progress.reconcile(offline_record, nil, 4)
same(push_action, "push", "offline progress is pushed when the server has no newer read")
same(push_record.last_page_read, 4, "push keeps the offline page")
check(Progress.is_dirty(push_record), "a failed push leaves the page dirty")
same(Progress.continue_target(offline_chapters).index, 4, "failed push does not move the continue page")
local older_action, older_record = Progress.reconcile(offline_record, {
    id = 9,
    lastPageRead = 0,
    lastReadAt = 1,
    isRead = false,
    pageCount = 12,
}, 4)
same(older_action, "push", "an older server page does not discard the offline page")
same(older_record.last_page_read, 4, "offline page wins over an older server page")
Progress.mark_synced(push_record)
check(not Progress.is_dirty(push_record), "a successful push clears the dirty flag")
same(push_record.last_page_read, 4, "sync does not reset the page")
local newer_server_action, newer_server = Progress.reconcile({
    chapter_id = 9,
    manga_id = 4,
    last_page_read = 5,
    page_count = 12,
    is_read = false,
    updated_at = 1003,
    synced_at = nil,
}, {
    id = 9,
    lastPageRead = 8,
    lastReadAt = 5000,
    isRead = false,
    pageCount = 12,
}, 4)
same(newer_server_action, "adopt", "a strictly newer server read is not overwritten")
same(newer_server.last_page_read, 8, "adopted server page is kept")
check(not Progress.is_dirty(newer_server), "adopted server progress is clean")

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
local grouped = Library.group_by_category({
    { id = 10, title = "A", category_ids = { 1 } },
    { id = 11, title = "B", category_ids = { 2, 1 } },
    { id = 12, title = "C", category_ids = {} },
    { id = 13, title = "D", category_ids = { 9 } },
}, {
    { id = 2, name = "Seinen", order = 2 },
    { id = 1, name = "Shonen", order = 1 },
    { id = 3, name = "Empty", order = 0 },
})
same(#grouped, 3, "empty categories are omitted and the rest stay")
same(grouped[1].name, "Shonen", "categories follow server order")
same(grouped[1].mangas[1].id, 10, "section keeps shelf order")
same(grouped[1].mangas[2].id, 11, "a shared title stays in the earlier category")
same(grouped[2].name, "Seinen", "later category follows")
same(grouped[2].mangas[1].id, 11, "a shared title is repeated in each category")
same(grouped[3].name, nil, "titles outside every category are a final section")
same(grouped[3].mangas[1].id, 12, "uncategorized keeps shelf order")
same(grouped[3].mangas[2].id, 13, "an unknown category id is uncategorized")
local grid = Library.cover_rows(grouped, 3)
same(grid[1].kind, "header", "a category starts with a header")
same(grid[1].text, "Shonen", "header uses the category name")
same(grid[2].kind, "covers", "covers follow the header")
same(#grid[2].tiles, 2, "a short category is one cover row")
same(grid[4].kind, "covers", "the next category has its own cover row")
local five = Library.cover_rows({
    { id = 1, name = "All", mangas = { 1, 2, 3, 4, 5 } },
}, 3)
same(#five, 3, "five covers are a header plus two rows")
same(#five[2].tiles, 3, "the first cover row fills the columns")
same(#five[3].tiles, 2, "the last cover row keeps the remainder")
same(Library.grid_columns(600), 2, "a narrow screen uses two columns")
same(Library.grid_columns(800), 3, "a medium screen uses three columns")
same(Library.grid_columns(1200), 4, "a wide screen uses four columns")
same(Library.choice_columns(759), 1, "a narrow chapter list is one column")
same(Library.choice_columns(760), 2, "chapter columns start at two on a medium screen")
same(Library.choice_columns(1200), 2, "chapters stay two columns where covers use four")
same(Library.choice_columns(1600), 2, "a wide chapter list stays at two columns")
local metrics = Library.grid_metrics(800, 700, {
    pad = 8,
    gap = 8,
    title_h = 22,
    header_h = 32,
    text_h = 46,
})
same(metrics.columns, 3, "metrics use the width's column count")
same(metrics.cell_w, 256, "cover cells share the row")
same(metrics.image_h, 192, "cover art shrinks so three rows fit")
same(metrics.row_h, 222, "a cover row includes the title")
local cover_pages = Library.pack_pages({ metrics.header_h, metrics.row_h, metrics.row_h, metrics.row_h, metrics.row_h }, 700)
same(#cover_pages[1], 4, "a header and three cover rows share the first page")
local section_pages = Library.pack_pages({ metrics.header_h, metrics.row_h, metrics.row_h, metrics.header_h, metrics.row_h }, 700, {
    [1] = true,
    [4] = true,
})
same(#section_pages[1], 3, "the next category header stays off the preceding page")
same(section_pages[2][1], 4, "a category header starts the next page")
same(section_pages[2][2], 5, "its first cover row follows on the same page")
local tall_section = Library.pack_pages({ 10, 10, 100 }, 40, { [2] = true })
same(#tall_section[1], 2, "an oversized cover row does not force an empty page")
same(tall_section[2][1], 3, "an oversized cover row remains visible")
local compact_metrics = Library.grid_metrics(800, 700, {
    pad = 8,
    gap = 8,
    row_gap = 4,
    title_h = 22,
    header_h = 32,
})
same(compact_metrics.gap, 8, "cover column spacing stays unchanged")
same(compact_metrics.row_gap, 4, "cover rows use the tighter vertical spacing")
same(compact_metrics.image_h, 196, "reduced row spacing leaves more room for cover art")
local pages = Library.pack_pages({ 10, 10, 10 }, 25)
same(#pages, 2, "rows flow onto the next page")
same(#pages[1], 2, "a page keeps the rows that fit")
same(pages[2][1], 3, "the overflow row starts the next page")
same(Library.pack_pages({ 100 }, 40)[1][1], 1, "a tall row is still shown")
same(#Library.pack_pages({}, 100)[1], 0, "an empty shelf is one blank page")
local choices = Library.choice_rows({ "a", "b", "c", "d", "e" }, 3)
same(#choices, 2, "chapter choices wrap to the next row")
same(choices[1].kind, "choices", "a chapter row is a choice grid")
same(#choices[1].tiles, 3, "a chapter row fills the columns")
same(#choices[2].tiles, 2, "the last chapter row keeps the remainder")
same(choices[2].tiles[1], "d", "chapter order is left to right")
same(#Library.choice_rows({}, 3), 0, "no chapters make no choice rows")
local choice_metrics = Library.choice_metrics(800, {
    pad = 8,
    gap = 8,
    text_h = 46,
    columns = 3,
})
same(choice_metrics.cell_w, 256, "choice cells share the row")
same(choice_metrics.row_h, 46, "a choice row stays one text line tall")
same(Library.choice_metrics(600, { text_h = 40 }).columns, 1, "choice columns follow the chapter list, not the cover grid")
local wide_choices = Library.choice_metrics(1200, {
    pad = 8,
    gap = 8,
    text_h = 46,
})
same(wide_choices.columns, 2, "a wide chapter list uses two columns")
same(wide_choices.cell_w, 588, "two chapter columns leave a wide cell")
same(Library.choice_metrics(800, { text_h = 40, row_h = 52 }).row_h, 52, "a chapter row can add a gap under the text")
local short_title, short_badge = Library.split_choice_widths(300, 40, 200, 8)
same(short_title, 40, "a short chapter name keeps its width")
same(short_badge, 200, "a short name does not ellipsize the status")
local long_title, long_badge = Library.split_choice_widths(300, 400, 50, 8)
same(long_badge, 50, "a short status stays whole beside a long title")
same(long_title, 242, "the title takes the room the status does not use")
local cramped_title, cramped_badge = Library.split_choice_widths(300, 400, 200, 8)
same(cramped_title, 180, "a long title keeps sixty percent when both overflow")
same(cramped_badge, 112, "status uses what the title floor leaves")
local only_title, only_badge = Library.split_choice_widths(300, 400, 0, 8)
same(only_title, 300, "no status gives the title the whole cell")
same(only_badge, 0, "no status has no badge width")
same(Library.toolbar_columns(4), 2, "four manga actions wrap to two columns")
same(Library.toolbar_columns(3), 3, "three manga actions stay on one row")
same(Library.toolbar_columns(2), 2, "two manga actions share one row")
same(Library.toolbar_columns(1), 1, "one manga action uses the full row")
local packed_actions = Library.button_rows({ "a", "b", "c", "d" }, 2)
same(#packed_actions, 2, "actions pack into a grid")
same(#packed_actions[1], 2, "the first action row is full")
same(packed_actions[2][2], "d", "the second action row keeps the last action")
same(#Library.button_rows({}, 2), 0, "no actions make no button rows")
local searchable = {
    { kind = "header", text = "Shonen" },
    { kind = "choices", tiles = {
        { text = "#1  One", callback = true },
        { text = "#2  Two", callback = true },
    } },
    { kind = "choices", tiles = {
        { text = "#10  Ten", callback = true },
        {},
    } },
    { text = "Loose", callback = true },
}
local found_index, found_tile = Library.find_labeled_item(searchable, "#2")
same(found_index, 2, "search finds a chapter inside a grid row")
same(found_tile, 2, "search reports which tile matched")
found_index, found_tile = Library.find_labeled_item(searchable, "ten", {
    start_index = 2,
    start_tile = 3,
})
same(found_index, 3, "search continues on the next row")
same(found_tile, 1, "search starts at the first tile of the next row")
found_index, found_tile = Library.find_labeled_item(searchable, "s", { goto_letter = true })
same(found_index, 1, "go to letter matches a header")
same(found_tile, 1, "a header is a single cell")
check(Library.find_labeled_item({ { kind = "choices", tiles = { {} } } }, "a") == nil,
    "a tile with no text is skipped")
check(Library.find_labeled_item(searchable, "%") == nil, "a search percent is not a Lua pattern")
local shortcut_rows = Library.shortcut_targets({ 1, 2, 3, 4 }, searchable)
same(#shortcut_rows, 4, "shortcuts skip the header and a tile with no callback")
same(shortcut_rows[1].index, 2, "the first shortcut is the first chapter")
same(shortcut_rows[1].tile, 1, "the first shortcut is the first tile")
same(shortcut_rows[2].tile, 2, "the next shortcut is the next tile in the row")
same(shortcut_rows[3].index, 3, "shortcuts continue on the next row")
same(shortcut_rows[4].index, 4, "a text row with a callback stays reachable")
local long_pages = {}
for i = 1, 40 do
    long_pages[i] = "page-" .. i
end
local streaming = Session.new({ pages = long_pages, index = 0 })
deep_same(Session.prefetch_indexes(streaming, 2), { 1, 2 }, "opening prefetches the next pages only")
same(Session.page_count(streaming), 40, "streaming keeps the rest of the chapter on the server")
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
local remembered = Settings.normalize({
    library = { sort = "last_read", unread_only = true },
    reader = { chapter_order = "asc" },
})
same(remembered.library.sort, "last_read", "library sort is remembered")
check(remembered.library.unread_only, "unread filter is remembered")
same(remembered.reader.chapter_order, "asc", "chapter order is remembered")
do
    local preferences = Settings.normalize(nil)
    Settings.add_server(preferences, { base_url = "http://first.example", auth_mode = "none" })
    Settings.add_server(preferences, { base_url = "http://second.example", auth_mode = "none" })
    preferences.library.sort = "unread"
    preferences.library.unread_only = true
    preferences.reader.direction = "ltr"
    preferences.reader.chapter_order = "asc"
    Settings.set_library_category(preferences, "s1", 7)
    Settings.set_library_category(preferences, "s2", 9)
    local serialized = assert(Persist.dump(preferences))
    local reopened = Settings.normalize(assert(Persist.load(serialized)))
    same(Settings.library_category(reopened, "s1"), 7, "first server category survives restart")
    same(Settings.library_category(reopened, "s2"), 9, "second server category survives restart")
    same(reopened.library.sort, "unread", "sort survives restart")
    check(reopened.library.unread_only, "unread filter survives restart")
    same(reopened.reader.direction, "ltr", "reading direction survives restart")
    same(reopened.reader.chapter_order, "asc", "chapter order survives restart")
    Settings.set_library_category(reopened, "s1", nil)
    local all_categories = Settings.normalize(assert(Persist.load(assert(Persist.dump(reopened)))))
    check(Settings.library_category(all_categories, "s1") == nil, "All category survives restart")
    same(Settings.library_category(all_categories, "s2"), 9, "All on one server keeps the other selection")
    Settings.delete_server(all_categories, "s2")
    check(Settings.library_category(all_categories, "s2") == nil, "deleting a server clears its category")
end
local forgotten = Settings.normalize({ library = { sort = "not-a-sort" } })
same(forgotten.library.sort, "title", "unknown sort falls back to title")
check(not forgotten.library.unread_only, "missing unread filter is off")
check(Settings.library_category(forgotten, "s1") == nil, "missing category defaults to All")
same(Settings.cycle_library_sort("title"), "title_desc", "sort cycles from title")
same(Settings.cycle_library_sort("last_read"), "title", "sort cycles back to title")
same(Settings.normalize(nil).library.sort, "title", "new settings remember a default sort")

local open_login = Settings.validate_login({
    base_url = " HTTP://192.168.1.20:4567/ ",
    auth_mode = "none",
})
same(open_login.base_url, "http://192.168.1.20:4567", "login url is normalized")
same(open_login.auth_mode, "none", "no-login mode is kept")
same(open_login.username, "", "no-login mode drops the username")
same(open_login.password, "", "no-login mode drops the password")
local ui_login = Settings.validate_login({
    base_url = "http://192.168.1.20:4567",
    auth_mode = "ui_login",
    username = " reader ",
    password = " secret ",
})
same(ui_login.username, "reader", "login username is trimmed")
same(ui_login.password, " secret ", "login password keeps surrounding spaces")
same(ui_login.name, "192.168.1.20:4567", "login name falls back to the host")
local _, missing_user = Settings.validate_login({
    base_url = "http://192.168.1.20:4567",
    auth_mode = "basic_auth",
    username = " ",
    password = "secret",
})
same(missing_user, "missing_username", "basic auth requires a username")
local _, missing_pass = Settings.validate_login({
    base_url = "http://192.168.1.20:4567",
    auth_mode = "simple_login",
    username = "reader",
    password = "",
})
same(missing_pass, "missing_password", "simple login requires a password")
local _, bad_mode = Settings.validate_login({
    base_url = "http://192.168.1.20:4567",
    auth_mode = "oauth",
    username = "reader",
    password = "secret",
})
same(bad_mode, "bad_auth_mode", "unknown login mode is rejected")
local _, bad_login_url = Settings.validate_login({
    base_url = "not a url",
    auth_mode = "none",
})
same(bad_login_url, "invalid_url", "login rejects a bad url")
check(Settings.login_needs_credentials("none") == false, "no-login mode has no credentials")
check(Settings.login_needs_credentials("ui_login"), "ui login needs credentials")
same(Settings.cycle_auth_mode("none"), "basic_auth", "login mode cycles from none")
same(Settings.cycle_auth_mode("simple_login"), "none", "login mode cycles back to none")
same(Settings.cycle_auth_mode("nope"), "none", "unknown login mode restarts the cycle")

local function only(dir)
    return function(path)
        return path == dir
    end
end
same(
    Paths.choose_cache_root({ "/mnt/us/koreader", "/home/reader", "/tmp" }, only("/mnt/us/koreader")),
    "/mnt/us/koreader/cache/kosu",
    "writable KOReader data dir is the cache parent"
)
same(
    Paths.choose_cache_root({ "/mnt/us/koreader/", "/tmp" }, only("/tmp")),
    "/tmp/cache/kosu",
    "missing data dir falls through to the next writable directory"
)
check(Paths.choose_cache_root({}, only("/tmp")) == nil, "no cache candidates")
check(Paths.choose_cache_root({ "/missing" }, function() return false end) == nil, "unwritable candidates are skipped")
deep_same(Paths.cache_data_dirs("/mnt/us/koreader", {
    HOME = "/home/reader",
    TMPDIR = "/var/tmp",
}), {
    "/mnt/us/koreader",
    "/home/reader",
    "/var/tmp",
}, "cache candidates prefer the KOReader data dir")
deep_same(Paths.cache_data_dirs("/mnt/us/koreader/", {
    HOME = "/mnt/us/koreader",
    TMPDIR = "",
}), {
    "/mnt/us/koreader",
    "/tmp",
}, "blank temp dir is /tmp and duplicates are skipped")
local probe_dir = "/tmp/kosu-cache-probe-" .. tostring(os.time())
os.execute('mkdir "' .. probe_dir .. '"')
check(Paths.directory_writable(probe_dir), "an existing directory can be a cache parent")
check(not Paths.directory_writable(probe_dir .. "/missing"), "a missing directory is not a cache parent")
same(
    Paths.choose_cache_root({ probe_dir .. "/missing", probe_dir }, Paths.directory_writable),
    probe_dir .. "/cache/kosu",
    "selection keeps cache/kosu inside the writable directory"
)
os.execute('rmdir "' .. probe_dir .. '"')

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
    if query:find("KosuChapterCount", 1, true) then
        return 200, Json.encode({
            data = { chapter = { id = body.variables.id, pageCount = 2 } },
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

local function count_queries(log, name)
    local count = 0
    for i = 1, #log do
        local body = log[i].body and Json.decode(log[i].body)
        local query = body and body.query or ""
        if query:find(name, 1, true) then
            count = count + 1
        end
    end
    return count
end

local unknown_calls = {}
local unknown_client = Client.new({
    base_url = "http://192.168.1.20:4567",
    auth_mode = "none",
}, function(req)
    unknown_calls[#unknown_calls + 1] = req
    local body = gql(req)
    local query = body.query or ""
    if query:find("KosuChapters", 1, true) then
        return 200, Json.encode({
            data = {
                manga = { id = 4, title = "One" },
                chapters = {
                    nodes = {
                        { id = 9, mangaId = 4, name = "Mid", sourceOrder = 1, pageCount = -1, lastPageRead = 0, isRead = false },
                    },
                },
            },
        }), {}
    end
    if query:find("KosuChapterCount", 1, true) then
        return 200, Json.encode({
            data = { chapter = { id = 9, pageCount = -1 } },
        }), {}
    end
    if query:find("KosuFetchPages", 1, true) then
        return 200, Json.encode({
            data = {
                fetchChapterPages = {
                    pages = { "/api/v1/manga/4/chapter/9/page/0" },
                    chapter = { id = 9, mangaId = 4, pageCount = 8, lastPageRead = 0, isRead = false },
                },
            },
        }), {}
    end
    if query:find("KosuUpdateProgress", 1, true) then
        check(body.variables.lastPageRead == 4, "progress keeps the page when the count was unknown")
        return 200, Json.encode({
            data = {
                updateChapters = {
                    chapters = { { id = 9, lastPageRead = 4, lastReadAt = 20, isRead = false, pageCount = 8 } },
                },
            },
        }), {}
    end
    return 500, "", {}
end, { now = function() return 1 end })
local listed = unknown_client:chapters(4)
same(listed.chapters[1].page_count, -1, "chapter list keeps an unknown pageCount")
local fetched_first = unknown_client:push_progress({
    chapter_id = 9,
    last_page_read = 4,
    is_read = false,
    page_count = -1,
})
same(fetched_first.last_page_read, 4, "push after fetching pages keeps the page")
same(fetched_first.page_count, 8, "push reports the fetched pageCount")
local push_order = {}
for i = 1, #unknown_calls do
    local body = unknown_calls[i].body and Json.decode(unknown_calls[i].body)
    local query = body and body.query or ""
    if query:find("KosuChapterCount", 1, true) then
        push_order[#push_order + 1] = "count"
    elseif query:find("KosuFetchPages", 1, true) then
        push_order[#push_order + 1] = "fetch"
    elseif query:find("KosuUpdateProgress", 1, true) then
        push_order[#push_order + 1] = "update"
    end
end
deep_same(push_order, { "count", "fetch", "update" }, "unknown pageCount is fetched before updateChapters")

local known_calls = {}
local known_client = Client.new({
    base_url = "http://192.168.1.20:4567",
    auth_mode = "none",
}, function(req)
    known_calls[#known_calls + 1] = req
    local query = (gql(req).query) or ""
    if query:find("KosuChapterCount", 1, true) then
        return 200, Json.encode({
            data = { chapter = { id = 9, pageCount = 8 } },
        }), {}
    end
    if query:find("KosuUpdateProgress", 1, true) then
        return 200, Json.encode({
            data = {
                updateChapters = {
                    chapters = { { id = 9, lastPageRead = 4, lastReadAt = 20, isRead = false, pageCount = -1 } },
                },
            },
        }), {}
    end
    return 500, "", {}
end, { now = function() return 1 end })
local echoed = known_client:push_progress({
    chapter_id = 9,
    last_page_read = 4,
    is_read = false,
})
same(echoed.page_count, -1, "a negative pageCount from updateChapters stays unknown")
same(count_queries(known_calls, "KosuFetchPages"), 0, "a known pageCount skips fetchChapterPages")

local stale_access = b64url('{"alg":"none"}') .. "." .. b64url('{"exp":9000}') .. ".sig"
local download_order = {}
local download_server = {
    base_url = "http://192.168.1.20:4567",
    auth_mode = "ui_login",
    access_token = "stale",
    refresh_token = "refresh-1",
    access_expires_at = 1000,
}
local download_client = Client.new(download_server, function(req)
    local query = (gql(req).query) or ""
    if query:find("KosuRefresh", 1, true) then
        download_order[#download_order + 1] = "refresh"
        check(req.headers.Authorization == nil, "download refresh omits the stale bearer")
        return 200, Json.encode({ data = { refreshToken = { accessToken = stale_access } } }), {}
    end
    return 500, "", {}
end, { now = function() return 1000 end })
local download_headers
local downloaded = download_client:download(
    "http://192.168.1.20:4567/api/v1/manga/4/thumbnail",
    function(headers)
        download_order[#download_order + 1] = "download"
        download_headers = headers
        return true, { ["content-type"] = "image/jpeg" }
    end
)
check(downloaded, "download runs after the token refresh")
same(download_headers.Authorization, "Bearer " .. stale_access, "download uses the refreshed bearer")
deep_same(download_order, { "refresh", "download" }, "ui_login is refreshed before a download")

local simple_download_calls = 0
local simple_login_calls = 0
local simple_download_server = {
    base_url = "http://192.168.1.20:4567",
    auth_mode = "simple_login",
    username = "reader",
    password = "secret",
    cookie = "JSESSIONID=dead",
}
local simple_download_client = Client.new(simple_download_server, function(req)
    if req.url:find("login.html", 1, true) then
        simple_login_calls = simple_login_calls + 1
        return 303, "", { ["Set-Cookie"] = "JSESSIONID=live; Path=/; HttpOnly" }
    end
    local query = (gql(req).query) or ""
    if query:find("KosuAbout", 1, true) then
        if req.headers.Cookie == "JSESSIONID=dead" then
            return 401, "", {}
        end
        return 200, Json.encode({
            data = { aboutServer = { name = "Suwayomi", version = "2.2", revision = "abc" } },
        }), {}
    end
    return 500, "", {}
end, { now = function() return 1000 end })
local relogged = simple_download_client:about()
same(relogged.version, "2.2", "a dead simple_login session is retried once")
same(simple_login_calls, 1, "simple_login retries a dead session one time")
same(simple_download_server.cookie, "JSESSIONID=live", "the retried session cookie is stored")
simple_download_server.cookie = "JSESSIONID=dead"
local page_ok = simple_download_client:download(
    "http://192.168.1.20:4567/api/v1/manga/4/chapter/9/page/0",
    function(headers)
        simple_download_calls = simple_download_calls + 1
        if headers.Cookie == "JSESSIONID=dead" then
            return nil, "http", "401"
        end
        return true, {}
    end
)
check(page_ok, "a page download succeeds after simple_login")
same(simple_download_calls, 2, "the page download is retried once")
same(simple_login_calls, 2, "the dead download session logs in once more")

do
    -- Suwayomi 2.4 rejects Basic credentials under /api/ with 404 and keeps the
    -- WWW-Authenticate challenge.
    local challenge = { ["www-authenticate"] = "Basic" }
    check(Auth.rejected(401, {}), "401 is a rejection")
    check(Auth.rejected(404, challenge), "a challenged 404 is a rejection")
    check(not Auth.rejected(404, {}), "a plain 404 is not a rejection")
    check(not Auth.rejected(200, nil), "200 without headers is not a rejection")

    local basic_server = {
        base_url = "http://192.168.1.20:4567",
        auth_mode = "basic_auth",
        username = "reader",
        password = "wrong",
    }
    local basic_client = Client.new(basic_server, function()
        return 404, "Not Found", challenge
    end)
    local _, basic_err = basic_client:about()
    same(basic_err, "unauthorized", "a challenged 404 reports rejected credentials")
    local _, missing_err, missing_detail = Client.new(basic_server, function()
        return 404, "Not Found", {}
    end):about()
    same(missing_err, "http", "a plain 404 stays an http error")
    same(missing_detail, "404", "the plain 404 keeps its status")

    local _, basic_dl_err = basic_client:download(
        "http://192.168.1.20:4567/api/v1/manga/4/thumbnail",
        function()
            return nil, "http", "404", challenge
        end
    )
    same(basic_dl_err, "unauthorized", "a challenged 404 download reports rejected credentials")
    local _, source_err = basic_client:download(
        "http://192.168.1.20:4567/api/v1/manga/4/chapter/1/page/0",
        function()
            return nil, "http", "424", {}
        end
    )
    same(source_err, "source_failed", "a 424 page is a source failure")
    local _, cdn_err, cdn_detail = basic_client:download(
        "https://cdn.example/p2.jpg",
        function()
            return nil, "http", "401", challenge
        end
    )
    same(cdn_err, "http", "a CDN rejection is not a dead server login")
    same(cdn_detail, "401", "the CDN status is kept")

    -- Suwayomi 2.4 puts the Java stack trace in the GraphQL message.
    local trace = "Exception while fetching data (/fetchChapterPages) : Refresh the chapter list.\r\n\r\n"
        .. "java.lang.IllegalStateException: Refresh the chapter list.\n\tat suwayomi.Chapter(Chapter.kt:1)\n"
    same(Client.error_reason(trace), "Refresh the chapter list.", "the stack trace is dropped from a GraphQL error")
    same(Client.error_reason("Plain reason"), "Plain reason", "a short GraphQL error is kept")
    same(Client.error_reason(nil), "graphql", "a missing GraphQL message falls back")
    local _, trace_err, trace_detail = Client.new(basic_server, function()
        return 200, Json.encode({ errors = { { message = trace } } }), {}
    end):open_chapter(98)
    same(trace_err, "graphql", "a source error stays a GraphQL error")
    same(trace_detail, "Refresh the chapter list.", "the GraphQL error detail is the reason")

    local ui_wrong = {
        base_url = "http://192.168.1.20:4567",
        auth_mode = "ui_login",
        username = "reader",
        password = "wrong",
    }
    local _, login_err = Client.new(ui_wrong, function()
        return 200, Json.encode({
            errors = { { message = "Exception while fetching data (/login) : Incorrect username or password.\r\n\r\njava.lang.Exception: Incorrect username or password.\n\tat x" } },
        }), {}
    end):connect()
    same(login_err, "unauthorized", "a refused ui_login reports rejected credentials")

    -- A wrong simple_login password renders the form again with 200 and an
    -- anonymous session cookie.
    local simple_wrong = {
        base_url = "http://192.168.1.20:4567",
        auth_mode = "simple_login",
        username = "reader",
        password = "wrong",
    }
    local _, simple_err, simple_detail = Client.new(simple_wrong, function(req)
        if req.url:find("login.html", 1, true) then
            return 200, "<html>", { ["Set-Cookie"] = "JSESSIONID=anon; Path=/; HttpOnly" }
        end
        return 500, "", {}
    end):connect()
    same(simple_err, "simple_login_failed", "a 200 login page is not a session")
    same(simple_detail, "200", "the refused login keeps its status")
    check(simple_wrong.cookie == nil, "the anonymous cookie is not stored")
end

-- Shelf sort, unread filter, covers, continue page, offline open, pre-cache.
local shelf_mangas = {
    { id = 1, title = "Beta", unread = 0 },
    { id = 2, title = "Alpha", unread = 3 },
    { id = 3, title = "Gamma", unread = 1, last_read_at = 50 },
}
local by_title = Library.sort_mangas(shelf_mangas, "title")
same(by_title[1].title, "Alpha", "title sort is A-Z")
same(by_title[3].title, "Gamma", "title sort orders the rest")
local by_title_desc = Library.sort_mangas(shelf_mangas, "title_desc")
same(by_title_desc[1].title, "Gamma", "reverse title sort")
local by_unread = Library.sort_mangas(shelf_mangas, "unread")
same(by_unread[1].id, 2, "unread sort puts the largest count first")
same(by_unread[3].id, 1, "zero unread sorts last")
local shelf_progress = {
    ["9"] = {
        chapter_id = 9,
        manga_id = 1,
        is_read = false,
        last_page_read = 2,
        updated_at = 80,
        page_count = 10,
    },
}
local by_recent = Library.sort_mangas(shelf_mangas, "last_read", shelf_progress)
same(by_recent[1].id, 1, "last-read sort uses local progress time")
local unread_shelf = Library.prepare_shelf(shelf_mangas, {
    unread_only = true,
    sort = "title",
    progress = shelf_progress,
})
same(#unread_shelf, 3, "local in-progress manga stays in the unread filter")
same(unread_shelf[1].title, "Alpha", "unread filter still applies the remembered sort")
local finished_chapters = {
    { id = 9, is_read = true, last_read_at = 10, last_page_read = 9, page_count = 10 },
}
check(not Library.manga_is_unread(
    { id = 2, unread = 3 },
    finished_chapters,
    { ["9"] = { manga_id = 2, is_read = true, updated_at = 11, last_page_read = 9, page_count = 10 } }
), "a fully read chapter list leaves the unread filter")
local cover_rows = Library.decorate_covers(shelf_mangas, function(id)
    if id == 2 then
        return "/covers/2.jpg"
    end
end)
same(cover_rows[1].cover_file, nil, "missing cover keeps the text row")
same(cover_rows[1].manga.title, "Beta", "text row keeps the title")
same(cover_rows[2].cover_file, "/covers/2.jpg", "known cover file is attached")
local missing_covers = Library.missing_cover_ids(shelf_mangas, function(id)
    return id == 2
end)
same(#missing_covers, 2, "only missing covers are fetched")
same(missing_covers[1], 1, "missing cover ids follow shelf order")

local resume = Library.resume_for_manga({
    { id = 1, source_order = 1, is_read = true, last_page_read = 10, last_read_at = 10, page_count = 11 },
    { id = 2, source_order = 2, is_read = false, last_page_read = 4, last_read_at = 20, page_count = 20 },
    { id = 3, source_order = 3, is_read = false, last_page_read = 0, last_read_at = 0, page_count = 15 },
}, {})
same(resume.chapter.id, 2, "manga continue picks the chapter in progress")
same(resume.index, 4, "manga continue uses the page last read")
local resume_local = Library.resume_for_manga({
    { id = 2, source_order = 1, is_read = false, last_page_read = 1, last_read_at = 10, page_count = 20 },
}, {
    ["2"] = {
        chapter_id = 2,
        manga_id = 1,
        is_read = false,
        last_page_read = 6,
        updated_at = 50,
        page_count = 20,
    },
})
same(resume_local.index, 6, "newer local page wins over the server chapter")
same(Library.session_index(6, { last_page_read = 0, page_count = 20 }, 20), 6, "explicit continue page is kept")
same(Library.session_index(nil, { last_page_read = 6, page_count = 20 }, 20), 6, "merged progress supplies the page")
same(Library.session_index(nil, nil, 20), 0, "unknown progress starts at the first page")
same(Library.session_index(0, { last_page_read = 2, page_count = 3 }, 3), 2, "opening at page 0 keeps a saved later page")
same(Library.session_index(nil, { last_page_read = 2, page_count = 3 }, 3, true), 0,
    "turning into the next chapter starts at its first page even with saved progress")
same(Library.session_index(0, nil, 2), 0, "a new chapter still opens at page 0")
same(Library.session_index(0, { last_page_read = 0, page_count = 2 }, 2), 0, "a saved first page still opens at page 0")
same(Library.chapter_badge(
    { is_read = false, last_page_read = 1, last_read_at = 3 },
    nil
), "started", "a started chapter is marked")
same(Library.chapter_badge(
    { is_read = false, last_page_read = 0, last_read_at = 9, page_count = 20 },
    nil
), "started", "page 0 counts as started")
same(Library.chapter_badge(
    { is_read = false, last_page_read = 5, last_read_at = 1, page_count = 20 },
    { is_read = false, last_page_read = 0, updated_at = 9, page_count = 20 }
), "started", "a local open of page 0 counts as started")
check(Library.chapter_badge(
    { is_read = false, last_page_read = 0, last_read_at = 0, page_count = 20 },
    nil
) == nil, "a chapter that was never opened is not started")
local server_resume = Library.server_continue({
    {
        id = 4,
        title = "One",
        last_read_chapter_id = 9,
        last_read_page = 5,
        last_read_at = 40,
        last_read_name = "Mid",
        last_read_finished = false,
    },
})
same(server_resume.index, 5, "server continue uses lastPageRead")
same(server_resume.chapter_id, 9, "server continue uses the last read chapter")
local server_next = Library.server_continue({
    {
        id = 4,
        title = "One",
        last_read_chapter_id = 9,
        last_read_page = 11,
        last_read_at = 40,
        last_read_finished = true,
        first_unread_chapter_id = 10,
        first_unread_name = "Next",
    },
})
same(server_next.chapter_id, 10, "a finished chapter continues into the next unread one")
same(server_next.index, 0, "the next unread chapter starts at its first page")
local global_continue = Library.continue_target(offline_chapters, {
    {
        id = 8,
        title = "Other",
        last_read_chapter_id = 3,
        last_read_page = 1,
        last_read_at = 1,
    },
})
same(global_continue.source, "local", "local progress wins continue over the library payload")
same(global_continue.index, 4, "global continue keeps the offline page")
local newer_server_continue = Library.continue_target({
    ["9"] = {
        chapter_id = 9,
        manga_id = 4,
        manga_title = "One",
        chapter_title = "Old",
        last_page_read = 2,
        page_count = 20,
        is_read = false,
        updated_at = 10,
    },
}, {
    {
        id = 4,
        title = "One",
        last_read_chapter_id = 9,
        last_read_page = 8,
        last_read_at = 50,
        last_read_name = "Mid",
        last_read_finished = false,
    },
})
same(newer_server_continue.source, "server", "a strictly newer server read wins continue")
same(newer_server_continue.index, 8, "continue uses the newer server page")
same(newer_server_continue.chapter_id, 9, "continue stays on the newer server chapter")
local finished_local = Library.continue_target({
    ["9"] = {
        chapter_id = 9,
        manga_id = 4,
        manga_title = "One",
        chapter_title = "Done",
        last_page_read = 11,
        page_count = 12,
        is_read = true,
        updated_at = 80,
    },
}, {
    {
        id = 4,
        title = "One",
        last_read_chapter_id = 9,
        last_read_page = 11,
        last_read_at = 40,
        last_read_finished = true,
        first_unread_chapter_id = 10,
        first_unread_name = "Next",
    },
})
same(finished_local.source, "local", "a newer finished local chapter still wins the timestamp")
same(finished_local.chapter_id, 10, "a finished local chapter continues into the next unread one")
same(finished_local.index, 0, "that next chapter starts at the first page")
local tied = Library.continue_target({
    ["9"] = {
        chapter_id = 9,
        manga_id = 4,
        last_page_read = 4,
        page_count = 12,
        is_read = false,
        updated_at = 40,
    },
}, {
    {
        id = 4,
        title = "One",
        last_read_chapter_id = 9,
        last_read_page = 8,
        last_read_at = 40,
        last_read_finished = false,
    },
})
same(tied.source, "local", "an equal server clock keeps the local page")
same(tied.index, 4, "an equal server clock does not replace the local page")
local after_finished = Library.next_unread({
    { id = 9, source_order = 1, is_read = true, last_read_at = 10, page_count = 12 },
    { id = 10, source_order = 2, is_read = true, last_read_at = 20, page_count = 8 },
    { id = 11, source_order = 3, is_read = false, last_read_at = 0, page_count = 8 },
}, 9, {})
same(after_finished.id, 11, "continue skips finished chapters for the next unread one")
local fresh_snapshot = Library.server_snapshot({
    chapter_id = 9,
    page_count = 12,
}, {
    ["4"] = {
        { id = 9, last_page_read = 1, last_read_at = 10, is_read = false, page_count = 12 },
    },
}, {
    {
        last_read_chapter_id = 9,
        last_read_page = 8,
        last_read_at = 50,
        last_read_finished = false,
    },
})
same(fresh_snapshot.last_page_read, 8, "library last-read wins over a stale chapter row")
local stale_library = Library.server_snapshot({
    chapter_id = 9,
    page_count = 12,
}, {
    ["4"] = {
        { id = 9, last_page_read = 6, last_read_at = 80, is_read = false, page_count = 12 },
    },
}, {
    {
        last_read_chapter_id = 9,
        last_read_page = 1,
        last_read_at = 10,
        last_read_finished = false,
    },
})
same(stale_library.last_page_read, 6, "a newer chapter row wins over an older library read")
local adopted_action, adopted_page = Progress.reconcile({
    chapter_id = 9,
    manga_id = 4,
    last_page_read = 4,
    page_count = 12,
    is_read = false,
    updated_at = 12,
    synced_at = nil,
}, fresh_snapshot, 4)
same(adopted_action, "adopt", "sync adopts the newer library page instead of uploading")
same(adopted_page.last_page_read, 8, "the adopted page is the library page")
local hinted = Library.apply_server_read({
    id = 9,
    name = "Mid",
    last_page_read = 0,
    last_read_at = 0,
    is_read = false,
    page_count = 12,
}, fresh_snapshot)
same(hinted.name, "Mid", "a server hint keeps the chapter name")
same(hinted.last_page_read, 8, "a cached chapter picks up the newer server page")
same(Library.apply_server_read(hinted, {
    last_page_read = 1,
    last_read_at = 10,
    is_read = false,
}).last_page_read, 8, "an older server hint does not move the page")

same(Library.open_plan(true, true), "cache", "a manifest skips the network even when online")
same(Library.open_plan(true, false), "cache", "a manifest opens offline")
same(Library.open_plan(false, true), "fetch", "missing pages are fetched online")
same(Library.open_plan(false, false), "unavailable", "offline without a manifest cannot open")
local manifest = {
    chapter_id = 9,
    manga_id = 4,
    chapter_title = "Mid",
    source_order = 2,
    page_count = 3,
    pages = { { url = "a" }, { url = "b" }, { url = "c" } },
}
check(Library.has_manifest(manifest), "manifest with pages is usable offline")
local index_doc = Library.add_index_entry(nil, Library.index_entry_from_manifest(manifest))
local indexed = Library.chapters_from_index(index_doc, 4)
same(indexed[1].id, 9, "chapter index finds the cached chapter")
local saved_chapters = { { id = 1, name = "One", source_order = 1, manga_id = 4 } }
local opened_offline = Library.merge_chapters(saved_chapters, indexed)
same(#opened_offline, 2, "saved chapters plus manifests are one list")
same(opened_offline[1].id, 1, "saved chapter order is kept")
same(Library.chapters_from_manifests({
    manifest,
    { chapter_id = 8, manga_id = 9, pages = { { url = "z" } } },
}, 4)[1].id, 9, "disk manifests are filtered by manga")
local stored = Library.store_page(nil, {
    mangas = { { id = 4, title = "One" } },
    categories = {},
    has_next = false,
    offset = 0,
}, false, 10)
stored = Library.store_chapters(stored, 4, indexed)
local refreshed = Library.store_page(stored, {
    mangas = { { id = 4, title = "One" }, { id = 5, title = "Two" } },
    has_next = true,
    offset = 0,
}, false, 11)
same(refreshed.chapter_lists["4"][1].id, 9, "refresh keeps saved chapter lists")
same(#refreshed.mangas, 2, "refresh replaces the manga page")
local appended = Library.store_page(refreshed, {
    mangas = { { id = 6, title = "Three" } },
    has_next = false,
    offset = 50,
}, true, 12)
same(#appended.mangas, 3, "more manga appends a page")
same(appended.chapter_lists["4"][1].id, 9, "append keeps saved chapter lists")

-- A saved shelf stays whole while later pages arrive. The title that sorts
-- past the first page is how World's End Harem was missing from Kobo.
local kobo = { { id = 1, name = "Kobo", order = 1 } }
local fill = Library.begin_fill({
    { id = 441, title = "One Piece", category_ids = { 1 } },
    { id = 6703, title = "Berserk", category_ids = { 1 } },
})
local first_page = Library.accept_fill_page(fill, {
    mangas = {
        { id = 441, title = "One Piece", category_ids = { 1 } },
        { id = 6703, title = "Berserk", category_ids = { 1 } },
    },
    has_next = true,
    categories = kobo,
})
same(#first_page.mangas, 2, "the first page does not shrink the saved shelf")
same(first_page.has_next, true, "a partial server page still has more")
same(first_page.offset, 2, "the next offset counts server rows")
local filled = Library.accept_fill_page(fill, {
    mangas = { { id = 19615, title = "World's End Harem", category_ids = { 1 } } },
    has_next = false,
    categories = kobo,
})
same(#filled.mangas, 3, "the last page adds the title past the first page")
same(filled.has_next, false, "the finished walk has no more pages")
same(filled.mangas[3].id, 19615, "the late title is the one the server just sent")
local kobo_section = Library.group_by_category(filled.mangas, kobo)
same(kobo_section[1].mangas[3].title, "World's End Harem", "the late title lands in its category")

local refreshing = Library.begin_fill({
    { id = 1, title = "Old", category_ids = { 1 } },
    { id = 2, title = "Later", category_ids = { 1 } },
})
local refreshed_page = Library.accept_fill_page(refreshing, {
    mangas = { { id = 1, title = "New", category_ids = { 1 } } },
    has_next = true,
})
same(refreshed_page.mangas[1].title, "New", "a server page replaces the saved copy of that title")
same(refreshed_page.mangas[2].title, "Later", "a saved title the page did not include stays until the walk ends")
local removed = Library.accept_fill_page(refreshing, {
    mangas = {},
    has_next = false,
})
same(#removed.mangas, 1, "a finished walk drops a title the server no longer has")
same(removed.mangas[1].id, 1, "the finished walk keeps the server title")

local stalled = Library.begin_fill({ { id = 2, title = "Kept" } })
Library.accept_fill_page(stalled, {
    mangas = { { id = 1, title = "Alpha" } },
    has_next = true,
})
local repeated = Library.accept_fill_page(stalled, {
    mangas = { { id = 1, title = "Alpha" } },
    has_next = true,
})
check(stalled.stalled, "a page that adds nothing stops the walk")
same(repeated.offset, 1, "a repeated page does not skip the next offset")
same(#repeated.mangas, 2, "a stalled walk keeps saved titles")
same(repeated.has_next, true, "a stalled walk can be asked to continue")

local capped = Library.begin_fill({ { id = 9, title = "Kept" } })
capped.page_limit = 1
local limited = Library.accept_fill_page(capped, {
    mangas = { { id = 1, title = "Alpha" } },
    has_next = true,
})
check(capped.stalled, "the page cap stops a walk that never ends")
same(#limited.mangas, 2, "the page cap keeps saved titles")
same(limited.offset, 1, "the page cap still advances past the page it accepted")

local cleared = Library.accept_fill_page(Library.begin_fill({
    { id = 4, title = "Gone" },
}), {
    mangas = {},
    has_next = false,
})
same(#cleared.mangas, 0, "an empty server library clears the saved shelf")
same(Library.fill_offset(nil), 0, "a missing fill has no offset")
same(Paths.chapter_index("/data/cache/kosu", "s1"), "/data/cache/kosu/pages/s1/chapters.lua", "chapter index path")

local precache_chapters = {
    { id = 1, is_read = true, name = "One" },
    { id = 2, is_read = false, name = "Two" },
    { id = 3, is_read = false, name = "Three" },
}
same(#Precache.select(precache_chapters, { mode = "all" }), 3, "pre-cache can take every chapter")
local unread_download = Precache.select(precache_chapters, { mode = "unread" })
same(#unread_download, 2, "pre-cache can take unread chapters")
same(unread_download[1].id, 2, "unread pre-cache skips finished chapters")
local selected_download = Precache.select(precache_chapters, { mode = "selected", ids = { [3] = true } })
same(#selected_download, 1, "pre-cache honors the selection")
same(selected_download[1].id, 3, "pre-cache selection keeps the chosen chapter")
deep_same(Precache.missing_page_indexes(4, function(index)
    return index == 0 or index == 2
end), { 1, 3 }, "pre-cache skips pages already on disk")
check(Precache.is_complete({
    pages = { { file = "0000.jpg" }, { file = "0001.jpg" } },
}, function()
    return true
end), "complete cache has no missing pages")
check(not Precache.is_complete({
    pages = { { file = "0000.jpg" }, {} },
}, function(index)
    return index == 0
end), "a missing page is not a complete cache")

local lib_client = Client.new({
    base_url = "http://192.168.1.20:4567",
    auth_mode = "none",
}, function()
    return 200, Json.encode({
        data = {
            categories = { nodes = {} },
            mangas = {
                nodes = {
                    {
                        id = 4,
                        title = "One",
                        unreadCount = 2,
                        categories = { nodes = {} },
                        lastReadChapter = {
                            id = 9,
                            name = "Mid",
                            chapterNumber = 3,
                            lastPageRead = 5,
                            lastReadAt = "40",
                            isRead = false,
                        },
                        firstUnreadChapter = { id = 9, name = "Mid", chapterNumber = 3 },
                    },
                },
                pageInfo = { hasNextPage = false },
                totalCount = 1,
            },
        },
    }), {}
end, { now = function() return 1 end })
local library_page = lib_client:library(0)
same(library_page.mangas[1].last_read_page, 5, "library keeps lastPageRead for continue")
same(library_page.mangas[1].last_read_at, 40, "library keeps lastReadAt")
same(library_page.mangas[1].last_read_chapter_id, 9, "library keeps the continue chapter")
check(not library_page.mangas[1].last_read_finished, "in-progress chapter is not finished")

-- Leaving the reader and leaving Kosu
dofile("tests/exit.lua")(check, same)

-- Automatic cache eviction keeps explicit offline saves.
dofile("tests/cache.lua")(check, same)
dofile("tests/storage_cache.lua")(check, same)

-- Reader overlay bar. Geometry only; the widgets need KOReader.
dofile("tests/reader_bar.lua")(check, same)

-- Page and cover ImageWidgets must skip KOReader's 8 MiB icon cache.
dofile("tests/image_widget.lua")(check)

-- Long color chapters must advance and free each decoded page.
dofile("tests/reader_pages.lua")(check, same)

-- Plugin directory layout used by KOReader, Storefront, and the App Store
dofile("tests/layout.lua")(check, same)

-- Suwayomi HTTP timeouts and the LuaSec redirect rule. Stubs KOReader modules.
dofile("tests/http.lua")(check, same)

-- Category picker persistence with a small stand-in for KOReader widgets.
dofile("tests/app_settings.lua")(check, same)

-- Source browsing and category assignment.
dofile("tests/source_browse.lua")(check, same)

if failures == 0 then
    print("ok")
else
    io.stderr:write(failures, " failed\n")
    os.exit(1)
end
