-- A satellite board: the same configuration as every board, linked to a databank and to no screen. The master, the
-- board with the screen on the same databank, keeps the blueprints, reads the containers and decides; a satellite
-- reads neither containers nor blueprints. It finds the master through the databank (Link.lua), runs the master's
-- commands on its own units and reports them (Remote.lua). Without a master its units end their batch and stop, and
-- so they do when the satellite stops.

local Link = require("Link")
local Remote = require("Remote")

local Satellite = {}
Satellite.__index = Satellite

local POLL = 0.25 -- seconds between two reads of the heartbeats and commands
local MASTER_WAIT = 10 -- seconds without a master before saying so

local stackTrace = traceback or (type(debug) == "table" and debug.traceback) or function(message)
    return message
end

---@param options {unit:table, system:table, databank:table, workers:table[], blueprints:string|nil, stopEachBatch:boolean|nil}
function Satellite.start(options)
    local self = setmetatable({}, Satellite)
    self.unit, self.system, self.databank = options.unit, options.system, options.databank
    self.stopEachBatch = options.stopEachBatch ~= false
    self.errors = {}
    local okId, id = pcall(self.unit.getLocalId)
    id = okId and math.tointeger(tonumber(id)) or 0
    local transfers, factories = 0, 0
    self.units, self.byId = {}, {} -- its units: element and description; elements by local id
    for _, worker in ipairs(options.workers) do
        if worker.kind == "transfer" then
            transfers = transfers + 1
        else
            factories = factories + 1
        end
        local description = Remote.describe(worker.element, id)
        self.units[#self.units + 1] = { element = worker.element, description = description }
        self.byId[description.id] = worker.element
    end
    local okName, name = pcall(self.unit.getName)
    self.link = Link.new({ databank = self.databank, id = id, role = "satellite",
        name = okName and name or "Programming board", transfers = transfers, factories = factories })
    self.startedAt = self.system.getArkTime()
    self.instance = string.format("%.3f", self.startedAt) -- commands sent to an earlier start of this board are void
    self.applied = 0

    pcall(self.unit.hideWidget)
    self:say(string.format("satellite board (databank linked, no screen): %d transfer units, %d factory units. The "
        .. "master board, the one with the screen on this databank, drives them.", transfers, factories))
    if tostring(options.blueprints or ""):find("%S") then
        self:say("the BLUEPRINTS block of a satellite board is ignored: the blueprints go in the master board.")
    end

    self.unit:onEvent("onTimer", function(_, timerId)
        if timerId == "link" then
            self:protect(self.poll)
        end
    end)
    self.unit:onEvent("onStop", function()
        if self.stopEachBatch then
            self:stopUnits()
        end
        self.link:leave()
        pcall(self.databank.clearValue, Remote.unitsKey(id))
    end)
    self.unit.setTimer("link", POLL)
    self:protect(self.poll)
    return self
end

function Satellite:say(text)
    self.system.print("Blueprint Supply: " .. text)
end

-- Runs fn and prints each new error once
function Satellite:protect(fn)
    local ok, err = xpcall(fn, stackTrace, self)
    if not ok then
        local message = "Blueprint Supply (satellite): " .. tostring(err)
        if not self.errors[message] then
            self.errors[message] = true
            self.system.print(message)
        end
    end
end

-- Every unit ends its batch and stops; a jammed or pending one stops at once
function Satellite:stopUnits()
    for _, unit in ipairs(self.units) do
        pcall(unit.element.stop, false, false)
    end
end

-- Reads the heartbeats and the master's commands, runs the new ones, reports the units; each step on its own
function Satellite:poll()
    self:protect(self.follow)
    if self.master ~= nil then
        self:protect(self.obey)
    end
    self:protect(self.report)
end

-- Reads the heartbeats: the master found, gone or awaited, the databank's delay from it
function Satellite:follow()
    local time = self.system.getArkTime()
    local _, gone, measured = self.link:poll(time)
    for _, board in ipairs(gone) do
        if board == self.master then
            self:say(string.format("master board %s is gone (stopped, or out of reach): the units end their batch "
                .. "and stop.", Link.label(board)))
            self.master, self.waitFrom, self.waitSaid = nil, time, false
            self:stopUnits()
        end
    end
    local master = self.link:master()
    if master ~= nil and master ~= self.master then
        self.master = master
        self:say(string.format("master board found: %s.", Link.label(master)))
    end
    for _, board in ipairs(measured) do
        if board == self.master then
            self:say(string.format("databank delay from the master: %.2f s (median of 10 heartbeats, %.2f s at most).",
                board.delay, board.delayMax))
        end
    end
    if self.master == nil and not self.waitSaid and time - (self.waitFrom or self.startedAt) >= MASTER_WAIT then
        self.waitSaid = true
        self:say("no master board on this databank yet: start the board with the screen, linked to the same "
            .. "databank.")
    end
end

-- Runs the master's commands not applied yet, in order. Those for another instance of this board are void; a new
-- run of the master starts its numbering again.
function Satellite:obey()
    local run, instance, commands =
        Remote.decodeCommands(Remote.readValue(self.databank, Remote.commandsKey(self.link.id, self.master.id)))
    if run == nil or instance ~= self.instance then
        return
    end
    if run ~= self.run then
        self.run, self.applied = run, 0
    end
    for _, command in ipairs(commands or {}) do
        if command.seq > self.applied then
            local element = self.byId[command.unit]
            if element ~= nil then
                pcall(Remote.apply, element, command)
            end
            self.applied = command.seq
        end
    end
end

-- Writes the units' report when it changed
function Satellite:report()
    local lines = {}
    for index, unit in ipairs(self.units) do
        lines[index] = Remote.reportLine(unit.element, unit.description)
    end
    local text = Remote.encodeReport(self.instance, self.run, self.applied, lines)
    if text ~= self.reported then
        self.reported = text
        self.databank.setStringValue(Remote.unitsKey(self.link.id), text)
    end
end

return Satellite
