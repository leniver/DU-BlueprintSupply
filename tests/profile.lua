---@diagnostic disable: lowercase-global, undefined-global, need-check-nil
-- Counts the Lua instructions of each board handler run (onStart, the timers, the screen's frames) on a large list,
-- to keep every run far under the game's CPU limit ("Lua: CPU Overload, shutdown"). Run with tests/profile.py.
local Mock = require("du_mock")

library = {
    embedFile = function(path)
        local file = assert(io.open(SRC_DIR .. path, "rb"))
        local text = file:read("a")
        file:close()
        return text
    end,
}

-- A list like the in-game one of 2026-12-19: 14 blueprints, about 650 entries, 140 items, pretty-printed as the game
-- copies them
math.randomseed(7)
local HONEYCOMBER, GLASS_FURNACE = 1000001, 1000002
local ids, materials = {}, {}
for i = 1, 140 do
    local id = 500000000 + i * 7919
    ids[i] = id
    materials[id] = i > 40
end
local lists = {}
local sizes = { 19, 8, 21, 8, 8, 33, 105, 33, 98, 46, 110, 54, 88, 20 }
for _, size in ipairs(sizes) do
    local entries = {}
    for e = 1, size do
        local id = ids[math.random(1, 140)]
        entries[e] = string.format('  {\n    "Id": "%d",\n    "Name": "Item %d \\"quoted\\" name",\n    "Quantity": %.6f,\n    "Category": "%s"\n  }',
            id, id, math.random() * 20000, materials[id] and "Materials" or "Elements")
    end
    lists[#lists + 1] = "[\n" .. table.concat(entries, ",\n") .. "\n]"
end
local BLOCK = table.concat(lists, "\n")
print(string.format("list: %d characters, %d entries", #BLOCK, select(2, BLOCK:gsub('"Id"', ''))))

local world = Mock.newWorld({ materials = materials, factoryBatch = 180 })
for i = 41, 140 do
    world.recipes[ids[i]] = { { id = i, producers = { i % 7 == 0 and GLASS_FURNACE or HONEYCOMBER } } }
    world.storage[ids[i]] = math.random(0, 3000)
end
for i = 1, 40 do
    world.storage[ids[i]] = math.random(0, 5)
end
local links = {}
for i = 1, 20 do
    links[#links + 1] = world:newIndustry("factory", i % 7 == 0 and GLASS_FURNACE or HONEYCOMBER, "Refiner " .. i, nil,
        "storage").element
end
for i = 1, 9 do
    links[#links + 1] = world:newIndustry("transfer", Mock.TRANSFER_UNIT, "Transfer Unit l [" .. (4700 + i) .. "]").element
end
local order = world:newContainer("blueprint", "Order 2")
local voxels = world:newContainer("storage", "Voxels")
links[#links + 1] = order.element
links[#links + 1] = voxels.element
local screen = world:newScreen()
links[#links + 1] = screen.element
local databank = world:newDatabank()
links[#links + 1] = databank.element

-- Instruction counting
local count = 0
local function counted(fn, ...)
    count = 0
    debug.sethook(function() count = count + 1 end, "", 100)
    local results = table.pack(pcall(fn, ...))
    debug.sethook()
    if not results[1] then
        print("ERROR " .. tostring(results[2]))
    end
    return count * 100
end

local worst = {}
local function note(name, instructions)
    local entry = worst[name] or { max = 0, total = 0, runs = 0 }
    entry.max = math.max(entry.max, instructions)
    entry.total = entry.total + instructions
    entry.runs = entry.runs + 1
    worst[name] = entry
end

local unit, system = world:newBoard(links)
local Supply = require("Supply")
local supply
note("onStart", counted(function()
    supply = Supply.start({ unit = unit, system = system, blueprints = BLOCK })
end))
print(string.format("items: %d, problem: %s", supply and #supply.items or -1, tostring(supply and supply.problem)))

-- 10 minutes of the board: each timer run and each screen frame counted on its own
local seconds = tonumber(PROFILE_SECONDS) or 600
for _ = 1, seconds do
    world:advance()
    for id, timer in pairs(world.timers) do
        if world.time >= timer.next then
            timer.next = world.time + math.max(1, timer.every)
            note("timer " .. id, counted(function() unit:triggerEvent("onTimer", id) end))
            if id == "screenLink" then
                note("screen frame", counted(screen.frame))
                note("timer " .. id, counted(function() unit:triggerEvent("onTimer", id) end))
            end
        end
    end
end
-- A restart with the list in the databank
local unit2, system2 = world:newBoard(links)
note("onStart (restart, databank)", counted(function()
    Supply.start({ unit = unit2, system = system2, blueprints = BLOCK })
end))

local names = {}
for name in pairs(worst) do
    names[#names + 1] = name
end
table.sort(names)
for _, name in ipairs(names) do
    local entry = worst[name]
    print(string.format("%-30s max %9d  mean %9d  (%d runs)", name, entry.max, entry.total // entry.runs, entry.runs))
end
