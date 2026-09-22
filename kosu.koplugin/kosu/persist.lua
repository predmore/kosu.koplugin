--[[--
Small Lua table dump used for progress, the library cache, and chapter manifests.

The loader runs with an empty environment. Only strings, finite numbers,
booleans, and acyclic tables are accepted.
]]

local Persist = {}

local function is_array(value)
    local count = 0
    for key in pairs(value) do
        if type(key) ~= "number" or key < 1 or key ~= math.floor(key) then
            return false
        end
        count = count + 1
    end
    return count == #value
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

local function dump_value(value, seen)
    local kind = type(value)
    if kind == "string" then
        return string.format("%q", value)
    elseif kind == "number" then
        return encode_number(value)
    elseif kind == "boolean" then
        return value and "true" or "false"
    elseif kind == "nil" then
        return "nil"
    elseif kind ~= "table" then
        return nil, "unsupported type"
    end
    if seen[value] then
        return nil, "cycle"
    end
    seen[value] = true
    local parts = {}
    if is_array(value) then
        for i = 1, #value do
            local encoded, err = dump_value(value[i], seen)
            if not encoded then
                seen[value] = nil
                return nil, err
            end
            parts[i] = encoded
        end
    else
        local keys = {}
        for key, item in pairs(value) do
            if item ~= nil then
                if type(key) ~= "string" then
                    seen[value] = nil
                    return nil, "unsupported key"
                end
                keys[#keys + 1] = key
            end
        end
        table.sort(keys)
        for i = 1, #keys do
            local encoded, err = dump_value(value[keys[i]], seen)
            if not encoded then
                seen[value] = nil
                return nil, err
            end
            parts[i] = "[" .. string.format("%q", keys[i]) .. "]=" .. encoded
        end
    end
    seen[value] = nil
    return "{" .. table.concat(parts, ",") .. "}"
end

function Persist.dump(value)
    local body, err = dump_value(value, {})
    if not body then
        return nil, err
    end
    return "return " .. body .. "\n"
end

function Persist.load(source)
    if type(source) ~= "string" then
        return nil, "expected string"
    end
    local chunk, err = loadstring(source)
    if not chunk then
        return nil, err
    end
    setfenv(chunk, {})
    local ok, value = pcall(chunk)
    if not ok then
        return nil, value
    end
    return value
end

function Persist.write(path, value)
    local text, err = Persist.dump(value)
    if not text then
        return nil, err
    end
    local temporary = path .. ".tmp"
    local file, open_err = io.open(temporary, "wb")
    if not file then
        return nil, open_err
    end
    local written, write_err = file:write(text)
    file:close()
    if not written then
        os.remove(temporary)
        return nil, write_err
    end
    os.remove(path)
    local renamed, rename_err = os.rename(temporary, path)
    if not renamed then
        return nil, rename_err
    end
    return true
end

function Persist.read(path)
    local file, open_err = io.open(path, "rb")
    if not file then
        return nil, open_err
    end
    local text = file:read("*a")
    file:close()
    return Persist.load(text)
end

return Persist
