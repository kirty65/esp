--[[
    esp.lua — universal ESP add-on for gui-library (iOS 26 liquid glass UI).
    No game-specific offsets: reads Character body parts, Humanoid and the active
    Camera, so it works in any Roblox place (PvP, prop hide-and-seek, NPC hunt).

    Load:
        loadstring(game:HttpGet("https://raw.githubusercontent.com/kirty65/esp/main/esp.lua"))()

    Requires gui-library (fetched below from its own repo, never modified):
        https://raw.githubusercontent.com/kirty65/gui-library/main/gui_library.lua

    Auto reset: every tracked target re-resolves its rig / Humanoid / prop cache
    once a second, CharacterAdded/CharacterRemoving clear stale state instantly,
    and a destroyed fallback ScreenGui rebuilds its renderers. Manual "Reset ESP"
    button rebuilds every renderer on demand.

    Box: built only from the rig's body parts (Head, Torso / UpperTorso /
    LowerTorso, arms, legs, hands, feet), with a bounded descendant fallback for
    wrapped rigs. Tools, accessories and slap/effect handles are never included.

    Prop / Hide-and-Seek (always on, no toggle): players with no live Humanoid
    are matched to morphed props by name, attributes, tags or child value
    objects, scanning up to depth 3 with a bounded budget. NPCs (live Humanoids
    and tagged prop forms) are tracked separately in violet/pink. Team check
    reads Team objects, team attributes, team Value objects and TeamColor.

    Perf: cached body parts, world-AABB -> 8 projected corners, dirty-checked
    Drawing setters, distance-string cache, FPS cap, throttled prop/NPC scans,
    nearest-NPC cap.
]]

local REPO = "https://raw.githubusercontent.com/kirty65/gui-library/main/"
local Library = loadstring(game:HttpGet(REPO .. "gui_library.lua"))()

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local LocalPlayer = Players.LocalPlayer

-- Config mirrored from the UI ------------------------------------------------------------------------------------------
local Cfg = {
    Enabled = false,
    TeamCheck = true,
    Box = true,
    Health = true,
    Name = true,
    Distance = true,
    Tracer = false,
    NPCs = true,
    AutoReset = true,
    MaxDistance = 1000,
    HealthColor = false,
    TeamColor = false,
    UpdateFPS = 60,
}

local WHITE = Color3.fromRGB(255, 255, 255)
local PROP_COLOR = Color3.fromRGB(255, 159, 10)
local NPC_COLOR = Color3.fromRGB(190, 120, 255)
local NPC_PROP_COLOR = Color3.fromRGB(255, 92, 141)

local AUTO_REFRESH = 1            -- seconds between automatic rig/humanoid re-resolve
local PROP_SCAN_INTERVAL = 2      -- seconds between prop scans per player
local NPC_SCAN_INTERVAL = 2       -- seconds between NPC scans
local MAX_PROP_SCAN_NODES = 450   -- instance budget per prop scan
local NPC_SCAN_BUDGET = 500       -- instance budget per NPC scan
local MAX_NPCS = 36               -- nearest NPC targets tracked at once

local hardReset -- forward declaration; assigned after renderer helpers

-- Body part whitelist (R6 + R15). Direct children of the Character only, so
-- Tool handles, accessories and effect parts are excluded by construction.
local BODY_NAMES = {
    Head = true,
    Torso = true,
    ["Left Arm"] = true,
    ["Right Arm"] = true,
    ["Left Leg"] = true,
    ["Right Leg"] = true,
    UpperTorso = true,
    LowerTorso = true,
    LeftUpperArm = true,
    LeftLowerArm = true,
    LeftHand = true,
    RightUpperArm = true,
    RightLowerArm = true,
    RightHand = true,
    LeftUpperLeg = true,
    LeftLowerLeg = true,
    LeftFoot = true,
    RightUpperLeg = true,
    RightLowerLeg = true,
    RightFoot = true,
}

-- UI -------------------------------------------------------------------------------------------------------------------
local Window = Library:CreateWindow({
    Title = "ESP",
    Author = "universal · any game",
    Icon = "◎",
    Footer = "RightShift to hide · RightControl toggles ESP",
    Size = UDim2.fromOffset(720, 540),
    AutoShow = true,
})

local Tab = Window:AddTab("ESP")
local Main = Tab:AddGroupbox({ Name = "ESP", Side = "Left" })
local Visuals = Tab:AddGroupbox({ Name = "Visuals", Side = "Right" })
local Extra = Tab:AddGroupbox({ Name = "Framing", Side = "Right" })

local enabledToggle
enabledToggle = Main:AddToggle("ESP_Enabled", { Text = "Enable ESP", Default = false })
enabledToggle:OnChanged(function(v) Cfg.Enabled = v == true end)

enabledToggle:AddKeyPicker("ESP_Key", { Default = "RightControl", Mode = "Toggle" }):OnClick(function(state)
    enabledToggle:SetValue(state == true)
end)

Main:AddToggle("ESP_TeamCheck", { Text = "Team check", Default = true }):OnChanged(function(v) Cfg.TeamCheck = v == true end)
Main:AddToggle("ESP_Box", { Text = "Box", Default = true }):OnChanged(function(v) Cfg.Box = v == true end)
Main:AddToggle("ESP_Health", { Text = "Health bar", Default = true }):OnChanged(function(v) Cfg.Health = v == true end)
Main:AddToggle("ESP_Name", { Text = "Name", Default = true }):OnChanged(function(v) Cfg.Name = v == true end)
Main:AddToggle("ESP_Distance", { Text = "Distance", Default = true }):OnChanged(function(v) Cfg.Distance = v == true end)
Main:AddToggle("ESP_Tracer", { Text = "Tracer", Default = false }):OnChanged(function(v) Cfg.Tracer = v == true end)
Main:AddToggle("ESP_NPCs", { Text = "NPCs (live + prop)", Default = true }):OnChanged(function(v) Cfg.NPCs = v == true end)
Main:AddToggle("ESP_AutoReset", { Text = "Auto reset", Default = true }):OnChanged(function(v) Cfg.AutoReset = v == true end)

Visuals:AddToggle("ESP_HealthColor", { Text = "Health colouring", Default = false }):OnChanged(function(v) Cfg.HealthColor = v == true end)
Visuals:AddToggle("ESP_TeamColor", { Text = "Team colouring", Default = false }):OnChanged(function(v) Cfg.TeamColor = v == true end)

