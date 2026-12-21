-- Replays one seed of the "overproduction, random setups" test and logs each factory batch start on one item
local Mock = require("du_mock")
library = {
    embedFile = function(path)
        local file = assert(io.open(SRC_DIR .. path, "rb"))
        local text = file:read("a")
        file:close()
        return text
    end,
}
local BEIGE, DARK_GRAY, YELLOW, GRAY, MARBLE, LIGHT_BEIGE = 2393759360, 2053573878, 3311407122, 2952839305, 2875516706, 3824635717
local GLASS = 3708327780
local HONEYCOMBER, GLASS_FURNACE = 1000001, 1000002
local MATERIALS = { GLASS, BEIGE, DARK_GRAY, YELLOW, GRAY, MARBLE, LIGHT_BEIGE }

local function newWorld(options)
    local materials = {}
    for _, id in ipairs(MATERIALS) do materials[id] = true end
    options.materials = materials
    local world = Mock.newWorld(options)
    for _, id in ipairs(MATERIALS) do
        local producer = id == GLASS and GLASS_FURNACE or HONEYCOMBER
        world.recipes[id] = { { id = id + 1, tier = 1, time = 10, producers = { producer },
            products = { { id = id, quantity = 1 } }, ingredients = {} } }
        world.items[id] = { name = "hc " .. id, icon = "resources_generated/env/voxel/hc/" .. id .. ".png" }
    end
    return world
end

local SEED, WATCH = SEED_ARG, WATCH_ARG
local items = { BEIGE, DARK_GRAY, YELLOW, GRAY, MARBLE, LIGHT_BEIGE }
math.randomseed(SEED)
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
local entries = {}
local watchId
for index, id in ipairs(items) do
    if math.random() < 0.8 then
        local quantity = math.random(1, 6000) + math.random()
        entries[#entries + 1] = string.format('{"Id":"%d","Name":"Item %d","Quantity":%.3f,"Category":"Materials"}', id, index, quantity)
        world.storage[id] = math.random() < 0.4 and math.random(0, 2000) or nil
        world.bp[id] = math.random() < 0.3 and math.random(0, 3000) or nil
        if index == WATCH then
            watchId = id
            print(string.format("item %d: need %.3f, storage %s, bp %s, outage %s", index, quantity,
                tostring(world.storage[id]), tostring(world.bp[id]), tostring(outage[id])))
        end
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
print(string.format("batch %d, factory time %d, toStorage %s, stopEachBatch %s, %d factories, %d transfers",
    batch, world.factoryTime, tostring(toStorage), tostring(stopEachBatch), factories, transfers))

local unit, system = world:newBoard(links)
local Supply = require("Supply")
local supply = Supply.start({ unit = unit, system = system, blueprints = "[" .. table.concat(entries, ",") .. "]",
    retryMinutes = 5, jamSeconds = 30, switchMinutes = math.random(0, 1) * 30, stopEachBatch = stopEachBatch })
local item = supply.byId[watchId]

local before = {}
local function inFlight(kind)
    local n = 0
    for _, u in ipairs(world.units) do
        if u.kind == kind and u.recipe == watchId and u.state == 2 then n = n + u.carry end
    end
    return n
end
for second = 1, 16 * 3600 do
    for _, u in ipairs(world.units) do before[u] = u.state end
    world:run(unit, 1)
    for _, u in ipairs(world.units) do
        if u.kind == "factory" and u.recipe == watchId and u.state == 2 and (before[u] ~= 2 or (u.runEnd == world.time + math.floor(world.factoryTime * (u.speed or 1)))) then
            local made = 0
            for _, v in ipairs(world.units) do if v.kind == "factory" then made = made + (v.produced[watchId] or 0) end end
            print(string.format("t=%5d %s starts (maintain %d): board have %.0f stock %s onTheWay %s toMake %s factories %d | real bp %d storage %d transfers carry %d factories carry %d | made so far %d",
                world.time - t0, u.name, u.maintain, item.have or -1, tostring(item.stock), tostring(item.onTheWay),
                tostring(supply:toMake(item)), #item.factories, world.bp[watchId] or 0, world.storage[watchId] or 0,
                inFlight("transfer"), inFlight("factory") - u.carry, made))
        end
    end
    local all = true
    for _, it in ipairs(supply.items) do all = all and it.done end
    if all then break end
end
local made = 0
for _, v in ipairs(world.units) do if v.kind == "factory" then made = made + (v.produced[watchId] or 0) end end
print(string.format("end t=%d: made %d, bp %d, storage %d, target %d", world.time - t0, made, world.bp[watchId] or 0,
    world.storage[watchId] or 0, item.target))
