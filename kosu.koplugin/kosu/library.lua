--[[--
Sorting and labeling for library and chapter lists.

Shelf sort and the unread filter are remembered by the caller (settings).
A continue target resumes at `last_page_read` (0-based), which is the page
last opened, including a page that was only stored locally.
]]

local Progress = require("kosu.progress")

local Library = {}

function Library.chapter_label(chapter)
    local number = chapter.chapter_number
    local name = chapter.name or ""
    local number_text
    if type(number) == "number" then
        if number == math.floor(number) then
            number_text = string.format("%d", number)
        else
            number_text = tostring(number)
        end
    end
    if number_text and name ~= "" then
        return "#" .. number_text .. "  " .. name
    end
    if number_text then
        return "#" .. number_text
    end
    if name ~= "" then
        return name
    end
    return "Chapter " .. tostring(chapter.id)
end

function Library.sort_chapters(chapters, order)
    local copy = {}
    for i = 1, #chapters do
        copy[i] = chapters[i]
    end
    table.sort(copy, function(left, right)
        local left_order = left.source_order or 0
        local right_order = right.source_order or 0
        if left_order == right_order then
            return (left.id or 0) < (right.id or 0)
        end
        if order == "asc" then
            return left_order < right_order
        end
        return left_order > right_order
    end)
    return copy
end

function Library.neighbors(chapters, chapter_id)
    local ordered = Library.sort_chapters(chapters, "asc")
    local current
    for i = 1, #ordered do
        if ordered[i].id == chapter_id then
            current = i
            break
        end
    end
    if not current then
        return {}
    end
    return {
        previous = ordered[current - 1],
        next = ordered[current + 1],
    }
end

