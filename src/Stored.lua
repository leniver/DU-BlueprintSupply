-- The list of what the blueprints need, kept in a linked databank. What is new in the BLUEPRINTS block (a fresh
-- paste, or one added below the previous ones) is added once: a board restart adds nothing more, and a new board
-- configuration, which empties the block, doesn't lose the list. /reset clears the databank: the list becomes what the
-- block holds then.
--
-- The list is stored one item per line ("BS2" first, then id, category, needed, name separated by tabs), read with
-- Lua's string functions: the JSON of the first version cost 430,000 instructions to read back for 140 items. A
-- databank still holding that JSON is read once with the blueprint parser, then written in lines.

local Blueprints = require("Blueprints")

local Stored = {}

local NEEDS = "blueprintSupply.needs"
local BLOCK = "blueprintSupply.block" -- the BLUEPRINTS block as last added
local HEADER = "BS2\n"

local tointeger = math.tointeger

local function trim(text)
    return (tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function read(databank, key)
    local ok, value = pcall(databank.getStringValue, key)
    return ok and type(value) == "string" and value or ""
end

-- The part of the block not added yet
local function newPart(text, last)
    if text == "" or text == last then
        return ""
    end
    if last ~= "" and text:sub(1, #last) == last then
        return text:sub(#last + 1)
    end
    return text -- replaced by another paste
end

-- The stored list, from lines or from the first version's JSON
local function readList(value)
    local list, byId = {}, {}
    local function add(id, name, category, needed)
        id = tointeger(tonumber(id))
        if id ~= nil and byId[id] == nil then
            local item = { id = id, name = tostring(name or id), category = tostring(category or ""),
                needed = tonumber(needed) or 0, target = 0 }
            byId[id] = item
            list[#list + 1] = item
        end
    end
    if value:sub(1, #HEADER) == HEADER then
        for id, category, needed, name in value:gmatch("(%d+)\t([^\t\n]*)\t([^\t\n]*)\t([^\n]*)") do
            add(id, name, category, needed)
        end
    elseif value:find("^%s*%[") then
        Blueprints.eachEntry(value, function(entry)
            add(entry.i, entry.n, entry.c, entry.q)
        end)
    end
    return list, byId
end

local function clean(text)
    return (tostring(text):gsub("[\t\n\r]", " "))
end

local function writeList(list)
    local lines = { HEADER }
    for _, item in ipairs(list) do
        lines[#lines + 1] = string.format("%d\t%s\t%.17g\t%s\n", item.id, clean(item.category), item.needed, clean(item.name))
    end
    return table.concat(lines)
end

---@param databank table
---@param text string|nil The BLUEPRINTS block
---@param slice integer|nil Inside a coroutine, the parse yields every slice entries
---@return SupplyItem[]|nil items The whole stored list
---@return integer|string added Entries added from the block, or the error
function Stored.load(databank, text, slice)
    text = trim(text)
    local stored = read(databank, NEEDS)
    local list, byId = readList(stored)
    local part = newPart(text, read(databank, BLOCK))
    local added = 0
    if part ~= "" then
        local items, countOrError = Blueprints.parse(part, nil, slice)
        if items == nil then
            return nil, countOrError
        end
        added = countOrError
        for _, item in ipairs(items) do
            local existing = byId[item.id]
            if existing ~= nil then
                existing.needed = existing.needed + item.needed
            else
                byId[item.id] = item
                list[#list + 1] = item
            end
        end
    end
    if part ~= "" or (stored ~= "" and stored:sub(1, #HEADER) ~= HEADER) then
        databank.setStringValue(NEEDS, writeList(list))
        databank.setStringValue(BLOCK, text)
    end
    Blueprints.setTargets(list)
    return list, added
end

-- Forgets the stored list
function Stored.reset(databank)
    pcall(databank.clearValue, NEEDS)
    pcall(databank.clearValue, BLOCK)
end

return Stored
