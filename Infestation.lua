function widget:GetInfo()
  return {
    name    = "Infestation",
    desc    = "Makes infestors more true to thier namesake and multiply aggressively when left idle",
    author  = "trig602",
    date    = "2026-12-27",
    license = "GNU GPL, v2 or later",
    layer   = 0,
    enabled = true,
  }
end

local function scaleValueRange(input, minIn, maxIn, minOut, maxOut)
  local normalizeValue = (math.clamp(input, minIn, maxIn) - minIn) / (maxIn - minIn)
  local scaledValue = minOut + normalizeValue * (maxOut - minOut)

  return scaledValue
end

local assistanceRange         = 500  -- range to call build assitance from with the fight command
local assistanceOrderDistance = 200  -- distance that fight order should be placed from unit
local buildRange              = 75   -- distance that build orders are placed from unit
local edgeGuardDistance       = 200  -- distance to keep infestors from the edge of the map
local unitCapPercent          = 0.85 -- percent of unit cap that infestors will fill up to
local minResourcePercent      = 0.2  -- min metal reserves were chance will be 0.
local maxProbability          = 1

local infestorUnitDef         = UnitDefNames["leginfestor"]
if not infestorUnitDef then
  error("[Infestation Widget] Legion not enabled — disabling widget.")
end

local myTeamID             = Spring.GetMyTeamID()
local mapWidth             = Game.mapX * 512
local mapHeight            = Game.mapY * 512
local myTeamUnitLimit      = Spring.GetTeamMaxUnits(myTeamID)
local waterLevel           = 0

local infestorIdleList     = {}
local infestorIdleIndexMap = {}
local infestorIndex        = 0
local infest               = 0

local cleanupUnitList      = {}

local CMD_INFEST           = 39123

function widget:CommandsChanged()
  if Spring.GetSelectedUnitsCount() == 0 then return end
  if Spring.GetSelectedUnitsSorted()[infestorUnitDef.id] == nil then return end
  local cmds = widgetHandler.customCommands
  cmds[#cmds + 1] = {
    id = CMD_INFEST,
    type = CMDTYPE.ICON_MODE,
    action = "infest",
    params = { infest, "infest_off", "infest_on" }
  }
end

function widget:CommandNotify(cmdID, params, options)
  if cmdID == CMD_INFEST then
    infest = 1 - infest
    if infest == 1 then Spring.Echo("Infestation Enabled") end
    if infest == 0 then Spring.Echo("Infestation Disabled") end
    Spring.ForceLayoutUpdate()
    return true
  end
end

-- maintains both an indexed list and a keyed list of idle Infestor unitIDs.
-- The keyed list has unitIDs as the keys and index positions of the ID from the indexed list as values.

local function addInfestorToLists(unitID)
  local newIndex = #infestorIdleList + 1
  infestorIdleList[newIndex] = unitID
  infestorIdleIndexMap[unitID] = newIndex
end


-- uses the swap n pop method
local function removeInfestorFromLists(unitID)
  if not unitID then return end
  local i = infestorIdleIndexMap[unitID]
  if not i then return end

  local size = #infestorIdleList
  if i ~= size then
    local last = infestorIdleList[size]
    infestorIdleList[i] = last
    infestorIdleIndexMap[last] = i
  end
  infestorIdleList[size] = nil
  infestorIdleIndexMap[unitID] = nil
end

local function getNextIdleInfestor()
  local size = #infestorIdleList
  if size == 0 then return nil end
  if infestorIndex < size then
    infestorIndex = infestorIndex + 1
  else
    infestorIndex = 1
  end
  return infestorIdleList[infestorIndex]
end

local function GetNearbyPoint(posX, posZ, range)
  local angle = math.random() * 2 * math.pi
  local offsetX = math.cos(angle) * range
  local offsetZ = math.sin(angle) * range
  local clampedX = math.clamp(posX + offsetX, edgeGuardDistance, mapWidth - edgeGuardDistance)
  local clampedZ = math.clamp(posZ + offsetZ, edgeGuardDistance, mapHeight - edgeGuardDistance)
  local height = Spring.GetGroundHeight(clampedX, clampedZ)

  return clampedX, height, clampedZ
end

-- Searches for a nearby build point.
-- Will retry up to 200 times until it finds one.

local function GetNearbyBuildPoint(posX, posZ, range)
  local attempts = 0
  local maxAttempts = 200
  local originalRange = range

  while attempts < maxAttempts do
    local targetRange = math.random(originalRange, range)
    local clampedX, height, clampedZ = GetNearbyPoint(posX, posZ, targetRange)

    if height > waterLevel then
      if Spring.TestBuildOrder(infestorUnitDef.id, clampedX, height, clampedZ, 0) > 1 then
        return clampedX, height, clampedZ
      end
    end

    range = range + 25
    attempts = attempts + 1
  end

  Spring.Echo("Infestation - Failed to find valid position above water near (" ..
    posX .. ", " .. posZ .. ") after " .. maxAttempts .. " attempts.")
  return nil
end

local function GetNearbyMovePoint(posX, posZ, range)
  local attempts = 0
  local maxAttempts = 200
  local originalRange = range

  while attempts < maxAttempts do
    local targetRange = math.random(originalRange, range)
    local clampedX, height, clampedZ = GetNearbyPoint(posX, posZ, targetRange)

    if height > waterLevel then
      if Spring.TestMoveOrder(infestorUnitDef.id, clampedX, height, clampedZ) then
        return clampedX, height, clampedZ
      end
    end

    range = range + 25
    attempts = attempts + 1
  end

  Spring.Echo("Infestation - Failed to find valid position above water near (" ..
    posX .. ", " .. posZ .. ") after " .. maxAttempts .. " attempts.")
  return nil
