--[[--
Minimal JSON codec for GraphQL bodies and responses.

KOReader ships rapidjson, but the client stays on this codec so protocol
tests run under stock Lua 5.1. Objects encode with sorted keys. A dense
sequence is an array; an empty table is an object. Use `Json.array` for
an empty array.
]]

local Json = {}

local array_mt = { __jsontype = "array" }

function Json.array(items)
    local list = {}
    for i = 1, #(items or {}) do
        list[i] = items[i]
    end
    return setmetatable(list, array_mt)
end

function Json.is_array(value)
    if type(value) ~= "table" then
        return false
    end
    local mt = getmetatable(value)
    if type(mt) == "table" and mt.__jsontype == "array" then
        return true
    end
    -- An empty table is an object. Call Json.array() for an empty list.
    if next(value) == nil then
        return false
    end
    local count = 0
    for key in pairs(value) do
        if type(key) ~= "number" or key < 1 or key ~= math.floor(key) then
            return false
        end
        count = count + 1
    end
    return count == #value
end

local function utf8_encode(codepoint)
    if codepoint < 0x80 then
        return string.char(codepoint)
    elseif codepoint < 0x800 then
        return string.char(
            0xC0 + math.floor(codepoint / 0x40),
            0x80 + (codepoint % 0x40)
        )
    elseif codepoint < 0x10000 then
        return string.char(
            0xE0 + math.floor(codepoint / 0x1000),
            0x80 + (math.floor(codepoint / 0x40) % 0x40),
            0x80 + (codepoint % 0x40)
        )
    end
    return string.char(
        0xF0 + math.floor(codepoint / 0x40000),
        0x80 + (math.floor(codepoint / 0x1000) % 0x40),
        0x80 + (math.floor(codepoint / 0x40) % 0x40),
        0x80 + (codepoint % 0x40)
    )
end

local function encode_string(value)
    local escaped = value:gsub('[%z\1-\31\\"]', function(char)
        if char == '"' then return '\\"' end
        if char == "\\" then return "\\\\" end
        if char == "\b" then return "\\b" end
        if char == "\f" then return "\\f" end
        if char == "\n" then return "\\n" end
        if char == "\r" then return "\\r" end
        if char == "\t" then return "\\t" end
        return string.format("\\u%04x", string.byte(char))
    end)
    return '"' .. escaped .. '"'
end

local function encode_number(value)
    if value ~= value or value == math.huge or value == -math.huge then
        return nil, "non-finite number"
    end
    if value == math.floor(value) and math.abs(value) < 1e15 then
        return string.format("%d", value)
    end
    return string.format("%.17g", value)
end

local encode_value

local function encode_array(value)
    local parts = {}
    for i = 1, #value do
        local encoded, err = encode_value(value[i])
        if not encoded then
            return nil, err
        end
        parts[i] = encoded
    end
    return "[" .. table.concat(parts, ",") .. "]"
end

