---@diagnostic disable: unused-local, redundant-parameter
-- A small Dual Universe for the offline tests: industry units that follow NQ's IndustryUnitGrain (Maintain checks
-- the output container and turns Pending, a soft stop ends the batch first, a missing ingredient jams), a storage,
-- the blueprint container, a screen running the render script, a clock and DU-LuaC's event helpers.

local M = {}

local STOPPED, RUNNING, MISSING_INGREDIENT, OUTPUT_FULL, NO_OUTPUT, PENDING = 1, 2, 3, 4, 5, 6
local FIXED_POINT = 16777216
M.TRANSFER_UNIT = 4139262245

-- DU-LuaC's library.addEventHandlers, reduced to what the board uses
function M.addEvents(object)
    local handlers = {}
    function object:onEvent(event, handler, ref)
        handlers[event] = handlers[event] or {}
        table.insert(handlers[event], { handler, ref })
    end
    function object:triggerEvent(event, ...)
        for _, entry in ipairs(handlers[event] or {}) do
            entry[1](entry[2] or object, ...)
        end
    end
    -- A board restarted in place: its script's handlers start afresh
    function object:clearEvents()
        handlers = {}
    end
    return object
end

---@param options {materials:table<integer,boolean>, factoryBatch:integer, factoryTime:number, transferTime:number, outputsAsTables:boolean}
function M.newWorld(options)
    options = options or {}
    local world = {
        time = 1000000,
        storage = {},
        bp = {},
        units = {},
        materials = options.materials or {},
        factoryBatch = options.factoryBatch or 180,
        factoryTime = options.factoryTime or 180,
        transferTime = options.transferTime or 10,
        outputsAsTables = options.outputsAsTables or false,
        ingredientsOk = function() return true end,
        prints = {},
        recipes = {},
        items = {},
        timers = {},
        commands = 0,
    }

    function world:batchOf(unit)
        if unit.kind == "transfer" then
            return self.materials[unit.recipe] and 10 or 1
        end
        return self.factoryBatch
    end

    -- A unit's output container: transfer units deliver to the final one (bp); a factory to bp or to the storage
    function world:outputOf(unit)
        return unit.output == "storage" and self.storage or self.bp
    end

    -- A transfer unit's input containers in plug order: "storage" or boxes from newBox (default: the storage)
    ---@return any[]
    function world:inputsOf(unit)
        return unit.inputs or { "storage" }
    end

    -- The first input container holding a batch of the item, or nil
    function world:sourceOf(unit, batch)
        for _, input in ipairs(self:inputsOf(unit)) do
            local content = input == "storage" and self.storage or input.content
            if (content[unit.recipe] or 0) >= batch then
                return content
            end
        end
        return nil
    end

    function world:tryRun(unit)
        if unit.maintain > 0 and (self:outputOf(unit)[unit.recipe] or 0) >= unit.maintain then
            unit.state = PENDING
            return
        end
        local batch = self:batchOf(unit)
        if unit.kind == "transfer" then
            local source = self:sourceOf(unit, batch)
            if source ~= nil then
                source[unit.recipe] = source[unit.recipe] - batch
                unit.carry, unit.carryFrom, unit.state, unit.runEnd = batch, source, RUNNING, self.time + self.transferTime
            else
                unit.state = MISSING_INGREDIENT
            end
        elseif self.ingredientsOk(unit.recipe, self.time) then
            unit.carry, unit.state, unit.runEnd = batch, RUNNING, self.time + math.floor(self.factoryTime * (unit.speed or 1))
        else
            unit.state = MISSING_INGREDIENT
        end
    end

    -- One second of the server
    function world:advance()
        self.time = self.time + 1
        for _, unit in ipairs(self.units) do
            if unit.state == RUNNING and self.time >= unit.runEnd and unit.noOutput then
                -- The link exists but the server's unit doesn't know it (output linked to a hub, 2026-12-19)
                unit.state = NO_OUTPUT
            elseif unit.state == RUNNING and self.time >= unit.runEnd then
                local output = self:outputOf(unit)
                output[unit.recipe] = (output[unit.recipe] or 0) + unit.carry
                unit.batches = (unit.batches or 0) + 1
                unit.produced[unit.recipe] = (unit.produced[unit.recipe] or 0) + unit.carry
                if unit.stopRequested then
                    unit.state, unit.stopRequested = STOPPED, false
                else
                    self:tryRun(unit)
                end
            elseif unit.state == MISSING_INGREDIENT or unit.state == PENDING then
                self:tryRun(unit)
            end
        end
        -- The most factories, and the most transfer units, seen running one item at once
        self.mostFactories, self.mostTransfers = self.mostFactories or {}, self.mostTransfers or {}
        local counts = { factory = {}, transfer = {} }
        for _, unit in ipairs(self.units) do
            if unit.state == RUNNING then
                local count = counts[unit.kind]
                count[unit.recipe] = (count[unit.recipe] or 0) + 1
                local most = unit.kind == "factory" and self.mostFactories or self.mostTransfers
                most[unit.recipe] = math.max(most[unit.recipe] or 0, count[unit.recipe])
            end
        end
    end

    ---@param output string|nil "storage" for a factory delivering to the storage, else the final container
    function world:newIndustry(kind, itemId, name, canProduce, output)
        local unit = {
            output = kind == "factory" and output or "bp", outputLocalId = nil,
            kind = kind, itemId = itemId, name = name, state = STOPPED, recipe = 0, nextRecipe = 0, maintain = 0,
            runEnd = 0, carry = 0, stopRequested = false, produced = {}, stops = 0, maintains = {},
            canProduce = canProduce or function() return true end,
        }
        local element = {}
        element.getClass = function() return kind == "transfer" and "TransferUnit" or "Industry1" end
        world.nextLocalId = (world.nextLocalId or 100) + 1
        local localId = world.nextLocalId
        element.getLocalId = function() return localId end
        -- Plug maps: the item output to the blueprint container, the item input from the storage, the board's link
        element.getOutPlugs = function()
            local id = unit.outputLocalId or (unit.output == "storage" and world.storageLocalId or world.blueprintLocalId)
            return { { type = 1, name = "item out", elementId = id } }
        end
        element.getInPlugs = function()
            local plugs = {}
            for _, input in ipairs(world:inputsOf(unit)) do
                plugs[#plugs + 1] = { type = 1, name = "item in",
                    elementId = input == "storage" and world.storageLocalId or input.localId }
            end
            plugs[#plugs + 1] = { type = 8, name = "control", elementId = unit.boardId or 1 }
            return plugs
        end
        element.getItemId = function() return itemId end
        element.getName = function() return name end
        element.getState = function() return unit.state end
        element.getOutputs = function()
            if unit.nextRecipe == 0 then
                return {}
            end
            return world.outputsAsTables and { { id = unit.nextRecipe, quantity = 1 } } or { unit.nextRecipe }
        end
        element.getInfo = function()
            return {
                state = unit.state,
                -- Like the client: a honeycomb's amount in NQ's storage unit (x 2^24), the Maintain in items
                currentProductAmount = (world:outputOf(unit)[unit.recipe] or 0)
                    * (world.materials[unit.recipe] and FIXED_POINT or 1),
                maintainProductAmount = unit.maintain,
                unitsProduced = unit.batches or 0, -- batches since the unit was started
                -- A batch's products, in NQ's storage unit for a honeycomb like currentProductAmount
                currentProducts = { { id = unit.recipe,
                    quantity = world:batchOf(unit) * (world.materials[unit.recipe] and FIXED_POINT or 1) } },
            }
        end
        element.setOutput = function(id)
            world.commands = world.commands + 1
            if unit.state ~= STOPPED then
                return -1
            end
            if unit.canProduce(id) then
                unit.nextRecipe = id
            end
            return 0
        end
        element.startMaintain = function(quantity)
            world.commands = world.commands + 1
            assert(math.type(quantity) == "integer", "startMaintain needs an integer, got " .. tostring(quantity))
            table.insert(unit.maintains, { unit.nextRecipe, quantity, world.time - 1000000, unit.state })
            unit.maintain = quantity
            if unit.state ~= STOPPED then
                unit.stopRequested = false
                if unit.state == PENDING then
                    world:tryRun(unit)
                end
                return
            end
            if unit.nextRecipe == 0 then
                return -- NQ: "Recipe not set"
            end
            unit.recipe = unit.nextRecipe
            unit.batches = 0 -- NQ: produced = 0 at a start
            world:tryRun(unit)
        end
        element.stop = function(force, allowLoss)
            world.commands = world.commands + 1
            unit.stops = unit.stops + 1
            if force then
                -- StopHard: the ingredients of the current batch go back to the input
                if unit.state == RUNNING or unit.state == OUTPUT_FULL or unit.state == NO_OUTPUT then
                    if unit.kind == "transfer" then
                        local source = unit.carryFrom or world.storage
                        source[unit.recipe] = (source[unit.recipe] or 0) + unit.carry
                    end
                    unit.refunds = (unit.refunds or 0) + 1
                end
                unit.state, unit.stopRequested = STOPPED, false
            elseif unit.state == RUNNING or unit.state == OUTPUT_FULL or unit.state == NO_OUTPUT then
                unit.stopRequested = true -- NQ's StopSoft: these states don't stop at once
            else
                unit.state = STOPPED
            end
        end
        -- Test helper: put the unit in a state as if a previous board had started it
        unit.startAs = function(recipe, maintain)
            unit.nextRecipe, unit.recipe, unit.maintain = recipe, recipe, maintain
            world:tryRun(unit)
        end
        unit.element = element
        self.unitOf = self.unitOf or {}
        self.unitOf[element] = unit -- newBoard sets the board on its control plug
        table.insert(self.units, unit)
        return unit
    end

    -- A container (or hub) linked to the board: its content is what the last updateContent saw, at most one call
    -- per 30 s like the game. which: "blueprint" (the units' output) or "storage" (their input)
    function world:newContainer(which, name)
        self.nextLocalId = (self.nextLocalId or 100) + 1
        local localId = self.nextLocalId
        if which == "blueprint" then
            self.blueprintLocalId = localId
        else
            self.storageLocalId = localId
        end
        local container = { snapshot = {}, lastUpdate = -math.huge, updates = 0 }
        local element = {}
        element.getClass = function() return "ContainerHub" end
        element.getItemId = function() return 2 end
        element.getName = function() return name end
        element.getLocalId = function() return localId end
        element.updateContent = function()
            -- One call per 30 s for all the board's containers together (in game 2026-12-19 the second
            -- container was never read while the first one was asked every 31 s)
            local wait = (world.lastContentUpdate or -math.huge) + 30 - world.time
            if wait > 0 then
                return wait
            end
            world.lastContentUpdate = world.time
            container.firstUpdate = container.firstUpdate or world.time
            container.lastUpdate = world.time
            container.updates = container.updates + 1
            container.snapshot = {}
            for id, quantity in pairs(which == "blueprint" and world.bp or world.storage) do
                if quantity > 0 then
                    table.insert(container.snapshot, { id = id, quantity = quantity })
                end
            end
            return 0
        end
        element.getContent = function() return container.snapshot end
        container.element = element
        return container
    end

    -- A container only on transfer units' inputs (unit.inputs), not linked to the board: the board can't read it
    function world:newBox(name)
        self.nextLocalId = (self.nextLocalId or 100) + 1
        return { localId = self.nextLocalId, name = name, content = {} }
    end

    -- A databank several boards share: string values by key, "" for a missing key like the game. Each board links its
    -- own view (databank:view()); what another board wrote shows `delay` seconds later (until then, the value before).
    function world:newDatabank(delay)
        local databank = { entries = {}, delay = delay or 0, views = 0 }
        function databank:view()
            self.views = self.views + 1
            local me = self.views
            local function visible(entry)
                if entry.writer == me or world.time - entry.at >= databank.delay then
                    return entry.value
                end
                return entry.previous
            end
            local element = {}
            element.getClass = function() return "DataBankUnit" end
            element.getItemId = function() return 3 end
            element.getName = function() return "Databank" end
            element.getLocalId = function() return 99 end
            element.setStringValue = function(key, value)
                local entry = databank.entries[key]
                databank.entries[key] = { value = tostring(value), at = world.time, writer = me,
                    previous = entry and entry.value or nil }
            end
            element.getStringValue = function(key)
                local entry = databank.entries[key]
                return entry and visible(entry) or ""
            end
            element.getKeyList = function()
                local keys = {}
                for key, entry in pairs(databank.entries) do
                    if visible(entry) ~= nil then
                        keys[#keys + 1] = key
                    end
                end
                table.sort(keys)
                return keys
            end
            element.clearValue = function(key)
                databank.entries[key] = nil
                return 1
            end
            return element
        end
        return databank
    end

    -- Screen that runs the board's render script in its own environment (its globals persist between frames)
    function world:newScreen()
        local screen = { input = "", output = "", script = nil, env = nil, frames = 0, texts = {}, errors = {} }
        local element = {}
        element.getClass = function() return "ScreenUnit" end
        element.getItemId = function() return 1 end
        element.getName = function() return "Screen" end
        element.activate = function() end
        element.setCenteredText = function(text) screen.centered = text end
        element.setRenderScript = function(script)
            screen.script, screen.env = script, nil
        end
        element.setScriptInput = function(text) screen.input = text end
        element.getScriptOutput = function() return screen.output end
        element.clearScriptOutput = function() screen.output = "" end
        function screen.frame()
            if screen.script == nil then
                return
            end
            if screen.env == nil then
                local env = setmetatable({}, { __index = _G })
                local function noop() end
                for _, name in ipairs({ "setBackgroundColor", "setDefaultFillColor", "setNextFillColor",
                    "setNextTextAlign", "addBox", "addBoxRounded", "addCircle", "addLine", "requestAnimationFrame" }) do
                    env[name] = noop
                end
                -- Like the client, layers, fonts and images last one frame (the script creates its layers and
                -- loads its fonts at every run): a handle kept from an earlier frame is invalid, as an icon cached
                -- in a global showed in game ("invalid image handle" on addImage, 2026-12-20)
                local function frameHandle(count)
                    return screen.frames * 1000 + count
                end
                local function current(handle)
                    return type(handle) == "number" and handle // 1000 == screen.frames
                end
                env.createLayer = function()
                    screen.used.layers = screen.used.layers + 1
                    return frameHandle(screen.used.layers)
                end
                env.loadFont = function(name, size)
                    assert(type(name) == "string" and type(size) == "number")
                    screen.used.fonts = screen.used.fonts + 1
                    return frameHandle(screen.used.fonts)
                end
                -- A render script loads 16 images at most in one frame (the exact limit is a guess between 16 and 17
                -- from the 2026-12-19 log), and mod assets have no loader
                env.loadImage = function(path)
                    assert(path:match("^resources_generated/"), "icon path " .. path)
                    assert(not path:match("^resources_generated/%d+/"), "mod icon path " .. path)
                    local used = screen.used
                    if used.loaded[path] == nil then
                        if used.images >= 16 then
                            error("exceeded maximum number of loaded images (16)")
                        end
                        used.images = used.images + 1
                        used.loaded[path] = frameHandle(used.images)
                    end
                    screen.images = used.images
                    return used.loaded[path]
                end
                env.addImage = function(layer, image, x, y, width, height)
                    if not current(layer) then
                        error("invalid layer handle")
                    end
                    if not current(image) then
                        error("invalid image handle")
                    end
                end
                env.getResolution = function() return 1024, 613 end
                env.getTextBounds = function(font, text) return #text * 8, 16 end
                env.getTime = function() return screen.frames * 0.5 end
                -- The player's pointer: (-1, -1) when nobody points at the screen; a click lasts one run
                env.getCursor = function() return screen.cursorX or -1, screen.cursorY or -1 end
                env.getCursorDown = function() return false end
                env.getCursorPressed = function()
                    local pressed = screen.pressed == true
                    screen.pressed = false
                    return pressed
                end
                env.getCursorReleased = function() return false end
                env.getInput = function() return screen.input end
                env.setOutput = function(text) screen.output = text end
                env.addText = function(layer, font, text, x, y)
                    assert(type(text) == "string", "addText needs a string")
                    table.insert(screen.texts, text)
                end
                env.Shape_Text, env.AlignH_Left, env.AlignH_Center, env.AlignH_Right, env.AlignV_Middle = 7, 0, 1, 2, 3
                screen.env = env
            end
            screen.texts = {}
            screen.frames = screen.frames + 1
            screen.used = { layers = 0, fonts = 0, images = 0, loaded = {} }
            screen.images = 0
            local chunk, err = load(screen.script, "render", "t", screen.env)
            if chunk == nil then
                table.insert(screen.errors, err)
                return
            end
            local ok, runErr = pcall(chunk)
            if not ok then
                table.insert(screen.errors, runErr)
            end
        end
        screen.element = element
        self.screen = screen
        return screen
    end

    -- The control unit, its links and the system object. Several boards can run in one world: each has its own local
    -- id (1, 2, ...), timers and prints (system.printed; world.prints gets every board's).
    function world:newBoard(links, boardName)
        local unit = M.addEvents({})
        world.boards = world.boards or {}
        local boardId = #world.boards + 1
        local plugs = {}
        for index, element in ipairs(links) do
            local name = "slot" .. index
            unit[name] = element
            plugs[#plugs + 1] = { name = name, type = "x" }
            local industry = world.unitOf and world.unitOf[element]
            if industry ~= nil then
                industry.boardId = boardId
            end
        end
        unit.getOutPlugs = function() return plugs end
        unit.getLocalId = function() return boardId end
        unit.getName = function() return boardName or ("Programming board " .. boardId) end
        unit.timers = {}
        unit.setTimer = function(id, seconds) unit.timers[id] = { every = seconds, next = world.time + seconds } end
        unit.stopTimer = function(id) unit.timers[id] = nil end
        unit.hideWidget = function() end
        unit.exit = function() end
        world.timers = unit.timers -- the last board's, for the tests that run one board by hand
        world.boards[boardId] = unit
        local system = M.addEvents({})
        system.printed = {}
        system.getArkTime = function() return world.time end
        system.print = function(text)
            table.insert(world.prints, text)
            table.insert(system.printed, text)
        end
        system.getItem = function(id)
            local item = world.items[id] or {}
            return { id = id, displayName = item.name or ("Item " .. id), iconPath = item.icon or "" }
        end
        system.getRecipes = function(id) return world.recipes[id] or {} end
        system.isItemInClass = function(itemId, className)
            return className == "TransferUnit" and itemId == M.TRANSFER_UNIT
        end
        unit.system = system
        return unit, system
    end

    -- A board stops (the player stops it): its onStop runs, then its timers no more
    function world:stopBoard(unit)
        unit:triggerEvent("onStop")
        for id in pairs(unit.timers) do
            unit.timers[id] = nil
        end
    end

    -- Runs the server and every board's timers, board by board (the timer handlers run in id order, like several DU
    -- timers). The first argument is not used any more: every board runs.
    function world:run(_, seconds)
        for _ = 1, seconds do
            self:advance()
            for _, unit in ipairs(self.boards or {}) do
                local due = {}
                for id, timer in pairs(unit.timers) do
                    if self.time >= timer.next then
                        timer.next = self.time + math.max(1, timer.every)
                        due[#due + 1] = id
                    end
                end
                table.sort(due)
                for _, id in ipairs(due) do
                    unit:triggerEvent("onTimer", id)
                    if id == "screenLink" and self.screen then
                        -- the screen renders a few frames between two link polls
                        self.screen.frame()
                        unit:triggerEvent("onTimer", id)
                    end
                end
            end
        end
    end

    return world
end

return M