Extra:AddSlider("ESP_MaxDistance", { Text = "Max distance", Default = 1000, Min = 50, Max = 5000, Rounding = 0, Suffix = " studs" })
    :OnChanged(function(v) Cfg.MaxDistance = tonumber(v) or 1000 end)
Extra:AddDropdown("ESP_FPS", { Text = "Update rate", Values = { "30 FPS", "60 FPS", "120 FPS" }, Default = "60 FPS" })
    :OnChanged(function(v)
        local n = tonumber(tostring(v):match("%d+")) or 60
        Cfg.UpdateFPS = math.clamp(n, 10, 240)
    end)
Extra:AddButton({ Text = "Reset ESP", Func = function()
    if hardReset then hardReset() end
end })

-- Renderer backends ----------------------------------------------------------------------------------------------------
-- Every setter is dirty-checked: Drawing property writes cross into C++ and are
-- the main source of lag when called 60x/sec per player, so they only fire when
-- the rounded value actually changed.
local DRAW_FONT = 2 -- Gotham-ish UI font

local function createDrawingRenderer()
    local box = Drawing.new("Square")
    box.Thickness = 1.4
    box.Filled = false
    box.Color = Color3.fromRGB(255, 255, 255)
    box.Transparency = 1
    box.Visible = false

    local healthBg = Drawing.new("Square")
    healthBg.Thickness = 0
    healthBg.Filled = true
    healthBg.Color = Color3.fromRGB(0, 0, 0)
    healthBg.Transparency = 0.45
    healthBg.Visible = false

    local healthFill = Drawing.new("Square")
    healthFill.Thickness = 0
    healthFill.Filled = true
    healthFill.Color = Color3.fromRGB(52, 199, 89)
    healthFill.Transparency = 1
    healthFill.Visible = false

    local nameText = Drawing.new("Text")
    nameText.Size = 14
    nameText.Font = DRAW_FONT
    nameText.Center = true
    nameText.Outline = true
    nameText.OutlineColor = Color3.fromRGB(0, 0, 0)
    nameText.Color = Color3.fromRGB(255, 255, 255)
    nameText.Transparency = 1
    nameText.Visible = false

    local distText = Drawing.new("Text")
    distText.Size = 13
    distText.Font = DRAW_FONT
    distText.Center = true
    distText.Outline = true
    distText.OutlineColor = Color3.fromRGB(0, 0, 0)
    distText.Color = Color3.fromRGB(255, 255, 255)
    distText.Transparency = 1
    distText.Visible = false

    local tracer = Drawing.new("Line")
    tracer.Thickness = 1.4
    tracer.Color = Color3.fromRGB(255, 255, 255)
    tracer.Transparency = 1
    tracer.Visible = false

    local bx, by, bw, bh, bvis, bcol
    local hx, hy, hh, hcol, hvis, hbgx, hbgy, hbgh
    local ntext, nx, ny, ncol, nvis
    local dtext, dx, dy, dcol, dvis
    local tfx, tfy, ttx, tty, tcol, tvis

    return {
        kind = "drawing",
        setBox = function(color, x, y, w, h, visible)
            if not visible then
                if bvis ~= false then box.Visible = false bvis = false end
                return
            end
            if bvis ~= true then box.Visible = true bvis = true end
            if x ~= bx or y ~= by then
                box.Position = Vector2.new(x, y)
                bx, by = x, y
            end
            if w ~= bw or h ~= bh then
                box.Size = Vector2.new(w, h)
                bw, bh = w, h
            end
            if color ~= bcol then
                box.Color = color
                bcol = color
            end
        end,
        setHealth = function(color, x, y, w, h, frac, visible)
            if not visible then
                if hvis ~= false then
                    healthBg.Visible = false
                    healthFill.Visible = false
                    hvis = false
                end
                return
            end
            if hvis ~= true then
                healthBg.Visible = true
                healthFill.Visible = true
                hvis = true
            end
            if x ~= hbgx or y ~= hbgy or h ~= hbgh then
                healthBg.Position = Vector2.new(x, y)
                healthBg.Size = Vector2.new(w, h)
                hbgx, hbgy, hbgh = x, y, h
            end
            local fy = y + h * (1 - frac)
            local fh = math.max(1, h * frac)
            if x ~= hx or fy ~= hy or fh ~= hh then
                healthFill.Position = Vector2.new(x, fy)
                healthFill.Size = Vector2.new(w, fh)
                hx, hy, hh = x, fy, fh
            end
            if color ~= hcol then
                healthFill.Color = color
                hcol = color
            end
        end,
        setName = function(text, x, y, color, visible)
            if not visible then
                if nvis ~= false then nameText.Visible = false nvis = false end
                return
            end
            if nvis ~= true then nameText.Visible = true nvis = true end
            if text ~= ntext then
                nameText.Text = text
                ntext = text
            end
            if x ~= nx or y ~= ny then
                nameText.Position = Vector2.new(x, y)
                nx, ny = x, y
            end
            if color ~= ncol then
                nameText.Color = color
                ncol = color
            end
        end,
        setDistance = function(text, x, y, color, visible)
            if not visible then
                if dvis ~= false then distText.Visible = false dvis = false end
                return
            end
            if dvis ~= true then distText.Visible = true dvis = true end
            if text ~= dtext then
                distText.Text = text
                dtext = text
            end
            if x ~= dx or y ~= dy then
                distText.Position = Vector2.new(x, y)
                dx, dy = x, y
            end
            if color ~= dcol then
                distText.Color = color
                dcol = color
            end
        end,
        setTracer = function(from, to, color, visible)
            if not visible then
                if tvis ~= false then tracer.Visible = false tvis = false end
                return
            end
            if tvis ~= true then tracer.Visible = true tvis = true end
            if from.X ~= tfx or from.Y ~= tfy then
                tracer.From = from
                tfx, tfy = from.X, from.Y
            end
            if to.X ~= ttx or to.Y ~= tty then
                tracer.To = to
                ttx, tty = to.X, to.Y
            end
            if color ~= tcol then
                tracer.Color = color
                tcol = color
            end
        end,
        destroy = function()
            box:Remove()
            healthBg:Remove()
            healthFill:Remove()
            nameText:Remove()
            distText:Remove()
            tracer:Remove()
        end,
    }
end

