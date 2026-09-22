--[[--
Where Kosu goes when the user leaves a screen.

The pager and the menus call these helpers. Closing a screen never deletes
cached pages or reading progress. The reader only closes itself, so the
chapter list or the library underneath stays put. The library and the Kosu
menu dismiss KOReader's own menu as well, which is what returns to the file
manager or the book that was already open.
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
    -- Only the library and the Kosu menu leave KOReader. Chapter lists,
    -- pre-cache, servers, and any other menu (including login) close just
    -- that widget.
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
