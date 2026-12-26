-- File-backed ImageWidgets must not use KOReader's 8 MiB icon cache.
-- A color page or a native-size cover can be larger than that cache, and
-- ImageCache:insert then crashes with "not enough storage for cache".

return function(check)
    local function read_file(path)
        local handle = assert(io.open(path, "rb"))
        local body = handle:read("*a")
        handle:close()
        return body
    end

    local function file_widgets_skip_cache(path)
        local body = read_file(path)
        local count = 0
        for block in body:gmatch("ImageWidget:new%s*(%b{})") do
            if block:find("file%s*=") then
                count = count + 1
                check(block:find("file_do_cache%s*=%s*false"),
                    path .. " file ImageWidget disables the icon cache")
            end
        end
        check(count > 0, path .. " loads at least one image file")
    end

    file_widgets_skip_cache("kosu.koplugin/kosu/ui/reader.lua")
    file_widgets_skip_cache("kosu.koplugin/kosu/ui/shelf.lua")
end
