-- Shared randomization utility: a "marble bag" per line list.
--
-- How it works:
--   * Every list (contextKey) has a bag. Each line can be drawn once; when every
--     line has been drawn the bag is refilled. The line drawn last is never the
--     first one after a refill, so you never get the same line twice in a row.
--   * Lines are remembered by their text, not by their position, so lines that are
--     only added sometimes (race, class, zone, holidays, ...) never confuse the bag.
--   * There is one general bag for when there is no target (or the "target" is
--     yourself), and a separate bag per target.
--   * Target bags are thrown away after PURGE_AFTER_ACTIVE_DAYS days of in-game
--     activity in which that target was not used. Only days on which you actually
--     logged in count, so a week of holiday does not purge anything.
--   * Everything is stored per character in TheWishingTableVars.MarbleBags.
TheWishingTable.RandomizeUtil = TheWishingTable.RandomizeUtil or {}

local RandomizeUtil = TheWishingTable.RandomizeUtil
local SAVED_VARIABLES_NAME = "TheWishingTableVars"
local PURGE_AFTER_ACTIVE_DAYS = 3
local MAX_LENGTH = 254
local GENERAL_BAG = "__general__"

-- Session only: last draw per contextKey (for ResetContext) and lines that turned
-- out too long after the name etc. were filled in.
local lastDraw = {}
local tooLongThisSession = {}
local function getStore()
  local vars = _G[SAVED_VARIABLES_NAME]
  if type(vars) ~= "table" then
    vars = {}
    _G[SAVED_VARIABLES_NAME] = vars
  end
  -- The old cycling state is no longer used.
  vars.RandomizeState = nil

  local store = vars.MarbleBags
  if type(store) ~= "table" then
    store = { activeDay = 1, lastDate = date("%Y-%m-%d"), contexts = {} }
    vars.MarbleBags = store
  end
  if type(store.contexts) ~= "table" then store.contexts = {} end
  store.activeDay = tonumber(store.activeDay) or 1
  return store
end

-- Counts a new active day when the date changed, and purges target bags that
-- have not been used in PURGE_AFTER_ACTIVE_DAYS active days.
local function tickActiveDay(store)
  local today = date("%Y-%m-%d")
  if store.lastDate == today then return end

  store.lastDate = today
  store.activeDay = store.activeDay + 1

  for contextKey, bags in pairs(store.contexts) do
    for bagKey, bag in pairs(bags) do
      if bagKey ~= GENERAL_BAG then
        local lastUsedDay = tonumber(bag.lastUsedDay) or 0
        if store.activeDay - lastUsedDay >= PURGE_AFTER_ACTIVE_DAYS then
          bags[bagKey] = nil
        end
      end
    end
    if next(bags) == nil then
      store.contexts[contextKey] = nil
    end
  end
end

-- Short, stable fingerprint of a line, so the saved variables stay small.
local function fingerprint(text)
  local hash = 5381
  for i = 1, #text do
    hash = (hash * 33 + string.byte(text, i)) % 4294967296
  end
  return string.format("%08x%04x", hash, #text % 65536)
end

local function isOwnName(name)
  if name == UnitName("player") then return true end
  local helpers = TheWishingTable.Helpers
  if helpers and helpers.GetUnitFullName then
    return name == helpers.GetUnitFullName("player")
  end
  return false
end

local function getBagKey(contextSalt)
  if contextSalt == nil then return GENERAL_BAG end
  local salt = tostring(contextSalt)
  if salt == "" or isOwnName(salt) then return GENERAL_BAG end
  return salt
end

local function pickRandom(list)
  return list[math.random(1, #list)]
end

-- Get a random line from a list, using a marble bag.
-- @param contextKey - unique identifier of the list (e.g., "compliment_prefix", "flirt_message")
-- @param dataTable - array of lines to pick from
-- @param contextSalt - the target (name) the bag belongs to; nil, "" or your own name uses the general bag
-- @return a line from dataTable (<= 254 characters when possible), or nil when the list is empty
function RandomizeUtil.GetRandomized(contextKey, dataTable, contextSalt)
  if not dataTable or #dataTable == 0 then
    return nil
  end

  local store = getStore()
  tickActiveDay(store)

  local bagKey = getBagKey(contextSalt)
  store.contexts[contextKey] = store.contexts[contextKey] or {}
  local bags = store.contexts[contextKey]
  local bag = bags[bagKey]
  if type(bag) ~= "table" or type(bag.used) ~= "table" then
    bag = { used = {} }
    bags[bagKey] = bag
  end
  bag.lastUsedDay = store.activeDay

  local sessionKey = contextKey .. "\001" .. bagKey
  local tooLong = tooLongThisSession[sessionKey] or {}

  -- The lines that can be drawn at all (unique text, short enough).
  local eligible, seen = {}, {}
  for _, line in ipairs(dataTable) do
    if type(line) == "string" then
      local id = fingerprint(line)
      if not seen[id] and #line <= MAX_LENGTH and not tooLong[id] then
        seen[id] = true
        eligible[#eligible + 1] = { line = line, id = id }
      end
    end
  end
  if #eligible == 0 then
    -- Nothing fits; fall back to the shortest line rather than saying nothing.
    local line
    for _, candidate in ipairs(dataTable) do
      if type(candidate) == "string" and (line == nil or #candidate < #line) then
        line = candidate
      end
    end
    if line == nil then return nil end
    lastDraw[contextKey] = { sessionKey = sessionKey, id = fingerprint(tostring(line)) }
    return line
  end

  -- The marbles still in the bag.
  local remaining = {}
  for _, entry in ipairs(eligible) do
    if not bag.used[entry.id] then
      remaining[#remaining + 1] = entry
    end
  end

  -- Bag is empty: refill it, but never start with the line that was drawn last.
  if #remaining == 0 then
    bag.used = {}
    for _, entry in ipairs(eligible) do
      if entry.id ~= bag.last or #eligible == 1 then
        remaining[#remaining + 1] = entry
      end
    end
  end

  local picked = pickRandom(remaining)
  bag.used[picked.id] = true
  bag.last = picked.id
  lastDraw[contextKey] = { sessionKey = sessionKey, id = picked.id }
  return picked.line
end

-- Call this when the line that was just drawn for contextKey turned out to be too
-- long (e.g. after the names were filled in). That line is skipped for this target
-- for the rest of the session; the bag itself is kept, so the order does not restart.
function RandomizeUtil.ResetContext(contextKey)
  local draw = lastDraw[contextKey]
  if not draw then return end
  tooLongThisSession[draw.sessionKey] = tooLongThisSession[draw.sessionKey] or {}
  tooLongThisSession[draw.sessionKey][draw.id] = true
  lastDraw[contextKey] = nil
end

-- Empty all bags (every line becomes available again).
function RandomizeUtil.ResetAll()
  local vars = _G[SAVED_VARIABLES_NAME]
  if type(vars) == "table" then
    vars.MarbleBags = nil
  end
  lastDraw = {}
  tooLongThisSession = {}
end

-- Count the active day as soon as you log in, not only when a line is drawn.
local loginFrame = CreateFrame("Frame")
loginFrame:RegisterEvent("PLAYER_LOGIN")
loginFrame:SetScript("OnEvent", function()
  tickActiveDay(getStore())
end)
