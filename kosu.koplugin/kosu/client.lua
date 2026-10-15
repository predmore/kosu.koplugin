--[[--
Suwayomi GraphQL client.

`transport(request) -> status, body, headers` is injected. `status == nil`
means the network failed and `body` is the error text. Tests pass a fake
transport; on device `kosu.http` is the transport.
]]

local Auth = require("kosu.auth")
local Images = require("kosu.images")
local Json = require("kosu.json")
local Queries = require("kosu.queries")
local Url = require("kosu.url")

local Client = {}
Client.__index = Client

Client.PAGE_SIZE = 50

local function positive(value)
    local number = tonumber(value)
    if number and number > 0 then
        return number
    end
end

-- Suwayomi's pageCount is -1 until fetchChapterPages. That means unknown.
-- Storing 0 hides it, and updateChapters then clamps lastPageRead to 0.
local function page_count_of(value)
    local number = tonumber(value)
    if number == nil then
        return 0
    end
    return number
end

local function map_chapter(node)
    if type(node) ~= "table" or not node.id then
        return nil
    end
    return {
        id = node.id,
        manga_id = node.mangaId,
        name = node.name or "",
        chapter_number = tonumber(node.chapterNumber),
        source_order = tonumber(node.sourceOrder) or 0,
        page_count = page_count_of(node.pageCount),
        last_page_read = tonumber(node.lastPageRead) or 0,
        last_read_at = tonumber(node.lastReadAt) or 0,
        is_read = node.isRead and true or false,
        is_downloaded = node.isDownloaded and true or false,
        scanlator = node.scanlator,
    }
end