local frameGui
local function getFrameGui()
    if frameGui and frameGui.Parent then return frameGui end
    frameGui = Instance.new("ScreenGui")
    frameGui.Name = "Library_ESP_Fallback"
    frameGui.IgnoreGuiInset = true
    frameGui.ResetOnSpawn = false
    frameGui.DisplayOrder = 999
    local ok = false
    if gethui then
        ok = pcall(function() frameGui.Parent = gethui() end)
    end
    if not ok or not frameGui.Parent then
        local ok2 = pcall(function() frameGui.Parent = LocalPlayer:WaitForChild("PlayerGui", 5) end)
        if not ok2 or not frameGui.Parent then
            frameGui.Parent = LocalPlayer:FindFirstChild("PlayerGui")
        end
    end
    return frameGui
end

local function createFrameRenderer()
    local parent = getFrameGui()

    local boxFrame = Instance.new("Frame")
    boxFrame.AnchorPoint = Vector2.new(0, 0)
    boxFrame.BackgroundTransparency = 1
    boxFrame.BorderSizePixel = 0
    boxFrame.Visible = false
    boxFrame.Parent = parent
    local boxStroke = Instance.new("UIStroke")
    boxStroke.Thickness = 1.4
    boxStroke.Color = Color3.fromRGB(255, 255, 255)
    boxStroke.Parent = boxFrame

    local healthBg = Instance.new("Frame")
    healthBg.BackgroundColor3 = Color3.fromRGB(0, 0, 0)
    healthBg.BackgroundTransparency = 0.45
    healthBg.BorderSizePixel = 0
    healthBg.Visible = false
    healthBg.Parent = parent

    local healthFill = Instance.new("Frame")
    healthFill.BackgroundColor3 = Color3.fromRGB(52, 199, 89)
    healthFill.BorderSizePixel = 0
    healthFill.Visible = false
    healthFill.Parent = parent

    local function makeLabel()
        local t = Instance.new("TextLabel")
        t.BackgroundTransparency = 1
        t.BorderSizePixel = 0
        t.Font = Enum.Font.GothamBold
        t.TextSize = 13
        t.TextColor3 = Color3.fromRGB(255, 255, 255)
        t.TextStrokeTransparency = 0
        t.TextStrokeColor3 = Color3.fromRGB(0, 0, 0)
        t.Visible = false
        t.Parent = parent
        return t
    end
    local nameLabel = makeLabel()
    nameLabel.Size = UDim2.fromOffset(200, 16)
    nameLabel.TextXAlignment = Enum.TextXAlignment.Center
    local distLabel = makeLabel()
    distLabel.Size = UDim2.fromOffset(120, 16)
    distLabel.TextSize = 12
    distLabel.TextXAlignment = Enum.TextXAlignment.Center

    local tracer = Instance.new("Frame")
    tracer.AnchorPoint = Vector2.new(0.5, 0.5)
    tracer.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
    tracer.BorderSizePixel = 0
    tracer.Visible = false
    tracer.ZIndex = 1
    tracer.Parent = parent

    local bx, by, bw, bh, bvis, bcol
    local hx, hy, hh, hfrac, hcol, hvis
    local ntext, nx, ny, ncol, nvis
    local dtext, dx, dy, dcol, dvis
    local tpx, tpy, tlen, trot, tcol, tvis

    local function setVis(frame, current, desired)
        if current ~= desired then
            frame.Visible = desired
            return desired
        end
        return current
    end

    return {
        kind = "frame",
        setBox = function(color, x, y, w, h, visible)
            if not visible then
                bvis = setVis(boxFrame, bvis, false)
                return
            end
            bvis = setVis(boxFrame, bvis, true)
            if x ~= bx or y ~= by then
                boxFrame.Position = UDim2.fromOffset(x, y)
                bx, by = x, y
            end
            if w ~= bw or h ~= bh then
                boxFrame.Size = UDim2.fromOffset(w, h)
                bw, bh = w, h
            end
            if color ~= bcol then
                boxStroke.Color = color
                bcol = color
            end
        end,
        setHealth = function(color, x, y, w, h, frac, visible)
            if not visible then
                if hvis ~= false then
                    healthBg.Visible = false
                    healthFill.Visible = false
                    hvis = false
                end
                return
            end
            if hvis ~= true then
                healthBg.Visible = true
                healthFill.Visible = true
                hvis = true
            end
            if x ~= hx or y ~= hy or h ~= hh then
                healthBg.Position = UDim2.fromOffset(x, y)
                healthBg.Size = UDim2.fromOffset(w, h)
                hx, hy, hh = x, y, h
            end
            if color ~= hcol then
                healthFill.BackgroundColor3 = color
                hcol = color
            end
            if x ~= hx or y ~= hy or frac ~= hfrac then
                local fy = math.floor(y + h * (1 - frac))
                local fh = math.max(1, math.floor(h * frac))
                healthFill.Position = UDim2.fromOffset(x, fy)
                healthFill.Size = UDim2.fromOffset(w, fh)
                hfrac = frac
            end
        end,
        setName = function(text, x, y, color, visible)
            if not visible then
                nvis = setVis(nameLabel, nvis, false)
                return
            end
            nvis = setVis(nameLabel, nvis, true)
            if text ~= ntext then
                nameLabel.Text = text
                ntext = text
            end
            local px, py = math.floor(x - 100), math.floor(y)
            if px ~= nx or py ~= ny then
                nameLabel.Position = UDim2.fromOffset(px, py)
                nx, ny = px, py
            end
            if color ~= ncol then
                nameLabel.TextColor3 = color
                ncol = color
            end
        end,
        setDistance = function(text, x, y, color, visible)
            if not visible then
                dvis = setVis(distLabel, dvis, false)
                return
            end
            dvis = setVis(distLabel, dvis, true)
            if text ~= dtext then
                distLabel.Text = text
                dtext = text
            end
            local px, py = math.floor(x - 60), math.floor(y)
            if px ~= dx or py ~= dy then
                distLabel.Position = UDim2.fromOffset(px, py)
                dx, dy = px, py
            end
            if color ~= dcol then
                distLabel.TextColor3 = color
                dcol = color
            end
        end,
        setTracer = function(from, to, color, visible)
            if not visible then
                tvis = setVis(tracer, tvis, false)
                return
            end
            local dx2, dy2 = to.X - from.X, to.Y - from.Y
            local len = math.sqrt(dx2 * dx2 + dy2 * dy2)
            if len < 1 then
                tvis = setVis(tracer, tvis, false)
                return
            end
            tvis = setVis(tracer, tvis, true)
            local px = math.floor((from.X + to.X) * 0.5)
            local py = math.floor((from.Y + to.Y) * 0.5)
            local rot = math.deg(math.atan2(dy2, dx2))
            if px ~= tpx or py ~= tpy then
                tracer.Position = UDim2.fromOffset(px, py)
                tpx, tpy = px, py
            end
            if len ~= tlen or rot ~= trot then
                tracer.Size = UDim2.fromOffset(math.floor(len), 2)
                tracer.Rotation = rot
                tlen, trot = len, rot
            end
            if color ~= tcol then
                tracer.BackgroundColor3 = color
                tcol = color
            end
        end,
        destroy = function()
            boxFrame:Destroy()
            healthBg:Destroy()
            healthFill:Destroy()
            nameLabel:Destroy()
            distLabel:Destroy()
            tracer:Destroy()
        end,
    }
