-- Blueprint Supply: fills one container with everything the blueprints below need.
-- Click on the empty line between "[==[" and "]==]" and paste the JSON copied from a blueprint (keep those two
-- lines as they are). Paste more blueprints below it, one after the other, then restart the board.
-- A blueprint pasted twice is needed twice.
local BLUEPRINTS = [==[

]==]

retryMinutes = 5 --export: Minutes before an item that could not be moved or made (not in storage, missing ingredients) is tried again
jamSeconds = 30 --export: Seconds a factory may wait for missing ingredients before it moves to another honeycomb
switchMinutes = 30 --export: Minutes a factory works on one honeycomb before it gives way to one that waits (0: only when it jams)
stopEachBatch = true --export: Units stop after each batch and the board starts them again, so they all stop when the board stops and several units can share an item (each transfer unit moves 10-20% less per hour). Off: they run on until their Maintain amount, one unit of each kind per item

local Supply = require("Supply")
Supply.start({
    unit = unit,
    system = system,
    blueprints = BLUEPRINTS,
    retryMinutes = retryMinutes,
    jamSeconds = jamSeconds,
    switchMinutes = switchMinutes,
    stopEachBatch = stopEachBatch,
})
