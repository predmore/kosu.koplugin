-- Image headers are read without decoding full-size pages.

local Images = require("kosu.images")

local function image_dimensions(bytes)
    local file = assert(io.tmpfile())
    assert(file:write(bytes))
    assert(file:seek("set", 0))
    local width, height = Images.dimensions(file)
    file:close()
    return width, height
end

local function be16(n)
    return string.char(math.floor(n / 256) % 256, n % 256)
end

local function be32(n)
    return be16(math.floor(n / 65536)) .. be16(n % 65536)
end

local function le16(n)
    return string.char(n % 256, math.floor(n / 256) % 256)
end

return function(same)
    local function image_size(bytes, expected_w, expected_h, label)
        local width, height = image_dimensions(bytes)
        same(width, expected_w, label .. " width")
        same(height, expected_h, label .. " height")
    end

    image_size(string.char(137, 80, 78, 71, 13, 10, 26, 10)
        .. be32(13) .. "IHDR" .. be32(1200) .. be32(800), 1200, 800, "PNG header")
    image_size("GIF89a" .. le16(800) .. le16(1200), 800, 1200, "GIF header")
    image_size(string.char(255, 216, 255, 224) .. be16(4) .. "ab"
        .. string.char(255, 192) .. be16(7) .. string.char(8)
        .. be16(800) .. be16(1200), 1200, 800, "JPEG header after APP segment")
    local webp = "RIFF" .. string.rep("\0", 4) .. "WEBP"
    image_size(webp .. "VP8X" .. string.rep("\0", 4)
        .. string.rep("\0", 4) .. string.char(175, 4, 0, 31, 3, 0),
        1200, 800, "extended WebP header")
    image_size(webp .. "VP8L" .. string.rep("\0", 4)
        .. string.char(47, 175, 196, 199, 0), 1200, 800, "lossless WebP header")
    image_size(webp .. "VP8 " .. string.rep("\0", 4)
        .. string.rep("\0", 3) .. string.char(157, 1, 42)
        .. le16(1200) .. le16(800), 1200, 800, "lossy WebP header")
    image_size("invalid image", nil, nil, "unsupported header")
    image_size(string.char(255, 216, 255, 224, 0), nil, nil, "truncated JPEG header")
end
