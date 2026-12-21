---@diagnostic disable: undefined-global, lowercase-global, need-check-nil
-- Runs the built out/production/main.json like the game: each handler is a function whose locals are the slots
-- (unit, system, library...), library handlers first, then unit > onStart. DU-LuaC's own event and link helpers run.
local Mock = require("du_mock")

local passed, failed = 0, {}
local function check(condition, message)
    if condition then
        passed = passed + 1
    else
        table.insert(failed, "build: " .. message)
    end
end

local world = Mock.newWorld({ materials = { [2952839305] = true } })
world.recipes[2952839305] = { { id = 1, producers = { 1000001 }, products = {}, ingredients = {} } }
world.storage[5824030] = 1
local refinery = world:newIndustry("factory", 1000001, "Honeycomb 1")
local transfer = world:newIndustry("transfer", Mock.TRANSFER_UNIT, "Transfer 1")
local screen = world:newScreen()
local unit, system = world:newBoard({ refinery.element, transfer.element, screen.element })
-- Let DU-LuaC add its own event helpers
unit.onEvent, unit.triggerEvent, system.onEvent, system.triggerEvent = nil, nil, nil, nil
local library = { systemResolution3 = function() end }
local player, construct = {}, {}
DULibrary, DUSystem, DUPlayer, DUConstruct = library, system, player, construct

local BLUEPRINT = '[{"Id":"5824030","Name":"Space Core Unit XL","Quantity":1,"Category":"Elements"},' ..
    '{"Id":"2952839305","Name":"Matte gray plastic","Quantity":20.5,"Category":"Materials"}]'

local function handler(entry)
    local code = entry.code
    if entry.slotKey == -1 and entry.signature == "onStart()" then
        -- What the player does in the Lua editor: paste the JSON in the BLUEPRINTS block
        -- as in game 2026-12-19: "==[ ... ]==" selected and replaced, the JSON's [ ] become the block's brackets
        local pasted, count = code:gsub("BLUEPRINTS = %[==%[\n\n%]==%]", function()
            return "BLUEPRINTS = [" .. BLUEPRINT .. "]"
        end)
        check(count == 1, "unit > onStart has the BLUEPRINTS block to paste into")
        code = pasted
    end
    local chunk, err = load("local unit, system, library, player, construct, slot1, slot2, slot3, timerId, text = ...\n"
        .. code, entry.signature, "t")
    check(chunk ~= nil, "handler " .. entry.signature .. " compiles: " .. tostring(err))
    return chunk
end

local onStart, onTimer, onInputText = {}, nil, nil
for _, entry in ipairs(BUILD_HANDLERS) do
    local chunk = handler(entry)
    if entry.signature == "onStart()" then
        table.insert(onStart, chunk)
    elseif entry.slotKey == -1 and entry.signature == "onTimer(timerId)" then
        onTimer = chunk
    elseif entry.slotKey == -4 and entry.signature == "onInputText(text)" then
        onInputText = chunk
    end
end
check(#onStart == 5 and onTimer ~= nil and onInputText ~= nil, "library, unit and timer handlers found")

local slots = { refinery.element, transfer.element, screen.element }
for _, chunk in ipairs(onStart) do
    local ok, err = pcall(chunk, unit, system, library, player, construct, slots[1], slots[2], slots[3])
    check(ok, "onStart handler runs: " .. tostring(err))
end
check(screen.script ~= nil and screen.script:find("BLUEPRINT SUPPLY", 1, true) ~= nil, "render script embedded")
check(world.timers.supply ~= nil and world.timers.screenLink ~= nil, "timers set")

-- The game calls the unit > onTimer handler with the timer id
unit.triggerEvent = unit.triggerEvent or function() end
local triggerEvent = unit.triggerEvent
for _ = 1, 600 do
    world:advance()
    for id, timer in pairs(world.timers) do
        if world.time >= timer.next then
            timer.next = world.time + math.max(1, timer.every)
            onTimer(unit, system, library, player, construct, slots[1], slots[2], slots[3], id)
            if id == "screenLink" then
                screen.frame()
                onTimer(unit, system, library, player, construct, slots[1], slots[2], slots[3], id)
            end
        end
    end
end
check(triggerEvent ~= nil, "DU-LuaC events present")
check(world.bp[5824030] == 1, "core moved by the transfer unit")
check((world.bp[2952839305] or 0) >= 21, "honeycomb made by the refinery")
check(#screen.errors == 0, "render script without error: " .. tostring(screen.errors[1]))
local data = screen.env and screen.env.Data
check(data ~= nil and data.d == 2 and data.n == 2, "screen shows 2 / 2 ready")
onInputText(unit, system, library, player, construct, slots[1], slots[2], slots[3], nil, "/status")
check(world.prints[#world.prints]:find("2 of 2 items ready", 1, true) ~= nil, "/status answers in the Lua chat")

print(string.format("%d build checks passed, %d failed", passed, #failed))
for _, message in ipairs(failed) do
    print("FAILED " .. message)
end
return #failed
