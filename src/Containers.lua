-- Where the units take from and deliver to, read from their own plugs.
-- * The final container: the transfer units' output, where everything the blueprints need gathers for the deploy.
--   Every transfer unit must deliver there.
-- * The storage: the transfer units' input. A factory delivers either to the storage, which the transfer units then
--   empty into the final container, or straight to the final container.
-- * Other inputs: a transfer unit may also take from other containers (elements, say). The board doesn't read them;
--   such a unit gets worker.unread, and finds out by trying what they hold.
-- When linked to the board, the final container and the storage are read every 30 seconds (updateContent allows one
-- call per 30 s).

local Containers = {}
Containers.__index = Containers

local REFRESH = 31 -- seconds between two updateContent of one container
local READ_DELAY = 3 -- seconds between updateContent and reading the new content

local tointeger = math.tointeger

local function toId(value)
    if type(value) == "table" then
        value = value.id
    end
    return tointeger(tonumber(value))
end

-- Local ids of the elements on an element's plugs of one side
local function linkedIds(element, getter)
    local ids = {}
    local ok, plugs = pcall(element[getter])
    if ok and type(plugs) == "table" then
        for _, plug in pairs(plugs) do
            local id = type(plug) == "table" and toId(plug.elementId) or nil
            if id ~= nil then
                ids[#ids + 1] = id
            end
        end
    end
    return ids
end

-- The id found most often, among ids not excluded
local function mostCommon(lists, excluded)
    local counts, best, bestCount = {}, nil, 0
    for _, list in ipairs(lists) do
        for _, id in ipairs(list) do
            if not excluded[id] then
                counts[id] = (counts[id] or 0) + 1
                if counts[id] > bestCount then
                    best, bestCount = id, counts[id]
                end
            end
        end
    end
    return best
end

-- The storage: the container most transfer units take from. A tie (transfer units with several input containers)
-- goes to the one the most factories deliver to, then to one linked to the board, then to the first plug: plug order
-- alone could make the board take an element container for the storage and leave the factories out.
local function chooseStorage(workers, finalId, linked)
    local stats, order = {}, {}
    for _, worker in ipairs(workers) do
        for _, id in ipairs(worker.inputIds or {}) do
            if id ~= finalId then
                local entry = stats[id]
                if entry == nil then
                    entry = { id = id, transfers = 0, factories = 0, linked = linked[id] ~= nil }
                    stats[id], order[#order + 1] = entry, entry
                end
                entry.transfers = entry.transfers + 1
            end
        end
    end
    for _, worker in ipairs(workers) do
        local entry = worker.kind ~= "transfer" and worker.outputId ~= nil and stats[worker.outputId] or nil
        if entry ~= nil then
            entry.factories = entry.factories + 1
        end
    end
    local best
    for _, entry in ipairs(order) do
        local better = best == nil or entry.transfers > best.transfers
            or (entry.transfers == best.transfers and (entry.factories > best.factories
                or (entry.factories == best.factories and entry.linked and not best.linked)))
        if better then
            best = entry
        end
    end
    return best and best.id or nil
end

---@param elements table[] Linked elements with getContent (containers, hubs)
---@param workers table[] The units; each gets outputId, its output's local id; a transfer unit also inputIds, its
--- input containers, and unread, true when one of them isn't read by the board
---@param boardId integer|nil The board's local id (it is on every unit's input plugs)
function Containers.find(elements, workers, boardId)
    local self = setmetatable({ boxes = {}, byId = {} }, Containers)
    for _, element in ipairs(elements) do
        self.byId[element.getLocalId()] = element
    end
    local transfers, factoryOutputs, outputs = 0, {}, {}
    for _, worker in ipairs(workers) do
        worker.outputId = linkedIds(worker.element, "getOutPlugs")[1]
        if worker.kind == "transfer" then
            transfers = transfers + 1
            worker.inputIds = {}
            for _, id in ipairs(linkedIds(worker.element, "getInPlugs")) do
                if id ~= boardId then
                    worker.inputIds[#worker.inputIds + 1] = id
                end
            end
            if worker.outputId ~= nil and not outputs[worker.outputId] then
                outputs[worker.outputId] = true
                outputs[#outputs + 1] = worker.outputId
            end
        else
            factoryOutputs[#factoryOutputs + 1] = { worker.outputId }
        end
    end

    -- Every transfer unit must deliver to the same container
    if #outputs > 1 then
        local lines = {}
        for _, worker in ipairs(workers) do
            if worker.kind == "transfer" then
                lines[#lines + 1] = worker.name .. " > " .. self:nameOf(worker.outputId)
            end
        end
        self.mismatch = "The transfer units must all deliver to the same container, the final one. Now: " ..
            table.concat(lines, ", ")
    end

    if transfers > 0 then
        self.finalId = outputs[1]
        self.storageId = chooseStorage(workers, self.finalId, self.byId)
    else
        self.finalId = mostCommon(factoryOutputs, {})
    end
    self.final = self.finalId and self.byId[self.finalId] or nil
    self.storage = self.storageId and self.byId[self.storageId] or nil

    for _, worker in ipairs(workers) do
        if worker.kind == "transfer" then
            self:markUnread(worker)
        end
    end

    for index, element in ipairs({ self.final, self.storage }) do
        if element ~= nil then
            -- The second one starts later: their updates don't fall on the same tick
            self.boxes[#self.boxes + 1] = { element = element, offset = (index - 1) * 2, name = element.getName() }
        end
    end
    self.finalBox = self.final and self.boxes[1] or nil
    self.storageBox = self.storage and self.boxes[#self.boxes] or nil
    return self
end

-- Whether a transfer unit also takes from containers the board doesn't read: other inputs than the storage, or the
-- storage itself when it isn't linked
function Containers:markUnread(worker)
    worker.unread = false
    for _, id in ipairs(worker.inputIds or {}) do
        if id ~= self.finalId and not (id == self.storageId and self.storage ~= nil) then
            worker.unread = true
        end
    end
end

-- A unit that joins later (a satellite board's): its plugs, against the final container and storage already chosen.
-- excluded: the boards' local ids (on the units' control plugs).
function Containers:place(worker, excluded)
    worker.outputId = linkedIds(worker.element, "getOutPlugs")[1]
    if worker.kind == "transfer" then
        worker.inputIds = {}
        for _, id in ipairs(linkedIds(worker.element, "getInPlugs")) do
            if not excluded[id] then
                worker.inputIds[#worker.inputIds + 1] = id
            end
        end
        self:markUnread(worker)
    end
end

-- A container's name when it is linked to the board, else its local id
function Containers:nameOf(id)
    local element = id and self.byId[id] or nil
    if element ~= nil then
        return element.getName()
    end
    return id and ("[" .. id .. "]") or "no output"
end

-- One updateContent at a time, the container read longest ago first (one asked for by /reload before): the game
-- allows one call per 30 s, seemingly for all the board's containers together. In game (2026-12-19) the storage was
-- never read while the final container, asked first, took every slot.
---@param time number
function Containers:refresh(time)
    for _, box in ipairs(self.boxes) do
        if box.readAt ~= nil and time >= box.readAt then
            box.readAt = nil
            local ok, content = pcall(box.element.getContent)
            if ok and type(content) == "table" then
                local amounts = {}
                for _, slot in pairs(content) do
                    local id = type(slot) == "table" and toId(slot.id) or nil
                    local quantity = type(slot) == "table" and tonumber(slot.quantity) or nil
                    if id ~= nil and quantity ~= nil then
                        amounts[id] = (amounts[id] or 0) + quantity
                    end
                end
                box.amounts, box.readTime, box.snapshotTime = amounts, time, box.askedAt
            end
        end
    end
    self.nextCall = self.nextCall or time
    if time < self.nextCall then
        return
    end
    local box = self:nextBox()
    if box == nil then
        return
    end
    local ok, wait = pcall(box.element.updateContent)
    wait = ok and tonumber(wait) or 0
    if wait > 0 then
        self.nextCall = time + wait + 0.5 -- asked too early: the game says how long to wait
    else
        box.readAt, box.askedAt, box.forced = time + READ_DELAY, time, nil
        self.nextCall = time + REFRESH
    end
end

-- The container to read next: one asked for by /reload first, then the one asked longest ago
function Containers:nextBox()
    local best
    for _, box in ipairs(self.boxes) do
        if box.readAt == nil then
            local better = best == nil
                or (box.forced and not best.forced)
                or (box.forced == best.forced and (box.askedAt or -1) < (best.askedAt or -1))
            if better then
                best = box
            end
        end
    end
    return best
end

-- Reads every container as soon as the game allows (/reload); returns about how many seconds it takes
function Containers:readNow(time)
    for _, box in ipairs(self.boxes) do
        box.forced = true
    end
    local first = math.max(0, (self.nextCall or time) - time)
    return first + REFRESH * (#self.boxes - 1) + READ_DELAY
end

-- True once every container was read after the given time
function Containers:readSince(time)
    for _, box in ipairs(self.boxes) do
        if box.readTime == nil or box.readTime < time then
            return false
        end
    end
    return true
end

function Containers:linked()
    return #self.boxes > 0
end

-- True once every linked container was read at least once
function Containers:allRead()
    for _, box in ipairs(self.boxes) do
        if box.readTime == nil then
            return false
        end
    end
    return true
end

-- Amount of an item in the final container; nil when it isn't linked or not read yet
function Containers:inFinal(id)
    local box = self.finalBox
    return box ~= nil and box.amounts ~= nil and (box.amounts[id] or 0) or nil
end

-- Amount of an item in the storage; nil when it isn't linked or not read yet
function Containers:inStorage(id)
    local box = self.storageBox
    return box ~= nil and box.amounts ~= nil and (box.amounts[id] or 0) or nil
end

-- When the final container's content was last read
function Containers:finalReadTime()
    return self.finalBox and self.finalBox.readTime or nil
end

-- When the content of the last reads was taken (updateContent), for the final container and the storage
function Containers:snapshotTimes()
    return self.finalBox and self.finalBox.snapshotTime or nil, self.storageBox and self.storageBox.snapshotTime or nil
end

-- The names of the final container and of the storage, "" when not linked
function Containers:names()
    return self.finalBox and self.finalBox.name or "", self.storageBox and self.storageBox.name or ""
end

return Containers
