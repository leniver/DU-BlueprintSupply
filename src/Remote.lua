-- The master drives a satellite board's units through the shared databank (Link.lua finds the boards). Both sides use
-- this module, so the format can't drift apart.
--
-- * The satellite reports its units under its own key, "blueprintSupply.units.<satellite id>": a header (format, its
--   instance, the master run and the last command it applied), then one line per unit (local id, item id, name,
--   state, output, batches since its start, amount in its output, Maintain amount, first product and its quantity,
--   output containers, input containers).
-- * The master writes the commands for a satellite under its own key, "blueprintSupply.commands.<satellite
--   id>.<master id>": a header (format, its run, the satellite instance they are for), then one line per command not
--   applied yet (sequence number, unit, operation, arguments). A run and an instance are their board's start time, so
--   commands are never replayed to a restarted satellite, nor taken from a master's earlier run.
-- * On the master each satellite unit is an element with the functions Supply uses (getState, getInfo, setOutput,
--   startMaintain, stop...). Until the satellite applied the last setOutput, startMaintain or hard stop sent to a
--   unit, its state reads unknown (0) and its info empty: no decision rests on a report older than the command. A
--   soft stop doesn't wait so: the unit goes on with its batch, which stays counted.

local Remote = {}
Remote.__index = Remote

local UNITS_PREFIX = "blueprintSupply.units."
local COMMANDS_PREFIX = "blueprintSupply.commands."
local REPORT_FORMAT = "BSU1"
local COMMANDS_FORMAT = "BSC1"
local MAX_QUEUE = 300 -- commands waiting for one satellite: beyond, it doesn't apply them (it follows another master)

local tointeger, concat = math.tointeger, table.concat

function Remote.unitsKey(satelliteId)
    return UNITS_PREFIX .. satelliteId
end

function Remote.commandsKey(satelliteId, masterId)
    return COMMANDS_PREFIX .. satelliteId .. "." .. masterId
end

local function read(databank, key)
    local ok, value = pcall(databank.getStringValue, key)
    return ok and type(value) == "string" and value or ""