function Library.filter_category(mangas, category_id)
    if category_id == nil then
        return mangas
    end
    local filtered = {}
    for i = 1, #mangas do
        local ids = mangas[i].category_ids or {}
        for j = 1, #ids do
            if ids[j] == category_id then
                filtered[#filtered + 1] = mangas[i]
                break
            end
        end
    end
    return filtered
end

function Library.merge_page(existing, incoming)
    local seen = {}
    local merged = {}
    for i = 1, #existing do
        merged[i] = existing[i]
        seen[existing[i].id] = true
    end
    for i = 1, #incoming do
        if not seen[incoming[i].id] then
            merged[#merged + 1] = incoming[i]
            seen[incoming[i].id] = true
        end
    end
    return merged
end

-- Stop a library walk that never reports a last page.
Library.FILL_PAGE_LIMIT = 100

-- `cached` stays on the shelf until the server walk finishes. The first
-- page must not replace a saved library with a shorter list: a title that
-- sorts past the first page would disappear until that page arrived.
-- The next request offset counts server rows, not titles currently shown.
function Library.begin_fill(cached)
    local copy = {}
    for i = 1, #(cached or {}) do
        copy[i] = cached[i]
    end
    return {
        cached = copy,
        fetched = {},
        offset = 0,
        pages = 0,
        done = false,
        stalled = false,
    }
end

function Library.fill_offset(fill)
    if type(fill) ~= "table" then
        return 0
    end
    return fill.offset or 0
end

function Library.accept_fill_page(fill, page)
    page = page or {}
    local rows = page.mangas or {}
    local before = #fill.fetched
    fill.fetched = Library.merge_page(fill.fetched, rows)
    local grew = #fill.fetched > before
    local limit = fill.page_limit or Library.FILL_PAGE_LIMIT
    if limit < 1 then
        limit = 1
    end
    fill.stalled = false
    if page.has_next ~= true then
        fill.done = true
        fill.offset = (fill.offset or 0) + #rows
        fill.pages = (fill.pages or 0) + 1
    elseif not grew then
        -- The same rows came back. Leave the offset so a retry asks again
        -- instead of skipping ahead.
        fill.done = true
        fill.stalled = true
    elseif (fill.pages or 0) + 1 >= limit then
        fill.done = true
        fill.stalled = true
        fill.offset = (fill.offset or 0) + #rows
        fill.pages = (fill.pages or 0) + 1
    else
        fill.done = false
        fill.offset = (fill.offset or 0) + #rows
        fill.pages = (fill.pages or 0) + 1
    end
    local mangas = fill.fetched
    if not fill.done or fill.stalled then
        mangas = Library.merge_page(fill.fetched, fill.cached)
    end
    return {
        mangas = mangas,
        categories = page.categories,
        has_next = (not fill.done) or fill.stalled,
        offset = fill.offset or 0,
    }
end

local SHELF_SORTS = {
    title = true,
    title_desc = true,
    unread = true,
    last_read = true,
}

function Library.normalize_sort(sort)
    if SHELF_SORTS[sort] then
        return sort
    end
    return "title"
end

function Library.has_manifest(manifest)
    return type(manifest) == "table"
        and type(manifest.pages) == "table"
        and #manifest.pages > 0
end

-- A cached chapter opens from its manifest. Page bytes that are missing are
-- streamed later; the chapter list itself is not fetched again.
function Library.open_plan(has_manifest, online)
    if has_manifest then
        return "cache"
    end
    if online then
        return "fetch"
    end
    return "unavailable"
end

function Library.session_index(start_index, merged, page_count, start_at_first_page)
    if start_at_first_page then
        return 0
    end
    if start_index ~= nil then
        if start_index == 0 then
            start_index = Progress.retain_saved_page(merged, start_index)
        end
        return Progress.resume_index({
            last_page_read = start_index,
            page_count = page_count,
        }, page_count)
    end
    if type(merged) == "table" then
        return Progress.resume_index(merged, page_count)
    end
    return 0
end

-- Local progress wins when it is at least as new as the server chapter.
-- `stamp` is what "opened" means: a never-read chapter stays at 0.
function Library.reading_state(chapter, record)
    chapter = chapter or {}
    local server_time = tonumber(chapter.last_read_at) or 0
    local local_time = -1
    if type(record) == "table" then
        local_time = tonumber(record.updated_at) or 0
    end
    if type(record) == "table" and local_time >= server_time then
        local page_count = chapter.page_count
        if (tonumber(record.page_count) or 0) > (tonumber(page_count) or 0) then
            page_count = record.page_count
        end
        return {
            index = Progress.resume_index(record, page_count),
            is_read = record.is_read and true or false,
            stamp = local_time,
        }
    end
    local page_count = chapter.page_count
    local remote = {
        last_page_read = chapter.last_page_read or 0,
        page_count = page_count,
        is_read = chapter.is_read and true or false,
    }
    if type(record) == "table" and record.is_read then
        remote.is_read = true
    end
    return {
        index = Progress.resume_index(remote, page_count),
        is_read = remote.is_read,
        stamp = server_time,
    }
end

function Library.chapter_badge(chapter, record)
    local state = Library.reading_state(chapter, record)
    if state.is_read then
        return "read"
    end
    if state.stamp > 0 then
        return "started"
    end
end

function Library.manga_is_unread(manga, chapter_list, progress_by_id)
    if type(chapter_list) == "table" and #chapter_list > 0 then
        for i = 1, #chapter_list do
            local chapter = chapter_list[i]
            local record = progress_by_id and progress_by_id[tostring(chapter.id)] or nil
            if not Library.reading_state(chapter, record).is_read then
                return true
            end
        end
        return false
    end
    if (tonumber(manga.unread) or 0) > 0 then
        return true
    end
    if manga.first_unread_chapter_id then
        return true
    end
    if type(progress_by_id) == "table" then
        for _, record in pairs(progress_by_id) do
            if type(record) == "table" and record.manga_id == manga.id and not record.is_read then
                return true
            end
        end
    end
    return false
end

function Library.last_read_stamp(manga, progress_by_id)
    local stamp = tonumber(manga.last_read_at) or 0
    if type(progress_by_id) == "table" then
        for _, record in pairs(progress_by_id) do
            if type(record) == "table" and record.manga_id == manga.id then
                local updated = tonumber(record.updated_at) or 0
                if updated > stamp then
                    stamp = updated
                end
            end
        end
    end
    return stamp
end

local function title_key(manga)
    local title = manga.title
    if type(title) ~= "string" then
        title = ""
    end
    return title:lower()
end

local function id_key(manga)
    return tonumber(manga.id) or 0
end

function Library.sort_mangas(mangas, sort, progress_by_id)
    sort = Library.normalize_sort(sort)
    local copy = {}
    for i = 1, #(mangas or {}) do
        copy[i] = mangas[i]
    end
    table.sort(copy, function(left, right)
        if sort == "unread" then
            local left_unread = tonumber(left.unread) or 0
            local right_unread = tonumber(right.unread) or 0
            if left_unread ~= right_unread then
                return left_unread > right_unread
            end
        elseif sort == "last_read" then
            local left_stamp = Library.last_read_stamp(left, progress_by_id)
            local right_stamp = Library.last_read_stamp(right, progress_by_id)
            if left_stamp ~= right_stamp then
                return left_stamp > right_stamp
            end
        end
        local left_title = title_key(left)
        local right_title = title_key(right)
        if left_title ~= right_title then
            if sort == "title_desc" then
                return left_title > right_title
            end
            return left_title < right_title
        end
        return id_key(left) < id_key(right)
    end)
    return copy
end

function Library.prepare_shelf(mangas, opts)
    opts = opts or {}
    local filtered = Library.filter_category(mangas or {}, opts.category_id)
    if opts.unread_only then
        local unread = {}
        for i = 1, #filtered do
            local manga = filtered[i]
            local chapter_list
            if opts.chapters_for then
                chapter_list = opts.chapters_for(manga.id)
            end
            if Library.manga_is_unread(manga, chapter_list, opts.progress) then
                unread[#unread + 1] = manga
            end
        end
        filtered = unread
    end
    return Library.sort_mangas(filtered, opts.sort, opts.progress)
end

-- Sections follow the server category order. A title in several categories
-- is listed in each one. Titles that match no category are last, with no name.
function Library.group_by_category(mangas, categories)
    mangas = mangas or {}
    local ordered = {}
    for i = 1, #(categories or {}) do
        ordered[i] = categories[i]
    end
    table.sort(ordered, function(left, right)
        local left_order = tonumber(left.order) or 0
        local right_order = tonumber(right.order) or 0
        if left_order ~= right_order then
            return left_order < right_order
        end
        local left_name = type(left.name) == "string" and left.name:lower() or ""
        local right_name = type(right.name) == "string" and right.name:lower() or ""
        if left_name ~= right_name then
            return left_name < right_name
        end
        return (tonumber(left.id) or 0) < (tonumber(right.id) or 0)
    end)
    local sections = {}
    local seen = {}
    for i = 1, #ordered do
        local category = ordered[i]
        if category.id ~= nil then
            local members = Library.filter_category(mangas, category.id)
            if #members > 0 then
                sections[#sections + 1] = {
                    id = category.id,
                    name = category.name or "",
                    mangas = members,
                }
                for j = 1, #members do
                    seen[members[j]] = true
                end
            end
        end
    end
    local loose = {}
    for i = 1, #mangas do
        if not seen[mangas[i]] then
            loose[#loose + 1] = mangas[i]
        end
    end
    if #loose > 0 then
        sections[#sections + 1] = {
            id = nil,
            name = nil,
            mangas = loose,
        }
    end
    return sections
end

function Library.grid_columns(width)
    width = tonumber(width) or 0
    if width >= 1400 then
        return 5
    elseif width >= 1100 then
        return 4
    elseif width >= 760 then
        return 3
    end
    return 2
end

-- Keep cover art as tall as space allows while fitting a category header
-- and three cover rows on a page when the images can stay readable.
function Library.grid_metrics(width, available, opts)
    opts = opts or {}
    local columns = tonumber(opts.columns) or Library.grid_columns(width)
    if columns < 1 then
        columns = 1
    end
    local pad = tonumber(opts.pad) or 8
    local gap = tonumber(opts.gap) or 8
    local row_gap = tonumber(opts.row_gap) or gap
    local title_h = tonumber(opts.title_h) or 36
    local header_h = tonumber(opts.header_h) or 32
    local text_h = tonumber(opts.text_h) or 46
    if title_h < 1 then
        title_h = 1
    end
    if header_h < 1 then
        header_h = 1
    end
    if text_h < 1 then
        text_h = 1
    end
    width = tonumber(width) or 0
    if width < 1 then
        width = 1
    end
    available = tonumber(available) or 0
    local inner = width - pad * 2
    if inner < columns then
        inner = columns
    end
    local cell_w = math.floor((inner - gap * (columns - 1)) / columns)
    if cell_w < 1 then
        cell_w = 1
    end
    local image_h = math.floor(cell_w * 3 / 2)
    if image_h < 1 then
        image_h = 1
    end
    if available > 0 then
        local budget = available - header_h
        local max_image = math.floor(budget / 3 - title_h - row_gap)
        if max_image >= 48 and image_h > max_image then
            image_h = max_image
        end
    end
    return {
        columns = columns,
        cell_w = cell_w,
        image_h = image_h,
        row_h = image_h + title_h + row_gap,
        header_h = header_h,
        text_h = text_h,
        pad = pad,
        gap = gap,
        row_gap = row_gap,
        title_h = title_h,
    }
end

local function append_tile_rows(rows, items, columns, kind)
    local start = 1
    while start <= #items do
        local tiles = {}
        local last = math.min(#items, start + columns - 1)
        for n = start, last do
            tiles[#tiles + 1] = items[n]
        end
        rows[#rows + 1] = {
            kind = kind,
            tiles = tiles,
        }
        start = last + 1
    end
end

-- Flatten category sections into header rows and cover rows of `columns`.
function Library.cover_rows(sections, columns)
    columns = tonumber(columns) or 2
    if columns < 1 then
        columns = 1
    end
    local rows = {}
    for i = 1, #(sections or {}) do
        local section = sections[i]
        local mangas = section.mangas or {}
        if #mangas > 0 then
            rows[#rows + 1] = {
                kind = "header",
                category_id = section.id,
                text = section.name,
            }
            append_tile_rows(rows, mangas, columns, "covers")
        end
    end
    return rows
end

-- A chapter cell holds a number, a title, and sometimes a status such as
-- "Read · Saved". The cover grid's three-to-five columns leave only a few
-- letters of that title. One column below the medium cover breakpoint;
-- two from there on, including screens wide enough for four covers.
function Library.choice_columns(width)
    width = tonumber(width) or 0
    if width >= 760 then
        return 2
    end
    return 1
end

-- Each cell stays one text row tall. Portrait cover tiles would be taller
-- than the list they replace, which would spend vertical space instead of
-- saving it. Pass choice_columns, not the cover grid.
function Library.choice_rows(items, columns)
    columns = tonumber(columns) or 2
    if columns < 1 then
        columns = 1
    end
    local rows = {}
    append_tile_rows(rows, items or {}, columns, "choices")
    return rows
end

function Library.choice_metrics(width, opts)
    opts = opts or {}
    local columns = tonumber(opts.columns) or Library.choice_columns(width)
    if columns < 1 then
        columns = 1
    end
    local pad = tonumber(opts.pad) or 8
    local gap = tonumber(opts.gap) or 8
    local text_h = tonumber(opts.text_h) or 46
    if text_h < 1 then
        text_h = 1
    end
    local row_h = tonumber(opts.row_h) or text_h
    if row_h < 1 then
        row_h = 1
    end
    width = tonumber(width) or 0
    if width < 1 then
        width = 1
    end
    local inner = width - pad * 2
    if inner < columns then
        inner = columns
    end
    local cell_w = math.floor((inner - gap * (columns - 1)) / columns)
    if cell_w < 1 then
        cell_w = 1
    end
    return {
        columns = columns,
        cell_w = cell_w,
        row_h = row_h,
        pad = pad,
        gap = gap,
        text_h = text_h,
    }
end

-- Unwrapped title and status widths inside one chapter cell. The 60%
-- title floor applies only when both do not fit, so a short name such as
-- "#12" does not ellipsize "Read" or a page while empty space remains.
function Library.split_choice_widths(inner, title_w, badge_w, gap)
    inner = tonumber(inner) or 0
    title_w = tonumber(title_w) or 0
    badge_w = tonumber(badge_w) or 0
    gap = tonumber(gap) or 0
    if inner < 1 then
        inner = 1
    end
    if title_w < 0 then
        title_w = 0
    end
    if badge_w < 0 then
        badge_w = 0
    end
    if gap < 0 then
        gap = 0
    end
    if badge_w == 0 then
        if title_w > inner or title_w == 0 then
            return inner, 0
        end
        return title_w, 0
    end
    local between = gap
    if title_w == 0 then
        between = 0
    end
    if title_w + between + badge_w <= inner then
        return title_w, badge_w
    end
    local min_title = math.floor(inner * 0.6)
    if min_title < 1 then
        min_title = 1
    end
    local title_floor = title_w
    if title_floor > min_title then
        title_floor = min_title
    end
    if between + title_floor > inner then
        title_floor = inner - between
    end
    if title_floor < 0 then
        title_floor = 0
    end
    local status_w = inner - between - title_floor
    if status_w < 1 then
        status_w = 1
    end
    if status_w > badge_w then
        status_w = badge_w
    end
    local text_w = inner - between - status_w
    if text_w < 0 then
        text_w = 0
    end
    if title_w > 0 and text_w > title_w then
        text_w = title_w
    end
    return text_w, status_w
end

-- Four manga actions wrap to two columns. Three share one row, the same
-- shape as the library toolbar. One or two stay on a single row.
function Library.toolbar_columns(count)
    count = tonumber(count) or 0
    if count >= 4 then
        return 2
    end
    if count <= 1 then
        return 1
    end
    return count
end

function Library.button_rows(buttons, columns)
    columns = tonumber(columns) or 1
    if columns < 1 then
        columns = 1
    end
    local rows = {}
    local row = {}
    for i = 1, #(buttons or {}) do
        row[#row + 1] = buttons[i]
        if #row >= columns then
            rows[#rows + 1] = row
            row = {}
        end
    end
    if #row > 0 then
        rows[#rows + 1] = row
    end
    return rows
end

-- Text a menu row can be searched for. Grid rows contribute one label per
-- tile; a header or text row contributes its own text. A missing label is
-- omitted so search does not call string methods on nil.
function Library.row_search_labels(item)
    local labels = {}
    if type(item) ~= "table" then
        return labels
    end
    if item.kind == "covers" or item.kind == "choices" then
        local tiles = item.tiles or {}
        for n = 1, #tiles do
            local text = type(tiles[n]) == "table" and tiles[n].text or nil
            if type(text) == "string" and text ~= "" then
                labels[#labels + 1] = { tile = n, text = text }
            end
        end
        return labels
    end
    if type(item.text) == "string" and item.text ~= "" then
        labels[1] = { tile = 1, text = item.text }
    end
    return labels
end

-- First label match at or after the start row and tile. `needle` is user
-- text, not a Lua pattern. `goto_letter` matches only at the start.
-- Returns the item index and the tile index, or nil.
function Library.find_labeled_item(items, needle, opts)
    opts = opts or {}
    local lower = opts.lower
    if type(lower) ~= "function" then
        lower = function(value)
            if type(value) ~= "string" then
                return ""
            end
            return value:lower()
        end
    end
    needle = lower(needle)
    if needle == "" then
        return nil
    end
    local start_index = tonumber(opts.start_index) or 1
    local start_tile = tonumber(opts.start_tile) or 1
    if start_index < 1 then
        start_index = 1
    end
    if start_tile < 1 then
        start_tile = 1
    end
    local goto_letter = opts.goto_letter and true or false
    for i = start_index, #(items or {}) do
        local labels = Library.row_search_labels(items[i])
        for n = 1, #labels do
            local label = labels[n]
            if i > start_index or label.tile >= start_tile then
                local at = lower(label.text):find(needle, 1, true)
                if at and (at == 1 or not goto_letter) then
                    return i, label.tile
                end
            end
        end
    end
end

-- Keyboard shortcuts walk visible tiles left to right. Headers and other
-- rows without a callback are skipped so a key still opens a chapter.
function Library.shortcut_targets(page_indexes, items)
    local targets = {}
    items = items or {}
    for i = 1, #(page_indexes or {}) do
        local index = page_indexes[i]
        local item = items[index]
        if type(item) == "table" then
            if item.kind == "covers" or item.kind == "choices" then
                local tiles = item.tiles or {}
                for n = 1, #tiles do
                    if type(tiles[n]) == "table" and tiles[n].callback then
                        targets[#targets + 1] = { index = index, tile = n }
                    end
                end
            elseif item.callback then
                targets[#targets + 1] = { index = index, tile = 1 }
            end
        end
    end
    return targets
end

-- Pack row heights into pages. A row taller than the page still occupies
-- one page so it is not dropped. Mark a header in keep_with_next to start
-- a new page when its following row cannot fit beside it.
function Library.pack_pages(heights, available, keep_with_next)
    available = tonumber(available) or 0
    if available < 1 then
        available = 1
    end
    heights = heights or {}
    local function row_height(index)
        local height = tonumber(heights[index]) or 0
        return math.max(1, height)
    end
    local pages = {}
    local page = {}
    local used = 0
    for i = 1, #heights do
        local height = row_height(i)
        local required = height
        if keep_with_next and keep_with_next[i] and i < #heights then
            local pair_height = height + row_height(i + 1)
            if pair_height <= available then
                required = pair_height
            end
        end
        if #page > 0 and used + required > available then
            pages[#pages + 1] = page
            page = { i }
            used = height
        else
            page[#page + 1] = i
            used = used + height
        end
    end
    if #page > 0 then
        pages[#pages + 1] = page
    end
    if #pages == 0 then
        pages[1] = {}
    end
    return pages
end

function Library.decorate_covers(mangas, cover_for)
    local rows = {}
    for i = 1, #(mangas or {}) do
        local cover
        if cover_for then
            cover = cover_for(mangas[i].id)
            if cover == "" then
                cover = nil
            end
        end
        rows[i] = {
            manga = mangas[i],
            cover_file = cover,
        }
    end
    return rows
end

function Library.missing_cover_ids(mangas, has_cover)
    local missing = {}
    for i = 1, #(mangas or {}) do
        local id = mangas[i].id
        if id ~= nil and not has_cover(id) then
            missing[#missing + 1] = id
        end
    end
    return missing
end

local function same_id(left, right)
    if left == nil or right == nil then
        return false
    end
    return left == right or tostring(left) == tostring(right)
end

-- The newest server view of one chapter: a saved chapter row, or the
-- library's last-read chapter when that snapshot is strictly newer.
function Library.server_snapshot(record, lists, mangas)
    if type(record) ~= "table" or record.chapter_id == nil then
        return nil
    end
    local from_list
    for _, chapters in pairs(lists or {}) do
        if type(chapters) == "table" then
            for i = 1, #chapters do
                if same_id(chapters[i].id, record.chapter_id) then
                    from_list = chapters[i]
                    break
                end
            end
        end
        if from_list then
            break
        end
    end
    local from_manga
    for i = 1, #(mangas or {}) do
        local manga = mangas[i]
        if same_id(manga.last_read_chapter_id, record.chapter_id) then
            from_manga = {
                id = manga.last_read_chapter_id,
                last_page_read = tonumber(manga.last_read_page) or 0,
                last_read_at = tonumber(manga.last_read_at) or 0,
                is_read = manga.last_read_finished and true or false,
                page_count = record.page_count,
            }
            break
        end
    end
    if from_manga and (not from_list or (tonumber(from_manga.last_read_at) or 0) > (tonumber(from_list.last_read_at) or 0)) then
        return from_manga
    end
    return from_list
end

function Library.apply_server_read(chapter, snapshot)
    if type(chapter) ~= "table" or type(snapshot) ~= "table" then
        return chapter
    end
    if (tonumber(snapshot.last_read_at) or 0) <= (tonumber(chapter.last_read_at) or 0) then
        return chapter
    end
    local copy = {}
    for key, value in pairs(chapter) do
        copy[key] = value
    end
    copy.last_page_read = tonumber(snapshot.last_page_read) or 0
    copy.last_read_at = tonumber(snapshot.last_read_at) or 0
    copy.is_read = snapshot.is_read and true or false
    local pages = tonumber(snapshot.page_count) or 0
    if pages > (tonumber(copy.page_count) or 0) then
        copy.page_count = pages
    end
    return copy
end

-- The next unread chapter after `after_id` in source order.
function Library.next_unread(chapters, after_id, progress_by_id)
    local ordered = Library.sort_chapters(chapters or {}, "asc")
    local seen = false
    for i = 1, #ordered do
        local chapter = ordered[i]
        if seen then
            local record = progress_by_id and progress_by_id[tostring(chapter.id)] or nil
            if not Library.reading_state(chapter, record).is_read then
                return chapter
            end
        elseif same_id(chapter.id, after_id) then
            seen = true
        end
    end
end

function Library.resume_for_manga(chapters, progress_by_id)
    if type(chapters) ~= "table" or #chapters == 0 then
        return nil
    end
    local ordered = Library.sort_chapters(chapters, "asc")
    local best
    local first_unread
    local latest_read
    for i = 1, #ordered do
        local chapter = ordered[i]
        local record = progress_by_id and progress_by_id[tostring(chapter.id)] or nil
        local state = Library.reading_state(chapter, record)
        if not state.is_read then
            if not first_unread then
                first_unread = chapter
            end
            if state.stamp > 0 then
                local order = chapter.source_order or 0
                local best_order = best and (best.chapter.source_order or 0) or -1
                if not best or state.stamp > best.stamp or (state.stamp == best.stamp and order > best_order) then
                    best = {
                        chapter = chapter,
                        index = state.index,
                        stamp = state.stamp,
                    }
                end
            end
        elseif not latest_read or state.stamp >= latest_read.stamp then
            latest_read = {
                chapter = chapter,
                index = state.index,
                stamp = state.stamp,
            }
        end
    end
    if best then
        return { chapter = best.chapter, index = best.index }
    end
    if first_unread then
        return { chapter = first_unread, index = 0 }
    end
    if latest_read and latest_read.stamp > 0 then
        return { chapter = latest_read.chapter, index = latest_read.index }
    end
    return { chapter = ordered[1], index = 0 }
end

function Library.continue_target(progress_chapters, mangas)
    local local_target = Progress.continue_target(progress_chapters)
    local remote = Library.server_continue(mangas)
    local record = local_target and local_target.record or nil
    -- A strictly newer server read wins. An equal or older server clock keeps
    -- the local page, including a page that was only stored offline.
    if remote and (not record or (tonumber(remote.stamp) or 0) > (tonumber(record.updated_at) or 0)) then
        remote.source = "server"
        return remote
    end
    if not record then
        return nil
    end
    local chapter_id = record.chapter_id
    local index = local_target.index
    local chapter_title = record.chapter_title or ""
    local manga_title = record.manga_title
    if record.is_read then
        local manga
        for i = 1, #(mangas or {}) do
            if same_id(mangas[i].id, record.manga_id) then
                manga = mangas[i]
                break
            end
        end
        local next_id = manga and manga.first_unread_chapter_id
        if next_id and not same_id(next_id, record.chapter_id) then
            local other = progress_chapters and progress_chapters[tostring(next_id)]
            if not (type(other) == "table" and other.is_read) then
                chapter_id = next_id
                index = 0
                chapter_title = manga.first_unread_name or ""
                if type(manga.title) == "string" and manga.title ~= "" then
                    manga_title = manga.title
                end
            end
        end
    end
    return {
        manga_id = record.manga_id,
        manga_title = manga_title,
        chapter_id = chapter_id,
        chapter_title = chapter_title,
        index = index,
        source = "local",
    }
end

function Library.server_continue(mangas)
    local best
    local best_stamp = -1
    local best_id = -1
    for i = 1, #(mangas or {}) do
        local manga = mangas[i]
        if manga.last_read_chapter_id then
            local stamp = tonumber(manga.last_read_at) or 0
            local id = tonumber(manga.id) or 0
            if not best or stamp > best_stamp or (stamp == best_stamp and id > best_id) then
                best = manga
                best_stamp = stamp
                best_id = id
            end
        end
    end
    if not best then
        return nil
    end
    local chapter_id = best.last_read_chapter_id
    local index = tonumber(best.last_read_page) or 0
    local chapter_title = best.last_read_name or ""
    if best.last_read_finished and best.first_unread_chapter_id then
        chapter_id = best.first_unread_chapter_id
        index = 0
        chapter_title = best.first_unread_name or ""
    end
    if index < 0 then
        index = 0
    end
    return {
        manga_id = best.id,
        manga_title = best.title,
        chapter_id = chapter_id,
        chapter_title = chapter_title,
        index = index,
        stamp = best_stamp,
    }
end

function Library.store_page(previous, page, append, now)
    local mangas = page.mangas or {}
    if append and previous and type(previous.mangas) == "table" then
        mangas = Library.merge_page(previous.mangas, mangas)
    end
    return {
        fetched_at = now,
        categories = page.categories or (previous and previous.categories) or {},
        mangas = mangas,
        has_next = page.has_next and true or false,
        offset = page.offset or 0,
        chapter_lists = (previous and previous.chapter_lists) or {},
    }
end

function Library.store_chapters(bucket, manga_id, chapters)
    local next_bucket = {}
    for key, value in pairs(bucket or {}) do
        next_bucket[key] = value
    end
    local lists = {}
    local previous_lists = (bucket and bucket.chapter_lists) or {}
    for key, value in pairs(previous_lists) do
        lists[key] = value
    end
    lists[tostring(manga_id)] = chapters or {}
    next_bucket.chapter_lists = lists
    if type(next_bucket.mangas) ~= "table" then
        next_bucket.mangas = {}
    end
    return next_bucket
end

function Library.index_entry_from_manifest(manifest, chapter)
    if type(manifest) ~= "table" or manifest.chapter_id == nil then
        return nil
    end
    local manga_id = manifest.manga_id or (chapter and chapter.manga_id)
    if manga_id == nil then
        return nil
    end
    local name = ""
    if chapter and type(chapter.name) == "string" and chapter.name ~= "" then
        name = chapter.name
    elseif type(manifest.chapter_title) == "string" then
        name = manifest.chapter_title
    end
    return {
        id = manifest.chapter_id,
        manga_id = manga_id,
        name = name,
        chapter_number = (chapter and chapter.chapter_number) or manifest.chapter_number,
        source_order = (chapter and chapter.source_order) or manifest.source_order or 0,
        page_count = manifest.page_count or #(manifest.pages or {}),
        last_page_read = 0,
        last_read_at = 0,
        is_read = false,
    }
end

function Library.add_index_entry(index_doc, entry)
    local doc = {
        version = 1,
        chapters = {},
    }
    if type(index_doc) == "table" and type(index_doc.chapters) == "table" then
        for key, value in pairs(index_doc.chapters) do
            doc.chapters[key] = value
        end
    end
    if type(entry) == "table" and entry.id ~= nil then
        doc.chapters[tostring(entry.id)] = entry
    end
    return doc
end

function Library.chapters_from_index(index_doc, manga_id)
    local chapters = {}
    local entries = index_doc and index_doc.chapters or {}
    for _, entry in pairs(entries) do
        if type(entry) == "table" and entry.manga_id == manga_id and entry.id ~= nil then
            chapters[#chapters + 1] = entry
        end
    end
    return Library.sort_chapters(chapters, "asc")
end

function Library.chapters_from_manifests(manifests, manga_id)
    local chapters = {}
    for i = 1, #(manifests or {}) do
        local entry = Library.index_entry_from_manifest(manifests[i])
        if entry and entry.manga_id == manga_id then
            chapters[#chapters + 1] = entry
        end
    end
    return chapters
end

function Library.merge_chapters(primary, extra)
    local seen = {}
    local merged = {}
    for i = 1, #(primary or {}) do
        local chapter = primary[i]
        merged[#merged + 1] = chapter
        if chapter.id ~= nil then
            seen[tostring(chapter.id)] = true
        end
    end
    for i = 1, #(extra or {}) do
        local chapter = extra[i]
        if chapter.id ~= nil and not seen[tostring(chapter.id)] then
            merged[#merged + 1] = chapter
            seen[tostring(chapter.id)] = true
        end
    end
    return merged
end

return Library