local function encode_object(value)
    local keys = {}
    for key, item in pairs(value) do
        if type(key) == "string" and item ~= nil then
            keys[#keys + 1] = key
        end
    end
    table.sort(keys)
    local parts = {}
    for i = 1, #keys do
        local encoded, err = encode_value(value[keys[i]])
        if not encoded then
            return nil, err
        end
        parts[i] = encode_string(keys[i]) .. ":" .. encoded
    end
    return "{" .. table.concat(parts, ",") .. "}"
end

function encode_value(value)
    local kind = type(value)
    if kind == "nil" then
        return "null"
    elseif kind == "boolean" then
        return value and "true" or "false"
    elseif kind == "number" then
        return encode_number(value)
    elseif kind == "string" then
        return encode_string(value)
    elseif kind == "table" then
        if Json.is_array(value) then
            return encode_array(value)
        end
        return encode_object(value)
    end
    return nil, "unsupported type " .. kind
end

function Json.encode(value)
    return encode_value(value)
end

local parse_value

local function skip(source, index)
    return source:match("^[ \n\r\t]*()", index) or index
end

local function parse_number(source, index)
    local rest = source:sub(index)
    local token = rest:match("^%-?%d+%.%d+[eE][+%-]?%d+")
        or rest:match("^%-?%d+[eE][+%-]?%d+")
        or rest:match("^%-?%d+%.%d+")
        or rest:match("^%-?%d+")
    if not token then
        return nil, "bad number"
    end
    local number = tonumber(token)
    if not number then
        return nil, "bad number"
    end
    return number, index + #token
end

local function parse_unicode_escape(source, index)
    local hex = source:sub(index, index + 3)
    if not hex:match("^%x%x%x%x$") then
        return nil, nil, "bad unicode escape"
    end
    local codepoint = tonumber(hex, 16)
    index = index + 4
    if codepoint >= 0xD800 and codepoint <= 0xDBFF then
        if source:sub(index, index + 1) ~= "\\u" then
            return nil, nil, "bad surrogate pair"
        end
        local low_hex = source:sub(index + 2, index + 5)
        local low = tonumber(low_hex, 16)
        if not low or low < 0xDC00 or low > 0xDFFF then
            return nil, nil, "bad surrogate pair"
        end
        codepoint = 0x10000 + (codepoint - 0xD800) * 0x400 + (low - 0xDC00)
        index = index + 6
    end
    return utf8_encode(codepoint), index
end

local function parse_string(source, index)
    local parts = {}
    index = index + 1
    while index <= #source do
        local char = source:sub(index, index)
        if char == '"' then
            return table.concat(parts), index + 1
        elseif char == "\\" then
            local escaped = source:sub(index + 1, index + 1)
            if escaped == '"' or escaped == "\\" or escaped == "/" then
                parts[#parts + 1] = escaped
                index = index + 2
            elseif escaped == "b" then
                parts[#parts + 1] = "\b"
                index = index + 2
            elseif escaped == "f" then
                parts[#parts + 1] = "\f"
                index = index + 2
            elseif escaped == "n" then
                parts[#parts + 1] = "\n"
                index = index + 2
            elseif escaped == "r" then
                parts[#parts + 1] = "\r"
                index = index + 2
            elseif escaped == "t" then
                parts[#parts + 1] = "\t"
                index = index + 2
            elseif escaped == "u" then
                local text, next_index, err = parse_unicode_escape(source, index + 2)
                if not text then
                    return nil, err
                end
                parts[#parts + 1] = text
                index = next_index
            else
                return nil, "bad string escape"
            end
        else
            parts[#parts + 1] = char
            index = index + 1
        end
    end
    return nil, "unterminated string"
end

local function parse_array(source, index)
    local list = Json.array()
    index = skip(source, index + 1)
    if source:sub(index, index) == "]" then
        return list, index + 1
    end
    while true do
        local value, next_index = parse_value(source, index)
        if type(next_index) ~= "number" then
            return nil, value or "bad array"
        end
        -- Lua cannot store nil inside a sequence. JSON nulls in arrays are omitted.
        if value ~= nil then
            list[#list + 1] = value
        end
        index = skip(source, next_index)
        local mark = source:sub(index, index)
        if mark == "]" then
            return list, index + 1
        elseif mark ~= "," then
            return nil, "bad array"
        end
        index = skip(source, index + 1)
    end
end

local function parse_object(source, index)
    local object = {}
    index = skip(source, index + 1)
    if source:sub(index, index) == "}" then
        return object, index + 1
    end
    while true do
        if source:sub(index, index) ~= '"' then
            return nil, "bad object key"
        end
        local key, key_err_or_index = parse_string(source, index)
        if type(key_err_or_index) ~= "number" then
            return nil, key_err_or_index or "bad object key"
        end
        index = skip(source, key_err_or_index)
        if source:sub(index, index) ~= ":" then
            return nil, "bad object"
        end
        local value, next_index = parse_value(source, skip(source, index + 1))
        if type(next_index) ~= "number" then
            return nil, value or "bad object"
        end
        object[key] = value
        index = skip(source, next_index)
        local mark = source:sub(index, index)
        if mark == "}" then
            return object, index + 1
        elseif mark ~= "," then
            return nil, "bad object"
        end
        index = skip(source, index + 1)
    end
end

function parse_value(source, index)
    index = skip(source, index)
    local char = source:sub(index, index)
    if char == '"' then
        return parse_string(source, index)
    elseif char == "{" then
        return parse_object(source, index)
    elseif char == "[" then
        return parse_array(source, index)
    elseif char == "t" and source:sub(index, index + 3) == "true" then
        return true, index + 4
    elseif char == "f" and source:sub(index, index + 4) == "false" then
        return false, index + 5
    elseif char == "n" and source:sub(index, index + 3) == "null" then
        return nil, index + 4
    elseif char == "-" or char:match("%d") then
        return parse_number(source, index)
    end
    return nil, "unexpected token"
end

function Json.decode(source)
    if type(source) ~= "string" then
        return nil, "expected string"
    end
    local value, index_or_err = parse_value(source, 1)
    if type(index_or_err) ~= "number" then
        return nil, index_or_err or "bad json"
    end
    local tail = skip(source, index_or_err)
    if tail <= #source then
        return nil, "trailing data"
    end
    return value
end

return Json