local function map_chapters(nodes)
    local chapters = {}
    for i = 1, #(nodes or {}) do
        local chapter = map_chapter(nodes[i])
        if chapter then
            chapters[#chapters + 1] = chapter
        end
    end
    return chapters
end

local function map_manga(node)
    if type(node) ~= "table" or not node.id then
        return nil
    end
    local category_ids = {}
    local categories = node.categories and node.categories.nodes or {}
    for i = 1, #categories do
        if categories[i].id then
            category_ids[#category_ids + 1] = categories[i].id
        end
    end
    local last_read = node.lastReadChapter
    local first_unread = node.firstUnreadChapter
    return {
        id = node.id,
        title = node.title or "",
        in_library = node.inLibrary and true or false,
        author = node.author or "",
        status = node.status or "",
        unread = tonumber(node.unreadCount) or 0,
        category_ids = category_ids,
        last_read_chapter_id = last_read and last_read.id or nil,
        last_read_page = last_read and (tonumber(last_read.lastPageRead) or 0) or nil,
        last_read_at = last_read and (tonumber(last_read.lastReadAt) or 0) or nil,
        last_read_finished = last_read and last_read.isRead and true or false,
        last_read_name = last_read and (last_read.name or "") or nil,
        last_read_number = last_read and tonumber(last_read.chapterNumber) or nil,
        first_unread_chapter_id = first_unread and first_unread.id or nil,
        first_unread_name = first_unread and (first_unread.name or "") or nil,
        first_unread_number = first_unread and tonumber(first_unread.chapterNumber) or nil,
    }
end

local function map_categories(nodes)
    local categories = {}
    for i = 1, #(nodes or {}) do
        local node = nodes[i]
        categories[#categories + 1] = {
            id = node.id,
            name = node.name or "",
            order = tonumber(node.order) or 0,
            default = node.default and true or false,
        }
    end
    return categories
end

function Client.new(server, transport, opts)
    opts = opts or {}
    return setmetatable({
        server = server,
        transport = transport,
        encode = opts.encode or Json.encode,
        decode = opts.decode or Json.decode,
        now = opts.now or os.time,
        on_auth = opts.on_auth,
    }, Client)
end

function Client:_remember_auth()
    if self.on_auth then
        self.on_auth(self.server)
    end
end

function Client:_post(url, body, headers, redirect)
    return self.transport({
        url = url,
        method = "POST",
        headers = headers,
        body = body,
        redirect = redirect,
    })
end

local function unauthorized_message(message)
    if type(message) ~= "string" then
        return false
    end
    local lower = message:lower()
    return lower:find("unauthorized", 1, true) ~= nil
        or lower:find("unauthenticated", 1, true) ~= nil
        or lower:find("incorrect username or password", 1, true) ~= nil
end

-- Suwayomi 2.4 sends the whole Java exception as the message:
-- "Exception while fetching data (/login) : Incorrect username or password.\r\n\r\njava.lang...".
-- Keep the reason, so it fits in a dialog.
function Client.error_reason(message)
    if type(message) ~= "string" then
        return "graphql"
    end
    local reason = message:match("^[^\r\n]*")
    reason = reason:gsub("^Exception while fetching data %b() : ", "")
    reason = Url.trim(reason)
    if reason == "" then
        return "graphql"
    end
    return reason
end

function Client:_graphql(query, variables, opts)
    opts = opts or {}
    local url, url_err = Url.graphql(self.server.base_url)
    if not url then
        return nil, url_err
    end
    local payload, encode_err = self.encode({
        query = query,
        variables = variables or {},
    })
    if not payload then
        return nil, "bad_json", encode_err
    end
    local headers = {
        ["Content-Type"] = "application/json",
        Accept = "application/json",
    }
    if not opts.anonymous then
        local auth_headers = Auth.request_headers(self.server)
        for key, value in pairs(auth_headers) do
            headers[key] = value
        end
    end
    local status, raw, response_headers = self:_post(url, payload, headers, true)
    if status == nil then
        return nil, "network", raw
    end
    if Auth.rejected(status, response_headers) then
        return nil, "unauthorized", tostring(status)
    end
    if status < 200 or status >= 300 then
        return nil, "http", tostring(status)
    end
    local decoded, decode_err = self.decode(raw or "")
    if type(decoded) ~= "table" then
        return nil, "bad_json", decode_err
    end
    if decoded.errors and decoded.errors[1] then
        local message = Client.error_reason(decoded.errors[1].message)
        if unauthorized_message(message) then
            return nil, "unauthorized", message
        end
        return nil, "graphql", message
    end
    return decoded.data, nil, nil, response_headers
end

function Client:graphql(query, variables, opts)
    opts = opts or {}
    if not opts.anonymous and not opts.skip_refresh then
        local ready, ready_err = self:_ensure_fresh_token()
        if not ready then
            return nil, ready_err
        end
    end
    local data, err, detail = self:_graphql(query, variables, opts)
    local mode = self.server.auth_mode
    local can_retry = not opts.anonymous and not opts.retried
        and (mode == "ui_login" or mode == "simple_login")
    if err == "unauthorized" and can_retry then
        local recovered = self:_retry_unauthorized()
        if not recovered then
            return nil, "unauthorized", detail
        end
        local retry_opts = {
            anonymous = opts.anonymous,
            retried = true,
            skip_refresh = true,
        }
        return self:graphql(query, variables, retry_opts)
    end
    return data, err, detail
end

function Client:_store_access_token(token, refresh_token)
    self.server.access_token = token
    if refresh_token then
        self.server.refresh_token = refresh_token
    end
    self.server.access_expires_at = Auth.jwt_expiry(token)
    self:_remember_auth()
end

function Client:_refresh()
    if self._refreshing then
        return nil, "unauthorized"
    end
    local token = self.server.refresh_token
    if not token or token == "" then
        return nil, "unauthorized"
    end
    self._refreshing = true
    local data, err, detail = self:graphql(Queries.refresh, {
        refreshToken = token,
    }, {
        anonymous = true,
        skip_refresh = true,
    })
    self._refreshing = false
    local access = data and data.refreshToken and data.refreshToken.accessToken
    if not access or access == "" then
        return nil, err or "unauthorized", detail
    end
    self:_store_access_token(access)
    return true
end

function Client:_ensure_fresh_token()
    if self.server.auth_mode ~= "ui_login" then
        return true
    end
    if Auth.access_token_fresh(self.server, self.now()) then
        return true
    end
    if self.server.refresh_token and self.server.refresh_token ~= "" then
        return self:_refresh()
    end
    if self.server.access_token and self.server.access_token ~= "" and not self.server.access_expires_at then
        return true
    end
    return nil, "unauthorized"
end

function Client:_relogin_simple()
    if self._relogging then
        return nil, "unauthorized"
    end
    self._relogging = true
    local ok, err, detail = self:simple_login(self.server.username, self.server.password)
    self._relogging = false
    if not ok then
        return nil, err, detail
    end
    return true
end

-- ui_login refreshes the access token. simple_login has no refresh token;
-- a dead session is replaced by logging in once.
function Client:_retry_unauthorized()
    if self.server.auth_mode == "ui_login" then
        return self:_refresh()
    end
    if self.server.auth_mode == "simple_login" then
        return self:_relogin_simple()
    end
    return nil, "unauthorized"
end

-- Why a download from the Suwayomi origin failed, when the status says more
-- than "http". `headers` are the failed response's headers, if the fetch
-- returned them.
local function server_failure(kind, detail, headers)
    if kind == "unauthorized" or kind == 401 or kind == 403 then
        return "unauthorized"
    end
    if kind == "http" then
        local code = tonumber(detail)
        if Auth.rejected(code, headers) then
            return "unauthorized"
        end
        -- Suwayomi 2.4 answers 424 when the manga's source site fails.
        if code == 424 then
            return "source_failed"
        end
    end
end

-- Refresh a ui_login token before the GET, then retry one dead session.
-- `fetch(headers)` performs the download. Credentials stay on the Suwayomi
-- origin; a CDN 401 is not treated as a dead login.
function Client:download(url, fetch)
    local ready, ready_err, ready_detail = self:_ensure_fresh_token()
    if not ready then
        return nil, ready_err, ready_detail
    end
    local own_origin = Url.same_origin(self.server.base_url, url)
    local function attempt()
        local headers = Images.headers_for(
            self.server.base_url,
            url,
            Auth.request_headers(self.server)
        )
        local ok, info, detail, response_headers = fetch(headers)
        local failure = (not ok) and own_origin and server_failure(info, detail, response_headers)
        if failure then
            return nil, failure, detail
        end
        return ok, info, detail
    end
    local ok, info, detail = attempt()
    local mode = self.server.auth_mode
    local can_retry = (not ok)
        and info == "unauthorized"
        and (mode == "ui_login" or mode == "simple_login")
    if can_retry then
        local recovered = self:_retry_unauthorized()
        if not recovered then
            return nil, "unauthorized", detail
        end
        return attempt()
    end
    return ok, info, detail
end

function Client:about()
    local data, err, detail = self:graphql(Queries.about)
    if not data or not data.aboutServer then
        return nil, err or "graphql", detail
    end
    local about = data.aboutServer
    return {
        name = about.name,
        version = about.version,
        revision = about.revision,
    }
end

function Client:login(username, password)
    local data, err, detail = self:graphql(Queries.login, {
        username = username or "",
        password = password or "",
    }, {
        anonymous = true,
        skip_refresh = true,
    })
    local payload = data and data.login
    if not payload or not payload.accessToken then
        return nil, err or "unauthorized", detail
    end
    self.server.username = username or ""
    self.server.password = password or ""
    self:_store_access_token(payload.accessToken, payload.refreshToken)
    return true
end

function Client:simple_login(username, password)
    local url, url_err = Url.login(self.server.base_url)
    if not url then
        return nil, url_err
    end
    local body = Url.form({
        { "user", username or "" },
        { "pass", password or "" },
    })
    local status, raw, headers = self.transport({
        url = url,
        method = "POST",
        headers = {
            ["Content-Type"] = "application/x-www-form-urlencoded",
        },
        body = body,
        redirect = false,
    })
    if status == nil then
        return nil, "network", raw
    end
    -- Success is a redirect away from the form. A wrong password renders the
    -- form again with 200, and still sets a cookie for an anonymous session.
    local cookie = Auth.cookie_from_headers(headers)
    local redirected = status == 301 or status == 302 or status == 303 or status == 307
    if cookie and redirected then
        self.server.username = username or ""
        self.server.password = password or ""
        self.server.cookie = cookie
        self:_remember_auth()
        return true
    end
    return nil, "simple_login_failed", tostring(status)
end

function Client:connect()
    local mode = self.server.auth_mode or "none"
    if mode == "ui_login" then
        if self.server.access_token and self.server.access_token ~= "" then
            local about = self:about()
            if about then
                return about
            end
        end
        local logged_in, err, detail = self:login(self.server.username, self.server.password)
        if not logged_in then
            return nil, err, detail
        end
        return self:about()
    elseif mode == "simple_login" then
        local logged_in, err, detail = self:simple_login(self.server.username, self.server.password)
        if not logged_in then
            return nil, err, detail
        end
        return self:about()
    end
    return self:about()
end

function Client:library(offset)
    offset = offset or 0
    local data, err, detail = self:graphql(Queries.library, {
        first = Client.PAGE_SIZE,
        offset = offset,
    })
    if not data then
        return nil, err, detail
    end
    local category_nodes = data.categories and data.categories.nodes or {}
    local categories = map_categories(category_nodes)
    local mangas = {}
    local manga_nodes = data.mangas and data.mangas.nodes or {}
    for i = 1, #manga_nodes do
        local manga = map_manga(manga_nodes[i])
        if manga then
            mangas[#mangas + 1] = manga
        end
    end
    local page_info = data.mangas and data.mangas.pageInfo or {}
    return {
        categories = categories,
        mangas = mangas,
        has_next = page_info.hasNextPage and true or false,
        total = tonumber(data.mangas and data.mangas.totalCount) or #mangas,
        offset = offset,
    }
end

function Client:sources()
    local sources = {}
    local seen = {}
    local offset = 0
    local complete = false
    for _ = 1, 100 do
        local data, err, detail = self:graphql(Queries.sources, {
            first = Client.PAGE_SIZE,
            offset = offset,
        })
        if not data or not data.sources then
            return nil, err or "graphql", detail
        end
        local nodes = data.sources.nodes or {}
        for i = 1, #nodes do
            local node = nodes[i]
            local id = node.id and tostring(node.id)
            if id and not seen[id] then
                sources[#sources + 1] = {
                    id = id,
                    name = node.displayName or node.name or "",
                    lang = node.lang or "",
                    supports_latest = node.supportsLatest and true or false,
                }
                seen[id] = true
            end
        end
        if not (data.sources.pageInfo and data.sources.pageInfo.hasNextPage) then
            complete = true
            break
        end
        if #nodes == 0 then
            return nil, "graphql", "Source list did not advance."
        end
        offset = offset + #nodes
    end
    if not complete then
        return nil, "graphql", "Source list exceeded the page limit."
    end
    table.sort(sources, function(a, b)
        local left, right = a.name:lower(), b.name:lower()
        if left == right then
            return a.id < b.id
        end
        return left < right
    end)
    return sources
end

function Client:source_manga(source_id, page, kind, query)
    local data, err, detail = self:graphql(Queries.source_manga, {
        source = tostring(source_id),
        page = page,
        type = kind,
        query = query,
    })
    local payload = data and data.fetchSourceManga
    if not payload then
        return nil, err or "graphql", detail
    end
    local mangas = {}
    for i = 1, #(payload.mangas or {}) do
        local manga = map_manga(payload.mangas[i])
        if manga then
            mangas[#mangas + 1] = manga
        end
    end
    return { mangas = mangas, has_next = payload.hasNextPage and true or false }
end

function Client:categories()
    local data, err, detail = self:graphql(Queries.categories)
    if not data or not data.categories then
        return nil, err or "graphql", detail
    end
    return map_categories(data.categories.nodes)
end

function Client:follow_manga(id)
    local data, err, detail = self:graphql(Queries.follow_manga, { id = id })
    local node = data and data.updateManga and data.updateManga.manga
    if not node then
        return nil, err or "graphql", detail
    end
    return map_manga(node)
end

function Client:set_manga_category(id, category_id)
    if category_id == 0 then
        category_id = nil
    end
    local query = category_id and Queries.add_manga_category or Queries.clear_manga_categories
    local data, err, detail = self:graphql(query, { id = id, categoryId = category_id })
    local node = data and data.updateMangaCategories and data.updateMangaCategories.manga
    if not node then
        return nil, err or "graphql", detail
    end
    return map_manga(node)
end

function Client:create_category(name)
    local data, err, detail = self:graphql(Queries.create_category, { name = name })
    local node = data and data.createCategory and data.createCategory.category
    if not node then
        return nil, err or "graphql", detail
    end
    return {
        id = node.id,
        name = node.name or "",
        order = tonumber(node.order) or 0,
        default = node.default and true or false,
    }
end

function Client:_chapter_listing(manga_node, nodes)
    local manga = map_manga(manga_node) or {
        id = manga_node and manga_node.id,
        title = manga_node and manga_node.title or "",
        author = manga_node and manga_node.author or "",
        status = manga_node and manga_node.status or "",
    }
    return {
        manga = manga,
        chapters = map_chapters(nodes),
    }
end

function Client:chapters(manga_id)
    local data, err, detail = self:graphql(Queries.chapters, { mangaId = manga_id })
    if not data then
        return nil, err, detail
    end
    local nodes = data.chapters and data.chapters.nodes or {}
    return self:_chapter_listing(data.manga, nodes)
end

function Client:fetch_chapters(manga_id)
    local data, err, detail = self:graphql(Queries.fetch_chapters, { mangaId = manga_id })
    if not data or not data.fetchChapters then
        return nil, err or "graphql", detail
    end
    return {
        chapters = map_chapters(data.fetchChapters.chapters),
    }
end

function Client:open_chapter(chapter_id)
    local data, err, detail = self:graphql(Queries.fetch_pages, { chapterId = chapter_id })
    local payload = data and data.fetchChapterPages
    if not payload then
        return nil, err or "graphql", detail
    end
    local pages, page_err = Images.page_urls(self.server.base_url, payload.pages)
    if not pages then
        return nil, page_err
    end
    local chapter = payload.chapter or {}
    local page_count = #pages
    local reported = positive(chapter.pageCount)
    if reported and reported > page_count then
        page_count = reported
    end
    return {
        chapter_id = chapter.id or chapter_id,
        manga_id = chapter.mangaId,
        page_count = page_count,
        pages = pages,
        server_progress = {
            id = chapter.id or chapter_id,
            page_count = page_count,
            last_page_read = tonumber(chapter.lastPageRead) or 0,
            last_read_at = tonumber(chapter.lastReadAt) or 0,
            is_read = chapter.isRead and true or false,
        },
    }
end

function Client:_ensure_server_page_count(chapter_id)
    local data, err, detail = self:graphql(Queries.chapter_page_count, { id = chapter_id })
    if not data or type(data.chapter) ~= "table" then
        return nil, err or "graphql", detail
    end
    local count = tonumber(data.chapter.pageCount)
    if count and count >= 0 then
        return true
    end
    local fetched, fetch_err, fetch_detail = self:graphql(Queries.fetch_pages, {
        chapterId = chapter_id,
    })
    if not fetched or not fetched.fetchChapterPages then
        return nil, fetch_err or "graphql", fetch_detail
    end
    return true
end

function Client:push_progress(record)
    local ready, ready_err, ready_detail = self:_ensure_server_page_count(record.chapter_id)
    if not ready then
        return nil, ready_err, ready_detail
    end
    local data, err, detail = self:graphql(Queries.update_progress, {
        ids = { record.chapter_id },
        lastPageRead = record.last_page_read or 0,
        isRead = record.is_read and true or false,
    })
    local chapters = data and data.updateChapters and data.updateChapters.chapters
    if not chapters or not chapters[1] then
        return nil, err or "graphql", detail
    end
    local chapter = chapters[1]
    local page_count = tonumber(chapter.pageCount)
    if page_count == nil then
        page_count = tonumber(record.page_count)
    end
    if page_count == nil then
        page_count = 0
    end
    return {
        id = chapter.id,
        page_count = page_count,
        last_page_read = tonumber(chapter.lastPageRead) or record.last_page_read,
        last_read_at = tonumber(chapter.lastReadAt) or 0,
        is_read = chapter.isRead and true or false,
    }
end

return Client