end

local rendererKind = nil
local function createRenderer()
    if rendererKind == "frame" then return createFrameRenderer() end
    if rendererKind == "drawing" then return createDrawingRenderer() end
    if Drawing and Drawing.new then
        local ok, r = pcall(createDrawingRenderer)
        if ok and r then
            rendererKind = "drawing"
            return r
        end
    end
    rendererKind = "frame"
    return createFrameRenderer()
end

-- Per-target state -----------------------------------------------------------------------------------------------------
local states = {}       -- [Player] = state
local npcStates = {}    -- [Instance] = state
local npcTargets = {}   -- [Instance] = true (current NPC candidates)
local npcScanAt = 0
local charConns = {}    -- [Player] = { connections }
local ZERO2 = Vector2.new()

local function newState()
    return {
        r = createRenderer(),
        drawn = false,
        color = WHITE,
        refreshAt = 0,
        partsCheckAt = 0,
        scanAt = 0,
    }
end

local function hideAll(st)
    if st.drawn and st.r then
        local r = st.r
        r.setBox(st.color, 0, 0, 0, 0, false)
        r.setHealth(st.color, 0, 0, 0, 0, 1, false)
        r.setName("", 0, 0, st.color, false)
        r.setDistance("", 0, 0, st.color, false)
        r.setTracer(ZERO2, ZERO2, st.color, false)
        st.drawn = false
    end
end

local function destroyState(st)
    if st and st.r then
        pcall(st.r.destroy)
        st.r = nil
    end
end

local function clearCaches(st)
    st.char = nil
    st.hum = nil
    st.parts = nil
    st.root = nil
    st.rigFallback = false
    st.isProp = false
    st.prop = nil
    st.propSize = nil
    st.propPivot = nil
    st.propCenterLocal = nil
    st.refreshAt = 0
    st.partsCheckAt = 0
    st.scanAt = 0
    st.humCheckAt = 0
    st.propRefreshAt = 0
    st.teamAt = 0
    st.teamKey = nil
    st.teamVal = nil
    st.distInt = nil
    st.distStr = nil
end

local function healthColor(frac)
    return Color3.fromRGB(math.floor(255 * (1 - frac)), math.floor(200 * frac) + 55, 60)
end

-- Player lifecycle / auto reset ----------------------------------------------------------------------------------------
local function resetPlayerState(plr)
    local st = states[plr]
    if st then
        hideAll(st)
        clearCaches(st)
    end
end

local function bindPlayer(plr)
    if plr == LocalPlayer then return end
    local old = charConns[plr]
    if old then
        for _, c in ipairs(old) do
            pcall(function() c:Disconnect() end)
        end
    end
    local list = {}
    table.insert(list, plr.CharacterAdded:Connect(function()
        if Cfg.AutoReset then resetPlayerState(plr) end
    end))
    table.insert(list, plr.CharacterRemoving:Connect(function()
        if Cfg.AutoReset then resetPlayerState(plr) end
    end))
    charConns[plr] = list
end

local function removePlayer(plr)
    local st = states[plr]
    if st then
        destroyState(st)
        states[plr] = nil
    end
    local list = charConns[plr]
    if list then
        for _, c in ipairs(list) do
            pcall(function() c:Disconnect() end)
        end
        charConns[plr] = nil
    end
end

-- Team check -----------------------------------------------------------------------------------------------------------
-- Team signature = (source key, value). Supports Player.Team, team-like
-- attributes on the Player or Character, team Value objects directly under the
-- Player/Character (or inside one folder such as leaderstats), and a non-default
-- Player.TeamColor. Cached per player for half a second.
local TEAM_REFRESH = 0.5
local TEAM_ATTRS = {
    "Team", "TeamId", "TeamName", "TeamColor", "TeamColorName",
    "Side", "Faction", "Allegiance",
}
local TEAM_VALUE_NAMES = {
    Team = true, TeamId = true, TeamName = true, TeamColor = true,
    TeamColorName = true, Side = true, Faction = true, Allegiance = true,
}
local DEFAULT_TEAM_COLORS = { ["White"] = true, ["Medium stone grey"] = true }

local function readValueObj(obj)
    local ok, v = pcall(function() return obj.Value end)
    if ok then return v end
    return nil
end

local function scanTeamValues(root)
    if not root then return nil, nil end
    local checked = 0
    for _, c in ipairs(root:GetChildren()) do
        checked += 1
        if checked > 30 then break end
        if c:IsA("ValueBase") and TEAM_VALUE_NAMES[c.Name] then
            local v = readValueObj(c)
            if v ~= nil and v ~= false then return c.Name, v end
        elseif c:IsA("Folder") or c:IsA("Configuration") then
            local n = 0
            for _, cc in ipairs(c:GetChildren()) do
                n += 1
                if n > 30 then break end
                if cc:IsA("ValueBase") and TEAM_VALUE_NAMES[cc.Name] then
                    local v = readValueObj(cc)
                    if v ~= nil and v ~= false then return cc.Name, v end
                end
            end
        end
    end
    return nil, nil
end

local function readTeam(plr, char)
    local team = plr.Team
    if team ~= nil then
        return "Team", team
    end
    for _, a in ipairs(TEAM_ATTRS) do
        local v = plr:GetAttribute(a)
        if v ~= nil and v ~= false then return "Attr:" .. a, v end
    end
    if char then
        for _, a in ipairs(TEAM_ATTRS) do
            local v = char:GetAttribute(a)
            if v ~= nil and v ~= false then return "Attr:" .. a, v end
        end
    end
    local k, v = scanTeamValues(plr)
    if k then return "Val:" .. k, v end
    if char then
        k, v = scanTeamValues(char)
        if k then return "Val:" .. k, v end
    end
    local tc = plr.TeamColor
    if tc ~= nil and not DEFAULT_TEAM_COLORS[tc.Name] then
        return "TeamColor", tc
    end
    return nil, nil
end