end

-- Orders nearby idle infestors to do a fight command nearby for assitance.
-- Many infestors slowly solo building will crash the ecomony.

local function orderNearbyAssistance(posX, posZ, issuingUnitID)
  local units = Spring.GetUnitsInCylinder(posX, posZ, assistanceRange, myTeamID)

  for i, unit in ipairs(units) do
    local unitDefID = Spring.GetUnitDefID(unit)
    if unitDefID == infestorUnitDef.id and unit ~= issuingUnitID then
      local commands = Spring.GetUnitCommands(unit, -1)
      if commands == nil or #commands == 0 then
        local unitPosX, _, unitPosZ = Spring.GetUnitPosition(unit)
        local orderPointX, OrderPointY, OrderPointZ = GetNearbyMovePoint(unitPosX, unitPosZ, assistanceOrderDistance)
        if orderPointX then
          Spring.GiveOrderToUnit(unit, CMD.FIGHT, { orderPointX, OrderPointY, OrderPointZ }, {})
        end
      end
    end
  end
end

local function buildInfestor(unitID)
  local unitPosX, _, unitPosZ = Spring.GetUnitPosition(unitID)
  if unitPosX == nil or unitPosZ == nil then return end
  local orderPointX, orderPointY, orderPointZ = GetNearbyBuildPoint(unitPosX, unitPosZ, buildRange)
  if orderPointX then
    Spring.GiveOrderToUnit(unitID, -(infestorUnitDef.id), { orderPointX, orderPointY, orderPointZ }, {})
    orderNearbyAssistance(orderPointX, orderPointZ, unitID)
  end
end

local function rollBuildChance()
  local energy = { Spring.GetTeamResources(myTeamID, "energy") }
  local energyStorageFill = energy[2] > 0 and (energy[1] / energy[2]) or 0
  local energyChance = scaleValueRange(energyStorageFill, minResourcePercent, 1, 0, maxProbability)

  local metal = { Spring.GetTeamResources(myTeamID, "metal") }
  local metalStorageFill = metal[2] > 0 and (metal[1] / metal[2]) or 0
  local metalChance = scaleValueRange(metalStorageFill, minResourcePercent, 1, 0, maxProbability)

  return math.random() < math.min(energyChance, metalChance)
end


local function tryBuildInfestor(unitID)
  if not Spring.ValidUnitID(unitID) then return end
  if Spring.GetTeamUnitCount(myTeamID) < (myTeamUnitLimit * unitCapPercent) then
    if rollBuildChance() then
      buildInfestor(unitID)
    end
  end
end

function widget:UnitIdle(unitID, unitDefID, unitTeam)
  if unitDefID == infestorUnitDef.id and unitTeam == myTeamID and infestorIdleIndexMap[unitID] == nil then
    addInfestorToLists(unitID)
  end
end

function widget:UnitCommand(unitID, unitDefID, unitTeam, cmdId, cmdParams, cmdOpts, cmdTag, playerID, fromSynced, fromLua)
  if unitDefID == infestorUnitDef.id and unitTeam == myTeamID then
    removeInfestorFromLists(unitID)
  end
end

function widget:MetaUnitRemoved(unitID, unitDefID, unitTeam)
  if unitDefID == infestorUnitDef.id and unitTeam == myTeamID then
    removeInfestorFromLists(unitID)
  end
end

local function cleanUpLostInfestors(frame)
  if #cleanupUnitList == 0 or frame % #cleanupUnitList == 0 then
    cleanupUnitList = Spring.GetTeamUnitsByDefs(myTeamID, infestorUnitDef.id)
  end
  if #cleanupUnitList > 0 then
    local index = frame % #cleanupUnitList + 1
    local unitID = cleanupUnitList[index]
    if infestorIdleIndexMap[unitID] then return end
    if Spring.GetUnitCommandCount(unitID) ~= 0 then return end
    if Spring.GetUnitIsBeingBuilt(unitID) then return end
    addInfestorToLists(unitID)
  end
end


-- 30 times per second we attempted to order an infestor to build another based on build probability
function widget:GameFrame(frame)
  if infest == 1 then
    if #infestorIdleList > 0 then
      local infestor = getNextIdleInfestor()
      tryBuildInfestor(infestor)
    end
  end
  cleanUpLostInfestors(frame)
end

-- Replaces gaurd commands on newly created infestors with fight commands
function widget:UnitFinished(unitID, unitDefID, unitTeam)
  if (unitDefID == infestorUnitDef.id and unitTeam == myTeamID) then
    local commands = Spring.GetUnitCommands(unitID, -1)
    if commands and #commands > 0 then
      local currentCmd = commands[1]
      if currentCmd.id == CMD.GUARD then
        if infest == 1 then
          local unitPosX, _, unitPosZ = Spring.GetUnitPosition(unitID)
          local orderPointX, orderPointY, orderPointZ = GetNearbyMovePoint(unitPosX, unitPosZ, buildRange)
          if orderPointX then
            Spring.GiveOrderToUnit(unitID, CMD.FIGHT, { orderPointX, orderPointY, orderPointZ }, {})
          else
            Spring.GiveOrderToUnit(unitID, CMD.STOP, {}, {})
          end
        else
          Spring.GiveOrderToUnit(unitID, CMD.STOP, {}, {})
        end
      end
    end
  end
end

function widget:Initialize()
  BAR.I18N.load({
    en = {
      commands = {
        infest_tooltip = "Toggle all infestors replicating",
        infest_on = "INFESTING",
        infest_off = "Not Infesting"
      },
    },
  })
end
