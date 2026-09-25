return function(check, same)
    local Cache = require("kosu.cache")
    same(Cache.AUTO_LIMIT_BYTES, 256 * 1024 * 1024, "automatic cache defaults to 256 MB")

    local entries = {
        { path = "old-chapter", size = 200, used_at = 1 },
        { path = "new-chapter", size = 80, used_at = 3 },
        { path = "cover", size = 10, used_at = 2 },
        { path = "offline-chapter", size = 1000, used_at = 0, protected = true },
        { path = "offline-cover", size = 100, used_at = 0, protected = true },
    }
    local remove = Cache.prune_plan(entries, 100)
    same(#remove, 1, "pruning removes only enough automatic data to fit")
    same(remove[1], "old-chapter", "the oldest automatic chapter goes first")
    check(#Cache.prune_plan(entries, 300) == 0, "cache under the limit is kept")
    local all_auto = Cache.prune_plan(entries, 0)
    same(#all_auto, 3, "offline chapters and covers stay protected above the limit")
end
