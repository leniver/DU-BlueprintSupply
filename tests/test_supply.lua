---@diagnostic disable: lowercase-global, undefined-global, param-type-mismatch, need-check-nil
-- Offline tests of the board script on du_mock.lua. Run with tests/run.py (Lua 5.3 through lupa).
local Mock = require("du_mock")
local json = require("dkjson")

library = {
    embedFile = function(path)
        local file = assert(io.open(SRC_DIR .. path, "rb"))
        local text = file:read("a")
        file:close()
        return text
    end,
}

local passed, failed = 0, {}
local currentTest = ""
local function check(condition, message)
    if condition then
        passed = passed + 1
    else
        table.insert(failed, currentTest .. ": " .. message)
    end
end

local function freshSupply()
    package.loaded.Supply, package.loaded.Blueprints, package.loaded.ScreenLink = nil, nil, nil
    return require("Supply")
end

-- The blueprint of the request (2026-12-19)
local EXAMPLE = [[
[
  { "Id": "5824030", "Name": "Space Core Unit XL", "Quantity": 1, "Category": "Elements" },
  { "Id": "3708327780", "Name": "Luminescent Red Glass", "Quantity": 6.75, "Category": "Materials" },
  { "Id": "2393759360", "Name": "Matte beige plastic (cold)", "Quantity": 1063.65625, "Category": "Materials" },
  { "Id": "2053573878", "Name": "Matte dark gray plastic", "Quantity": 551.5625, "Category": "Materials" },
  { "Id": "3311407122", "Name": "Matte dark yellow plastic (cold)", "Quantity": 1664.59375, "Category": "Materials" },
  { "Id": "2952839305", "Name": "Matte gray plastic", "Quantity": 1220.15625, "Category": "Materials" },
  { "Id": "2875516706", "Name": "Matte light beige marble (cold)", "Quantity": 4382.28125, "Category": "Materials" },
  { "Id": "3824635717", "Name": "Matte light beige plastic(cold)", "Quantity": 1531.71875, "Category": "Materials" }
]
]]
local CORE, GLASS, BEIGE, DARK_GRAY, YELLOW, GRAY, MARBLE, LIGHT_BEIGE =
    5824030, 3708327780, 2393759360, 2053573878, 3311407122, 2952839305, 2875516706, 3824635717
local HONEYCOMBER, GLASS_FURNACE = 1000001, 1000002
local MATERIALS = { GLASS, BEIGE, DARK_GRAY, YELLOW, GRAY, MARBLE, LIGHT_BEIGE }

local function newWorld(options)
    options = options or {}
    local materials = {}
    for _, id in ipairs(MATERIALS) do
        materials[id] = true
    end
    options.materials = materials
    local world = Mock.newWorld(options)
    for _, id in ipairs(MATERIALS) do
        local producer = id == GLASS and GLASS_FURNACE or HONEYCOMBER
        world.recipes[id] = { { id = id + 1, tier = 1, time = 10, producers = { producer },
            products = { { id = id, quantity = 1 } }, ingredients = {} } }
        world.items[id] = { name = "hc " .. id, icon = "resources_generated/env/voxel/hc/" .. id .. ".png" }
    end
    world.items[CORE] = { name = "core", icon = "resources_generated/elements/core.png" }
    return world
end

local function startBoard(world, links, blueprints, options)
    options = options or {}
    local unit, system = world:newBoard(links)
    local Supply = freshSupply()
    local supply = Supply.start({
        unit = unit, system = system, blueprints = blueprints,
        retryMinutes = options.retryMinutes or 5, jamSeconds = options.jamSeconds or 30,
        switchMinutes = options.switchMinutes or 30,
        stopEachBatch = options.stopEachBatch,
    })
    return supply, unit, system
end

local function screenData(world)
    return world.screen.env and world.screen.env.Data
end

local function itemOf(supply, id)
    return supply.byId[id]
end

