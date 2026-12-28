-- Blueprint Supply: gathers what the pasted blueprints need in the final container, the transfer units' output.
--
-- * Transfer units move the elements and the honeycomb from the storage (their input) to the final container.
-- * Factory units (honeycomb refineries, glass furnaces) make the honeycomb. A factory delivers either to the
--   storage, which the transfer units then empty into the final container, or straight to the final container.
-- * Every unit runs on Maintain, never on batch counts, so nothing is made twice: NQ counts the unit's output
--   container itself and the unit turns Pending once it holds the amount. A transfer unit, or a factory delivering to
--   the final container, maintains what the blueprints need. A factory delivering to the storage maintains only what
--   the final container still lacks, updated as the transfer units deliver.
-- * The final container and the storage, linked to the board (Containers.lua), say what is ready and what the
--   storage holds. A factory delivering to the storage needs the final container linked.
-- * With stopEachBatch (DU-Honeycomb's way), a unit gets a soft stop as soon as it runs: it ends its batch and stops,
--   and the board starts it again with an updated Maintain. When the board stops, every unit stops after its batch.
-- * Several units per item (with stopEachBatch). Factories on a large honeycomb: one more joins only when what is
--   left to make covers the batches in progress plus its own, and a factory goes on after a batch only under the
--   same rule, so all of them together never make more than one batch beyond the need. Transfer units likewise, and
--   the storage must also hold a batch for each of them; every item with stock gets a first transfer unit before any
--   item gets a second one.
-- * Factories and transfer units on one item work independently. A unit that jams moves on to the item waiting longest; the
--   jammed item waits retryMinutes, which gives the other factories time to make its ingredients. A factory also
--   gives way to a waiting honeycomb after switchMinutes.
-- * A transfer unit may also take from containers the board doesn't read (elements, say). An item the storage lacks
--   and no factory makes is tried there, unit by unit: one that finds none tries it again after retryMinutes, and the
--   board remembers (in memory only, for this run) which unit moved which item, so that unit goes for it again.

local Blueprints = require("Blueprints")
local Containers = require("Containers")
local Link = require("Link")
local Remote = require("Remote")
local Satellite = require("Satellite")
local ScreenLink = require("ScreenLink")

local Supply = {}
Supply.__index = Supply

local tointeger, ceil, floor, max = math.tointeger, math.ceil, math.floor, math.max

-- Industry states (Industry.getState)
local STOPPED, RUNNING, MISSING_INGREDIENT, OUTPUT_FULL, NO_OUTPUT, PENDING, MISSING_SCHEMATIC = 1, 2, 3, 4, 5, 6, 7

-- Item status on the screen; the render script (screen/render.lua) has the same list
local NONE, DONE, TRANSFERRING, PRODUCING, WAITING, NOT_IN_STORAGE, NO_INGREDIENTS, NO_FACTORY, CONTAINER_FULL,
NO_SCHEMATIC, STARTING, NO_TRANSFER_UNIT, WAITING_STOCK, ENOUGH_IN_STORAGE =
    0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 14

local TRANSFER_UNIT_ITEM_ID = 4139262245 -- NQ's TransferUnit, if system.isItemInClass is missing
local TICK = 1 -- seconds between two looks at the units (a transfer batch takes 10 s)
local REARM_GUARD = 3 -- seconds after a start before a Stopped unit counts as done with its batch (the client lags)
local OUTPUT_WAIT = 20 -- seconds a unit may take to show the output it was given before it counts as refused
local MAINTAIN_UPDATE = 2 -- seconds between two Maintain updates of a running factory delivering to the storage
local STORAGE_WAIT = 65 -- seconds before a transfer unit tries again an item the storage lacked (next storage read)
local FIXED_POINT = 16777216 -- NQ stores material quantities x 2^24
-- Work per run, kept far under the game's Lua CPU limit ("Lua: CPU Overload, shutdown": 14 blueprints of 650 entries
-- read in one onStart did it, 2026-12-19). tests/profile.py measures each run.
local LOAD_INTERVAL = 0.05 -- seconds between two slices of the loading
local PARSE_SLICE = 150 -- blueprint entries read per slice
local CHECK_SLICE = 25 -- items checked (name, icon, recipes) per slice
local MAX_PICKS = 4 -- idle units looking for an item per look at the units
local CHECK_EVERY = 10 -- seconds between two checks of a busy unit for a better item
local BOARDS_POLL = 0.25 -- seconds between two reads of the other boards' heartbeats (Link.lua)

-- How good an item is for a transfer unit (Supply:transferScore), lower first
local FIRST_WITH_STOCK = 0 -- no transfer unit on it, the storage holds a batch (or this unit moved some this run)
local FIRST_UNKNOWN = 1 -- no transfer unit on it, the storage not read yet
local FIRST_UNREAD = 1.5 -- no transfer unit on it, the storage lacks it, this unit's other containers may hold some
local EXTRA = 2 -- one more on it (plus a hundredth per unit already on it: the items with fewest first)
local WAIT_REFILL = 3 -- no transfer unit on it, the storage lacks it, the factories refill it: wait there jammed

local function now(system)
    return system.getArkTime()
end

---@return integer|nil
local function toId(value)
    if type(value) == "table" then
        value = value.id
    end
    return tointeger(tonumber(value))
end

-- Main product the unit is set to make, or nil when the client doesn't say
local function mainOutput(element)
    local ok, outputs = pcall(element.getOutputs)
    if ok and type(outputs) == "table" and outputs[1] ~= nil then
        return toId(outputs[1])
    end
    local okInfo, info = pcall(element.getInfo)
    if okInfo and type(info) == "table" and type(info.currentProducts) == "table" and info.currentProducts[1] then
        return toId(info.currentProducts[1])
    end
    return nil
end

-- Whether a transfer unit holds a batch, at the board's last look: taken from the storage, not in the final
-- container yet
local function carrying(worker)
    return worker.state == RUNNING or worker.state == OUTPUT_FULL
end

local function isTransferUnit(system, itemId)
    local ok, inClass = pcall(system.isItemInClass, itemId, "TransferUnit")
    if ok and type(inClass) == "boolean" then
        return inClass
    end
    return itemId == TRANSFER_UNIT_ITEM_ID
end