local function isSameTeam(k1, v1, k2, v2)
    if k1 == nil or k2 == nil then return false end
    return k1 == k2 and v1 == v2
end

local lpTeamAt, lpTeamKey, lpTeamVal, lpTeamObj = 0, nil, nil, nil
local function getLocalTeam(now)
    local curTeam = LocalPlayer.Team
    if now >= lpTeamAt or curTeam ~= lpTeamObj then
        lpTeamAt = now + TEAM_REFRESH
        lpTeamObj = curTeam
        lpTeamKey, lpTeamVal = readTeam(LocalPlayer, LocalPlayer.Character)
    end
    return lpTeamKey, lpTeamVal
end

-- Rig resolution -------------------------------------------------------------------------------------------------------
local function isExcludedPart(part)
    return part:FindFirstAncestorWhichIsA("Tool") ~= nil
        or part:FindFirstAncestorWhichIsA("Accoutrement") ~= nil
end

-- Direct BasePart children whose name is in BODY_NAMES; wrapped rigs get a
-- bounded descendant scan that skips Tools and Accessories.
local function resolveBody(char)
    local parts = {}
    local root = nil
    for _, d in ipairs(char:GetChildren()) do
        if d:IsA("BasePart") then
            if BODY_NAMES[d.Name] then
                table.insert(parts, d)
            elseif d.Name == "HumanoidRootPart" then
                root = d
            end
        end
    end
    if #parts == 0 then
        local n, seen = 0, 0
        for _, d in ipairs(char:GetDescendants()) do
            n += 1
            if n > 800 then break end
            if d:IsA("BasePart") and BODY_NAMES[d.Name] and not isExcludedPart(d) then
                table.insert(parts, d)
                seen += 1
                if seen >= 40 then break end
            end
        end
    end
    if not root then root = char.PrimaryPart end
    return parts, root or parts[1]
end

-- Fallback for custom rigs with non-standard part names: every BasePart in the
-- model except Tools and Accessories. Capped so huge morphs cannot stall a frame.
local function fallbackParts(char)
    local parts = {}
    local n = 0
    for _, d in ipairs(char:GetDescendants()) do
        n += 1
        if n > 800 then break end
        if d:IsA("BasePart") and not isExcludedPart(d) then
            table.insert(parts, d)
            if #parts >= 48 then break end
        end
    end
    return parts
end

local function resolveRig(model)
    local named, root = resolveBody(model)
    if #named >= 2 then
        return named, root, false
    end
    local all = fallbackParts(model)
    if #all >= 1 then
        return all, root or all[1], true
    end
    if #named == 1 then
        return named, root or named[1], true
    end
    return named, root, false
end

local function refreshRig(st, model)
    st.char = model
    st.hum = model:FindFirstChildOfClass("Humanoid")
    local parts, root, fallback = resolveRig(model)
    st.parts = parts
    st.root = root
    st.rigFallback = fallback
    st.refreshAt = os.clock() + AUTO_REFRESH
    st.partsCheckAt = st.refreshAt
    st.humCheckAt = st.refreshAt
end

-- World AABB from a cached part list.
local function partsAABB(parts)
    if not parts or #parts == 0 then return nil end
    local minX, minY, minZ = math.huge, math.huge, math.huge
    local maxX, maxY, maxZ = -math.huge, -math.huge, -math.huge
    for i = 1, #parts do
        local p = parts[i]
        if p.Parent == nil then return nil end
        local pos = p.Position
        local half = p.Size * 0.5
        local x0, x1 = pos.X - half.X, pos.X + half.X
        local y0, y1 = pos.Y - half.Y, pos.Y + half.Y
        local z0, z1 = pos.Z - half.Z, pos.Z + half.Z
        if x0 < minX then minX = x0 end
        if x1 > maxX then maxX = x1 end
        if y0 < minY then minY = y0 end
        if y1 > maxY then maxY = y1 end
        if z0 < minZ then minZ = z0 end
        if z1 > maxZ then maxZ = z1 end
    end
    return minX, minY, minZ, maxX, maxY, maxZ
end

-- Prop / NPC detection -------------------------------------------------------------------------------------------------
local PLAYER_ATTRS = {
    "Player", "UserId", "Owner", "OwnerId", "Character", "Plr",
    "PlayerName", "PlayerUserId", "MorphedPlayer", "PropOwner",
}
local PLAYER_VALUE_NAMES = {
    Player = true, Owner = true, UserId = true, OwnerId = true,
    Character = true, Plr = true,
}
local NPC_ATTRS = { "NPC", "IsNPC", "AI", "IsAI", "Hunter", "Seeker" }
local NPC_TAGS = { NPC = true, AI = true, Hunter = true, Seeker = true, Hider = true, Monster = true }

local function valueMatches(v, plr, uid)
    if v == nil then return false end
    if v == plr then return true end
    local s = tostring(v)
    return s == uid or s == plr.Name or s == plr.DisplayName
end

local function matchesPlayer(inst, plr, uid)
    for _, attr in ipairs(PLAYER_ATTRS) do
        if valueMatches(inst:GetAttribute(attr), plr, uid) then return true end
    end
    local n = inst.Name
    if n == plr.Name or n == plr.DisplayName or n == uid then return true end
    local okTags, tags = pcall(inst.GetTags, inst)
    if okTags and tags then
        for _, t in ipairs(tags) do
            if valueMatches(t, plr, uid) then return true end
        end
    end
    local checked = 0
    for _, c in ipairs(inst:GetChildren()) do
        checked += 1
        if checked > 12 then break end
        if c:IsA("ValueBase") and PLAYER_VALUE_NAMES[c.Name] then
            local okv, v = pcall(function() return c.Value end)
            if okv and valueMatches(v, plr, uid) then return true end
        end
    end
    return false
end

local function matchesNPC(inst)
    for _, attr in ipairs(NPC_ATTRS) do
        local v = inst:GetAttribute(attr)
        if v ~= nil and v ~= false then return true end
    end
    local ok, tags = pcall(inst.GetTags, inst)
    if ok and tags then
        for _, t in ipairs(tags) do
            if NPC_TAGS[t] then return true end
        end
    end
    return false
end