------------------------------------------------------------------------------------------------------------------------
currentTest = "parse"
do
    local Blueprints = require("Blueprints")
    local items, count = Blueprints.parse(EXAMPLE .. "\n" .. EXAMPLE, json)
    check(count == 16, "16 entries read, got " .. tostring(count))
    check(#items == 8, "8 distinct items, got " .. #items)
    local byId = {}
    for _, item in ipairs(items) do
        byId[item.id] = item
    end
    check(byId[CORE].needed == 2 and byId[CORE].target == 2, "core needed twice")
    check(byId[MARBLE].target == 8765, "marble target 8765, got " .. byId[MARBLE].target)
    check(byId[GLASS].target == 14, "glass 13.5 -> 14, got " .. byId[GLASS].target)
    check(math.type(byId[GLASS].target) == "integer", "targets are integers")
    check(math.type(byId[CORE].id) == "integer", "ids are integers")

    -- In game (2026-12-19) the JSON's outer [ ] merged with the paste block's brackets: entries without a list
    local merged = EXAMPLE:match("^%s*%[(.*)%]%s*$")
    local mergedItems, mergedCount = Blueprints.parse(merged, json)
    check(mergedItems ~= nil and #mergedItems == 8 and mergedCount == 8, "entries without their list read: " .. tostring(mergedCount))
    local twoMerged = Blueprints.parse(merged .. "\n]\n[\n" .. merged, json)
    check(twoMerged ~= nil and #twoMerged == 8 and twoMerged[1].needed == 2, "two merged pastes add up")

    local none, err = Blueprints.parse(EXAMPLE .. "\n[ { \"Id\": ", json)
    check(none == nil and tostring(err):find("Blueprint JSON, line 12", 1, true) ~= nil, "error gives the line: " .. tostring(err))
    local missing, err2 = Blueprints.parse('[{"Name":"x","Quantity":1}]', json)
    check(missing == nil and tostring(err2):find("Id or Quantity missing", 1, true) ~= nil, "missing Id reported: " .. tostring(err2))
    local junk, err3 = Blueprints.parse(EXAMPLE .. "\nhello", json)
    check(junk == nil and tostring(err3):find('unexpected "h"', 1, true) ~= nil, "other text refused: " .. tostring(err3))
    local empty, zero = Blueprints.parse("\n\n  \n", json)
    check(empty ~= nil and #empty == 0 and zero == 0, "blank text = no item")
end

------------------------------------------------------------------------------------------------------------------------
currentTest = "full run"
do
    local world = newWorld()
    local t0 = world.time
    -- Marble's ingredients only come after 30 min: its factory jams and gives way
    world.ingredientsOk = function(recipe, time)
        return recipe ~= MARBLE or time >= t0 + 1800
    end
    world.storage[CORE] = 2
    world.storage[GRAY] = 500
    local links = {}
    for i = 1, 3 do
        links[#links + 1] = world:newIndustry("factory", HONEYCOMBER, "Honeycomb " .. i).element
    end
    links[#links + 1] = world:newIndustry("factory", GLASS_FURNACE, "Glass furnace").element
    for i = 1, 2 do
        links[#links + 1] = world:newIndustry("transfer", Mock.TRANSFER_UNIT, "Transfer " .. i).element
    end
    links[#links + 1] = world:newScreen().element

    local supply = startBoard(world, links, EXAMPLE .. EXAMPLE)
    check(supply.factoryCount == 4 and supply.transferCount == 2 and supply.screen ~= nil, "units found")

    local sawMarbleJam = false
    for _ = 1, 6 * 3600 / 60 do
        world:run(supply.unit, 60)
        local marble = itemOf(supply, MARBLE)
        if marble.problem == 6 then
            sawMarbleJam = true
        end
        local all = true
        for _, item in ipairs(supply.items) do
            all = all and item.done
        end
        if all then
            break
        end
    end
    world:run(supply.unit, 30)

    check(sawMarbleJam, "marble showed missing ingredients and waited")
    for _, item in ipairs(supply.items) do
        check(item.done, item.name .. " done")
        local have = world.bp[item.id] or 0
        check(have >= item.target, string.format("%s: %s in container for %d", item.name, have, item.target))
        local batch = item.isMaterial and (item.id == GRAY and 180 or 180) or 1
        check(have - item.target < batch,
            string.format("%s: overshoot %s is less than one batch", item.name, have - item.target))
    end
    check(world.storage[GRAY] < 10, "the gray stock went to the container first, left " .. tostring(world.storage[GRAY]))
    for _, unit in ipairs(world.units) do
        for _, maintain in ipairs(unit.maintains) do
            local item = itemOf(supply, maintain[1])
            check(item ~= nil and maintain[2] == item.target,
                string.format("%s maintains %s for item %s", unit.name, maintain[2], maintain[1]))
        end
        if unit.kind == "factory" and unit.itemId == HONEYCOMBER then
            check((unit.produced[GLASS] or 0) == 0, "honeycomb refineries never make glass")
        end
    end
    local data = screenData(world)
    check(data ~= nil and data.n == 8 and data.d == 8, "screen shows 8 / 8 ready")
    check(#world.screen.errors == 0, "render script ran without error: " .. tostring(world.screen.errors[1]))
    local readyText = false
    for _, text in ipairs(world.screen.texts) do
        readyText = readyText or text == "8 / 8 ready"
    end
    check(readyText, "render script drew 8 / 8 ready")
    check((world.screen.images or 0) == 8, "8 icons shown for 8 items, got " .. tostring(world.screen.images))
    for _, unit in ipairs(world.units) do
        check(unit.state == 1, unit.name .. " stopped at the end (state " .. unit.state .. ")")
    end
end

------------------------------------------------------------------------------------------------------------------------
currentTest = "restart keeps running units"
do
    local world = newWorld()
    world.storage[CORE] = 1
    local refinery = world:newIndustry("factory", HONEYCOMBER, "Honeycomb 1")
    local transfer = world:newIndustry("transfer", Mock.TRANSFER_UNIT, "Transfer 1")
    -- A previous board left them working on needed items, with older amounts
    refinery.startAs(MARBLE, 100)
    world.storage[GRAY] = 1000
    transfer.startAs(GRAY, 50)
    world:advance()
    check(refinery.state == 2 and transfer.state == 2, "both run before the restart")
    local supply = startBoard(world, { refinery.element, transfer.element }, EXAMPLE)
    check(refinery.stops == 0 and transfer.stops == 0, "no stop at start")
    check(refinery.maintain == 4383 and transfer.maintain == 1221, "Maintain amounts updated to the blueprints")
    check(#itemOf(supply, MARBLE).factories == 1 and #itemOf(supply, GRAY).transfers == 1,
        "items kept by their units")
    world:run(supply.unit, 60)
    check(#itemOf(supply, MARBLE).factories == 1 and refinery.recipe == MARBLE,
        "refinery still on the marble after a minute")
end

------------------------------------------------------------------------------------------------------------------------
currentTest = "bad JSON touches nothing"
do
    local world = newWorld()
    local refinery = world:newIndustry("factory", HONEYCOMBER, "Honeycomb 1")
    local screen = world:newScreen()
    local supply = startBoard(world, { refinery.element, screen.element }, EXAMPLE .. "\n[ {")
    world:run(supply.unit, 60)
    check(world.commands == 0, "no command sent to the units, got " .. world.commands)
    local data = screenData(world)
    check(data ~= nil and data.p:find("Blueprint JSON, line", 1, true) ~= nil, "screen shows the error")
    local printed = false
    for _, text in ipairs(world.prints) do
        printed = printed or text:find("Blueprint JSON, line", 1, true) ~= nil
    end
    check(printed, "error printed in the Lua chat")
end

currentTest = "empty paste"
do
    local world = newWorld()
    local refinery = world:newIndustry("factory", HONEYCOMBER, "Honeycomb 1")
    local screen = world:newScreen()
    local supply = startBoard(world, { refinery.element, screen.element }, "\n\n")
    world:run(supply.unit, 30)
    check(world.commands == 0, "no command sent")
    local data = screenData(world)
    check(data ~= nil and data.p:find("Paste", 1, true) ~= nil, "screen asks for the JSON")
end

------------------------------------------------------------------------------------------------------------------------
currentTest = "refused recipe"
do
    local world = newWorld()
    local refuses = world:newIndustry("factory", HONEYCOMBER, "Honeycomb A", function() return false end)
    local accepts = world:newIndustry("factory", HONEYCOMBER, "Honeycomb B")
    local blueprint = '[{"Id":"2053573878","Name":"Matte dark gray plastic","Quantity":300,"Category":"Materials"}]'
    local supply = startBoard(world, { refuses.element, accepts.element }, blueprint)
    world:run(supply.unit, 1800)
    local item = itemOf(supply, DARK_GRAY)
    check(item.done, "made by the unit that accepts it")
    check(item.refusedBy ~= nil, "refusal noted")
    check((refuses.produced[DARK_GRAY] or 0) == 0, "the refusing unit made none")
end

------------------------------------------------------------------------------------------------------------------------
currentTest = "element not in storage"
do
    local world = newWorld()
    local transfer = world:newIndustry("transfer", Mock.TRANSFER_UNIT, "Transfer 1")
    local screen = world:newScreen()
    local blueprint = '[{"Id":"5824030","Name":"Space Core Unit XL","Quantity":1,"Category":"Elements"}]'
    local supply, unit, system = startBoard(world, { transfer.element, screen.element }, blueprint, { retryMinutes = 5 })
    world:run(unit, 60)
    local item = itemOf(supply, CORE)
    check(not item.done and item.problem == 5, "shows not in storage")
    local data = screenData(world)
    check(data ~= nil and data.r[1][7] == 5 and data.r[1][8]:find("retry in", 1, true) ~= nil,
        "screen: transfer column not in storage, retry in minutes")
    world.storage[CORE] = 1
    system:triggerEvent("onInputText", "/retry")
    world:run(unit, 60)
    check(item.done and world.bp[CORE] == 1, "moved after /retry")
end

------------------------------------------------------------------------------------------------------------------------
currentTest = "outputs as tables"
do
    local world = newWorld({ outputsAsTables = true })
    local refinery = world:newIndustry("factory", HONEYCOMBER, "Honeycomb 1")
    local blueprint = '[{"Id":"2952839305","Name":"Matte gray plastic","Quantity":200,"Category":"Materials"}]'
    local supply = startBoard(world, { refinery.element }, blueprint)
    world:run(supply.unit, 900)
    check(itemOf(supply, GRAY).done and world.bp[GRAY] == 360, "done with getOutputs as {id=...}")
end

------------------------------------------------------------------------------------------------------------------------
currentTest = "rotation"
do
    local world = newWorld()
    local refinery = world:newIndustry("factory", HONEYCOMBER, "Honeycomb 1")
    local blueprint = '[{"Id":"2393759360","Name":"A","Quantity":3000,"Category":"Materials"},' ..
        '{"Id":"3311407122","Name":"B","Quantity":3000,"Category":"Materials"}]'
    local supply = startBoard(world, { refinery.element }, blueprint, { switchMinutes = 30 })
    world:run(supply.unit, 3 * 3600)
    local switches, last = 0, nil
    for _, maintain in ipairs(refinery.maintains) do
        if maintain[1] ~= last then
            switches = switches + 1
            last = maintain[1]
        end
    end
    check(switches >= 4, "the refinery alternates between A and B, switches " .. switches)
    check(itemOf(supply, BEIGE).done and itemOf(supply, YELLOW).done, "both done")
    check(world.bp[BEIGE] - 3000 < 180 and world.bp[YELLOW] - 3000 < 180, "overshoot below one batch")
end

------------------------------------------------------------------------------------------------------------------------
currentTest = "amount from the units"
do
    -- Without linked containers the amount comes from getInfo, which gives a honeycomb's amount x 2^24 (2026-12-19)
    local world = newWorld()
    local refinery = world:newIndustry("factory", HONEYCOMBER, "Honeycomb 1")
    local blueprint = '[{"Id":"2952839305","Name":"Matte gray plastic","Quantity":2000,"Category":"Materials"}]'
    local supply = startBoard(world, { refinery.element }, blueprint)
    world:run(supply.unit, 1000)
    local item = itemOf(supply, GRAY)
    check(item.have ~= nil and item.have == world.bp[GRAY], string.format("have %s = container %s",
        tostring(item.have), tostring(world.bp[GRAY])))
end

------------------------------------------------------------------------------------------------------------------------
currentTest = "linked containers"
do
    local world = newWorld()
    world.storage[CORE] = 2
    world.storage[GRAY] = 500
    world.storage[BEIGE] = 5 -- less than a transfer batch: the factories make it
    world.bp[DARK_GRAY] = 2000 -- already there for both blueprints (1104)
    local links = {}
    for i = 1, 3 do
        links[#links + 1] = world:newIndustry("factory", HONEYCOMBER, "Honeycomb " .. i).element
    end
    links[#links + 1] = world:newIndustry("factory", GLASS_FURNACE, "Glass furnace").element
    for i = 1, 2 do
        links[#links + 1] = world:newIndustry("transfer", Mock.TRANSFER_UNIT, "Transfer " .. i).element
    end
    local order = world:newContainer("blueprint", "Order 2")
    local voxels = world:newContainer("storage", "Voxels")
    links[#links + 1] = order.element
    links[#links + 1] = voxels.element
    links[#links + 1] = world:newScreen().element
    local supply = startBoard(world, links, EXAMPLE .. EXAMPLE)
    local blueprintName, storageName = supply.containers:names()
    check(blueprintName == "Order 2" and storageName == "Voxels", "containers told apart by the units' plugs: "
        .. blueprintName .. ", " .. storageName)

    world:run(supply.unit, 40)
    local busyFactories = 0
    for _, worker in ipairs(supply.workers) do
        if worker.kind == "factory" and worker.item ~= nil then
            busyFactories = busyFactories + 1
        end
    end
    check(busyFactories == 4, "every factory busy 40 s after the start (no stock check by transfer), got " .. busyFactories)
    check(itemOf(supply, DARK_GRAY).done and itemOf(supply, DARK_GRAY).have == 2000, "ready item found in the container")

    for _ = 1, 6 * 60 do
        world:run(supply.unit, 60)
        local all = true
        for _, item in ipairs(supply.items) do
            all = all and item.done
        end
        if all then
            break
        end
    end
    for _, item in ipairs(supply.items) do
        check(item.done, item.name .. " done")
    end
    -- Before the storage's first read a transfer unit starts right away (its Maintain caps it); after, it leaves
    -- alone what the storage lacks and no factory refills
    local storageRead = (voxels.firstUpdate or math.huge) - 1000000 + 3
    for _, unit in ipairs(world.units) do
        for _, maintain in ipairs(unit.maintains) do
            check(maintain[1] ~= DARK_GRAY or maintain[3] < (order.firstUpdate or math.huge) - 1000000 + 3,
                unit.name .. " never worked on the ready item once it was read")
            check(not (unit.kind == "transfer" and maintain[3] > storageRead
                and (maintain[1] == MARBLE or maintain[1] == BEIGE)),
                unit.name .. " never tried an item the storage lacks after reading it: " .. tostring(maintain[1])
                .. " at " .. tostring(maintain[3]))
        end
    end
    check(world.storage[GRAY] < 10, "gray stock moved first")
    check(order.updates > 0 and voxels.updates > 0, "both containers read")
    local data = screenData(world)
    check(data ~= nil and data.c[1] == "Order 2" and data.c[2] == "Voxels", "screen names the containers")
end

------------------------------------------------------------------------------------------------------------------------
currentTest = "databank"
do
    local A = '[{"Id":"2053573878","Name":"Matte dark gray plastic","Quantity":100,"Category":"Materials"}]'
    local B = '[{"Id":"5824030","Name":"Space Core Unit XL","Quantity":1,"Category":"Elements"},' ..
        '{"Id":"2053573878","Name":"Matte dark gray plastic","Quantity":50,"Category":"Materials"}]'
    local C = '[{"Id":"2952839305","Name":"Matte gray plastic","Quantity":30,"Category":"Materials"}]'
    local world = newWorld()
    local databank = world:newDatabank()
    local function boot(block)
        local supply, unit, system = startBoard(world, { databank.element }, block)
        local needs = {}
        for _, item in ipairs(supply.items) do
            needs[item.id] = item.needed
        end
        return supply, needs, system
    end
    local _, needs = boot(A)
    check(needs[DARK_GRAY] == 100, "first paste stored")
    _, needs = boot(A)
    check(needs[DARK_GRAY] == 100, "restart with the same block adds nothing")
    _, needs = boot(A .. "\n" .. B)
    check(needs[DARK_GRAY] == 150 and needs[CORE] == 1, "a JSON added below: only it is added")
    _, needs = boot("\n\n")
    check(needs[DARK_GRAY] == 150 and needs[CORE] == 1, "an emptied block (new configuration) keeps the list")
    _, needs = boot(C)
    check(needs[DARK_GRAY] == 150 and needs[GRAY] == 30, "a new paste in place of the old one is added")
    _, needs = boot(C .. "\n[ {")
    check(needs[GRAY] == nil, "a bad JSON stores nothing")
    local supply, needsBefore, system = boot(C)
    check(needsBefore[GRAY] == 30 and needsBefore[DARK_GRAY] == 150, "the bad paste changed nothing")
    system:triggerEvent("onInputText", "/reset")
    local after = {}
    for _, item in ipairs(supply.items) do
        after[item.id] = item.needed
    end
    check(after[GRAY] == 30 and after[DARK_GRAY] == nil, "/reset: the list is the block's content, at once")
    _, needs = boot(C)
    check(needs[GRAY] == 30 and needs[DARK_GRAY] == nil, "and stays so after a restart")
end

------------------------------------------------------------------------------------------------------------------------
currentTest = "factories into the storage"
do
    -- The in-game setup of 2026-12-19: factories deliver to Voxels, transfer units move Voxels to Order 2 (final)
    local world = newWorld({ factoryBatch = 180 })
    local t0 = world.time
    world.ingredientsOk = function(recipe, time)
        return recipe ~= MARBLE or time >= t0 + 1800
    end
    world.storage[CORE] = 2
    world.storage[GRAY] = 500
    world.bp[DARK_GRAY] = 300 -- some already in the final container
    world.storage[DARK_GRAY] = 200 -- and some in the storage
    local links = {}
    for i = 1, 3 do
        links[#links + 1] = world:newIndustry("factory", HONEYCOMBER, "Refiner 0" .. i, nil, "storage").element
    end
    links[#links + 1] = world:newIndustry("factory", GLASS_FURNACE, "Glass furnace", nil, "storage").element
    for i = 1, 3 do
        links[#links + 1] = world:newIndustry("transfer", Mock.TRANSFER_UNIT, "Transfer " .. i).element
    end
    local order = world:newContainer("blueprint", "Order 2")
    local voxels = world:newContainer("storage", "Voxels")
    links[#links + 1] = order.element
    links[#links + 1] = voxels.element
    links[#links + 1] = world:newScreen().element
    local supply = startBoard(world, links, EXAMPLE .. EXAMPLE)
    local finalName, storageName = supply.containers:names()
    check(finalName == "Order 2" and storageName == "Voxels", "final = the transfer units' output: " .. finalName
        .. ", storage = their input: " .. storageName)
    check(supply.chained == 4 and supply.problem == nil, "the 4 factories deliver to the storage")

    world:run(supply.unit, 60)
    local busy = 0
    for _, worker in ipairs(supply.workers) do
        if worker.kind == "factory" and worker.item ~= nil then
            busy = busy + 1
        end
    end
    check(busy == 4, "every factory busy a minute after the start, got " .. busy)

    -- Between two reads the amount follows the transfer units' batches
    local item = itemOf(supply, GRAY)
    local estimates, reads = {}, {}
    for _ = 1, 30 do
        world:run(supply.unit, 2)
        estimates[#estimates + 1] = item.have or -1
        reads[#reads + 1] = supply.containers:inFinal(GRAY) or -1
    end
    local grewBetweenReads = false
    for i = 2, #estimates do
        if reads[i] == reads[i - 1] and estimates[i] > estimates[i - 1] then
            grewBetweenReads = true
        end
    end
    check(grewBetweenReads, "the final amount grows with each transfer batch between two reads")
    check(math.abs((item.have or 0) - world.bp[GRAY]) <= 20, string.format("estimate %s close to the real %s",
        tostring(item.have), tostring(world.bp[GRAY])))

    for _ = 1, 8 * 60 do
        world:run(supply.unit, 60)
        local all = true
        for _, it in ipairs(supply.items) do
            all = all and it.done
        end
        if all then
            break
        end
    end
    for _, it in ipairs(supply.items) do
        check(it.done and (world.bp[it.id] or 0) >= it.target, string.format("%s in Order 2: %s / %d", it.name,
            tostring(world.bp[it.id]), it.target))
        if it.isMaterial and it.id ~= GRAY and it.id ~= DARK_GRAY then
            -- Made for this list: what Order 2 and Voxels hold beyond the need stays under one factory batch
            -- plus a transfer batch
            local extra = (world.bp[it.id] or 0) + (world.storage[it.id] or 0) - it.target
            check(extra < 190, string.format("%s: %s made beyond the need", it.name, extra))
        end
    end
    -- Gray: 500 in Voxels at the start, 1,221 needed, only the transfer units deliver to Order 2
    check(((world.mostTransfers or {})[GRAY] or 0) >= 2, "several transfer units on the gray stock at once, most "
        .. tostring((world.mostTransfers or {})[GRAY]))
    check(world.bp[GRAY] - itemOf(supply, GRAY).target < 10, string.format("gray: %d moved for %d (a batch is 10)",
        world.bp[GRAY], itemOf(supply, GRAY).target))
    local data = screenData(world)
    check(data ~= nil and data.c[1] == "Order 2" and data.c[2] == "Voxels" and data.r[1][10] ~= nil,
        "screen: final, storage and the storage column")
end

------------------------------------------------------------------------------------------------------------------------
currentTest = "several factories, no overproduction"
do
    -- A large honeycomb: several factories share it while what is left covers their batches, and together they
    -- never make more than one batch beyond the need
    local world = newWorld({ factoryBatch = 180, factoryTime = 180 })
    local links = {}
    for i = 1, 6 do
        links[#links + 1] = world:newIndustry("factory", HONEYCOMBER, "Refiner 0" .. i, nil, "storage").element
    end
    for i = 1, 2 do
        links[#links + 1] = world:newIndustry("transfer", Mock.TRANSFER_UNIT, "Transfer " .. i).element
    end
    local order = world:newContainer("blueprint", "Order 2")
    local voxels = world:newContainer("storage", "Voxels")
    links[#links + 1] = order.element
    links[#links + 1] = voxels.element
    local blueprint = '[{"Id":"3311407122","Name":"Matte dark yellow plastic (cold)","Quantity":5000,"Category":"Materials"},' ..
        '{"Id":"2393759360","Name":"Matte beige plastic (cold)","Quantity":700,"Category":"Materials"}]'
    local supply = startBoard(world, links, blueprint)
    for _ = 1, 12 * 60 do
        world:run(supply.unit, 60)
        if itemOf(supply, YELLOW).done and itemOf(supply, BEIGE).done then
            break
        end
    end
    check(itemOf(supply, YELLOW).done and itemOf(supply, BEIGE).done, "both done")
    local most = (world.mostFactories or {})[YELLOW] or 0
    check(most >= 4, "several factories at once on the large one, most " .. most)
    for _, id in ipairs({ YELLOW, BEIGE }) do
        local item = itemOf(supply, id)
        local made = (world.bp[id] or 0) + (world.storage[id] or 0)
        check(made - item.target < 180, string.format("%s: %d made for %d (one batch is 180)", item.name, made,
            item.target))
    end

    -- stopEachBatch off: one factory per item
    world = newWorld({ factoryBatch = 180, factoryTime = 180 })
    links = {}
    for i = 1, 4 do
        links[#links + 1] = world:newIndustry("factory", HONEYCOMBER, "Refiner 0" .. i).element
    end
    blueprint = '[{"Id":"3311407122","Name":"Matte dark yellow plastic (cold)","Quantity":2000,"Category":"Materials"}]'
    supply = startBoard(world, links, blueprint, { stopEachBatch = false })
    world:run(supply.unit, 3600)
    check(((world.mostFactories or {})[YELLOW] or 0) == 1, "stopEachBatch off: one factory per item")
    check((world.bp[YELLOW] or 0) - 2000 < 180, "and no overproduction: " .. tostring(world.bp[YELLOW]))
end

------------------------------------------------------------------------------------------------------------------------
currentTest = "several transfer units on one item"
do
    -- The in-game screen of 2026-12-19: 3 items in progress, 1 transfer unit each, 4 idle. Now the idle ones join
    -- the items whose stock covers a batch for each, an item with stock and no unit first, never beyond the need.
    local world = newWorld()
    world.storage[DARK_GRAY] = 3000
    world.storage[CORE] = 5
    local transfers = {}
    local links = {}
    for i = 1, 5 do
        transfers[i] = world:newIndustry("transfer", Mock.TRANSFER_UNIT, "Transfer Unit l [47" .. (16 + i) .. "]")
        links[#links + 1] = transfers[i].element
    end
    local order = world:newContainer("blueprint", "Order 2")
    local voxels = world:newContainer("storage", "Voxels")
    links[#links + 1] = order.element
    links[#links + 1] = voxels.element
    links[#links + 1] = world:newScreen().element
    local blueprint = '[{"Id":"2053573878","Name":"Matte dark gray plastic","Quantity":2000,"Category":"Materials"},' ..
        '{"Id":"3311407122","Name":"Matte dark yellow plastic (cold)","Quantity":300,"Category":"Materials"},' ..
        '{"Id":"5824030","Name":"Space Core Unit XL","Quantity":3,"Category":"Elements"}]'
    local supply = startBoard(world, links, blueprint)
    local start = world.time
    world:run(supply.unit, 150)
    local gray = itemOf(supply, DARK_GRAY)
    check(#gray.transfers >= 4, "the idle units joined the dark gray, " .. #gray.transfers .. " on it")
    local data = screenData(world)
    local row
    for _, r in ipairs(data and data.r or {}) do
        if r[1] == "Matte dark gray plastic" then
            row = r
        end
    end
    check(row ~= nil and row[8]:find(" %+%d+$") ~= nil, "screen: transfer column names one unit and +N: "
        .. tostring(row and row[8]))
    check(world.mostTransfers[CORE] ~= nil and world.mostTransfers[CORE] <= 3, "3 cores needed: at most 3 units on them")

    -- Dark yellow arrives in the storage: a unit leaves the dark gray for it after its batch
    world.storage[YELLOW] = 400
    local yellowAt
    for second = 1, 300 do
        world:run(supply.unit, 1)
        if #itemOf(supply, YELLOW).transfers > 0 then
            yellowAt = second
            break
        end
    end
    check(yellowAt ~= nil and yellowAt <= 100, "dark yellow got a transfer unit within the next storage read and a "
        .. "batch: " .. tostring(yellowAt) .. " s")

    for _ = 1, 60 do
        world:run(supply.unit, 60)
        if gray.done and itemOf(supply, YELLOW).done and itemOf(supply, CORE).done then
            break
        end
    end
    check(gray.done and itemOf(supply, YELLOW).done and itemOf(supply, CORE).done, "all three done")
    -- One unit alone: 2,000 in batches of 10 every 11 s or so, about 37 min
    check(world.time - start < 20 * 60, string.format("done in %d min", (world.time - start) // 60))
    check(world.bp[DARK_GRAY] - 2000 < 10 and world.bp[YELLOW] - 300 < 10 and world.bp[CORE] == 3,
        string.format("never beyond the need: %d / 2000, %d / 300, %d / 3", world.bp[DARK_GRAY], world.bp[YELLOW],
            world.bp[CORE]))
    world:run(supply.unit, 30)
    for _, unit in ipairs(transfers) do
        check(unit.state == 1, unit.name .. " stopped at the end")
    end

    -- stopEachBatch off: a unit keeps going to its Maintain, so one transfer unit per item
    world = newWorld()
    world.storage[DARK_GRAY] = 3000
    links = {}
    for i = 1, 4 do
        links[#links + 1] = world:newIndustry("transfer", Mock.TRANSFER_UNIT, "Transfer " .. i).element
    end
    links[#links + 1] = world:newContainer("blueprint", "Order 2").element
    links[#links + 1] = world:newContainer("storage", "Voxels").element
    supply = startBoard(world, links, blueprint, { stopEachBatch = false })
    world:run(supply.unit, 600)
    check((world.mostTransfers[DARK_GRAY] or 0) == 1, "stopEachBatch off: one transfer unit on the dark gray, got "
        .. tostring(world.mostTransfers[DARK_GRAY]))
end

------------------------------------------------------------------------------------------------------------------------
currentTest = "overproduction, random setups"
do
    -- Random setups with fixed seeds: whatever the layout, unit counts, speeds, batch sizes, stocks and ingredient
    -- outages, the factories never make more than one batch beyond what they had to make, give or take two transfer
    -- batches (what was in the final container, and in the storage when transfer units can move it, counts)
    local items = { BEIGE, DARK_GRAY, YELLOW, GRAY, MARBLE, LIGHT_BEIGE }
    local worst, scenarios, worstMove, mostShared = nil, 0, -math.huge, 0
    for seed = 1, 60 do
        math.randomseed(seed)
        local batch = math.random(30, 400)
        local world = newWorld({ factoryBatch = batch, factoryTime = math.random(60, 240) })
        local toStorage = math.random() < 0.6
        local stopEachBatch = math.random() < 0.75
        local outage = {}
        for _, id in ipairs(items) do
            outage[id] = math.random() < 0.3 and math.random(0, 3000) or nil
        end
        local t0 = world.time
        world.ingredientsOk = function(recipe, time)
            local from = outage[recipe]
            return from == nil or time < t0 + from or time > t0 + from + 900
        end
        local entries, bpBefore, storageBefore = {}, {}, {}
        for index, id in ipairs(items) do
            if math.random() < 0.8 then
                local quantity = math.random(1, 6000) + math.random()
                entries[#entries + 1] = string.format('{"Id":"%d","Name":"Item %d","Quantity":%.3f,"Category":"Materials"}',
                    id, index, quantity)
                world.storage[id] = math.random() < 0.4 and math.random(0, 2000) or nil
                world.bp[id] = math.random() < 0.3 and math.random(0, 3000) or nil
                storageBefore[id], bpBefore[id] = world.storage[id], world.bp[id]
            end
        end
        local links = {}
        local factories = math.random(1, 8)
        for i = 1, factories do
            local unit = world:newIndustry("factory", HONEYCOMBER, "Refiner " .. i, nil, toStorage and "storage" or nil)
            unit.speed = 0.7 + math.random() * 0.6
            links[#links + 1] = unit.element
        end
        local transfers = toStorage and math.random(1, 6) or math.random(0, 4)
        for i = 1, transfers do
            links[#links + 1] = world:newIndustry("transfer", Mock.TRANSFER_UNIT, "Transfer " .. i).element
        end
        local order = world:newContainer("blueprint", "Order 2")
        local voxels = world:newContainer("storage", "Voxels")
        links[#links + 1] = order.element
        links[#links + 1] = voxels.element
        local ok, supply = pcall(startBoard, world, links, "[" .. table.concat(entries, ",") .. "]",
            { stopEachBatch = stopEachBatch, switchMinutes = math.random(0, 1) * 30 })
        if ok and supply.problem == nil and #entries > 0 then
            scenarios = scenarios + 1
            for _ = 1, 16 * 60 do
                world:run(supply.unit, 60)
                local all = true
                for _, item in ipairs(supply.items) do
                    all = all and item.done
                end
                if all then
                    break
                end
            end
            for _, item in ipairs(supply.items) do
                -- What the factories made, against what they had to make: the need minus what was in the final
                -- container, and minus the storage's stock when transfer units can move it
                local made = 0
                for _, unit in ipairs(world.units) do
                    if unit.kind == "factory" then
                        made = made + (unit.produced[item.id] or 0)
                    end
                end
                local usable = (bpBefore[item.id] or 0) + (transfers > 0 and (storageBefore[item.id] or 0) or 0)
                local need = math.max(0, item.target - usable)
                local extra = made - need
                -- One factory batch, plus a transfer batch still in a unit when the test ends, plus a transfer
                -- batch the Maintain may be late by
                local allowed = batch + 20
                if worst == nil or extra - allowed > worst.over then
                    worst = { over = extra - allowed, text = string.format("seed %d %s: made %d for %d to make (batch %d, %d factories %s, %d transfer units, stopEachBatch %s)",
                        seed, item.name, made, need, batch, factories, toStorage and "into the storage" or "into the final container",
                        transfers, tostring(stopEachBatch)) }
                end
                check(extra < allowed, string.format("seed %d, %s: made %d for %d to make (allowed under %d more)",
                    seed, item.name, made, need, allowed))
                if toStorage then
                    -- Only the transfer units deliver to the final container: together never more than a batch
                    -- (10) beyond the need, however many of them shared the item
                    local moved = (world.bp[item.id] or 0) - math.max(item.target, bpBefore[item.id] or 0)
                    worstMove = math.max(worstMove, moved)
                    check(moved < 10, string.format("seed %d, %s: %d moved beyond the need by %d transfer units, "
                        .. "at most %d at once", seed, item.name, moved, transfers, world.mostTransfers[item.id] or 0))
                end
            end
            for id, count in pairs(world.mostTransfers) do
                mostShared = math.max(mostShared, count)
                if not stopEachBatch then
                    check(count == 1, string.format("seed %d: stopEachBatch off, one transfer unit per item, %d on %d",
                        seed, count, id))
                end
            end
        end
    end
    check(scenarios >= 45, "most random setups ran: " .. scenarios)
    check(mostShared >= 3, "some setups had several transfer units on one item, most " .. mostShared)
    print("  worst random setup: " .. (worst and worst.text or "none"))
    print(string.format("  transfer units: most %d on one item, worst %d moved beyond the need", mostShared, worstMove))
end

------------------------------------------------------------------------------------------------------------------------
currentTest = "click to turn pages"
do
    local world = newWorld()
    local entries = {}
    for i = 1, 45 do
        entries[#entries + 1] = string.format('{"Id":"%d","Name":"Element %02d","Quantity":1,"Category":"Elements"}', 8000000 + i, i)
    end
    local screen = world:newScreen()
    local supply = startBoard(world, { screen.element }, "[" .. table.concat(entries, ",") .. "]")
    world:run(supply.unit, 10)
    local function page()
        for _, value in ipairs(screen.texts) do
            local current, total = value:match("^Page (%d+) / (%d+)$")
            if current then
                return tonumber(current), tonumber(total)
            end
        end
    end
    local function hint()
        for _, value in ipairs(screen.texts) do
            if value:find("click left or right", 1, true) or value:find("Click left or right", 1, true) then
                return value
            end
        end
    end
    local first, total = page()
    check(first ~= nil and total == 3, "45 lines on 3 pages: " .. tostring(total))
    check(hint() ~= nil, "the footer says how to turn the pages")
    check(first == 1, "the first page first: " .. tostring(first))
    -- Only a click turns the pages (the user's choice, 2026-12-20): 2 minutes without one, the page stays (a frame is
    -- 0.5 s here), also with a player pointing at the screen
    local moved = false
    for index = 1, 240 do
        screen.cursorX, screen.cursorY = index % 2 == 0 and 500 or nil, 300
        screen.frame()
        moved = moved or page() ~= 1
    end
    check(not moved, "the pages don't turn by themselves")
    -- A click on the right half: next page; on the left half: back; around the ends both ways
    screen.cursorX, screen.cursorY, screen.pressed = 900, 300, true
    screen.frame()
    check(page() == 2, "right click: page 2, got " .. tostring(page()))
    screen.pressed = true
    screen.frame()
    screen.pressed = true
    screen.frame()
    check(page() == 1, "right click on the last page: the first one, got " .. tostring(page()))
    screen.cursorX, screen.pressed = 100, true
    screen.frame()
    check(page() == 3, "left click on the first page: the last one, got " .. tostring(page()))
    screen.pressed = true
    screen.frame()
    check(page() == 2, "left click: back to page 2, got " .. tostring(page()))
    -- One click, one page: the pages stay put after it
    screen.cursorX = nil
    for _ = 1, 40 do
        screen.frame()
        moved = moved or page() ~= 2
    end
    check(not moved, "the page stays after a click")
    check(#screen.errors == 0, "no render error: " .. tostring(screen.errors[1]))
end

------------------------------------------------------------------------------------------------------------------------
currentTest = "start right away"
do
    -- In game 2026-12-19: Voxels was never read (one content read per 30 s for the whole board) and no transfer unit
    -- started. Both containers must be read in turn, and the transfer units start before any read.
    local world = newWorld()
    world.storage[CORE] = 1
    world.storage[GRAY] = 3000
    world.storage[BEIGE] = 3000
    world.storage[YELLOW] = 3000
    local links = {}
    for i = 1, 4 do
        links[#links + 1] = world:newIndustry("factory", HONEYCOMBER, "Refiner 0" .. i, nil, "storage").element
    end
    for i = 1, 5 do
        links[#links + 1] = world:newIndustry("transfer", Mock.TRANSFER_UNIT, "Transfer " .. i).element
    end
    local order = world:newContainer("blueprint", "Order 2")
    local voxels = world:newContainer("storage", "Voxels")
    links[#links + 1] = order.element
    links[#links + 1] = voxels.element
    local supply = startBoard(world, links, EXAMPLE)
    world:run(supply.unit, 10)
    local transfers, factories = 0, 0
    for _, worker in ipairs(supply.workers) do
        if worker.item ~= nil then
            if worker.kind == "transfer" then
                transfers = transfers + 1
            else
                factories = factories + 1
            end
        end
    end
    check(transfers == 5, "the 5 transfer units busy 10 s after the start, got " .. transfers)
    check(order.updates + voxels.updates == 1, "one read so far (one per 30 s for the board)")
    world:run(supply.unit, 60)
    check(order.updates >= 1 and voxels.updates >= 1, string.format("both read within 70 s (Order 2 %d, Voxels %d)",
        order.updates, voxels.updates))
    world:run(supply.unit, 180)
    check(order.updates >= 3 and voxels.updates >= 3, string.format("read in turn (Order 2 %d, Voxels %d)",
        order.updates, voxels.updates))
    check(itemOf(supply, GRAY).stock ~= nil, "the screen gets the Voxels amounts")
end

------------------------------------------------------------------------------------------------------------------------
currentTest = "board stops"
do
    local function setup(options)
        local world = newWorld({ factoryBatch = 180 })
        world.storage[GRAY] = 5000
        world.storage[CORE] = 2
        local links = {}
        for i = 1, 3 do
            links[#links + 1] = world:newIndustry("factory", HONEYCOMBER, "Refiner 0" .. i, nil, "storage").element
        end
        for i = 1, 2 do
            links[#links + 1] = world:newIndustry("transfer", Mock.TRANSFER_UNIT, "Transfer " .. i).element
        end
        local order = world:newContainer("blueprint", "Order 2")
        local voxels = world:newContainer("storage", "Voxels")
        links[#links + 1] = order.element
        links[#links + 1] = voxels.element
        local supply, unit = startBoard(world, links, EXAMPLE, options)
        world:run(unit, 600)
        return world, supply, unit
    end
    local function running(world)
        local names = {}
        for _, unit in ipairs(world.units) do
            if unit.state == 2 then
                names[#names + 1] = unit.name
            end
        end
        return names
    end
    local function total(world)
        local sum = 0
        for _, store in ipairs({ world.bp, world.storage }) do
            for _, quantity in pairs(store) do
                sum = sum + quantity
            end
        end
        return sum
    end

    -- The player stops the board: onStop, then no more timers
    local world, _, unit = setup()
    check(#running(world) > 0, "units at work before the stop")
    unit:triggerEvent("onStop")
    world.timers = {}
    for _ = 1, 200 do
        world:advance()
    end
    check(#running(world) == 0, "every unit stopped after its batch: " .. table.concat(running(world), ", "))
    local after = total(world)
    for _ = 1, 600 do
        world:advance()
    end
    check(#running(world) == 0 and total(world) == after, "and nothing more is made or moved")

    -- The board vanishes without onStop (game closed): the running units that got their soft stop end with their
    -- batch. One started in the last second (its stop goes out at the next look) runs on, but never past its Maintain.
    local supplyVanish
    world, supplyVanish, unit = setup()
    local stopped = {}
    for _, worker in ipairs(supplyVanish.workers) do
        if worker.element.getState() == 2 and worker.stopSent then
            stopped[worker.name] = true
        end
    end
    world.timers = {}
    for _ = 1, 200 do
        world:advance()
    end
    local still, count = {}, 0
    for _, unit2 in ipairs(world.units) do
        if stopped[unit2.name] then
            count = count + 1
            if unit2.state == 2 then
                still[#still + 1] = unit2.name
            end
        end
    end
    check(count > 0 and #still == 0, "units that had their stop ended with their batch: " .. table.concat(still, ", "))
    for _ = 1, 7200 do
        world:advance()
    end
    for _, item in ipairs(supplyVanish.items) do
        if item.isMaterial then
            local made = (world.bp[item.id] or 0) + (world.storage[item.id] or 0)
            check(world.bp[item.id] == nil or world.bp[item.id] < item.target + 10,
                string.format("%s: the final container never gets more than the need (%s for %d)", item.name,
                    tostring(world.bp[item.id]), item.target))
        end
    end

    -- stopEachBatch off: units run on Maintain without a stop between batches
    world = newWorld({ factoryBatch = 180 })
    local refiner = world:newIndustry("factory", HONEYCOMBER, "Refiner 01")
    local blueprint = '[{"Id":"2952839305","Name":"Matte gray plastic","Quantity":900,"Category":"Materials"}]'
    local supply2 = startBoard(world, { refiner.element }, blueprint, { stopEachBatch = false })
    world:run(supply2.unit, 1200)
    check(itemOf(supply2, GRAY).done and refiner.stops <= 1 and #refiner.maintains == 1,
        string.format("one start for 5 batches, a stop only once done (stops %d, starts %d)", refiner.stops,
            #refiner.maintains))
    -- and on: a soft stop after each batch, a start for each
    world = newWorld({ factoryBatch = 180 })
    refiner = world:newIndustry("factory", HONEYCOMBER, "Refiner 01")
    supply2 = startBoard(world, { refiner.element }, blueprint)
    world:run(supply2.unit, 1200)
    check(itemOf(supply2, GRAY).done and world.bp[GRAY] == 900 and #refiner.maintains >= 5,
        string.format("one start per batch (starts %d), exactly 900 made (%s)", #refiner.maintains, world.bp[GRAY]))
end

------------------------------------------------------------------------------------------------------------------------
currentTest = "transfer units to different containers"
do
    local world = newWorld()
    local first = world:newIndustry("transfer", Mock.TRANSFER_UNIT, "Transfer 1")
    local second = world:newIndustry("transfer", Mock.TRANSFER_UNIT, "Transfer 2")
    local order = world:newContainer("blueprint", "Order 2")
    second.outputLocalId = 555 -- another container, not linked to the board
    local screen = world:newScreen()
    local supply = startBoard(world, { first.element, second.element, order.element, screen.element }, EXAMPLE)
    world:run(supply.unit, 30)
    check(supply.problem ~= nil and supply.problem:find("Transfer 1 > Order 2", 1, true) ~= nil
        and supply.problem:find("Transfer 2 > [555]", 1, true) ~= nil, "problem names each unit's output: "
        .. tostring(supply.problem))
    check(world.commands == 0, "no command sent to the units")
    check(screenData(world).p == supply.problem, "the screen shows it")
end

currentTest = "final container not linked"
do
    local world = newWorld()
    local refiner = world:newIndustry("factory", HONEYCOMBER, "Refiner 01", nil, "storage")
    local transfer = world:newIndustry("transfer", Mock.TRANSFER_UNIT, "Transfer 1")
    world:newContainer("blueprint", "Order 2") -- exists, but not linked to the board
    local voxels = world:newContainer("storage", "Voxels")
    local supply = startBoard(world, { refiner.element, transfer.element, voxels.element }, EXAMPLE)
    world:run(supply.unit, 30)
    check(supply.problem ~= nil and supply.problem:find("final container", 1, true) ~= nil,
        "asks to link the final container: " .. tostring(supply.problem))
    check(world.commands == 0, "no command sent to the units")
end

------------------------------------------------------------------------------------------------------------------------
currentTest = "/reload and /help"
do
    local world = newWorld()
    world.storage[GRAY] = 300
    world.bp[DARK_GRAY] = 600
    local transfer = world:newIndustry("transfer", Mock.TRANSFER_UNIT, "Transfer 1")
    local order = world:newContainer("blueprint", "Order 2")
    local voxels = world:newContainer("storage", "Voxels")
    local blueprint = '[{"Id":"2053573878","Name":"Matte dark gray plastic","Quantity":551.5,"Category":"Materials"},' ..
        '{"Id":"2952839305","Name":"Matte gray plastic","Quantity":100,"Category":"Materials"}]'
    local supply, unit, system = startBoard(world, { transfer.element, order.element, voxels.element }, blueprint)
    world:run(unit, 12)
    world.bp[GRAY] = 40 -- someone brings some by hand
    local printedBefore = #world.prints
    system:triggerEvent("onInputText", "/reload")
    check(world.prints[#world.prints]:find("follow in about", 1, true) ~= nil, "/reload says when the amounts follow: "
        .. world.prints[#world.prints])
    world:run(unit, 75)
    local lines = table.concat(world.prints, "\n", printedBefore + 1)
    check(lines:find("Matte dark gray plastic: 600 / 552", 1, true) ~= nil, "/reload lists the amounts:\n" .. lines)
    check(lines:find("Matte gray plastic: %d+ / 100, Voxels %d+") ~= nil, "/reload lists the storage too")
    check(lines:find("Order 2 holds 1 of 2 items", 1, true) ~= nil, "/reload sums up")
    local beforeHelp = #world.prints
    system:triggerEvent("onInputText", "/help")
    local help = table.concat(world.prints, "\n", beforeHelp + 1)
    check(help:find("/reload", 1, true) and help:find("/retry", 1, true) and help:find("/help", 1, true), "/help lists the commands")
end

------------------------------------------------------------------------------------------------------------------------
currentTest = "unit without output on the server"
do
    local world = newWorld()
    world.storage[CORE] = 1
    local broken = world:newIndustry("transfer", Mock.TRANSFER_UNIT, "Transfer 1")
    broken.noOutput = true
    local good = world:newIndustry("transfer", Mock.TRANSFER_UNIT, "Transfer 2")
    local blueprint = '[{"Id":"5824030","Name":"Space Core Unit XL","Quantity":1,"Category":"Elements"}]'
    local supply, unit, system = startBoard(world, { broken.element, good.element }, blueprint)
    world:run(unit, 120)
    local item = itemOf(supply, CORE)
    check(item.done and world.bp[CORE] == 1, "the other transfer unit delivered it")
    check(supply.workers[1].noOutput == true, "the broken unit is left out")
    check(broken.state == 1 and (broken.refunds or 0) == 1 and world.storage[CORE] == 0,
        "hard stopped, its batch back in the storage then moved by the other unit")
    local printed = false
    for _, text in ipairs(world.prints) do
        printed = printed or text:find("Transfer 1 can't deliver", 1, true) ~= nil
    end
    check(printed, "the broken unit is named in the Lua chat")
    system:triggerEvent("onInputText", "/retry")
    check(supply.workers[1].noOutput == nil, "/retry takes it back")

    -- A unit already jammed so at the start doesn't stay "Starting" (soft stop never ends that jam)
    local world2 = newWorld()
    world2.storage[CORE] = 1
    local jammed = world2:newIndustry("transfer", Mock.TRANSFER_UNIT, "Transfer A")
    jammed.noOutput = true
    jammed.startAs(GRAY, 10)
    world2.storage[GRAY] = 100
    jammed.state, jammed.recipe = 5, GRAY
    local helper = world2:newIndustry("transfer", Mock.TRANSFER_UNIT, "Transfer B")
    local supply2 = startBoard(world2, { jammed.element, helper.element }, blueprint)
    world2:run(supply2.unit, 30)
    check(supply2.workers[1].noOutput == true and supply2.workers[1].item == nil, "jammed unit left out within 30 s")
    world2:run(supply2.unit, 60)
    check(itemOf(supply2, CORE).done, "item done by the other unit")
end

------------------------------------------------------------------------------------------------------------------------
currentTest = "many icons"
do
    -- In game 2026-12-19: 19 items with their own icons broke the render script (image limit)
    local world = newWorld()
    local entries = {}
    for i = 1, 19 do
        local id = 7000000 + i
        world.items[id] = { name = "hc " .. id, icon = "resources_generated/env/voxel/hc/" .. id .. ".png" }
        entries[#entries + 1] = string.format('{"Id":"%d","Name":"Honeycomb %d","Quantity":10,"Category":"Materials"}', id, i)
    end
    world.items[7000001].icon = "resources_generated/00001/ttv/voxels/luminescent/icons/luminescent_cold_icon.png"
    local screen = world:newScreen()
    local supply = startBoard(world, { screen.element }, "[" .. table.concat(entries, ",") .. "]")
    check(itemOf(supply, 7000001).icon == "", "mod icon left out")
    world:run(supply.unit, 60)
    check(#screen.errors == 0, "no render error with 19 icons: " .. tostring(screen.errors[1]))
    check((screen.images or 0) == 0, "no icon loaded for a long list, got " .. tostring(screen.images))
    local data = screenData(world)
    check(data ~= nil and #data.r == 19, "the 19 lines reached the screen")
end

------------------------------------------------------------------------------------------------------------------------
print(string.format("%d checks passed, %d failed", passed, #failed))
for _, message in ipairs(failed) do
    print("FAILED " .. message)
end
return #failed
