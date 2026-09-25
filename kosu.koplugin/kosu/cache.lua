-- Select the oldest automatic downloads until their total fits the budget.
-- Entries marked for offline use never count toward that budget.
local Cache = {}

Cache.AUTO_LIMIT_BYTES = 256 * 1024 * 1024

function Cache.prune_plan(entries, limit)
    limit = limit or Cache.AUTO_LIMIT_BYTES
    local automatic = {}
    local total = 0
    for i = 1, #(entries or {}) do
        local entry = entries[i]
        if not entry.protected then
            total = total + (entry.size or 0)
            automatic[#automatic + 1] = entry
        end
    end
    table.sort(automatic, function(a, b)
        if a.used_at == b.used_at then
            return a.path < b.path
        end
        return (a.used_at or 0) < (b.used_at or 0)
    end)
    local remove = {}
    for i = 1, #automatic do
        if total <= limit then
            break
        end
        local entry = automatic[i]
        remove[#remove + 1] = entry.path
        total = total - (entry.size or 0)
    end
    return remove
end

return Cache
