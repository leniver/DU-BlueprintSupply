-- Reads the blueprint JSONs pasted in the board: each one is a list of {Id, Name, Quantity, Category}, as the game
-- copies it from a blueprint. Several lists can follow each other; the same item in several lists is summed.
-- Only the entries count: the brackets and commas around them are skipped, so a paste whose outer [ ] merged with
-- the paste block's own brackets ("[[ {...}, {...} ]]", seen in game 2026-12-19) still reads. Anything else is an error.
--
-- An entry is a flat object: it is read with Lua's string functions (run in C), not with dkjson, which reads one
-- character at a time in Lua. 14 blueprints of 650 entries took 1.2 million instructions with dkjson in onStart and
-- stopped the board ("Lua: CPU Overload, shutdown", 2026-12-19). Run inside a coroutine, parse also yields every
-- `slice` entries, so the board can spread a long list over several runs.

local Blueprints = {}

local tointeger, ceil = math.tointeger, math.ceil
local find, sub, match = string.find, string.sub, string.match

---@class SupplyItem
---@field id integer
---@field name string
---@field category string
---@field needed number Sum of the quantities of every pasted blueprint
---@field target integer Amount the units maintain in the final container (needed, rounded up)
---@field icon string|nil Icon path, "@" for "resources_generated/"
---@field isMaterial boolean|nil Honeycomb: moved from storage first, then made by a factory
---@field done boolean|nil The final container holds the target
---@field have number|nil Amount in the final container (read, or estimated between reads)
---@field stockEmpty boolean|nil A transfer unit found less than a batch of it in storage
---@field transferRetryAt number|nil
---@field makeRetryAt number|nil
---@field lastTried number|nil
---@field producers table<integer, boolean>|nil Unit types its recipes list
---@field recipeCount integer|nil
---@field makers integer|nil Linked factories that can make it
---@field refusedBy table|nil Units NQ refused it to
---@field problem integer|nil Screen status while it waits for a retry
---@field batch integer|nil What a transfer unit moves per batch
---@field factoryBatch number|nil What a factory makes per batch, read from the units
---@field stock number|nil Amount in the storage, when linked and read
---@field liveHave number|nil Amount in the final container as a unit delivering there last counted it
---@field liveAt number|nil
---@field doneAt number|nil
---@field transfers table|nil Transfer units working on it
---@field extraRetryAt number|nil No second transfer unit before then
---@field transferJamAt number|nil When a transfer unit last let it go for lack of stock
---@field onTheWay number|nil Amount the transfer units carry to the final container now
---@field factories table|nil Factories working on it
---@field moved table|nil Transfer batches since the last reads: {end time, amount, start time}
---@field made table|nil Factory batches into the storage since its last read
---@field madeFinal table|nil Factory batches into the final container since its last read

local ESCAPES = { ['"'] = '"', ['\\'] = '\\', ['/'] = '/', b = '\b', f = '\f', n = '\n', r = '\r', t = '\t' }

---@param text string
---@param position integer
---@return integer
local function lineOf(text, position)
    local _, newlines = sub(text, 1, position):gsub("\n", "")
    return newlines + 1
end

