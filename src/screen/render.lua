---@diagnostic disable: undefined-global
-- Blueprint Supply screen: one line per item the blueprints need, the units' use, pages a click turns.
-- The board sends its data in chunks ("MSG <id> <index>/<total> <chunk>"); the screen asks for a missing chunk with
-- "REQ <id> <index>" and confirms with "SUCCESS <id> <total>" (setOutput). The data is text, one line per item and
-- fields separated by tabs (Supply:screenText), read with Lua's string functions: decoding JSON in Lua costs far more.
local find, sub = string.find, string.sub

-- Colours
local TEXT = { 0.88, 0.92, 0.96 }
local MUTED = { 0.55, 0.6, 0.67 }
local GREEN = { 0.33, 0.82, 0.45 }
local BLUE = { 0.36, 0.66, 1 }
local CYAN = { 0.3, 0.84, 0.94 }
local GREY = { 0.5, 0.55, 0.6 }
local AMBER = { 1, 0.66, 0.22 }
local RED = { 1, 0.38, 0.34 }

-- Same codes as Supply.lua: label and colour
local STATUS = {
    [1] = { 'Ready', GREEN },
    [2] = { 'Transferring', BLUE },
    [3] = { 'Producing', CYAN },
    [4] = { 'Waiting', GREY },
    [5] = { 'Not in storage', AMBER },
    [6] = { 'Missing ingredients', AMBER },
    [7] = { 'No factory makes it', RED },
    [8] = { 'Container full', RED },
    [9] = { 'Missing schematic', RED },
    [10] = { 'Starting', BLUE },
    [11] = { 'No transfer unit', RED },
    [13] = { 'Waiting for stock', BLUE },
    [14] = { 'Enough in storage', GREY },
}
-- A render script loads about 16 images at most in one frame ("exceeded maximum number of loaded images", seen in game
-- 2026-12-19 with 19 icons): icons only when the whole list needs few enough, so every line looks the same
local ICON_BUDGET = 15

