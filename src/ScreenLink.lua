-- Sends a text to the screen's render script in chunks: setScriptInput only carries a short text.
-- Board -> screen: "MSG <id> <index>/<total> <chunk>". Screen -> board (setOutput): "REQ <id> <index>" for a
-- missing chunk, "SUCCESS <id> <total>" once it has them all. Same protocol as DU-Honeycomb's screen.

local ScreenLink = {}
ScreenLink.__index = ScreenLink

local CHUNK_SIZE = 800
local ACK_TIMEOUT = 10 -- seconds: a screen that doesn't answer (turned off, script error) gets the text again

---@param screen table ScreenUnit
---@param firstId integer Message ids start here: a restarted board must not reuse the ids the screen saw
function ScreenLink.new(screen, firstId)
    local self = setmetatable({}, ScreenLink)
    self.screen = screen
    self.id = firstId
    self.chunks = {}
    self.content = nil
    self.waiting = false
    self.sentAt = 0
    return self
end

---@param content string
---@param now number
function ScreenLink:send(content, now)
    if self.waiting then
        if now - self.sentAt < ACK_TIMEOUT then
            return
        end
    elseif content == self.content then
        return
    end
    local chunks = {}
    for pos = 1, math.max(#content, 1), CHUNK_SIZE do
        chunks[#chunks + 1] = content:sub(pos, pos + CHUNK_SIZE - 1)
    end
    self.id = self.id + 1
    self.chunks = chunks
    self.content = content
    self.waiting = true
    self.sentAt = now
    self:sendChunk(1)
end

---@param index integer
function ScreenLink:sendChunk(index)
    local chunk = self.chunks[index]
    if chunk ~= nil then
        self.screen.setScriptInput(string.format("MSG %d %d/%d %s", self.id, index, #self.chunks, chunk))
    end
end

function ScreenLink:poll()
    local output = self.screen.getScriptOutput()
    if output == nil or output == "" then
        return
    end
    self.screen.clearScriptOutput()
    local command, id, index = output:match("^(%u+)%s+(%d+)%s+(%d+)$")
    if tonumber(id) ~= self.id then
        return
    end
    if command == "REQ" then
        self:sendChunk(tonumber(index) or 0)
    elseif command == "SUCCESS" then
        self.waiting = false
    end
end

return ScreenLink