-- A JSON string starting at pos (its opening quote): its value and the position after it, or nil and an error
local function readString(text, pos)
    local from, parts = pos + 1, nil
    while true do
        local at = find(text, '["\\]', from)
        if at == nil then
            return nil, "a text is not closed"
        end
        local piece = sub(text, from, at - 1)
        if sub(text, at, at) == '"' then
            if parts == nil then
                return piece, at + 1
            end
            parts[#parts + 1] = piece
            return table.concat(parts), at + 1
        end
        parts = parts or {}
        parts[#parts + 1] = piece
        local escape = sub(text, at + 1, at + 1)
        if escape == "u" then
            parts[#parts + 1] = utf8.char(tonumber(sub(text, at + 2, at + 5), 16) or 63)
            from = at + 6
        else
            parts[#parts + 1] = ESCAPES[escape] or escape
            from = at + 2
        end
    end
end

-- A flat object starting at pos (its "{"): its fields and the position after its "}", or nil and an error
local function readEntry(text, pos)
    local entry, at = {}, pos + 1
    while true do
        local _, last, character = find(text, "^%s*(.)", at)
        if character == nil then
            return nil, "an entry is not closed"
        elseif character == "}" then
            return entry, last + 1
        elseif character == "," then
            at = last + 1
        elseif character == '"' then
            local key, after = readString(text, last)
            if key == nil then
                return nil, after
            end
            local _, colon = find(text, "^%s*:%s*", after)
            if colon == nil then
                return nil, '":" expected after "' .. key .. '"'
            end
            at = colon + 1
            if sub(text, at, at) == '"' then
                local value, next = readString(text, at)
                if value == nil then
                    return nil, next
                end
                entry[key], at = value, next
            else
                local word = match(text, "^[%w%.%-%+]+", at)
                if word == nil then
                    return nil, 'a value expected after "' .. key .. '"'
                end
                entry[key], at = tonumber(word) or word, at + #word
            end
        else
            return nil, 'unexpected "' .. character .. '"'
        end
    end
end

---@param text string|nil
---@param _ any (was dkjson; not used any more)
---@param slice integer|nil Inside a coroutine, yield after this many entries
---@return SupplyItem[]|nil items
---@return integer|string entries Number of entries read, or the error
function Blueprints.parse(text, _, slice)
    text = text or ""
    local items, byId = {}, {}
    local entries, pos = 0, 1
    local yielding = slice ~= nil and coroutine.isyieldable()
    while true do
        local start = find(text, "%S", pos)
        if start == nil then
            break
        end
        local character = sub(text, start, start)
        if character == "[" or character == "]" or character == "," then
            pos = start + 1
        elseif character ~= "{" then
            return nil, string.format("Blueprint JSON, line %d: unexpected \"%s\" (paste only the JSON copied from a blueprint)",
                lineOf(text, start), character)
        else
            local entry, after = readEntry(text, start)
            if entry == nil then
                return nil, string.format("Blueprint JSON, line %d: %s", lineOf(text, start), tostring(after))
            end
            entries = entries + 1
            local id = tointeger(tonumber(entry.Id))
            local quantity = tonumber(entry.Quantity)
            if id == nil or quantity == nil then
                return nil, string.format("Blueprint JSON, line %d: Id or Quantity missing", lineOf(text, start))
            end
            local item = byId[id]
            if item == nil then
                item = {
                    id = id,
                    name = tostring(entry.Name or id),
                    category = tostring(entry.Category or ""),
                    needed = 0,
                    target = 0,
                }
                byId[id] = item
                items[#items + 1] = item
            end
            item.needed = item.needed + quantity
            pos = after
            if yielding and entries % slice == 0 then
                coroutine.yield("Reading the blueprints", entries)
            end
        end
    end
    Blueprints.setTargets(items)
    return items, entries
end

-- Calls fn with each flat object of a text (other characters than brackets, commas and spaces are an error); returns
-- nil or the error. For the databank's older JSON list.
function Blueprints.eachEntry(text, fn)
    local pos = 1
    while true do
        local start = find(text, "[^%s%[%],]", pos)
        if start == nil then
            return nil
        end
        if sub(text, start, start) ~= "{" then
            return 'unexpected "' .. sub(text, start, start) .. '"'
        end
        local entry, after = readEntry(text, start)
        if entry == nil then
            return after
        end
        fn(entry)
        pos = after
    end
end

-- The amount the units maintain: what is needed, rounded up to a whole unit
function Blueprints.setTargets(items)
    for _, item in ipairs(items) do
        -- The small margin keeps float sums such as 2.9999999 from asking one more
        item.target = tointeger(ceil(item.needed - 1e-6)) or 0
    end
end

return Blueprints