-- The fields of a line, separated by tabs
local function split(line)
    local fields, pos = {}, 1
    while true do
        local tab = find(line, '\t', pos, true)
        if tab == nil then
            fields[#fields + 1] = sub(line, pos)
            return fields
        end
        fields[#fields + 1] = sub(line, pos, tab - 1)
        pos = tab + 1
    end
end

-- The board's text (Supply:screenText) as { d, n, u, c, p, l, r, sat }
local function decode(text)
    local data
    for line in text:gmatch('[^\n]+') do
        local f = split(line)
        if data == nil then
            if f[1] ~= 'BS1' then
                return nil
            end
            data = { d = tonumber(f[2]) or 0, n = tonumber(f[3]) or 0,
                u = { tonumber(f[4]) or 0, tonumber(f[5]) or 0, tonumber(f[6]) or 0, tonumber(f[7]) or 0, tonumber(f[8]) or 0 },
                c = { f[9] or '', f[10] or '' }, p = f[11] or '', l = f[12] or '', r = {},
                -- satellite boards found, their transfer units, their factory units
                sat = { tonumber(f[13]) or 0, tonumber(f[14]) or 0, tonumber(f[15]) or 0 } }
        else
            data.r[#data.r + 1] = { f[1] or '', tonumber(f[2]) or 0, tonumber(f[3]) or -1, tonumber(f[4]) or 4,
                tonumber(f[5]) or 0, f[6] or '', tonumber(f[7]) or 0, f[8] or '', f[9] or '', tonumber(f[10]) or -1 }
        end
    end
    return data
end

local function receive()
    local input = getInput()
    local id, index, total, chunk = input:match('^MSG%s+(%d+)%s+(%d+)/(%d+)%s(.*)$')
    if id == nil then
        return
    end
    id, index, total = tonumber(id), tonumber(index), tonumber(total)
    if Received == nil or Received.id ~= id then
        Received = { id = id, total = total, chunks = {} }
    end
    Received.chunks[index or 1] = chunk
    for i = 1, Received.total do
        if Received.chunks[i] == nil then
            setOutput('REQ ' .. id .. ' ' .. i)
            return
        end
    end
    setOutput('SUCCESS ' .. id .. ' ' .. Received.total)
    if DecodedId ~= id then
        DecodedId = id
        local value = decode(table.concat(Received.chunks))
        if value ~= nil then
            Data = value -- global: stays on screen while the next message arrives
        end
    end
end

local function number(value)
    if value == nil or value < 0 then
        return '–'
    end
    if value >= 1000000 then
        return string.format('%.2fM', value / 1000000)
    end
    local text = string.format('%d', math.floor(value + 0.5))
    local before
    repeat
        before = text
        text = text:gsub('^(%d+)(%d%d%d)', '%1,%2')
    until text == before
    return text
end

-- Cuts text to fit width with the font, adding an ellipsis
local function fit(font, text, width)
    if getTextBounds(font, text) <= width then
        return text
    end
    local low, high = 0, #text
    while low < high do
        local middle = math.ceil((low + high) / 2)
        if getTextBounds(font, text:sub(1, middle) .. '…') <= width then
            low = middle
        else
            high = middle - 1
        end
    end
    return text:sub(1, low) .. '…'
end

-- Splits text into lines that fit width
local function wrap(font, text, width)
    local lines, line = {}, ''
    for word in text:gmatch('%S+') do
        local candidate = line == '' and word or (line .. ' ' .. word)
        if getTextBounds(font, candidate) <= width or line == '' then
            line = candidate
        else
            lines[#lines + 1] = line
            line = word
        end
    end
    if line ~= '' then
        lines[#lines + 1] = line
    end
    return lines
end

-- True when the list's icons fit in the budget (counted once per list)
local function iconsFit(rows)
    if IconsFor ~= rows then
        IconsFor = rows
        local paths, count = {}, 0
        for _, row in ipairs(rows) do
            local path = row[9]
            if path ~= nil and path ~= '' and not paths[path] then
                paths[path] = true
                count = count + 1
            end
        end
        IconsFitList = count > 0 and count <= ICON_BUDGET
    end
    return IconsFitList and not NoIcons
end

-- Images, like layers and fonts, last one frame: each frame loads its icons again (the game keeps the files), a
-- handle kept from an earlier frame is invalid ("invalid image handle" on addImage, seen in game 2026-12-20)
local icons = {}

local function icon(path)
    if path == nil or path == '' or NoIcons then
        return nil
    end
    local image = icons[path]
    if image == nil then
        local ok, loaded = pcall(loadImage, (path:gsub('^@', 'resources_generated/')))
        if not ok then
            NoIcons = true -- the limit is lower than thought: text only from now on
            return nil
        end
        image = loaded
        icons[path] = image
    end
    return image
end

receive()

local width, height = getResolution()
local s = height / 613
local back, middle, front = createLayer(), createLayer(), createLayer()
local titleFont = loadFont('Play-Bold', math.floor(24 * s))
local boldFont = loadFont('Play-Bold', math.floor(13 * s))
local textFont = loadFont('Play', math.floor(15 * s))
local smallFont = loadFont('Play', math.floor(13 * s))
local margin = 20 * s

local function fill(layer, colour, alpha)
    setNextFillColor(layer, colour[1], colour[2], colour[3], alpha or 1)
end

local function text(layer, font, value, x, y, colour, align)
    fill(layer, colour)
    setNextTextAlign(layer, align or AlignH_Left, AlignV_Middle)
    addText(layer, font, value, x, y)
end

-- A rounded label with an optional value; returns its width
local function chip(x, y, label, value, colour)
    local padding = 8 * s
    local labelWidth = getTextBounds(boldFont, label)
    local valueWidth = value ~= '' and getTextBounds(smallFont, value) + 6 * s or 0
    local chipWidth = labelWidth + valueWidth + 2 * padding
    fill(back, colour or { 0.12, 0.16, 0.21 }, colour and 0.25 or 1)
    addBoxRounded(back, x, y - 9 * s, chipWidth, 18 * s, 4 * s)
    text(front, boldFont, label, x + padding, y, colour or MUTED)
    if value ~= '' then
        text(front, smallFont, value, x + padding + labelWidth + 6 * s, y, TEXT)
    end
    return chipWidth
end

setBackgroundColor(0.035, 0.05, 0.07)

-- Header
fill(back, { 0.07, 0.095, 0.125 })
addBox(back, 0, 0, width, 92 * s)
text(front, titleFont, 'BLUEPRINT SUPPLY', margin, 26 * s, TEXT)

if Data == nil then
    text(front, textFont, 'Waiting for the programming board…', width / 2, height / 2, MUTED, AlignH_Center)
    requestAnimationFrame(5)
    return
end

local message = (Data.p ~= nil and Data.p ~= '') and Data.p or ((Data.l ~= nil and Data.l ~= '') and Data.l or nil)
if message ~= nil then
    -- A problem, or the board still loading the list
    local loading = Data.p == nil or Data.p == ''
    local colour = loading and BLUE or AMBER
    local cardWidth = math.min(width - 4 * margin, 640 * s)
    local lines = wrap(textFont, message, cardWidth - 40 * s)
    local cardHeight = (56 + #lines * 22) * s
    local x, y = (width - cardWidth) / 2, (height - cardHeight) / 2 + 40 * s
    fill(back, colour, 0.12)
    addBoxRounded(back, x, y, cardWidth, cardHeight, 8 * s)
    fill(middle, colour)
    addBox(middle, x, y + 8 * s, 4 * s, cardHeight - 16 * s)
    text(front, boldFont, loading and 'LOADING' or 'NEEDS YOUR ATTENTION', x + 22 * s, y + 22 * s, colour)
    for index, line in ipairs(lines) do
        text(front, textFont, line, x + 22 * s, y + (24 + index * 22) * s, TEXT)
    end
    requestAnimationFrame(5)
    return
end

local done, total = Data.d or 0, Data.n or 0
local allDone = total > 0 and done == total
text(front, titleFont, string.format('%d / %d ready', done, total), width - margin, 26 * s, allDone and GREEN or TEXT,
    AlignH_Right)

local barY, barHeight = 46 * s, 8 * s
fill(middle, { 0.14, 0.18, 0.23 })
addBoxRounded(middle, margin, barY, width - 2 * margin, barHeight, 4 * s)
if total > 0 and done > 0 then
    fill(front, GREEN)
    addBoxRounded(front, margin, barY, math.max(barHeight, (width - 2 * margin) * done / total), barHeight, 4 * s)
end

local units = Data.u or { 0, 0, 0, 0, 0 }
local containers = Data.c or {}
local chipX, chipY = margin, 74 * s
chipX = chipX + chip(chipX, chipY, 'FACTORIES', string.format('%d / %d', units[1], units[2])) + 8 * s
chipX = chipX + chip(chipX, chipY, 'TRANSFER UNITS', string.format('%d / %d', units[3], units[4])) + 8 * s
if units[5] > 0 then
    chipX = chipX + chip(chipX, chipY, string.format('%d LEFT OUT', units[5]), '', RED) + 8 * s
end
local satellites = Data.sat or { 0, 0, 0 }
if satellites[1] > 0 then
    -- The satellite boards' units, apart: this version doesn't drive them yet
    local value = string.format('%d board%s · %d transfer unit%s', satellites[1], satellites[1] == 1 and '' or 's',
        satellites[2], satellites[2] == 1 and '' or 's')
    if satellites[3] > 0 then
        value = value .. string.format(' · %d factor%s', satellites[3], satellites[3] == 1 and 'y' or 'ies')
    end
    chipX = chipX + chip(chipX, chipY, 'SATELLITES', value) + 8 * s
end
if (containers[1] or '') ~= '' then
    chipX = chipX + chip(chipX, chipY, 'FINAL', containers[1]) + 8 * s
end
if (containers[2] or '') ~= '' then
    chip(chipX, chipY, 'STORAGE', containers[2])
end

-- Table: item, in storage, in the final container / needed with a bar, then one column per kind of unit
local rows = Data.r or {}
local withIcons = iconsFit(rows)
local rowHeight = 24 * s
local headerY = 108 * s
local top = headerY + 14 * s
local iconSize = 18 * s
local nameX = margin + 12 * s + (withIcons and iconSize + 8 * s or 0)
local finalName, storageName = containers[1] or '', containers[2] or ''
local stockX = storageName ~= '' and width * 0.37 or nil
local amountX = width * 0.53
local progressX, progressWidth = width * 0.545, width * 0.075
local productionX, transferX = width * 0.64, width * 0.82
local nameEnd = (stockX or amountX - 110 * s) - 58 * s

text(front, boldFont, 'ITEM', margin + 12 * s, headerY, MUTED)
if stockX ~= nil then
    text(front, boldFont, fit(boldFont, 'IN ' .. storageName:upper(), 90 * s), stockX, headerY, MUTED, AlignH_Right)
end
text(front, boldFont, fit(boldFont, 'IN ' .. (finalName ~= '' and finalName:upper() or 'CONTAINER') .. ' / NEEDED',
    amountX - (stockX or margin) - 16 * s), amountX, headerY, MUTED, AlignH_Right)
text(front, boldFont, 'PRODUCTION', productionX, headerY, MUTED)
text(front, boldFont, 'TRANSFER', transferX, headerY, MUTED)
fill(back, { 1, 1, 1 }, 0.08)
addBox(back, margin, headerY + 9 * s, width - 2 * margin, 1)

local perPage = math.max(1, math.floor((height - top - 26 * s) / rowHeight))
local pages = math.max(1, math.ceil(#rows / perPage))

-- Pages: only a click turns them (left half: back, right half: next). The screen reads the click itself
-- (getCursorPressed: pressed at any time since the last run), so the screen can be on any of the board's links.
local cursorX = getCursor()
Pager = Pager or { page = 0 }
Pager.page = Pager.page % pages
if getCursorPressed() and cursorX >= 0 and pages > 1 then
    Pager.page = (Pager.page + (cursorX < width / 2 and -1 or 1)) % pages
end
local page = Pager.page
local first = page * perPage + 1

for line = 0, perPage - 1 do
    local row = rows[first + line]
    if row == nil then
        break
    end
    local name, needed, have, overall = row[1], row[2], row[3], row[4]
    local production, productionDetail, transfer, transferDetail = row[5], row[6], row[7], row[8]
    local iconPath, stock = row[9], row[10]
    local colour = (STATUS[overall] or { '', GREY })[2]
    local y = top + (line + 0.5) * rowHeight
    if overall == 1 and have < needed then
        have = needed -- NQ found at least the Maintain amount
    end

    if line % 2 == 0 then
        fill(back, { 1, 1, 1 }, 0.025)
        addBox(back, margin, y - rowHeight / 2, width - 2 * margin, rowHeight)
    end
    fill(middle, colour)
    addBox(middle, margin, y - rowHeight / 2 + 4 * s, 3 * s, rowHeight - 8 * s)

    local image = withIcons and icon(iconPath) or nil
    if image ~= nil then
        addImage(front, image, margin + 12 * s, y - iconSize / 2, iconSize, iconSize)
    end
    text(front, textFont, fit(textFont, name, nameEnd - nameX), nameX, y, overall == 1 and MUTED or TEXT)
    if stockX ~= nil then
        text(front, smallFont, number(stock), stockX, y, MUTED, AlignH_Right)
    end

    local neededText = ' / ' .. number(needed)
    local neededWidth = getTextBounds(smallFont, neededText)
    text(front, smallFont, neededText, amountX, y, MUTED, AlignH_Right)
    text(front, textFont, number(have), amountX - neededWidth, y, overall == 1 and GREEN or TEXT, AlignH_Right)

    local ratio = (have >= 0 and needed > 0) and math.min(1, have / needed) or 0
    fill(middle, { 0.14, 0.18, 0.23 })
    addBoxRounded(middle, progressX, y - 3 * s, progressWidth, 6 * s, 3 * s)
    if ratio > 0 then
        fill(front, overall == 1 and GREEN or BLUE)
        addBoxRounded(front, progressX, y - 3 * s, math.max(6 * s, progressWidth * ratio), 6 * s, 3 * s)
    end

    if overall == 1 then
        text(front, boldFont, 'Ready', productionX, y, GREEN)
    else
        -- Each column: the label in colour, the unit or the retry time in grey after it
        for _, column in ipairs({ { productionX, transferX - 8 * s, production, productionDetail },
            { transferX, width - margin, transfer, transferDetail } }) do
            local x, right, code, detail = column[1], column[2], column[3], column[4]
            if code ~= 0 then
                local status = STATUS[code] or { 'Unknown', GREY }
                local label = fit(boldFont, status[1], right - x)
                text(front, boldFont, label, x, y, status[2])
                if detail ~= '' then
                    local labelWidth = getTextBounds(boldFont, label) + 6 * s
                    local room = right - x - labelWidth
                    if room > 24 * s then
                        -- A default name too long ("Transfer Unit l [4717]", "... [4717] +2") shows its element id only
                        local id = detail:match('(%[%d+%])$') or detail:match('(%[%d+%]) %+%d+$')
                        if id ~= nil and getTextBounds(smallFont, detail) > room then
                            detail = id .. (detail:match('( %+%d+)$') or '')
                        end
                        local minutes = detail:match('^retry in (%d+ min)$')
                        if minutes ~= nil and getTextBounds(smallFont, detail) > room then
                            detail = minutes
                        end
                        text(front, smallFont, fit(smallFont, detail, room), x + labelWidth, y, MUTED)
                    end
                end
            end
        end
    end
end

-- Pages
if pages > 1 then
    local dotY, gap = height - 13 * s, 14 * s
    local dotX = width / 2 - (pages - 1) * gap / 2
    for index = 0, pages - 1 do
        fill(front, index == page and TEXT or GREY, index == page and 1 or 0.5)
        addCircle(front, dotX + index * gap, dotY, 3.5 * s)
    end
    text(front, smallFont, string.format('Page %d / %d', page + 1, pages), width - margin, dotY, MUTED, AlignH_Right)
    text(front, smallFont, 'Click left or right to turn the pages', margin, dotY, MUTED)
end

-- Every frame while a player points at the screen (a click turns the page at once), else every 5 frames
requestAnimationFrame(cursorX >= 0 and 1 or 5)