-- Linked elements, the way DU-LuaC's library.getLinks finds them
local function linkedElements(unit)
    local elements = {}
    local ok, plugs = pcall(unit.getOutPlugs)
    if ok and type(plugs) == "table" then
        for _, plug in pairs(plugs) do
            local element = plug.name and unit[plug.name]
            if type(element) == "table" and type(element.getClass) == "function" then
                elements[#elements + 1] = element
            end
        end
    end
    return elements
end

-- Unit types that can make the item, from its recipes. nil: no producer listed (the unit tries, NQ decides).
local function producersOf(system, itemId)
    local ok, recipes = pcall(system.getRecipes, itemId)
    if not ok or type(recipes) ~= "table" then
        return nil, 0
    end
    local producers, any = {}, false
    for _, recipe in ipairs(recipes) do
        for _, producer in ipairs(recipe.producers or {}) do
            local id = toId(producer)
            if id ~= nil then
                producers[id] = true
                any = true
            end
        end
    end
    return any and producers or nil, #recipes
end

-- "@" for "resources_generated/". Mod assets ("resources_generated/<version>/...") are left out: screens can't load
-- them ("no loader can handle image request", seen in game 2026-12-19)
local function shortIcon(path)
    path = tostring(path or "")
    if path:match("^resources_generated/%d+/") then
        return ""
    end
    return (path:gsub("^resources_generated/", "@"))
end

---@param options {unit:table, system:table, blueprints:string, retryMinutes:number, jamSeconds:number, switchMinutes:number, stopEachBatch:boolean}
function Supply.start(options)
    local self = setmetatable({}, Supply)
    self.unit = options.unit
    self.system = options.system
    self.retrySeconds = max(0, tonumber(options.retryMinutes) or 5) * 60
    self.jamSeconds = max(0, tonumber(options.jamSeconds) or 30)
    self.switchSeconds = max(0, tonumber(options.switchMinutes) or 30) * 60
    self.stopEachBatch = options.stopEachBatch ~= false
    self.errors = {}

    self.blueprints = options.blueprints
    self.items, self.byId = {}, {}
    -- Which transfer unit moved a batch of which item during this run: canMove[worker][item id] = true. In memory
    -- only: a unit's containers change while the board is off.
    self.canMove = {}
    self:findUnits()
    if self.screen == nil and self.databank ~= nil then
        -- Every board runs this configuration: one with a databank and no screen is a satellite of the board with
        -- the screen. It reads neither containers nor blueprints.
        return Satellite.start({ unit = self.unit, system = self.system, databank = self.databank,
            workers = self.workers, blueprints = options.blueprints, stopEachBatch = self.stopEachBatch })
    end
    if self.screen ~= nil then
        self.screen.activate()
        self.screen.setRenderScript(library.embedFile("screen/render.lua"))
        self.link = ScreenLink.new(self.screen, floor(now(self.system)))
        if self.databank ~= nil then
            -- The master: it finds the satellite boards on the databank and drives their units
            local okId, id = pcall(self.unit.getLocalId)
            local okName, name = pcall(self.unit.getName)
            id = okId and math.tointeger(tonumber(id)) or 0
            self.boards = Link.new({ databank = self.databank, id = id, role = "master",
                name = okName and name or "Programming board", transfers = self.transferCount,
                factories = self.factoryCount })
            self.remote = Remote.new(self.databank, id, string.format("%.3f", now(self.system)))
            self.remoteWorkers = {} -- the satellites' units, by their unit table in Remote
        end
    end

    self.unit.hideWidget()
    self.unit:onEvent("onTimer", function(_, timerId)
        if timerId == "load" then
            self:protect("load", self.stepLoading)
        elseif timerId == "supply" then
            self:protect("tick", self.tick)
        elseif timerId == "screenData" then
            self:protect("screen", self.updateScreen)
        elseif timerId == "screenLink" and self.link ~= nil then
            self:protect("screen link", function() self.link:poll() end)
        elseif timerId == "boards" then
            self:protect("boards", self.pollBoards)
        end
    end)
    self.unit:onEvent("onStop", function()
        if self.stopEachBatch then
            -- Every unit ends its batch and stops; a jammed or pending one stops at once. The satellites get the
            -- stop, and stop their units by themselves too once the master's heartbeat is gone.
            for _, worker in ipairs(self.workers) do
                if not worker.away then
                    pcall(worker.element.stop, false, false)
                end
            end
        end
        if self.remote ~= nil and not self.steppedDown then
            pcall(self.remote.flush, self.remote)
        end
        if self.boards ~= nil then
            self.boards:leave()
        end
        if self.screen ~= nil then
            self.screen.setCenteredText("Blueprint Supply stopped")
        end
    end)
    self.system:onEvent("onInputText", function(_, text)
        self:protect("command", self.command, text)
    end)

    self:startLoading()
    self.unit.setTimer("supply", TICK)
    self.unit.setTimer("screenData", 1)
    self.unit.setTimer("screenLink", 0.1)
    if self.boards ~= nil then
        self.unit.setTimer("boards", BOARDS_POLL)
        self:protect("boards", self.pollBoards)
    end
    return self
end

function Supply:say(text)
    self.system.print("Blueprint Supply: " .. text)
end

-- The master reads the boards' heartbeats and the satellites' reports: it names each satellite board that comes or
-- goes, and the databank's delay from it; the satellites' units join its own, and leave with their board. Two masters
-- on one databank: the one with the lower local id stays master, the other lets its units go.
function Supply:pollBoards()
    local time = now(self.system)
    local up, gone, measured = self.boards:poll(time)
    for _, board in ipairs(up) do
        if board.role == "satellite" then
            self:say(string.format("satellite board found: %s, %d transfer units, %d factory units.", Link.label(board),
                board.transfers or 0, board.factories or 0))
        elseif board.role == "master" and board.id > self.boards.id then
            self:say(string.format("another master board on this databank, %s: this board has the lower local id "
                .. "and stays master. Unlink the screen from the other one.", Link.label(board)))
        end
    end
    for _, board in ipairs(gone) do
        if board.role == "satellite" then
            self:say(string.format("satellite board %s is gone (stopped, or out of reach): its units are left out "
                .. "until it is back.", Link.label(board)))
            self:satelliteGone(board.id, time)
        end
    end
    for _, board in ipairs(measured) do
        if board.role == "satellite" then
            self:say(string.format("databank delay from %s: %.2f s (median of 10 heartbeats, %.2f s at most).",
                Link.label(board), board.delay, board.delayMax))
        end
    end
    local master, selfMaster = self.boards:master()
    if not selfMaster and not self.steppedDown then
        self:stepDown(master, time)
    end
    if not self.steppedDown then
        self:readSatellites(time)
        self.remote:flush()
    end
end

-- The satellites' reports that changed: new units join, units back from a gone board are usable again, units no
-- longer reported (unlinked from their board) leave. A board that restarted voids what was sent before: its units
-- are let go first.
function Supply:readSatellites(time)
    local changed = self.remote:read(self.boards.boards)
    if #changed == 0 then
        return
    end
    for _, satellite in ipairs(changed) do
        if satellite.restarted then
            -- What was sent to its earlier start is void: its units start afresh
            for _, worker in ipairs(self.workers) do
                if worker.remote == satellite.id and not worker.away then
                    self:release(worker, time)
                end
            end
        end
        if satellite.stuck and not self.stuckSaid then
            self.stuckSaid = true
            self:say(string.format("satellite board [%d] doesn't run this board's commands (does it follow another "
                .. "master?): its units wait.", satellite.id))
        end
        local present, joined, members, factories = {}, {}, false, false
        for _, unit in ipairs(satellite.units) do
            present[unit] = true
            local worker = self.remoteWorkers[unit]
            if worker == nil then
                worker = self:addRemoteWorker(satellite.id, unit)
                joined[#joined + 1] = worker
                factories = factories or worker.kind == "factory"
            elseif worker.away then
                worker.away, members = nil, true
                factories = factories or worker.kind == "factory"
            end
        end
        for unit, worker in pairs(self.remoteWorkers) do
            if worker.remote == satellite.id and not present[unit] and not worker.away then
                self:release(worker, time)
                worker.away, members = true, true
                factories = factories or worker.kind == "factory"
            end
        end
        if #joined > 0 or members then
            -- Sorted and counted once, and only when units came or went: a report changes at nearly every read, and
            -- 29 units join at once (CPU). The factories per honeycomb only when factories came or went.
            self:sortWorkers()
            self:recount()
            if factories then
                self:countMakers()
            end
        end
        if self.loading == nil and not self.problem then
            for _, worker in ipairs(joined) do
                self:adopt(worker, time)
            end
        end
    end
end

-- A satellite unit joins the master's: placed against the final container and the storage like a linked one; a
-- transfer unit delivering elsewhere, or a factory delivering somewhere the board doesn't follow, is left out. The
-- caller sorts and counts the units once all joined, then takes over the ones already at work (adopt).
function Supply:addRemoteWorker(satelliteId, unit)
    local element = unit.element
    local itemId = element.getItemId()
    local kind = isTransferUnit(self.system, itemId) and "transfer" or "factory"
    local worker = { element = element, kind = kind, itemId = itemId, name = element.getName(), phase = "idle",
        phaseAt = 0, missed = {}, remote = satelliteId }
    self.containers:place(worker, { [self.boards.id] = true, [satelliteId] = true })
    local containers = self.containers
    if kind == "transfer" then
        if containers.finalId ~= nil and worker.outputId ~= containers.finalId then
            worker.elsewhere = true
            self:say(string.format("%s, on satellite board [%d], delivers to %s, not to the final container (%s): "
                .. "left out.", worker.name, satelliteId, containers:nameOf(worker.outputId),
                containers:nameOf(containers.finalId)))
        end
    else
        self:classifyFactory(worker)
        if worker.toFinal == false and containers.final == nil then
            worker.elsewhere, worker.toFinal = true, nil
        end
        if worker.elsewhere then
            self:say(string.format("%s, on satellite board [%d], delivers to %s, neither the storage (%s) nor the final "
                .. "container (%s): left out.", worker.name, satelliteId, containers:nameOf(worker.outputId),
                containers:nameOf(containers.storageId), containers:nameOf(containers.finalId)))
        end
    end
    self.workers[#self.workers + 1] = worker
    self.remoteWorkers[unit] = worker
    return worker
end

-- A satellite gone: its units let their items go and are left out until it reports again
function Supply:satelliteGone(satelliteId, time)
    for _, worker in ipairs(self.workers) do
        if worker.remote == satelliteId and not worker.away then
            self:release(worker, time)
            worker.away = true
        end
    end
    self.remote:forget(satelliteId)
    self:recount()
    self:countMakers()
end

-- Another master with a lower local id runs on the databank: this board lets its units go (each ends its batch) and
-- stops deciding until it restarts
function Supply:stepDown(master, time)
    self.steppedDown = string.format("Another master board on this databank, %s, has the lower local id: it stays "
        .. "master. Unlink the screen from one of the two boards, then restart this one.", Link.label(master))
    self:say(self.steppedDown)
    for _, worker in ipairs(self.workers) do
        if worker.item ~= nil then
            pcall(worker.element.stop, false, false)
            self:release(worker, time)
        end
    end
    if self.remote ~= nil then
        self.remote:flush()
    end
end

-- DU's sandbox may have no debug.traceback (debug can even be a function there)
local stackTrace = traceback or (type(debug) == "table" and debug.traceback) or function(message)
    return message
end

-- Runs fn and prints each new error once, so one fault doesn't stop the board or flood the chat
function Supply:protect(where, fn, ...)
    local ok, err = xpcall(fn, stackTrace, self, ...)
    if not ok then
        local message = "Blueprint Supply (" .. where .. "): " .. tostring(err)
        if not self.errors[message] then
            self.errors[message] = true
            self.system.print(message)
        end
    end
end

-- Loads the list (the BLUEPRINTS block) in slices on a fast timer, then reports and takes over the units at work
function Supply:startLoading()
    self.loading = coroutine.create(function()
        self:loadBlueprints(true)
    end)
    self.loadingText = "Loading the blueprints"
    self.unit.setTimer("load", LOAD_INTERVAL)
    self:stepLoading()
end

function Supply:stepLoading()
    if self.loading == nil then
        return
    end
    local ok, text, count, total = coroutine.resume(self.loading)
    if not ok then
        self.loading = nil
        self.unit.stopTimer("load")
        self.problem = "Loading the blueprints failed: " .. tostring(text)
        self.system.print("Blueprint Supply: " .. self.problem)
        return
    end
    if coroutine.status(self.loading) ~= "dead" then
        self.loadingText = total and string.format("%s: %d / %d", text, count, total)
            or string.format("%s: %d entries", text, count)
        return
    end
    self.loading = nil
    self.unit.stopTimer("load")
    self:report()
    self:protect("start", self.adoptRunningUnits)
    self:protect("screen", self.updateScreen)
end

function Supply:findUnits()
    self.workers = {}
    local containers = {}
    for _, element in ipairs(linkedElements(self.unit)) do
        if type(element.setRenderScript) == "function" then
            self.screen = self.screen or element
        elseif type(element.getContent) == "function" then
            containers[#containers + 1] = element
        elseif type(element.setStringValue) == "function" then
            self.databank = self.databank or element -- the link between boards (Link.lua)
        elseif type(element.startMaintain) == "function" then
            local itemId = element.getItemId()
            self.workers[#self.workers + 1] = {
                element = element,
                kind = isTransferUnit(self.system, itemId) and "transfer" or "factory",
                itemId = itemId,
                name = element.getName(),
                phase = "idle",
                phaseAt = 0,
                missed = {}, -- transfer unit: item id = when to try it again, its containers lacked it
            }
        end
    end
    self:sortWorkers()
    local okId, boardId = pcall(self.unit.getLocalId)
    self.containers = Containers.find(containers, self.workers, okId and boardId or nil)
    for _, worker in ipairs(self.workers) do
        if worker.kind == "factory" then
            self:classifyFactory(worker)
        end
    end
    self:recount()
end

-- Transfer units first, then by name
function Supply:sortWorkers()
    table.sort(self.workers, function(a, b)
        if a.kind ~= b.kind then
            return a.kind == "transfer"
        end
        return a.name < b.name
    end)
end

-- Where a factory delivers: the final container, the storage, or somewhere the board doesn't follow
function Supply:classifyFactory(worker)
    local output = worker.outputId
    if output == nil or output == self.containers.finalId then
        worker.toFinal = true
    elseif output == self.containers.storageId then
        worker.toFinal = false
    else
        worker.elsewhere = true
    end
end

-- The units the board has (a gone satellite's left out): transfer units, factories, factories delivering to the
-- storage, transfer units also taking from containers the board doesn't read
function Supply:recount()
    self.transferCount, self.factoryCount, self.chained, self.unreadUnits = 0, 0, 0, 0
    for _, worker in ipairs(self.workers) do
        if not worker.away then
            if worker.kind == "transfer" then
                self.transferCount = self.transferCount + 1
                if worker.unread and not worker.elsewhere then
                    self.unreadUnits = self.unreadUnits + 1
                end
            else
                self.factoryCount = self.factoryCount + 1
                if worker.toFinal == false then
                    self.chained = self.chained + 1
                end
            end
        end
    end
end

-- How many usable factories can make each honeycomb (after a satellite's factories came or went)
function Supply:countMakers()
    local factories = {}
    for _, worker in ipairs(self.workers) do
        if worker.kind == "factory" and self:usable(worker) then
            factories[#factories + 1] = worker
        end
    end
    for _, item in ipairs(self.items) do
        if item.isMaterial then
            item.makers = 0
            for _, worker in ipairs(factories) do
                if self:canMake(worker, item) then
                    item.makers = item.makers + 1
                end
            end
        end
    end
end

-- The list from the BLUEPRINTS block. Inside the loading coroutine it yields between slices.
function Supply:loadBlueprints(sliced)
    self.items, self.byId, self.problem = {}, {}, nil
    local slice = sliced and PARSE_SLICE or nil
    if self.containers.mismatch ~= nil then
        self.problem = self.containers.mismatch
        return
    end
    if self.chained > 0 and self.containers.final == nil then
        self.problem = "Link the transfer units' destination (the final container) to the board: the factories "
            .. "deliver to the storage, the board must see what the final container already holds."
        return
    end
    local items, countOrError = Blueprints.parse(self.blueprints, nil, slice)
    if items == nil then
        self.problem = countOrError
        return
    end
    self.entryCount = countOrError
    for index, item in ipairs(items) do
        if sliced and index % CHECK_SLICE == 0 then
            coroutine.yield("Checking the items", index, #items)
        end
        local info = self.system.getItem(item.id) or {}
        item.icon = shortIcon(info.iconPath)
        item.isMaterial = item.category == "Materials"
        item.batch = item.isMaterial and 10 or 1 -- what a transfer unit moves per batch (item bank transferUnitBatchSize)
        item.done = false
        item.stockEmpty = false -- a transfer unit found less than a batch of it in storage
        item.transferRetryAt, item.makeRetryAt, item.lastTried = 0, 0, 0
        item.extraRetryAt = 0 -- no second transfer unit before then: one jammed for lack of stock
        item.factories = {} -- factories working on it
        item.transfers = {} -- transfer units working on it
        item.moved, item.made, item.madeFinal = {}, {}, {} -- batches since the last reads: {time, amount}
        if item.isMaterial then
            item.producers, item.recipeCount = producersOf(self.system, item.id)
            item.makers = 0
            for _, worker in ipairs(self.workers) do
                if worker.kind == "factory" and self:usable(worker) and self:canMake(worker, item) then
                    item.makers = item.makers + 1
                end
            end
        else
            item.recipeCount, item.makers = 0, 0
        end
        self.items[#self.items + 1] = item
        self.byId[item.id] = item
    end
    if #self.items == 0 then
        self.problem = "Paste the blueprint JSONs in the board: Edit Lua, unit > onStart, BLUEPRINTS block, then "
            .. "restart the board."
    end
end

function Supply:report()
    local system = self.system
    system.print(string.format("Blueprint Supply: %d factory units, %d transfer units, %s", self.factoryCount,
        self.transferCount, self.screen and "1 screen" or "no screen"))
    if self.boards ~= nil then
        system.print("Blueprint Supply: master board (screen and databank linked): satellite boards on the same "
            .. "databank are named here as they come.")
    end
    local containers = self.containers
    if containers.finalId ~= nil then
        system.print(string.format("Blueprint Supply: final container %s%s, storage %s%s",
            containers:nameOf(containers.finalId), containers.final and "" or " (not linked to the board)",
            containers:nameOf(containers.storageId), containers.storage and "" or " (not linked to the board)"))
    end
    if self.chained > 0 then
        system.print(string.format("Blueprint Supply: %d factories deliver to %s, %d to %s", self.chained,
            containers:nameOf(containers.storageId), self.factoryCount - self.chained,
            containers:nameOf(containers.finalId)))
    end
    for _, worker in ipairs(self.workers) do
        if worker.elsewhere then
            system.print(string.format("Blueprint Supply: %s delivers to %s, neither the storage (%s) nor the final "
                .. "container (%s): left out", worker.name, containers:nameOf(worker.outputId),
                containers:nameOf(containers.storageId), containers:nameOf(containers.finalId)))
        end
    end
    if self.unreadUnits > 0 then
        -- "also" only when the board reads the storage: without it, the units take from unread containers alone
        local one, storageRead = self.unreadUnits == 1, containers.storage ~= nil
        system.print(string.format("Blueprint Supply: %d transfer unit%s %stake%s from containers the board doesn't "
            .. "read: %s", self.unreadUnits, one and "" or "s", storageRead and "also " or "", one and "s" or "",
            storageRead and "what the storage lacks and no factory makes (elements) is tried there"
            or "each one tries there what no factory makes (elements)"))
    end
    if self.problem then
        system.print("Blueprint Supply: " .. self.problem)
        return
    end
    system.print(string.format("Blueprint Supply: %d blueprint entries, %d items", self.entryCount, #self.items))
    for _, item in ipairs(self.items) do
        if item.isMaterial and item.makers == 0 then
            system.print("Blueprint Supply: no linked factory can make " .. item.name)
        end
    end
end

---@return boolean
function Supply:canMake(worker, item)
    if item.refusedBy ~= nil and item.refusedBy[worker] then
        return false
    end
    if item.producers == nil then
        -- No producer listed: try it if the item has a recipe, NQ refuses a unit that can't make it
        return (item.recipeCount or 0) > 0
    end
    return item.producers[worker.itemId] == true
end

-- What the final container still lacks; nil while unknown
function Supply:missing(item)
    if item.have == nil then
        return nil
    end
    return max(0, item.target - item.have)
end

-- What the factories still have to make: what the final container lacks beyond what the storage holds and the
-- transfer units carry; nil while unknown
function Supply:toMake(item)
    local missing = self:missing(item)
    if missing == nil then
        return nil
    end
    return max(0, missing - (item.stock or 0) - (item.onTheWay or 0))
end

-- Whether one more factory batch on the item is needed on top of the batches in progress (count other factories).
-- A first factory always: NQ's Maintain counts its output, it makes one batch too many at worst. Another one only
-- when the storage was read: before, its stock counts as 0 and the board would see far too much to make (a random
-- test caught 2 batches made for 43 needed).
function Supply:batchNeeded(item, others)
    if others == 0 then
        return true
    end
    local batch, toMake = item.factoryBatch, self:toMake(item)
    return self.stopEachBatch and batch ~= nil and toMake ~= nil and item.stock ~= nil
        and toMake >= (others + 1) * batch
end

-- The amount a unit maintains in its output container
function Supply:maintainFor(worker, item)
    if worker.kind == "factory" and not worker.toFinal then
        -- What the final container lacks beyond the batches the transfer units carry there
        local missing = self:missing(item)
        return missing and tointeger(ceil(missing - (item.onTheWay or 0) - 1e-6)) or nil
    end
    return item.target
end

-- Whether the storage holds less than a transfer batch of the item: read from the linked storage, else learnt
-- when a transfer unit jammed on it
function Supply:storageShort(item)
    if item.stock ~= nil then
        return item.stock < item.batch
    end
    return item.stockEmpty
end

-- Whether factories refill the storage with this item (they deliver there and can make it)
function Supply:refilled(item)
    return item.isMaterial and self.chained > 0 and (item.makers or 0) > 0
end

-- Whether each transfer unit finds out for itself whether its containers hold the item: some take from containers
-- the board doesn't read, so one that finds none doesn't speak for the others. Only for what no linked factory makes:
-- a honeycomb a factory makes stays with the factories when the storage lacks it.
function Supply:perUnitStock(item)
    return self.unreadUnits > 0 and (item.makers or 0) == 0
end

-- Whether the transfer units may find the item in containers the board doesn't read (perUnitStock), the storage
-- holding less than a batch of it (or not linked)
function Supply:maybeUnread(item)
    if not self:perUnitStock(item) then
        return false
    end
    if item.stock ~= nil then
        return item.stock < item.batch
    end
    return self.containers.storage == nil
end

-- Whether this transfer unit moved a batch of the item during this run (from any of its containers)
function Supply:knownSource(worker, item)
    local items = self.canMove[worker]
    return items ~= nil and items[item.id] == true
end

-- Notes that the unit took a batch of the item (moved true), or found less than a batch of it (false)
function Supply:noteSource(worker, item, moved)
    local items = self.canMove[worker]
    if items == nil then
        if not moved then
            return
        end
        items = {}
        self.canMove[worker] = items
    end
    items[item.id] = moved or nil
end

-- Whether this transfer unit found less than a batch of the item in its containers less than retryMinutes ago
function Supply:missedBy(worker, item, time)
    return worker ~= nil and time < (worker.missed[item.id] or 0)
end

-- How good an item that may be in unread containers (maybeUnread) is for this transfer unit: first when it moved
-- some this run, else worth a try; nil when it takes only from read containers, or found none less than retryMinutes
-- ago
function Supply:unreadScore(worker, item, time)
    if worker == nil or not worker.unread or self:missedBy(worker, item, time) then
        return nil
    end
    return self:knownSource(worker, item) and FIRST_WITH_STOCK or FIRST_UNREAD
end

-- Once no transfer unit may find the item any more (each one found none in its containers, or takes only from the
-- storage, read without it): when the first one tries again. nil while one may still find some.
function Supply:retryAfterMisses(item, time)
    local short = item.stock ~= nil and item.stock < item.batch
    local soonest
    for _, worker in ipairs(self.workers) do
        if worker.kind == "transfer" and self:usable(worker) then
            if self:missedBy(worker, item, time) then
                local retryAt = worker.missed[item.id]
                soonest = soonest and math.min(soonest, retryAt) or retryAt
            elseif worker.unread or not short then
                return nil
            end
        end
    end
    return soonest
end

-- Whether one more transfer batch on the item, by this unit, is needed on top of the other transfer units' batches,
-- and the storage holds one for it and for each of the others not carrying one yet. A first unit always: its Maintain
-- never moves more than needed, it jams if the storage lacks it. Another one only with stopEachBatch (each batch is
-- decided anew) and the storage read; without a linked storage it tries, and once one jammed no other joins before
-- STORAGE_WAIT. For an item in unread containers (maybeUnread) the stock is unknown: a unit that may find some there
-- joins, and lets go when it finds none.
function Supply:transferNeeded(item, worker, time)
    local others, waiting = 0, 0
    for _, other in ipairs(item.transfers) do
        if other ~= worker then
            others = others + 1
            if not carrying(other) then
                waiting = waiting + 1
            end
        end
    end
    if others == 0 then
        return true
    end
    local missing = self:missing(item)
    if not self.stopEachBatch or missing == nil or missing < (others + 1) * item.batch then
        return false
    end
    if self:maybeUnread(item) then
        return self:unreadScore(worker, item, time) ~= nil
    end
    if item.stock ~= nil then
        return item.stock >= (waiting + 1) * item.batch
    end
    return self.containers.storage == nil and not item.stockEmpty
end

-- How good an item is for this transfer unit, lower first (FIRST_WITH_STOCK ... WAIT_REFILL). nil: not for it now.
function Supply:transferScore(item, time, worker)
    if item.done or time < item.transferRetryAt or self:missedBy(worker, item, time) then
        return nil
    end
    local count = #item.transfers
    if count > 0 then
        if time < item.extraRetryAt or not self:transferNeeded(item, worker, time) then
            return nil
        end
        return EXTRA + count / 100
    end
    if item.stock ~= nil and item.stock >= item.batch then
        return FIRST_WITH_STOCK
    end
    if self:maybeUnread(item) then
        return self:unreadScore(worker, item, time)
    end
    if item.stock ~= nil then
        return self:refilled(item) and WAIT_REFILL or nil
    end
    if self.containers.storage ~= nil then
        return FIRST_UNKNOWN -- the storage is linked, not read yet
    end
    -- No storage linked: a transfer unit finds out by trying; once it jammed, the factories make the rest
    if not item.isMaterial or not item.stockEmpty or item.makers == 0 then
        return FIRST_UNKNOWN
    end
    return self:refilled(item) and WAIT_REFILL or nil
end

function Supply:wantsFactory(worker, item, time)
    if item.done or worker.item == item or not item.isMaterial or time < item.makeRetryAt then
        return false
    end
    if not self:canMake(worker, item) then
        return false
    end
    if #item.factories > 0 then
        -- Another factory on it only when every batch in progress and its own are needed: never 10 units on the
        -- last batches
        return self:batchNeeded(item, #item.factories)
    end
    if worker.toFinal then
        -- Storage first: the transfer units move what is there, the factory makes what it lacks
        return self.transferCount == 0 or self:storageShort(item)
    end
    -- Delivering to the storage: make what the final container lacks beyond what the storage holds
    local missing = self:missing(item)
    return missing ~= nil and missing > (item.stock or 0)
end

-- The best wanted item, then the one tried least recently: a unit that gives up an item takes another one first
function Supply:pick(worker, time)
    local best, bestScore
    for _, item in ipairs(self.items) do
        local score
        if worker.kind == "transfer" then
            if item ~= worker.item then
                score = self:transferScore(item, time, worker)
            end
        elseif self:wantsFactory(worker, item, time) then
            score = #item.factories > 0 and 1 or 0 -- an item nobody makes yet first
        end
        if score ~= nil and (best == nil or score < bestScore or (score == bestScore and item.lastTried < best.lastTried)) then
            best, bestScore = item, score
        end
    end
    return best, bestScore
end

function Supply:assign(worker, item, time)
    worker.item = item
    worker.lastProduced = nil
    worker.phaseAt = time
    worker.jamSince = nil
    worker.blocked = nil
    worker.maintain = nil
    worker.mergedState = nil
    table.insert(worker.kind == "transfer" and item.transfers or item.factories, worker)
    item.problem = nil
    item.lastTried = time
end

function Supply:release(worker, time)
    local item = worker.item
    local state = worker.state
    if state == PENDING or state == MISSING_INGREDIENT or state == MISSING_SCHEMATIC then
        -- A Maintain the board no longer follows: NQ would start it again as its container empties or its
        -- ingredients come (a random test caught a refinery let go when Pending make a batch nobody needed). A soft
        -- stop ends these states at once.
        pcall(worker.element.stop, false, false)
    end
    if item ~= nil then
        local list = worker.kind == "transfer" and item.transfers or item.factories
        for index, other in ipairs(list) do
            if other == worker then
                table.remove(list, index)
                break
            end
        end
        item.lastTried = time
    end
    worker.item = nil
    worker.phase = "idle"
    worker.phaseAt = time
    worker.jamSince = nil
    worker.blocked = nil
end

-- After a restart, keep the units already working on a needed item: update their Maintain amount. A factory
-- delivering to the storage gets its amount once the final container is read.
function Supply:adoptRunningUnits()
    if self.problem or self.steppedDown then
        return
    end
    local time = now(self.system)
    for _, worker in ipairs(self.workers) do
        self:adopt(worker, time)
    end
end

-- A unit already at work on a needed item keeps it (a restart, or a satellite's unit joining)
function Supply:adopt(worker, time)
    local element = worker.element
    if worker.item ~= nil or not self:usable(worker) or element.getState() == STOPPED then
        return
    end
    local item = self.byId[mainOutput(element) or 0]
    -- One transfer unit per item: the amounts are not read yet, the next ones join by the usual rule
    local fits = item ~= nil and ((worker.kind == "transfer" and #item.transfers == 0)
        or (worker.kind == "factory" and item.isMaterial and self:canMake(worker, item)))
    if fits then
        if worker.kind == "factory" and worker.toFinal then
            item.stockEmpty = true -- the previous run gave it to a factory: storage was short
        end
        self:assign(worker, item, time)
        worker.phase = "work"
        -- Its batch started before the board: before the first read of the storage, which doesn't count it
        worker.workStart, worker.startedAt, worker.stopSent, worker.batchFrom = time, time, false, time
        local amount = self:maintainFor(worker, item)
        if amount ~= nil then
            element.startMaintain(amount)
            worker.maintain, worker.maintainAt = amount, time
        end
    end
end

function Supply:tick()
    if self.loading ~= nil or self.problem or self.steppedDown then
        return
    end
    local time = now(self.system)
    self.containers:refresh(time)
    local finalSnapshot, storageSnapshot = self.containers:snapshotTimes()
    if finalSnapshot ~= self.seenFinal or storageSnapshot ~= self.seenStorage then
        -- A container was read: the amounts of every item (between reads, batches update their own item)
        self.seenFinal, self.seenStorage = finalSnapshot, storageSnapshot
        self:applyContents()
    end
    if self.reloadAt ~= nil and self.containers:readSince(self.reloadAt) then
        self.reloadAt = nil
        self:printAmounts()
    end
    -- Each unit every look, from a different one each time: the few idle ones allowed to look for an item
    -- (MAX_PICKS) take turns
    self.picks = MAX_PICKS
    local count = #self.workers
    self.offset = (self.offset or 0) % math.max(count, 1) + 1
    for index = 0, count - 1 do
        local worker = self.workers[(self.offset + index - 1) % count + 1]
        if self:usable(worker) then
            self:step(worker, time)
        end
    end
    if self.remote ~= nil then
        -- The satellites' units' commands of this look, at once
        self.remote:flush()
    end
end

-- The amount of the batches of a list ({end time, amount, start time}) finished after a time, or with field 3 started
-- after it
local function since(list, time, field)
    field = field or 1
    local total = 0
    for _, entry in ipairs(list) do
        if entry[field] > time then
            total = total + entry[2]
        end
    end
    return total
end

-- Drops the batches finished before a time: the reads include them
local function prune(list, time)
    if #list == 0 or list[1][1] > time then
        return list
    end
    local kept = {}
    for _, entry in ipairs(list) do
        if entry[1] > time then
            kept[#kept + 1] = entry
        end
    end
    return kept
end

-- The amounts between two reads of the containers (each one is read about every minute): the last read plus the
-- batches finished since (transfer units: storage to final container; factories: into their output), or what NQ last
-- counted for a unit delivering to the final container (at each of its batches), whichever is higher. The final
-- amount errs high: a factory then makes less, never too much. "Ready" only comes from a read or from NQ.
-- A transfer batch leaves the storage when it starts and reaches the final container when it ends: the storage loses
-- the batches started after its read, finished or not, and the ones on their way count apart (onTheWay). Counting
-- them at their end instead took them twice from the storage when a read fell during the batch: a random test with
-- 5 transfer units on one item caught the factories making 38 too many.
function Supply:mergeHave(item)
    local finalSnapshot, storageSnapshot = self.containers:snapshotTimes()
    finalSnapshot, storageSnapshot = finalSnapshot or 0, storageSnapshot or 0
    local have = self.containers:inFinal(item.id)
    if have ~= nil then
        have = have + since(item.moved, finalSnapshot) + since(item.madeFinal, finalSnapshot)
        if item.liveAt ~= nil and item.liveAt > finalSnapshot and item.liveHave > have then
            have = item.liveHave
        end
    else
        have = item.liveHave
    end
    item.have = have
    local onTheWay, leftSinceRead = 0, 0
    for _, worker in ipairs(item.transfers) do
        if carrying(worker) then
            onTheWay = onTheWay + item.batch
            if (worker.batchFrom or 0) > storageSnapshot then
                leftSinceRead = leftSinceRead + item.batch
            end
        end
    end
    item.onTheWay = onTheWay
    local stock = self.containers:inStorage(item.id)
    if stock ~= nil then
        stock = max(0, stock - since(item.moved, storageSnapshot, 3) - leftSinceRead
            + since(item.made, storageSnapshot))
    end
    item.stock = stock
    item.moved = prune(item.moved, math.min(finalSnapshot, storageSnapshot))
    item.made = prune(item.made, storageSnapshot)
    item.madeFinal = prune(item.madeFinal, finalSnapshot)
    return have
end

-- Counts the batches a unit finished since the last look (its unitsProduced counter, from 0 at each start); true
-- when it counted some
function Supply:countBatches(worker, item, info, time)
    local produced = tonumber(info.unitsProduced)
    if produced == nil then
        return false
    end
    local last = worker.lastProduced
    worker.lastProduced = produced
    if last == nil or produced <= last then
        return false
    end
    local batches = produced - last
    if worker.kind == "transfer" then
        table.insert(item.moved, { time, batches * item.batch, worker.batchFrom or time })
        -- A unit going on by itself (no stopEachBatch) started its next batch as this one ended
        worker.batchFrom = time - TICK
    elseif item.factoryBatch ~= nil then
        table.insert(worker.toFinal and item.madeFinal or item.made, { time, batches * item.factoryBatch })
    else
        return false
    end
    return true
end

-- What the linked containers say: the amount in the final container, the stock in the storage
function Supply:applyContents()
    local readTime = self.containers:finalReadTime()
    local _, storageSnapshot = self.containers:snapshotTimes()
    for _, item in ipairs(self.items) do
        self:mergeHave(item)
        if item.transferJamAt ~= nil and storageSnapshot ~= nil and storageSnapshot > item.transferJamAt
            and item.stock ~= nil and item.stock >= item.batch then
            -- A read taken after a transfer unit jammed on it shows a batch now (filled by hand, or made): no wait
            item.transferJamAt, item.transferRetryAt, item.extraRetryAt = nil, 0, 0
            if item.problem == NOT_IN_STORAGE then
                item.problem = nil
            end
            for _, worker in ipairs(self.workers) do
                worker.missed[item.id] = nil
            end
        end
        local read = self.containers:inFinal(item.id)
        if read ~= nil and readTime ~= nil then
            if read >= item.target then
                item.done, item.doneAt = true, item.doneAt or readTime
            elseif item.done and readTime > (item.doneAt or 0) + 5 then
                -- Read after the item was done: something took from the container
                item.done, item.doneAt = false, nil
            end
        end
    end
end

function Supply:step(worker, time)
    local element = worker.element
    local state = element.getState()
    worker.state = state

    if worker.phase == "idle" then
        if state == STOPPED then
            worker.idleStopAt = nil
        end
        if self.picks <= 0 then
            return -- its turn comes at a next look
        end
        self.picks = self.picks - 1
        local item = self:pick(worker, time)
        if item == nil then
            -- Nothing to do: don't leave it running on something the blueprints don't need
            if state ~= STOPPED and worker.idleStopAt == nil then
                element.stop(false, false)
                worker.idleStopAt = time
            end
            return
        end
        worker.idleStopAt = nil
        self:assign(worker, item, time)
        if state == STOPPED then
            worker.phase = "set"
        else
            -- A running unit ends its batch first, so no ingredient is lost
            element.stop(false, false)
            worker.phase = "stopping"
            return
        end
    end

    local item = worker.item
    if worker.phase == "stopping" then
        if state == NO_OUTPUT then
            -- A soft stop never ends this jam
            self:noOutput(worker, time)
            return
        end
        if state ~= STOPPED then
            if state ~= RUNNING and time - worker.phaseAt >= 10 then
                element.stop(false, false)
                worker.phaseAt = time
            end
            return
        end
        worker.phase = "set"
    end

    if worker.phase == "set" then
        local result = element.setOutput(item.id)
        if result ~= nil and result ~= 0 then
            worker.phase = "stopping" -- the client still sees it running
            return
        end
        worker.phase = "start"
        worker.phaseAt = time
        return
    end

    if worker.phase == "start" then
        local output = mainOutput(element)
        if output ~= nil and output ~= item.id then
            if time - worker.phaseAt >= OUTPUT_WAIT then
                -- NQ refused the recipe: this unit can't make it
                item.refusedBy = item.refusedBy or {}
                item.refusedBy[worker] = true
                item.makers = max(0, (item.makers or 0) - (worker.kind == "factory" and 1 or 0))
                self:release(worker, time)
            elseif state == STOPPED and time - (worker.resentAt or worker.phaseAt) >= 3 * TICK then
                element.setOutput(item.id)
                worker.resentAt = time
            end
            return
        end
        worker.resentAt = nil
        local amount = self:maintainFor(worker, item)
        if amount == nil or amount <= 0 then
            self:release(worker, time)
            return
        end
        element.startMaintain(amount)
        worker.maintain, worker.maintainAt = amount, time
        worker.lastProduced = 0 -- NQ counts the batches from 0 at each start
        worker.phase = "work"
        worker.workStart, worker.startedAt, worker.stopSent, worker.batchFrom = time, time, false, time
        return
    end

    if worker.phase == "yielding" then
        -- Gives way once its batch ends; it keeps the item until then, so no other unit starts it meanwhile
        if state ~= RUNNING then
            self:release(worker, time)
        end
        return
    end

    self:watch(worker, state, time)
end

function Supply:watch(worker, state, time)
    local item = worker.item
    local element = worker.element
    if item.done and state ~= RUNNING then
        -- Ready (read in the final container): the unit lets it go, its next item or a stop follows
        self:release(worker, time)
        return
    end
    local output = mainOutput(element)
    if output ~= nil and output ~= item.id then
        -- Not on this item (NQ refused it, or someone changed it by hand): never count its Maintain as done
        if time - worker.workStart >= OUTPUT_WAIT then
            self:release(worker, time)
        end
        return
    end
    local deliversToFinal = worker.kind == "transfer" or worker.toFinal
    self:readUnit(worker, item, time)

    -- A factory delivering to the storage follows what the final container still lacks. With stopEachBatch the
    -- amount is updated at each new start instead: a start on a running unit would cancel its soft stop.
    if not deliversToFinal and not self.stopEachBatch and state ~= PENDING then
        local amount = self:maintainFor(worker, item)
        if amount ~= nil and amount ~= worker.maintain and time - (worker.maintainAt or 0) >= MAINTAIN_UPDATE then
            if amount <= 0 then
                element.stop(false, false)
                worker.phase = "yielding"
                return
            end
            element.startMaintain(amount)
            worker.maintain, worker.maintainAt = amount, time
        end
    end

    if state == PENDING then
        if deliversToFinal then
            -- Maintain reached: the final container holds what the blueprints need
            item.done, item.doneAt = true, time
            item.have = max(item.have or 0, item.target)
        end
        -- Delivering to the storage: it holds what the final container lacks, the transfer units do the rest
        if not deliversToFinal then
            item.makeRetryAt = time + 60
        end
        self:release(worker, time)
    elseif state == RUNNING then
        worker.jamSince = nil
        worker.blocked = nil
        if self.stopEachBatch and not worker.stopSent then
            -- This batch only: the board starts the next one (DU-Honeycomb's way)
            element.stop(false, false)
            worker.stopSent = true
        end
        if worker.kind == "factory" and self.switchSeconds > 0 and time - worker.workStart >= self.switchSeconds
            and time >= (worker.checkAt or 0) then
            worker.checkAt = time + CHECK_EVERY
            if self:pick(worker, time) ~= nil then
                element.stop(false, false)
                worker.phase = "yielding"
            end
        end
    elseif state == MISSING_INGREDIENT then
        if worker.kind == "transfer" then
            -- Its containers hold less than a batch now: it can't move more of it until they are filled
            self:noteSource(worker, item, false)
            if self:perUnitStock(item) then
                -- Another unit may take from other containers: this one tries it again after retryMinutes, and the
                -- item shows Not in storage once no unit may find it. A storage read showing a batch ends the wait
                -- (applyContents).
                worker.missed[item.id] = time + self.retrySeconds
                item.transferJamAt = time
                if #item.transfers > 1 then
                    item.extraRetryAt = time + STORAGE_WAIT
                else
                    local retryAt = self:retryAfterMisses(item, time)
                    if retryAt ~= nil then
                        item.transferRetryAt, item.problem = retryAt, NOT_IN_STORAGE
                    end
                end
                self:release(worker, time)
                return
            end
            if #item.transfers > 1 then
                -- The storage ran short for several: this one lets go without marking the item, the others wait for
                -- the stock, and no other one joins before the next storage read
                item.transferJamAt = time
                item.extraRetryAt = time + STORAGE_WAIT
                self:release(worker, time)
                return
            end
            if self:refilled(item) then
                if time < (worker.checkAt or 0) then
                    return
                end
                worker.checkAt = time + CHECK_EVERY
                local _, alternative = self:pick(worker, time)
                if alternative == nil or alternative >= WAIT_REFILL then
                    return -- the factories refill the storage and nothing better waits: NQ resumes it by itself
                end
            end
            -- The storage read was older than the jam, or not done yet: wait for the next read
            item.transferJamAt = time
            item.transferRetryAt = time + STORAGE_WAIT
            if item.isMaterial and item.makers > 0 then
                item.stockEmpty = true -- the factories make the rest
            else
                item.transferRetryAt = time + self.retrySeconds
                item.problem = NOT_IN_STORAGE
            end
            self:release(worker, time)
        else
            worker.jamSince = worker.jamSince or time
            if time - worker.jamSince >= self.jamSeconds then
                item.makeRetryAt = time + self.retrySeconds
                item.problem = NO_INGREDIENTS
                self:release(worker, time)
            end
        end
    elseif state == MISSING_SCHEMATIC then
        item.makeRetryAt = time + self.retrySeconds
        item.problem = NO_SCHEMATIC
        self:release(worker, time)
    elseif state == OUTPUT_FULL then
        worker.blocked = CONTAINER_FULL -- it goes on by itself once there is room
    elseif state == NO_OUTPUT then
        self:noOutput(worker, time)
    elseif state == STOPPED and time - (worker.startedAt or worker.workStart) >= REARM_GUARD then
        if not self.stopEachBatch then
            -- Stopped by hand: the item goes back in the queue
            self:release(worker, time)
            return
        end
        -- The batch is done: start the next one with what is needed now
        if worker.kind == "factory" and not self:batchNeeded(item, #item.factories - 1) then
            -- The other factories' batches cover what is left: this one lets the item go
            self:release(worker, time)
            return
        end
        if worker.kind == "transfer" and #item.transfers > 1 then
            if not self:transferNeeded(item, worker, time) then
                -- The other units' batches cover what is left, or the storage lacks a batch for each
                self:release(worker, time)
                return
            end
            local _, score = self:pick(worker, time)
            if score ~= nil and score < EXTRA then
                -- An item with stock and no transfer unit: it gets this one, first units before extra ones
                self:release(worker, time)
                return
            end
        end
        local amount = self:maintainFor(worker, item)
        if amount == nil or amount <= 0 then
            self:release(worker, time)
            return
        end
        element.startMaintain(amount)
        worker.maintain, worker.maintainAt = amount, time
        worker.startedAt, worker.stopSent, worker.lastProduced, worker.batchFrom = time, false, 0, time
    end
end

-- What a unit's own status says: a factory's batch size, the batches it finished since the last look, and for a unit
-- delivering to the final container NQ's count of it
function Supply:readUnit(worker, item, time)
    local ok, info = pcall(worker.element.getInfo)
    if not ok or type(info) ~= "table" then
        return
    end
    if worker.kind == "factory" then
        local first = type(info.currentProducts) == "table" and info.currentProducts[1] or nil
        local quantity = type(first) == "table" and toId(first.id) == item.id and tonumber(first.quantity) or nil
        if quantity ~= nil and quantity > 0 then
            if item.isMaterial and quantity >= 1048576 then
                quantity = quantity / FIXED_POINT -- NQ's storage unit, like currentProductAmount
            end
            item.factoryBatch = max(item.factoryBatch or 0, quantity)
        end
    end
    local counted = self:countBatches(worker, item, info, time)
    if worker.kind == "transfer" and (counted or carrying(worker)) then
        -- It took a batch from its containers: it can move more of it later in this run
        self:noteSource(worker, item, true)
    end
    if counted or (worker.kind == "transfer" and worker.mergedState ~= worker.state) then
        -- At once: the next unit's decision in this same look must see this batch (in game all six factories of an
        -- item end their batches together), and a transfer unit that took a batch or stopped carrying one
        worker.mergedState = worker.state
        self:mergeHave(item)
    end
    if worker.kind == "transfer" or worker.toFinal then
        local current, maintain = tonumber(info.currentProductAmount), tonumber(info.maintainProductAmount)
        if current == nil or maintain == nil or item.target <= 0 then
            return
        end
        -- Trust the amount only when the Maintain is this item's, not the previous one's. The client gives the
        -- Maintain in items but a honeycomb's amount in NQ's storage unit, x 2^24 (seen in game 2026-12-19:
        -- 8,220,835,840 for 490)
        if math.abs(maintain - item.target) < 0.5 then
            item.liveHave, item.liveAt = item.isMaterial and current / FIXED_POINT or current, time
            self:mergeHave(item)
        end
    end
end

-- A unit the server sees without output container (JAMMED_NO_OUTPUT_CONTAINER) can't deliver anything: it is
-- stopped (a hard stop puts its ingredients back in its input) and left out until /retry. Seen 2026-12-19: a link
-- batch replacing a unit's output with a container hub left the running unit without output (NQ's update order).
function Supply:noOutput(worker, time)
    if not worker.noOutput then
        worker.noOutput = true
        self.system.print(string.format("Blueprint Supply: %s can't deliver, the server sees no output container "
            .. "for it. Make its output link again by hand, then /retry.", worker.name))
    end
    pcall(worker.element.stop, true, false)
    self:release(worker, time)
end

-- Whether the board can use a unit: not without output, not delivering elsewhere, not on a gone satellite
function Supply:usable(worker)
    return not worker.noOutput and not worker.elsewhere and not worker.away
end

function Supply:command(text)
    local command = tostring(text or ""):lower():match("^%s*/?(%S+)")
    if self.loading ~= nil and command ~= "help" then
        self.system.print("Blueprint Supply: still loading the blueprints, try again in a moment")
        return
    end
    if command == "retry" then
        for _, item in ipairs(self.items) do
            item.transferRetryAt, item.makeRetryAt, item.problem = 0, 0, nil
            item.stockEmpty = false
        end
        for _, worker in ipairs(self.workers) do
            worker.noOutput = nil
            worker.missed = {}
        end
        self.system.print("Blueprint Supply: every item is tried again")
    elseif command == "reload" then
        if not self.containers:linked() then
            self.system.print("Blueprint Supply: no container linked to the board, the amounts come from the units")
            return
        end
        local time = now(self.system)
        local wait = self.containers:readNow(time)
        self.reloadAt = time
        self.system.print(string.format("Blueprint Supply: reading the containers (the game allows one read per 30 s), "
            .. "the amounts follow in about %d s", ceil(wait)))
    elseif command == "status" then
        local done = 0
        for _, item in ipairs(self.items) do
            if item.done then
                done = done + 1
            end
        end
        self.system.print(string.format("Blueprint Supply: %d of %d items ready", done, #self.items))
    elseif command == "help" then
        local system = self.system
        system.print("Blueprint Supply commands:")
        system.print("/reload - read the linked containers now and list each item: in final container / needed, in storage")
        system.print("/retry - try every item again now (after you filled a container or fixed a unit's output)")
        system.print("/status - how many items are ready")
        system.print("/help - this list")
    end
end

-- One line per item after /reload: what the containers hold
function Supply:printAmounts()
    local system = self.system
    local finalName, storageName = self.containers:names()
    local ready = 0
    for _, item in ipairs(self.items) do
        local have = self.containers:inFinal(item.id)
        local stock = self.containers:inStorage(item.id)
        if have ~= nil and have >= item.target then
            ready = ready + 1
        end
        local line = string.format("%s: %s / %d", item.name, have and string.format("%.0f", have) or "?", item.target)
        if stock ~= nil then
            line = line .. string.format(", %s %.0f", storageName, stock)
        end
        system.print(line)
    end
    system.print(string.format("Blueprint Supply: %s holds %d of %d items", finalName ~= "" and finalName or
        "the final container", ready, #self.items))
end

-- One unit's state for the screen, from its state at the last look (every second)
function Supply:workerStatus(worker)
    if worker.phase ~= "work" and worker.phase ~= "yielding" then
        return STARTING
    elseif worker.blocked ~= nil then
        return worker.blocked
    elseif worker.state == MISSING_INGREDIENT then
        return worker.kind == "transfer" and WAITING_STOCK or NO_INGREDIENTS
    end
    return worker.kind == "transfer" and TRANSFERRING or PRODUCING
end

local function retryText(retryAt, time)
    return string.format("retry in %d min", max(1, ceil((retryAt - time) / 60)))
end

-- The production column: the factories on the item, else why none works on it
function Supply:productionStatus(item, time)
    if not item.isMaterial then
        return NONE, ""
    end
    local first = item.factories[1]
    if first ~= nil then
        local detail = first.name
        if #item.factories > 1 then
            detail = detail .. string.format(" +%d", #item.factories - 1)
        end
        return self:workerStatus(first), detail
    end
    if item.problem == NO_INGREDIENTS or item.problem == NO_SCHEMATIC then
        return item.problem, retryText(item.makeRetryAt, time)
    end
    if item.makers == 0 then
        return NO_FACTORY, ""
    end
    local toMake = self:toMake(item)
    if toMake ~= nil and toMake <= 0 and self.transferCount > 0 then
        return ENOUGH_IN_STORAGE, "" -- the transfer units do the rest
    end
    return WAITING, ""
end

-- The transfer column: the transfer units on the item, else why none works on it
function Supply:transferStatus(item, time)
    local first = item.transfers[1]
    if first ~= nil then
        local detail = first.name
        if #item.transfers > 1 then
            detail = detail .. string.format(" +%d", #item.transfers - 1)
        end
        return self:workerStatus(first), detail
    end
    if self.transferCount == 0 then
        return NO_TRANSFER_UNIT, ""
    end
    if item.problem == NOT_IN_STORAGE then
        return NOT_IN_STORAGE, retryText(item.transferRetryAt, time)
    end
    if not item.isMaterial and item.stock ~= nil and item.stock < item.batch and not self:maybeUnread(item) then
        return NOT_IN_STORAGE, ""
    end
    return WAITING, ""
end

local ACTIVE = { [PRODUCING] = true, [TRANSFERRING] = true, [STARTING] = true, [WAITING_STOCK] = true }
local PROBLEM = { [NO_INGREDIENTS] = 2, [NOT_IN_STORAGE] = 2, [CONTAINER_FULL] = 1, [NO_SCHEMATIC] = 1,
    [NO_FACTORY] = 1, [NO_TRANSFER_UNIT] = 1 }

-- The item's status on both columns, and an overall one for the order and the colour mark
function Supply:itemStatus(item, time)
    if item.done then
        return DONE, NONE, "", NONE, ""
    end
    local production, productionDetail = self:productionStatus(item, time)
    local transfer, transferDetail = self:transferStatus(item, time)
    local overall = WAITING
    if ACTIVE[production] or ACTIVE[transfer] then
        overall = ACTIVE[production] and production or transfer
    elseif PROBLEM[production] or PROBLEM[transfer] then
        -- The more serious one (red before amber)
        local productionRank, transferRank = PROBLEM[production] or 9, PROBLEM[transfer] or 9
        overall = productionRank <= transferRank and production or transfer
    end
    return overall, production, productionDetail, transfer, transferDetail
end

local ORDER = {
    [PRODUCING] = 1, [TRANSFERRING] = 1, [STARTING] = 1, [WAITING_STOCK] = 1,
    [CONTAINER_FULL] = 2, [NO_INGREDIENTS] = 2, [NOT_IN_STORAGE] = 2, [NO_SCHEMATIC] = 2, [NO_FACTORY] = 2,
    [NO_TRANSFER_UNIT] = 2, [WAITING] = 3, [DONE] = 4,
}

function Supply:screenData()
    local time = now(self.system)
    local rows, done = {}, 0
    for _, item in ipairs(self.loading == nil and self.items or {}) do
        local overall, production, productionDetail, transfer, transferDetail = self:itemStatus(item, time)
        if overall == DONE then
            done = done + 1
        end
        -- name, needed, in final, overall, production, its detail, transfer, its detail, icon, in storage
        rows[#rows + 1] = {
            item.name, item.target, item.have and floor(item.have) or -1, overall, production, productionDetail,
            transfer, transferDetail, item.icon, item.stock and floor(item.stock) or -1,
        }
    end
    table.sort(rows, function(a, b)
        local orderA, orderB = ORDER[a[4]] or 3, ORDER[b[4]] or 3
        if orderA ~= orderB then
            return orderA < orderB
        end
        return a[1] < b[1]
    end)
    -- factories busy, factories, transfer units busy, transfer units, left out; a gone satellite's units not at all
    local units = { 0, 0, 0, 0, 0 }
    for _, worker in ipairs(self.workers) do
        if not worker.away then
            local busy = worker.item ~= nil and 1 or 0
            if worker.kind == "factory" then
                units[1], units[2] = units[1] + busy, units[2] + 1
            else
                units[3], units[4] = units[3] + busy, units[4] + 1
            end
            if not self:usable(worker) then
                units[5] = units[5] + 1
            end
        end
    end
    local satellites = { 0, 0, 0 } -- satellite boards up, their transfer units, their factory units
    for _, board in pairs(self.boards and self.boards.boards or {}) do
        if board.up and board.role == "satellite" then
            satellites[1] = satellites[1] + 1
            satellites[2] = satellites[2] + (board.transfers or 0)
            satellites[3] = satellites[3] + (board.factories or 0)
        end
    end
    local finalName, storageName = self.containers:names()
    return { p = self.steppedDown or self.problem or "", l = self.loading and self.loadingText or "", d = done,
        n = #self.items, u = units, r = rows, c = { finalName, storageName }, s = satellites }
end

local function field(value)
    return (tostring(value):gsub("[\t\n\r]", " "))
end

-- The screen's data as text: a first line (format, ready, total, units, containers, problem, loading, satellite
-- boards, their transfer units and factory units), then one line per item, fields separated by tabs. Built and read
-- with Lua's string functions: dkjson cost 160,000 instructions a second for 140 items.
function Supply:screenText()
    local data = self:screenData()
    local units, containers, satellites = data.u, data.c, data.s
    local lines = { table.concat({ "BS1", data.d, data.n, units[1], units[2], units[3], units[4], units[5],
        field(containers[1]), field(containers[2]), field(data.p), field(data.l), satellites[1], satellites[2],
        satellites[3] }, "\t") }
    for _, row in ipairs(data.r) do
        lines[#lines + 1] = table.concat({ field(row[1]), row[2], row[3], row[4], row[5], field(row[6]), row[7],
            field(row[8]), field(row[9]), row[10] }, "\t")
    end
    return table.concat(lines, "\n")
end

function Supply:updateScreen()
    if self.link ~= nil then
        self.link:send(self:screenText(), now(self.system))
    end
end

return Supply
