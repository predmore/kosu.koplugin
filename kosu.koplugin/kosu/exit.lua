--[[--
Where Kosu goes when the user leaves a screen.

The pager and the menus call these helpers. Closing a screen never deletes
cached pages or reading progress. The reader only closes itself, so the
chapter list or the library underneath stays put. Closing the library
dismisses KOReader's own menu as well, which returns to the file manager
or the book that was already open.
]]

local Exit = {}

function Exit.reader_close_plan(under)
    local reveal = "library"
    if under == "chapters" then
        reveal = "chapters"
    end
    return {
        reveal = reveal,
        dismiss_under = false,
        push_progress = true,
        delete_cache = false,
        delete_progress = false,
    }
end

function Exit.menu_close_action(kind, host)
    -- The library leaves KOReader. A menu-kind close does the same.
    -- Chapter lists, pre-cache, servers, and any other menu (including
    -- login) close just that widget.
    if kind == "chapters" then
        return {
            destination = "library",
            dismiss_koreader_menu = false,
            delete_cache = false,
            delete_progress = false,
        }
    end
    if kind == "precache" then
        return {
            destination = "chapters",
            dismiss_koreader_menu = false,
            delete_cache = false,
            delete_progress = false,
        }
    end
    if kind ~= "library" and kind ~= "menu" then
        return {
            destination = "library",
            dismiss_koreader_menu = false,
            delete_cache = false,
            delete_progress = false,
        }
    end
    local destination = "filemanager"
    if host == "book" then
        destination = "book"
    end
    return {
        destination = destination,
        dismiss_koreader_menu = true,
        delete_cache = false,
        delete_progress = false,
    }
end

function Exit.after_close(kind, under, host)
    if kind == "reader" then
        return Exit.reader_close_plan(under)
    end
    return Exit.menu_close_action(kind, host)
end

-- A fetch that finishes after Close, a server change, or a newer fetch
-- must not paint that old result onto the shelf.
function Exit.library_refresh_applies(request, active_server_id, open_menu, latest_id)
    if type(request) ~= "table" or request.id ~= latest_id then
        return false
    end
    if active_server_id == nil or request.server_id ~= active_server_id then
        return false
    end
    return request.menu == open_menu
end

-- The shelf is not the screen the user is looking at. A library walk must
-- not fetch, paint, or open a dialog until these are gone.
function Exit.shelf_is_covered(front)
    if type(front) ~= "table" then
        return false
    end
    return front.reader == true
        or front.chapters == true
        or front.precache == true
        or front.servers == true
        or front.sources == true
end

-- Resume only the walk for this server, and only when it has not finished.
function Exit.fill_can_resume(fill, server_id)
    if type(fill) ~= "table" or server_id == nil or fill.server_id ~= server_id then
        return false
    end
    if fill.done and not fill.stalled then
        return false
    end
    return true
end

-- Next/previous chapter closes the pager only to open another one. That
-- close is not a return to the shelf, so the library walk stays paused.
function Exit.reader_close_releases_library(handoff)
    return handoff ~= true
end

-- `want_list` is true after delete, where the servers screen should come
-- back once the shelf matches. A prompt or a stale fetch stays in front.
function Exit.reopen_servers(outcome, want_list)
    if outcome == "prompt" or outcome == "stale" or outcome == "error" or outcome == "deferred" then
        return false
    end
    if not outcome then
        return true
    end
    if not want_list then
        return false
    end
    return outcome == "ready" or outcome == "closed"
end

function Exit.with_close_row(items, label, on_close)
    if type(items) ~= "table" then
        return items
    end
    if items[1] and items[1].kosu_close then
        return items
    end
    table.insert(items, 1, {
        kosu_close = true,
        text = label or "Close",
        callback = on_close,
    })
    return items
end

--- Walk Back from the top of a stack until the user is outside Kosu.
-- `stack` is top-first and is not modified.
function Exit.walk_back(stack, host)
    local rest = {}
    for i = 1, #stack do
        rest[i] = stack[i]
    end
    local guard = 0
    while rest[1] do
        guard = guard + 1
        if guard > 8 then
            return "trapped"
        end
        local kind = table.remove(rest, 1)
        local plan = Exit.after_close(kind, rest[1], host)
        if plan.delete_cache or plan.delete_progress then
            return "deleted"
        end
        if kind == "reader" then
            if plan.dismiss_under then
                return "trapped"
            end
        elseif plan.dismiss_koreader_menu then
            return plan.destination
        end
    end
    if host == "book" then
        return "book"
    end
    return "filemanager"
end

return Exit