-- Bounded depth-3 BFS for a morphed prop linked to the player.
local function scanProp(plr)
    local uid = tostring(plr.UserId)
    local skip = {}
    for _, p in ipairs(Players:GetPlayers()) do
        if p.Character then skip[p.Character] = true end
    end
    local queue, depths = {}, {}
    local head, tail = 1, 0
    for _, m in ipairs(Workspace:GetChildren()) do
        tail += 1
        queue[tail] = m
        depths[tail] = 1
    end
    local visited = 0
    local ok, found = pcall(function()
        while head <= tail and visited < MAX_PROP_SCAN_NODES do
            local inst = queue[head]
            local d = depths[head]
            head += 1
            visited += 1
            if inst.Parent ~= nil and not skip[inst] then
                if (inst:IsA("Model") or inst:IsA("BasePart")) and matchesPlayer(inst, plr, uid) then
                    return inst
                end
                if d < 3 and (inst:IsA("Folder") or inst:IsA("Model")) then
                    local n = 0
                    for _, c in ipairs(inst:GetChildren()) do
                        if not skip[c] and (c:IsA("Folder") or c:IsA("Model") or c:IsA("BasePart")) then
                            n += 1
                            if n > 100 then break end
                            tail += 1
                            queue[tail] = c
                            depths[tail] = d + 1
                        end
                    end
                end
            end
        end
        return nil
    end)
    if ok then return found end
    return nil
end

local function propBounds(prop, st)
    -- Returns model centre position + half extents. The centre is the real
    -- bounding-box centre offset from the pivot part, so the box frames the
    -- whole morph model instead of sitting on one limb, and follows rotation.
    if prop:IsA("BasePart") then
        return prop.Position, prop.Size * 0.5
    end
    local pivot = prop.PrimaryPart or prop:FindFirstChildWhichIsA("BasePart")
    if not pivot then return nil end
    if st.propSize == nil or st.propPivot ~= pivot then
        local ok, cf, size = pcall(prop.GetBoundingBox, prop)
        st.propPivot = pivot
        if ok and cf and size then
            st.propSize = size
            st.propCenterLocal = pivot.CFrame:PointToObjectSpace(cf.Position)
        else
            st.propSize = Vector3.new(4, 4, 4)
            st.propCenterLocal = Vector3.zero
        end
    end
    return pivot.CFrame:PointToWorldSpace(st.propCenterLocal), st.propSize * 0.5
end