end
Remote.readValue = read -- (not Remote.read: the master's Remote:read below)

-- A number as text without loss ("" for nil): a honeycomb's amount is in NQ's unit, x 2^24
local function num(value)
    if value == nil then
        return ""
    end
    if math.type(value) == "integer" then
        return tostring(value)
    end
    return string.format("%.17g", value)
end

local function field(value)
    return (tostring(value or ""):gsub("[\t\n\r,]", " "))
end

local function ids(list)
    local parts = {}
    for index, id in ipairs(list or {}) do
        parts[index] = num(id)
    end
    return concat(parts, ",")
end

local function idList(text)
    local list = {}
    for id in tostring(text or ""):gmatch("[^,]+") do
        list[#list + 1] = tointeger(tonumber(id))
    end
    return list
end

local function toId(value)
    if type(value) == "table" then
        value = value.id
    end
    return tointeger(tonumber(value))
end

-- The local ids on an element's plugs of one side, but one (the board's own)
local function plugIds(element, getter, excluded)
    local list = {}
    local ok, plugs = pcall(element[getter])
    if ok and type(plugs) == "table" then
        for _, plug in pairs(plugs) do
            local id = type(plug) == "table" and toId(plug.elementId) or nil
            if id ~= nil and id ~= excluded then
                list[#list + 1] = id
            end
        end
    end
    return list
end

------------------------------------------------------------------------------------------------------------------------
-- Satellite side

-- What doesn't change while the board runs: local id, item id, name, plugs (the board's own control plug left out)
function Remote.describe(element, boardId)
    return { id = element.getLocalId(), itemId = element.getItemId(), name = element.getName(),
        outIds = plugIds(element, "getOutPlugs", boardId), inIds = plugIds(element, "getInPlugs", boardId) }
end

-- One unit's report line: its description and what it does now
function Remote.reportLine(element, description)
    local okState, state = pcall(element.getState)
    local okInfo, info = pcall(element.getInfo)
    info = okInfo and type(info) == "table" and info or {}
    local product = type(info.currentProducts) == "table" and info.currentProducts[1] or nil
    local okOutputs, outputs = pcall(element.getOutputs)
    local output = okOutputs and type(outputs) == "table" and toId(outputs[1]) or nil
    if output == nil and product ~= nil then
        output = toId(product)
    end
    return concat({ num(description.id), num(description.itemId), field(description.name),
        num(okState and tonumber(state) or 0), num(output), num(tonumber(info.unitsProduced)),
        num(tonumber(info.currentProductAmount)), num(tonumber(info.maintainProductAmount)),
        num(product and toId(product)), num(type(product) == "table" and tonumber(product.quantity) or nil),
        ids(description.outIds), ids(description.inIds) }, "\t")
end

function Remote.encodeReport(instance, run, ack, lines)
    return concat({ REPORT_FORMAT, instance, run or "", num(ack or 0) }, "\t") .. "\n" .. concat(lines, "\n")
end

-- The commands for this satellite: the master's run, the instance they are for, and the list in order
function Remote.decodeCommands(text)
    local run, instance, commands
    for line in tostring(text or ""):gmatch("[^\n]+") do
        if run == nil then
            local format
            format, run, instance = line:match("^(%w+)\t([^\t]+)\t([^\t]+)$")
            if format ~= COMMANDS_FORMAT then
                return nil
            end
            commands = {}
        else
            local seq, unit, op, a, b = line:match("^(%d+)\t(%d+)\t(%a)\t([^\t]*)\t([^\t]*)$")
            if seq ~= nil then
                commands[#commands + 1] = { seq = tointeger(tonumber(seq)), unit = tointeger(tonumber(unit)), op = op,
                    a = tonumber(a), b = tonumber(b) }
            end
        end
    end
    return run, instance, commands
end

-- Runs a command on the satellite's own unit
function Remote.apply(element, command)
    if command.op == "o" then
        element.setOutput(tointeger(command.a) or command.a)
    elseif command.op == "m" then
        element.startMaintain(tointeger(command.a) or command.a)
    elseif command.op == "s" then
        element.stop(command.a == 1, command.b == 1)
    end
end

------------------------------------------------------------------------------------------------------------------------
-- Master side

---@param databank table
---@param masterId integer
---@param run string The master's run: its start time
function Remote.new(databank, masterId, run)
    local self = setmetatable({}, Remote)
    self.databank, self.masterId, self.run = databank, masterId, run
    self.seq = 0
    self.satellites = {} -- by satellite id: instance, ack, queue, units by local id
    return self
end

local function decodeReport(text)
    local header, units
    for line in text:gmatch("[^\n]+") do
        if header == nil then
            local format, instance, run, ack = line:match("^(%w+)\t([^\t]+)\t([^\t]*)\t(%d+)$")
            if format ~= REPORT_FORMAT then
                return nil
            end
            header, units = { instance = instance, run = run, ack = tointeger(tonumber(ack)) or 0 }, {}
        else
            local f, pos = {}, 1
            while true do
                local tab = line:find("\t", pos, true)
                f[#f + 1] = line:sub(pos, (tab or 0) - 1)
                if tab == nil then
                    break
                end
                pos = tab + 1
            end
            local id = tointeger(tonumber(f[1]))
            if id ~= nil and #f >= 12 then
                units[#units + 1] = { id = id, itemId = tointeger(tonumber(f[2])), name = f[3],
                    state = tointeger(tonumber(f[4])) or 0, output = tointeger(tonumber(f[5])),
                    produced = tonumber(f[6]), current = tonumber(f[7]), maintain = tonumber(f[8]),
                    productId = tointeger(tonumber(f[9])), productQuantity = tonumber(f[10]),
                    outIds = idList(f[11]), inIds = idList(f[12]) }
            end
        end
    end
    return header, units
end

-- Whether the satellite applied the last command that changes what a unit does (setOutput, startMaintain, hard stop)
local function settled(self, satellite, unit)
    return unit.critical == 0 or (satellite.ackRun == self.run and satellite.ack >= unit.critical)
end

function Remote:queue(satellite, unit, critical, op, a, b)
    self.seq = self.seq + 1
    satellite.queue[#satellite.queue + 1] = { self.seq, unit.id, op, num(a), num(b) }
    satellite.dirty = true
    if critical then
        unit.critical = self.seq
    end
    if #satellite.queue > MAX_QUEUE then
        -- It applies none (it follows another master, or fails): the queue never grows beyond
        satellite.queue, satellite.stuck = {}, true
    end
end

-- The element the master's Supply drives for a satellite unit
function Remote:element(satellite, unit)
    local element = {}
    local function plugs(list)
        local result = {}
        for index, id in ipairs(list) do
            result[index] = { elementId = id }
        end
        return result
    end
    element.getClass = function() return "RemoteUnit" end
    element.getLocalId = function() return unit.id end
    element.getItemId = function() return unit.report.itemId end
    element.getName = function() return unit.report.name end
    element.getOutPlugs = function() return plugs(unit.report.outIds) end
    element.getInPlugs = function() return plugs(unit.report.inIds) end
    element.getState = function()
        return settled(self, satellite, unit) and unit.report.state or 0
    end
    element.getInfo = function()
        if not settled(self, satellite, unit) then
            return {}
        end
        local report = unit.report
        return { unitsProduced = report.produced, currentProductAmount = report.current,
            maintainProductAmount = report.maintain, currentProducts = report.productId
                and { { id = report.productId, quantity = report.productQuantity } } or {} }
    end
    element.getOutputs = function()
        return unit.report.output and { unit.report.output } or {}
    end
    element.setOutput = function(id)
        self:queue(satellite, unit, true, "o", id)
        return 0
    end
    element.startMaintain = function(amount)
        self:queue(satellite, unit, true, "m", amount)
    end
    element.stop = function(force, allowLoss)
        self:queue(satellite, unit, force == true, "s", force and 1 or 0, allowLoss and 1 or 0)
    end
    return element
end

-- Reads the reports of the satellites up (boards: Link's). Returns the satellites whose report changed, or whose
-- queue overflowed: { id, restarted (its board restarted: commands sent before are void), stuck (it applied none of
-- MAX_QUEUE commands), units = { { id, element }, ... } }. A unit keeps its table, and so its element, as long as its
-- satellite runs.
function Remote:read(boards)
    local changed = {}
    for id, board in pairs(boards) do
        if board.up and board.role == "satellite" then
            local satellite = self.satellites[id]
            if satellite == nil then
                satellite = { id = id, queue = {}, units = {}, list = {}, ack = 0 }
                self.satellites[id] = satellite
            end
            local stuck = satellite.stuck == true
            satellite.stuck = nil
            local text = read(self.databank, Remote.unitsKey(id))
            if text == satellite.text then
                if stuck then
                    changed[#changed + 1] = { id = id, stuck = true, units = satellite.list }
                end
            else
                satellite.text = text
                local header, reports = decodeReport(text)
                if header ~= nil then
                    local restarted = satellite.instance ~= nil and header.instance ~= satellite.instance
                    if header.instance ~= satellite.instance then
                        -- A new instance of the board: whatever was sent before is void
                        satellite.instance, satellite.queue, satellite.dirty = header.instance, {}, true
                        for _, unit in pairs(satellite.units) do
                            unit.critical = 0
                        end
                    end
                    satellite.ackRun, satellite.ack = header.run, header.ack
                    if header.run == self.run then
                        local kept = {}
                        for _, command in ipairs(satellite.queue) do
                            if command[1] > header.ack then
                                kept[#kept + 1] = command
                            end
                        end
                        if #kept ~= #satellite.queue then
                            satellite.queue, satellite.dirty = kept, true
                        end
                    end
                    local units = {}
                    for _, report in ipairs(reports or {}) do
                        local unit = satellite.units[report.id]
                        if unit == nil then
                            unit = { id = report.id, critical = 0 }
                            unit.report = report
                            unit.element = self:element(satellite, unit)
                            satellite.units[report.id] = unit
                        end
                        unit.report = report
                        units[#units + 1] = unit
                    end
                    satellite.list = units
                    changed[#changed + 1] = { id = id, restarted = restarted, stuck = stuck, units = units }
                end
            end
        end
    end
    table.sort(changed, function(a, b) return a.id < b.id end)
    return changed
end

-- Writes the commands not applied yet, for each satellite that got new ones or applied some
function Remote:flush()
    for id, satellite in pairs(self.satellites) do
        if satellite.dirty and satellite.instance ~= nil then
            satellite.dirty = false
            local lines = { concat({ COMMANDS_FORMAT, self.run, satellite.instance }, "\t") }
            for _, command in ipairs(satellite.queue) do
                lines[#lines + 1] = concat(command, "\t")
            end
            self.databank.setStringValue(Remote.commandsKey(id, self.masterId), concat(lines, "\n"))
        end
    end
end

-- A satellite gone: its commands are dropped (its key cleared), it starts afresh when it comes back
function Remote:forget(id)
    local satellite = self.satellites[id]
    if satellite ~= nil then
        satellite.queue, satellite.instance, satellite.text, satellite.dirty = {}, nil, nil, false
        for _, unit in pairs(satellite.units) do
            unit.critical = 0
        end
    end
    pcall(self.databank.clearValue, Remote.commandsKey(id, self.masterId))
end

return Remote
