-- File-backed ImageWidgets must not use KOReader's 8 MiB icon cache.
-- A native-size cover can be larger than that cache, and ImageCache:insert
-- then crashes with "not enough storage for cache". Reader pages are decoded
-- by the pager itself, so they never enter that cache.

return function(check)
    local function read_file(path)
        local handle = assert(io.open(path, "rb"))
        local body = handle:read("*a")
        handle:close()
        return body
    end

    local function file_widgets_skip_cache(path, expect_file)
        local body = read_file(path)
        local count = 0
        for block in body:gmatch("ImageWidget:new%s*(%b{})") do
            if block:find("file%s*=") then
                count = count + 1
                check(block:find("file_do_cache%s*=%s*false"),
                    path .. " file ImageWidget disables the icon cache")
            end
        end
        if expect_file then
            check(count > 0, path .. " loads at least one image file")
        else
            check(count == 0, path .. " does not decode page files through ImageWidget")
        end
    end

    file_widgets_skip_cache("kosu.koplugin/kosu/ui/reader.lua", false)
    file_widgets_skip_cache("kosu.koplugin/kosu/ui/shelf.lua", true)
end
