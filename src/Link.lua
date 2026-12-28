-- Boards that share a databank find each other. Every board runs the same configuration; its links give its role:
-- the board with the screen is the master, a board with a databank and no screen is a satellite (Satellite.lua).
--
-- Each board writes its heartbeat about every second, under its own key ("blueprintSupply.board.<local id>": no two
-- boards ever write the same key), and reads the others'. A heartbeat is one line of tab-separated fields: format,
-- role, the ark time it was written, the board's name, its transfer units and its factory units. The time also
-- measures the databank's delay between two boards: how long after its writing a heartbeat shows on this board.

local Link = {}
Link.__index = Link

local PREFIX = "blueprintSupply.board."
local KEY_PATTERN = "^blueprintSupply%.board%.(%d+)$"
local FORMAT = "BSL1"
local BEAT = 1 -- seconds between two heartbeats of a board
local STALE = 5 -- seconds without a new heartbeat before a board counts as gone
local SAMPLES = 10 -- heartbeats that measure the delay

local tointeger = math.tointeger

-- The databank's keys: getKeyList, or the older getKeys (a JSON list of strings)
local function keyList(databank)
    local ok, keys = pcall(databank.getKeyList)
    if ok and type(keys) == "table" then
        return keys
    end
    local list = {}
    local okJson, json = pcall(databank.getKeys)
    if okJson and type(json) == "string" then
        for key in json:gmatch('"([^"]*)"') do
            list[#list + 1] = key
        end
    end
    return list
end

local function read(databank, key)
    local ok, value = pcall(databank.getStringValue, key)
    return ok and type(value) == "string" and value or ""
end

local function field(value)
    return (tostring(value):gsub("[\t\n\r]", " "))
end

---@param options {databank:table, id:integer, role:string, name:string, transfers:integer, factories:integer}
function Link.new(options)
    local self = setmetatable({}, Link)
    self.databank = options.databank
    self.id = options.id
    self.role = options.role
    self.key = PREFIX .. options.id
    -- The heartbeat around its time (a name may hold "%": no format string)
    self.head = FORMAT .. "\t" .. options.role .. "\t"
    self.tail = table.concat({ "", field(options.name), options.transfers, options.factories }, "\t")
    self.boards = {} -- the other boards seen, by local id
    return self
end

-- Writes this board's heartbeat, once per BEAT at most
function Link:beat(time)
    if self.beatAt ~= nil and time - self.beatAt < BEAT then
        return
    end
    self.beatAt = time
    self.databank.setStringValue(self.key, self.head .. string.format("%.3f", time) .. self.tail)
end

-- Clears this board's heartbeat (it stops): the others see it gone at their next read
function Link:leave()
    pcall(self.databank.clearValue, self.key)
end

-- Writes the heartbeat and reads the others'. Returns three lists, by local id: the boards up since the last call,
-- the boards gone, and the boards whose delay was just measured (median and max in board.delay, board.delayMax).
-- A board is up once its heartbeat changed while this board watched: a key left by a board that stopped without
-- clearing it never changes. It is gone after STALE seconds without a new heartbeat, or once its key is cleared.
function Link:poll(time)
    self:beat(time)
    local up, gone, measured, seen = {}, {}, {}, {}
    for _, key in ipairs(keyList(self.databank)) do
        local id = tointeger(tonumber(tostring(key):match(KEY_PATTERN)))
        if id ~= nil and id ~= self.id then
            seen[id] = true
            local board = self.boards[id]
            if board == nil then
                board = { id = id }
                self.boards[id] = board
            end
            local format, role, written, name, transfers, factories =
                read(self.databank, key):match("^(%w+)\t(%a+)\t([%d%.]+)\t([^\t]*)\t(%d+)\t(%d+)$")
            written = tonumber(written)
            if format == FORMAT and written ~= nil and written ~= board.writtenAt then
                if board.writtenAt ~= nil then
                    board.changedAt = time
                    if not board.up then
                        board.up, board.samples = true, {}
                        up[#up + 1] = board
                    end
                    if board.samples ~= nil then
                        board.samples[#board.samples + 1] = time - written
                        if #board.samples == SAMPLES then
                            table.sort(board.samples)
                            board.delay, board.delayMax = board.samples[SAMPLES // 2 + 1], board.samples[SAMPLES]
                            board.samples = nil
                            measured[#measured + 1] = board
                        end
                    end
                end
                board.writtenAt, board.role, board.name = written, role, name
                board.transfers, board.factories = tonumber(transfers), tonumber(factories)
            end
        end
    end
    for id, board in pairs(self.boards) do
        if not seen[id] then
            board.writtenAt = nil -- a key written again later must change once more before the board is up
        end
        if board.up and (not seen[id] or time - board.changedAt > STALE) then
            board.up = false
            gone[#gone + 1] = board
        end
    end
    local function byId(a, b)
        return a.id < b.id
    end
    table.sort(up, byId)
    table.sort(gone, byId)
    table.sort(measured, byId)
    return up, gone, measured
end

-- The master the boards follow: the live master board with the lowest local id, this one included when it is one
---@return table|nil board nil when it is this board or none is up
---@return boolean selfMaster whether this board is that master
function Link:master()
    local best
    for id, board in pairs(self.boards) do
        if board.up and board.role == "master" and (best == nil or id < best.id) then
            best = board
        end
    end
    if self.role == "master" and (best == nil or self.id < best.id) then
        return nil, true
    end
    return best, false
end

-- "name [local id]" for the Lua chat. A name the game gave already ends with the id ("Programming board xs [4890]",
-- seen in game 2026-12-28): not twice.
function Link.label(board)
    local name, id = board.name or "board", "[" .. board.id .. "]"
    if name:find(id, 1, true) then
        return name
    end
    return name .. " " .. id
end

return Link
