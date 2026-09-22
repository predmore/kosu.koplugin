--[[--
Reading progress.

Suwayomi's `lastPageRead` is the 0-based index of the page last opened.
A chapter is read when that index is the last page (`lastPageRead + 1 == pageCount`).
KOReader's own document pages are 1-based; convert only at the native-reader boundary.

Conflict rule: the newer timestamp wins. A dirty local record is kept when the
server clock is not strictly later, so an unpushed page turn is not discarded.
`is_read` stays true once either side has marked the chapter read.

Close, the first paint, and sync must not replace a saved page with 0.
A page turn that actually opens page 0 still stores that page.
]]

local Progress = {}

local function whole(value)
    local number = tonumber(value)
    if not number then
        return 0
    end
    return number
end

function Progress.empty()
    return {
        version = 1,
        servers = {},
    }
end

function Progress.normalize(store)
    local clean = Progress.empty()
    if type(store) ~= "table" then
        return clean
    end
    for server_id, bucket in pairs(store.servers or {}) do
        if type(server_id) == "string" and type(bucket) == "table" then
            local chapters = {}
            for chapter_id, record in pairs(bucket.chapters or {}) do
                if type(record) == "table" and record.chapter_id then
                    chapters[tostring(chapter_id)] = record
                end
            end
            clean.servers[server_id] = { chapters = chapters }
        end
    end
    return clean
end

function Progress.chapters(store, server_id)
    store.servers = store.servers or {}
    local bucket = store.servers[server_id]
    if not bucket then
        bucket = { chapters = {} }
        store.servers[server_id] = bucket
    end
    bucket.chapters = bucket.chapters or {}
    return bucket.chapters
end

function Progress.is_dirty(record)
    if type(record) ~= "table" then
        return false
    end
    if not record.synced_at then
        return record.updated_at ~= nil
    end
    return whole(record.updated_at) > whole(record.synced_at)
end

function Progress.dirty_list(chapters)
    local list = {}
    for _, record in pairs(chapters or {}) do
        if Progress.is_dirty(record) then
            list[#list + 1] = record
        end
    end
    table.sort(list, function(left, right)
        return whole(left.updated_at) < whole(right.updated_at)
    end)
    return list
end

function Progress.from_server(chapter, manga_id)
    -- A negative pageCount is Suwayomi's "not fetched yet", not zero pages.
    local page_count = whole(chapter.page_count or chapter.pageCount)
    local index = whole(chapter.last_page_read or chapter.lastPageRead)
    if index < 0 then
        index = 0
    end
    if page_count > 0 and index > page_count - 1 then
        index = page_count - 1
    end
    local read_at = whole(chapter.last_read_at or chapter.lastReadAt)
    local is_read = chapter.is_read
    if is_read == nil then
        is_read = chapter.isRead
    end
    return {
        chapter_id = chapter.id or chapter.chapter_id,
        manga_id = manga_id,
        last_page_read = index,
        page_count = page_count,
        is_read = is_read and true or false,
        updated_at = read_at,
        synced_at = read_at,
    }
end

function Progress.merge(local_record, chapter, manga_id)
    local remote = Progress.from_server(chapter, manga_id)
    if local_record then
        remote.manga_title = local_record.manga_title
        remote.chapter_title = local_record.chapter_title
        if local_record.is_read then
            remote.is_read = true
        end
    end
    if not local_record then
        return remote, false
    end
    local server_time = whole(chapter.last_read_at or chapter.lastReadAt)
    local local_time = whole(local_record.updated_at)
    if server_time > local_time then
        return remote, false
    end
    return local_record, Progress.is_dirty(local_record)
end

function Progress.touch(previous, meta, index, page_count, now)
    page_count = whole(page_count)
    if page_count <= 0 and previous then
        page_count = whole(previous.page_count)
    end
    index = whole(index)
    if index < 0 then
        index = 0
    end
    if page_count > 0 and index > page_count - 1 then
        index = page_count - 1
    end
    local is_read = page_count > 0 and index >= page_count - 1
    if previous and previous.is_read then
        is_read = true
    end
    return {
        chapter_id = meta.chapter_id,
        manga_id = meta.manga_id,
        manga_title = meta.manga_title or (previous and previous.manga_title),
        chapter_title = meta.chapter_title or (previous and previous.chapter_title),
        last_page_read = index,
        page_count = page_count,
        is_read = is_read,
        updated_at = now,
        synced_at = nil,
    }
end

function Progress.mark_synced(record)
    if record then
        record.synced_at = record.updated_at
    end
    return record
end

-- Page 0 is real when the reader is on that page. Close and the first paint
-- pass through here so they cannot upload 0 over a saved later page.
function Progress.retain_saved_page(previous, index)
    index = whole(index)
    if index ~= 0 or type(previous) ~= "table" then
        return index
    end
    local saved = whole(previous.last_page_read)
    if saved > 0 then
        return saved
    end
    return 0
end

-- Mark a push complete. An ack of page 0 must not be written over a saved page.
function Progress.apply_sync(record, ack)
    if type(record) ~= "table" then
        return record
    end
    if type(ack) == "table" and ack.is_read then
        record.is_read = true
    end
    record.synced_at = record.updated_at
    return record
end

-- KOReader document pages are 1-based. Suwayomi page indexes are 0-based.
function Progress.from_koreader_page(page, page_count)
    local index = whole(page) - 1
    if index < 0 then
        index = 0
    end
    local count = whole(page_count)
    if count < 0 then
        count = 0
    end
    if count > 0 and index > count - 1 then
        index = count - 1
    end
    local is_read = count > 0 and index >= count - 1
    return index, is_read
end

function Progress.resume_index(record, page_count)
    local index = 0
    if type(record) == "table" then
        index = whole(record.last_page_read)
    end
    if index < 0 then
        index = 0
    end
    local count = whole(page_count)
    if count <= 0 and type(record) == "table" then
        count = whole(record.page_count)
    end
    if count > 0 and index > count - 1 then
        index = count - 1
    end
    return index
end

-- The chapter to reopen, and the 0-based page that was last opened in it.
-- This is the Suwayomi continue position: the page itself, not the chapter start.
function Progress.continue_target(chapters)
    local record = Progress.continue_from(chapters)
    if not record then
        return nil
    end
    return {
        record = record,
        index = Progress.resume_index(record),
    }
end

-- Decide what an offline page turn should do once the server answers.
-- "push" keeps the local page. "adopt" takes a strictly newer server read
-- and must not upload the older local page over it.
function Progress.reconcile(local_record, server_chapter, manga_id)
    if type(local_record) ~= "table" then
        return "keep", nil
    end
    if type(server_chapter) ~= "table" then
        if Progress.is_dirty(local_record) then
            return "push", local_record
        end
        return "keep", local_record
    end
    local merged, dirty = Progress.merge(
        local_record,
        server_chapter,
        manga_id or local_record.manga_id
    )
    if merged ~= local_record then
        return "adopt", merged
    end
    if dirty or Progress.is_dirty(merged) then
        return "push", merged
    end
    return "keep", merged
end

function Progress.continue_from(chapters)
    local latest
    local latest_unread
    for _, record in pairs(chapters or {}) do
        local stamp = whole(record.updated_at)
        if not latest or stamp > whole(latest.updated_at) then
            latest = record
        end
        if not record.is_read and (not latest_unread or stamp > whole(latest_unread.updated_at)) then
            latest_unread = record
        end
    end
    return latest_unread or latest
end

return Progress