-- NPC scan: humanoid NPCs plus prop-form NPCs tagged / attributed as NPC.
-- Bounded BFS, keeps the nearest MAX_NPCS candidates, prunes dropped states.
local function refreshNPCTargets(origin)
    local chars = {}
    for _, p in ipairs(Players:GetPlayers()) do
        if p.Character then chars[p.Character] = true end
    end
    local candidates = {}
    local queue = {}
    local head, tail = 1, 0
    for _, c in ipairs(Workspace:GetChildren()) do
        tail += 1
        queue[tail] = c
    end
    local visited = 0
    while head <= tail and visited < NPC_SCAN_BUDGET do
        local inst = queue[head]
        head += 1
        visited += 1
        if inst.Parent ~= nil and not chars[inst] then
            local isNpc = false
            if inst:IsA("Model") then
                if inst:FindFirstChildOfClass("Humanoid") or matchesNPC(inst) then
                    isNpc = true
                end
            elseif inst:IsA("BasePart") and matchesNPC(inst) then
                isNpc = true
            end
            if isNpc then
                local pos
                if inst:IsA("BasePart") then
                    pos = inst.Position
                else
                    local ok, pivot = pcall(function() return inst:GetPivot().Position end)
                    if ok then pos = pivot end
                end
                if pos then
                    candidates[#candidates + 1] = { inst = inst, d = (pos - origin).Magnitude }
                end
            elseif inst:IsA("Folder") or inst:IsA("Model") then
                local n = 0
                for _, c in ipairs(inst:GetChildren()) do
                    if not chars[c] and (c:IsA("Folder") or c:IsA("Model") or c:IsA("BasePart")) then
                        n += 1
                        if n > 120 then break end
                        tail += 1
                        queue[tail] = c
                    end
                end
            end
        end
    end
    table.sort(candidates, function(a, b) return a.d < b.d end)
    local newTargets = {}
    local limit = math.min(#candidates, MAX_NPCS)
    for i = 1, limit do
        newTargets[candidates[i].inst] = true
    end
    for inst, st in pairs(npcStates) do
        if not newTargets[inst] then
            hideAll(st)
            destroyState(st)
            npcStates[inst] = nil
        end
    end
    npcTargets = newTargets
end

-- Drawing --------------------------------------------------------------------------------------------------------------
local function drawState(st, env, root, minX, minY, minZ, maxX, maxY, maxZ, color, label, frac, showHealthBar)
    local rootPos = root.Position
    local dx, dy, dz = rootPos.X - env.camPos.X, rootPos.Y - env.camPos.Y, rootPos.Z - env.camPos.Z
    local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
    local drawn = false

    if dist <= env.maxDist then
        local camCF, cam, vp = env.camCF, env.cam, env.vp
        local okProj = true
        local sMinX, sMinY, sMaxX, sMaxY = math.huge, math.huge, -math.huge, -math.huge
        -- 8 AABB corners -> project
        for ix = 0, 1 do
            local x = ix == 0 and minX or maxX
            for iy = 0, 1 do
                local y = iy == 0 and minY or maxY
                for iz = 0, 1 do
                    local z = iz == 0 and minZ or maxZ
                    local world = Vector3.new(x, y, z)
                    local rel = camCF:PointToObjectSpace(world)
                    if rel.Z >= 0 then
                        okProj = false
                        break
                    end
                    local sp = cam:WorldToViewportPoint(world)
                    if sp.X < sMinX then sMinX = sp.X end
                    if sp.Y < sMinY then sMinY = sp.Y end
                    if sp.X > sMaxX then sMaxX = sp.X end
                    if sp.Y > sMaxY then sMaxY = sp.Y end
                end
                if not okProj then break end
            end
            if not okProj then break end
        end

        local w, h = sMaxX - sMinX, sMaxY - sMinY
        if okProj and w > 1 and h > 1 then
            local bx = math.floor(sMinX + 0.5)
            local by = math.floor(sMinY + 0.5)
            local bw = math.max(1, math.floor(w + 0.5))
            local bh = math.max(1, math.floor(h + 0.5))
            if bx < vp.X and bx + bw > 0 and by < vp.Y and by + bh > 0 then
                st.color = color
                local r = st.r
                local cx = bx + math.floor(bw * 0.5)

                if env.showBox then
                    r.setBox(color, bx, by, bw, bh, true)
                else
                    r.setBox(color, 0, 0, 0, 0, false)
                end

                if env.showHealth and showHealthBar then
                    r.setHealth(healthColor(frac), bx - 6, by, 3, bh, frac, true)
                else
                    r.setHealth(color, 0, 0, 0, 0, 1, false)
                end

                if env.showName then
                    r.setName(label, cx, by - 18, color, true)
                else
                    r.setName("", 0, 0, color, false)
                end

                if env.showDist then
                    local studs = math.floor(dist + 0.5)
                    if st.distInt ~= studs then
                        st.distInt = studs
                        st.distStr = studs .. " studs"
                    end
                    r.setDistance(st.distStr, cx, by + bh + 3, color, true)
                else
                    r.setDistance("", 0, 0, color, false)
                end

                if env.showTracer then
                    r.setTracer(Vector2.new(vp.X * 0.5, vp.Y), Vector2.new(cx, by + bh), color, true)
                else
                    r.setTracer(ZERO2, ZERO2, color, false)
                end

                st.drawn = true
                drawn = true
            end
        end
    end

    if not drawn and st.drawn then
        hideAll(st)
    end
end

-- Target processing ----------------------------------------------------------------------------------------------------
local function processPlayer(plr, env)
    local st = states[plr]
    if not st then
        st = newState()
        states[plr] = st
    end

    if env.teamCheck then
        if env.now >= (st.teamAt or 0) then
            st.teamAt = env.now + TEAM_REFRESH
            st.teamKey, st.teamVal = readTeam(plr, plr.Character)
        end
        if isSameTeam(st.teamKey, st.teamVal, env.lpTeamKey, env.lpTeamVal) then
            hideAll(st)
            return
        end
    end

    local char = plr.Character
    if st.char ~= char then
        hideAll(st)
        clearCaches(st)
        if char then refreshRig(st, char) end
    end
    if not char then
        hideAll(st)
        return
    end

    -- Auto reset tick: refresh cached Humanoid and rig once per second.
    if Cfg.AutoReset and env.now >= st.refreshAt then
        refreshRig(st, char)
    end
    local hum = st.hum
    if hum and hum.Parent ~= char then
        hum = char:FindFirstChildOfClass("Humanoid")
        st.hum = hum
        st.parts = nil
        st.refreshAt = 0
    end
    if not hum and env.now >= (st.humCheckAt or 0) then
        st.humCheckAt = env.now + AUTO_REFRESH
        hum = char:FindFirstChildOfClass("Humanoid")
        if hum then
            st.hum = hum
            local parts, root, fallback = resolveRig(char)
            st.parts, st.root, st.rigFallback = parts, root, fallback
        end
    end

    if hum and hum.Health > 0 then
        -- Live rig: body parts only, tools/accessories excluded.
        st.prop = nil
        st.propSize = nil
        st.propPivot = nil
        st.propCenterLocal = nil
        if not Cfg.AutoReset and (not st.parts or #st.parts == 0 or st.parts[1].Parent == nil) then
            if env.now >= (st.partsCheckAt or 0) then
                st.partsCheckAt = env.now + AUTO_REFRESH
                local parts, root, fallback = resolveRig(char)
                st.parts, st.root, st.rigFallback = parts, root, fallback
            end
        end
        local a, b, c, d, e, f = partsAABB(st.parts)
        if not a then
            hideAll(st)
            return
        end
        local root = st.root
        if not root or root.Parent == nil then
            root = st.parts[1]
            st.root = root
        end
        local frac = math.clamp(hum.Health / math.max(1, hum.MaxHealth), 0, 1)
        local isProp = st.rigFallback == true
        st.isProp = isProp
        local color
        if isProp then
            color = PROP_COLOR
        elseif env.teamColorOn and plr.Team and plr.Team.TeamColor then
            color = plr.Team.TeamColor.Color
        elseif env.healthColorOn then
            color = healthColor(frac)
        else
            color = WHITE
        end
        local label = plr.DisplayName .. (isProp and " [prop]" or "")
        drawState(st, env, root, a, b, c, d, e, f, color, label, frac, not isProp)
        return
    end

    if hum then
        -- Dead Humanoid: never box the corpse.
        hideAll(st)
        return
    end

    -- Morphed prop / no Humanoid. Rescan on an interval so a prop pool reusing
    -- models cannot leave a stale box behind; fall back to the character model
    -- itself when no linked prop is found.
    st.isProp = true
    local prop = st.prop
    if prop and prop.Parent == nil then
        prop = nil
        st.prop = nil
    end
    if env.now >= (st.scanAt or 0) then
        st.scanAt = env.now + PROP_SCAN_INTERVAL
        local scanned = scanProp(plr)
        if scanned then
            if scanned ~= prop then
                st.propSize = nil
                st.propPivot = nil
                st.propCenterLocal = nil
            end
            prop = scanned
            st.prop = scanned
        elseif prop and prop ~= char then
            prop = nil
            st.prop = nil
        end
    end
    if not prop then
        if char:IsA("Model") and char:FindFirstChildWhichIsA("BasePart") then
            prop = char
        else
            hideAll(st)
            return
        end
    end
    if not prop or prop.Parent == nil then
        hideAll(st)
        return
    end
    if Cfg.AutoReset and env.now >= (st.propRefreshAt or 0) then
        -- Refresh morph bounds once a second so scale / shape changes follow.
        st.propRefreshAt = env.now + AUTO_REFRESH
        st.propSize = nil
    end
    local pos, half = propBounds(prop, st)
    if not pos or not half then
        hideAll(st)
        return
    end
    local root = (prop:IsA("BasePart") and prop) or prop.PrimaryPart or prop:FindFirstChildWhichIsA("BasePart")
    if not root then
        hideAll(st)
        return
    end
    st.root = root
    drawState(st, env, root,
        pos.X - half.X, pos.Y - half.Y, pos.Z - half.Z,
        pos.X + half.X, pos.Y + half.Y, pos.Z + half.Z,
        PROP_COLOR, plr.DisplayName .. " [prop]", 1, false)
end

local function processNPC(inst, env)
    if inst.Parent == nil then
        local st = npcStates[inst]
        if st then
            hideAll(st)
            destroyState(st)
            npcStates[inst] = nil
        end
        return
    end

    local st = npcStates[inst]
    if not st then
        st = newState()
        st.char = inst
        st.hum = inst:FindFirstChildOfClass("Humanoid")
        st.refreshAt = 0
        npcStates[inst] = st
    end

    local hum = st.hum
    if hum and hum.Parent ~= inst then
        st.hum = inst:FindFirstChildOfClass("Humanoid")
        hum = st.hum
        st.parts = nil
        st.refreshAt = 0
    end

    if Cfg.AutoReset and env.now >= st.refreshAt then
        st.refreshAt = env.now + AUTO_REFRESH
        if inst:IsA("Model") then
            local h = inst:FindFirstChildOfClass("Humanoid")
            if h ~= st.hum then
                st.hum = h
                st.parts = nil
                st.root = nil
            end
            hum = st.hum
            if hum then
                local parts, root, fallback = resolveRig(inst)
                st.parts, st.root, st.rigFallback = parts, root, fallback
            end
        end
    elseif not hum and inst:IsA("Model") and env.now >= (st.humCheckAt or 0) then
        st.humCheckAt = env.now + AUTO_REFRESH
        hum = inst:FindFirstChildOfClass("Humanoid")
        if hum then
            st.hum = hum
            local parts, root, fallback = resolveRig(inst)
            st.parts, st.root, st.rigFallback = parts, root, fallback
        end
    end

    if hum and hum.Health > 0 then
        if not Cfg.AutoReset and (not st.parts or #st.parts == 0 or st.parts[1].Parent == nil) then
            if env.now >= (st.partsCheckAt or 0) then
                st.partsCheckAt = env.now + AUTO_REFRESH
                local parts, root, fallback = resolveRig(inst)
                st.parts, st.root, st.rigFallback = parts, root, fallback
            end
        end
        local a, b, c, d, e, f = partsAABB(st.parts)
        if not a then
            hideAll(st)
            return
        end
        local root = st.root
        if not root or root.Parent == nil then
            root = st.parts[1]
            st.root = root
        end
        local frac = math.clamp(hum.Health / math.max(1, hum.MaxHealth), 0, 1)
        drawState(st, env, root, a, b, c, d, e, f, NPC_COLOR, inst.Name .. " [npc]", frac, true)
        return
    end

    if hum then
        hideAll(st)
        return
    end

    -- Prop-form NPC: tagged / attributed model or part without a Humanoid.
    if Cfg.AutoReset and env.now >= (st.propRefreshAt or 0) then
        st.propRefreshAt = env.now + AUTO_REFRESH
        st.propSize = nil
    end
    local pos, half = propBounds(inst, st)
    if not pos or not half then
        hideAll(st)
        return
    end
    local root = (inst:IsA("BasePart") and inst) or inst.PrimaryPart or inst:FindFirstChildWhichIsA("BasePart")
    if not root then
        hideAll(st)
        return
    end
    st.root = root
    st.isProp = true
    drawState(st, env, root,
        pos.X - half.X, pos.Y - half.Y, pos.Z - half.Z,
        pos.X + half.X, pos.Y + half.Y, pos.Z + half.Z,
        NPC_PROP_COLOR, inst.Name .. " [npc prop]", 1, false)
end

-- Main loop ------------------------------------------------------------------------------------------------------------
local frame = 0
local cleared = true
local lastTick = 0

local function render()
    local now = os.clock()
    local interval = 1 / math.max(10, Cfg.UpdateFPS)
    if now - lastTick < interval - 0.0005 and not (not Cfg.Enabled or Library.Unloaded) then
        return
    end
    lastTick = now

    local cam = Workspace.CurrentCamera
    if not cam then return end

    if not Cfg.Enabled or Library.Unloaded then
        if not cleared then
            for _, st in pairs(states) do hideAll(st) end
            for _, st in pairs(npcStates) do hideAll(st) end
            cleared = true
        end
        return
    end
    cleared = false

    -- Auto reset: if the fallback ScreenGui was destroyed, rebuild renderers.
    if rendererKind == "frame" and frameGui ~= nil and frameGui.Parent == nil then
        hardReset()
    end

    frame += 1
    local vp = cam.ViewportSize
    local camCF = cam.CFrame
    local lpTeamKey, lpTeamVal = nil, nil
    if Cfg.TeamCheck then
        lpTeamKey, lpTeamVal = getLocalTeam(now)
    end
    local env = {
        now = now,
        cam = cam,
        camCF = camCF,
        camPos = camCF.Position,
        vp = vp,
        maxDist = Cfg.MaxDistance,
        teamCheck = Cfg.TeamCheck,
        showBox = Cfg.Box,
        showHealth = Cfg.Health,
        showName = Cfg.Name,
        showDist = Cfg.Distance,
        showTracer = Cfg.Tracer,
        healthColorOn = Cfg.HealthColor,
        teamColorOn = Cfg.TeamColor,
        lpTeamKey = lpTeamKey,
        lpTeamVal = lpTeamVal,
    }

    for _, plr in ipairs(Players:GetPlayers()) do
        if plr.UserId ~= LocalPlayer.UserId then
            processPlayer(plr, env)
        end
    end

    if Cfg.NPCs then
        if now >= npcScanAt then
            npcScanAt = now + NPC_SCAN_INTERVAL
            refreshNPCTargets(env.camPos)
        end
        for inst in pairs(npcTargets) do
            processNPC(inst, env)
        end
    elseif npcScanAt ~= 0 then
        npcScanAt = 0
        for _, st in pairs(npcStates) do hideAll(st) end
        npcTargets = {}
    end
end

hardReset = function()
    for plr, st in pairs(states) do
        destroyState(st)
        states[plr] = nil
    end
    for inst, st in pairs(npcStates) do
        destroyState(st)
        npcStates[inst] = nil
    end
    npcTargets = {}
    npcScanAt = 0
    if frameGui and not frameGui.Parent then
        frameGui = nil
    end
    cleared = true
end

-- Wiring ---------------------------------------------------------------------------------------------------------------
local conns = {}
table.insert(conns, RunService.RenderStepped:Connect(render))
table.insert(conns, Players.PlayerAdded:Connect(function(plr)
    bindPlayer(plr)
end))
table.insert(conns, Players.PlayerRemoving:Connect(function(plr)
    removePlayer(plr)
end))
for _, plr in ipairs(Players:GetPlayers()) do
    bindPlayer(plr)
end

Library:OnUnload(function()
    for plr, st in pairs(states) do
        destroyState(st)
        states[plr] = nil
    end
    for inst, st in pairs(npcStates) do
        destroyState(st)
        npcStates[inst] = nil
    end
    for _, list in pairs(charConns) do
        for _, c in ipairs(list) do
            pcall(function() c:Disconnect() end)
        end
    end
    charConns = {}
    for _, c in ipairs(conns) do
        pcall(function() c:Disconnect() end)
    end
    if frameGui then
        pcall(function() frameGui:Destroy() end)
        frameGui = nil
    end
end)
