--[[--
One open chapter.

Page indexes are 0-based. `pages` is a Lua array of absolute image URLs, so
page 0 is `pages[1]`. Direction (RTL manga vs LTR comics) is a gesture concern
and lives in the pager, not here.
]]

local Session = {}

function Session.new(opts)
    local pages = {}
    for i = 1, #(opts.pages or {}) do
        pages[i] = opts.pages[i]
    end
    local count = #pages
    local index = tonumber(opts.index) or 0
    if index < 0 then
        index = 0
    end
    if count > 0 and index > count - 1 then
        index = count - 1
    end
    return {
        chapter_id = opts.chapter_id,
        manga_id = opts.manga_id,
        manga_title = opts.manga_title,
        chapter_title = opts.chapter_title,
        pages = pages,
        index = index,
    }
end

function Session.page_count(session)
    return #session.pages
end

function Session.url(session)
    return session.pages[session.index + 1]
end

function Session.turn(session, delta)
    local count = #session.pages
    local next_index = session.index + delta
    if next_index < 0 then
        return nil, "before_start"
    end
    if next_index >= count then
        return nil, "past_end"
    end
    session.index = next_index
    return session.index
end

function Session.prefetch_indexes(session, count)
    local indexes = {}
    local ahead = tonumber(count) or 0
    if ahead < 1 then
        return indexes
    end
    for step = 1, ahead do
        local index = session.index + step
        if index >= #session.pages then
            break
        end
        indexes[#indexes + 1] = index
    end
    return indexes
end

return Session
