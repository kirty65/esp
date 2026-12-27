--[[
    esp.lua — universal ESP add-on for gui-library (iOS 26 liquid glass UI).
    No game-specific offsets: reads Character body parts, Humanoid and the active
    Camera, so it works in any Roblox place.

    Load:
        loadstring(game:HttpGet("https://raw.githubusercontent.com/kirty65/esp/main/esp.lua"))()

    Requires gui-library (fetched below from its own repo, never modified):
        https://raw.githubusercontent.com/kirty65/gui-library/main/gui_library.lua

    Box fix: the box is built only from the rig's body parts (Head, Torso /
    UpperTorso / LowerTorso, arms, legs, hands, feet). Tools, accessories and
    slap/effect handles are never included, so the box stays on the player.
    Prop / Hide-and-Seek detection: if a player has no live humanoid rig, the
    script looks for a morphed prop model (name or Player/UserId attribute match)
    or uses the character model itself, and boxes that instead.

    Perf: body-part cache per character, world-AABB -> 8 projected corners,
    dirty-checked Drawing setters, distance-string cache, FPS cap, throttled
    prop scan (max once every 2 s per player).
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
    DetectProps = true,
    MaxDistance = 1000,
    HealthColor = false,
    TeamColor = false,
    UpdateFPS = 60,
}

local PROP_COLOR = Color3.fromRGB(255, 159, 10)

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
    Size = UDim2.fromOffset(720, 520),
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
Main:AddToggle("ESP_Props", { Text = "Detect prop forms", Default = true }):OnChanged(function(v) Cfg.DetectProps = v == true end)

Visuals:AddToggle("ESP_HealthColor", { Text = "Health colouring", Default = false }):OnChanged(function(v) Cfg.HealthColor = v == true end)
Visuals:AddToggle("ESP_TeamColor", { Text = "Team colouring", Default = false }):OnChanged(function(v) Cfg.TeamColor = v == true end)

Extra:AddSlider("ESP_MaxDistance", { Text = "Max distance", Default = 1000, Min = 50, Max = 5000, Rounding = 0, Suffix = " studs" })
    :OnChanged(function(v) Cfg.MaxDistance = tonumber(v) or 1000 end)
Extra:AddDropdown("ESP_FPS", { Text = "Update rate", Values = { "30 FPS", "60 FPS", "120 FPS" }, Default = "60 FPS" })
    :OnChanged(function(v)
        local n = tonumber(tostring(v):match("%d+")) or 60
        Cfg.UpdateFPS = math.clamp(n, 10, 240)
    end)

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

-- Per-player state -----------------------------------------------------------------------------------------------------
local states = {}

local function hideAll(st)
    local r = st.r
    if st.drawn then
        r.setBox(st.color, 0, 0, 0, 0, false)
        r.setHealth(st.color, 0, 0, 0, 0, 1, false)
        r.setName("", 0, 0, st.color, false)
        r.setDistance("", 0, 0, st.color, false)
        r.setTracer(Vector2.new(), Vector2.new(), st.color, false)
        st.drawn = false
    end
end

local function destroyState(plr)
    local st = states[plr]
    if st then
        pcall(st.r.destroy)
        states[plr] = nil
    end
end

Players.PlayerRemoving:Connect(destroyState)

local function healthColor(frac)
    return Color3.fromRGB(math.floor(255 * (1 - frac)), math.floor(200 * frac) + 55, 60)
end

-- Body-part resolution: direct BasePart children whose name is in BODY_NAMES.
-- HumanoidRootPart is only used when no torso/limb parts exist.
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
    -- Some rigs nest the body parts under a wrapper Model/Folder. Fall back to a
    -- bounded descendant scan, skipping anything inside a Tool or Accessory.
    if #parts == 0 then
        local seen, n = 0, 0
        for _, d in ipairs(char:GetDescendants()) do
            n += 1
            if n > 600 then break end
            if d:IsA("BasePart") and BODY_NAMES[d.Name] then
                if not d:FindFirstAncestorOfClass("Tool") and not d:FindFirstAncestorOfClass("Accessory") then
                    table.insert(parts, d)
                    seen += 1
                    if seen > 40 then break end
                end
            end
        end
    end
    if not root then root = char.PrimaryPart end
    return parts, root or parts[1]
end

-- Prop lookup for Hide-and-Seek style morphs: a model/part named after the
-- player or carrying a Player / UserId / Owner / Character attribute.
local function matchesPlayer(inst, plr, uid)
    local a = inst:GetAttribute("Player") or inst:GetAttribute("UserId") or inst:GetAttribute("Owner") or inst:GetAttribute("Character")
    if a ~= nil then
        if a == plr or tostring(a) == uid or a == plr.Name or a == plr.DisplayName then
            return true
        end
    end
    local n = inst.Name
    if n == plr.Name or n == plr.DisplayName or n == uid then
        return true
    end
    return false
end

local function scanProp(plr)
    local uid = tostring(plr.UserId)
    local ok, found = pcall(function()
        for _, m in ipairs(Workspace:GetChildren()) do
            if m ~= LocalPlayer.Character and (m:IsA("Model") or m:IsA("BasePart")) then
                if matchesPlayer(m, plr, uid) then return m end
                if m:IsA("Model") or m:IsA("Folder") then
                    local n = 0
                    for _, c in ipairs(m:GetChildren()) do
                        n += 1
                        if n > 120 then break end
                        if (c:IsA("Model") or c:IsA("BasePart")) and matchesPlayer(c, plr, uid) then
                            return c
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
    -- Returns model centre position + half extents for a morph target. The
    -- centre is the real bounding-box centre offset from the pivot part, so the
    -- box frames the whole model instead of sitting on one limb.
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

local function refreshChar(st, char)
    st.char = char
    st.hum = nil
    st.parts = nil
    st.root = nil
    st.prop = nil
    st.propSize = nil
    st.propPivot = nil
    st.propCenterLocal = nil
    st.isProp = false
    st.partsCheckAt = 0
    if not char then return end
    local hum = char:FindFirstChildOfClass("Humanoid")
    st.hum = hum
    local parts, root = resolveBody(char)
    st.parts = parts
    st.root = root
end

-- World AABB from the cached body parts, converted to 8 corners.
local function bodyAABB(st)
    local parts = st.parts
    if not parts or #parts == 0 then return nil end
    local first = parts[1]
    if first.Parent == nil then return nil end

    local minX, minY, minZ = math.huge, math.huge, math.huge
    local maxX, maxY, maxZ = -math.huge, -math.huge, -math.huge
    local ok = true
    for i = 1, #parts do
        local p = parts[i]
        if p.Parent == nil then ok = false break end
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
    if not ok then return nil end
    return minX, minY, minZ, maxX, maxY, maxZ
end

local frame = 0
local cleared = true
local lastTick = 0
local WHITE = Color3.fromRGB(255, 255, 255)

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
            cleared = true
        end
        return
    end
    cleared = false

    frame += 1
    local vp = cam.ViewportSize
    local camCF = cam.CFrame
    local camPos = camCF.Position
    local lpTeam = LocalPlayer.Team
    local lpId = LocalPlayer.UserId
    local maxDist = Cfg.MaxDistance
    local teamCheck = Cfg.TeamCheck
    local detectProps = Cfg.DetectProps
    local showBox, showHealth = Cfg.Box, Cfg.Health
    local showName, showDist, showTracer = Cfg.Name, Cfg.Distance, Cfg.Tracer
    local healthColorOn, teamColorOn = Cfg.HealthColor, Cfg.TeamColor
    local nowScan = now

    for _, plr in ipairs(Players:GetPlayers()) do
        if plr.UserId ~= lpId then
            local st = states[plr]
            local hidden = false

            -- Team check: Team object, or Team attribute fallback.
            if teamCheck then
                local pTeam = plr.Team
                if pTeam ~= nil and lpTeam ~= nil then
                    if pTeam == lpTeam then hidden = true end
                else
                    local a, b = plr:GetAttribute("Team"), LocalPlayer:GetAttribute("Team")
                    if a ~= nil and a == b then hidden = true end
                end
            end

            local char = plr.Character
            if not st then
                st = { r = createRenderer(), char = nil, drawn = false, color = WHITE, name = plr.DisplayName }
                states[plr] = st
            end
            if st.char ~= char then
                refreshChar(st, char)
                st.prop = nil
                st.propSize = nil
            end

            local minX, minY, minZ, maxX, maxY, maxZ

            if not hidden then
                local hum = st.hum
                if hum and hum.Parent ~= char then
                    refreshChar(st, char)
                    hum = st.hum
                end

                if hum and hum.Health > 0 then
                    -- Live rig: body parts only, tools/accessories excluded.
                    if not st.parts or #st.parts < 2 or st.parts[1].Parent == nil then
                        if nowScan >= st.partsCheckAt then
                            st.partsCheckAt = nowScan + 1
                            local parts, root = resolveBody(char)
                            st.parts, st.root = parts, root
                        end
                    end
                    local a, b, c, d, e, f
                    if st.parts and #st.parts >= 2 then
                        a, b, c, d, e, f = bodyAABB(st)
                    end
                    if a then
                        minX, minY, minZ, maxX, maxY, maxZ = a, b, c, d, e, f
                        st.isProp = false
                    elseif detectProps and char and char:FindFirstChildWhichIsA("BasePart") then
                        -- Incomplete or swapped rig: frame the whole character model,
                        -- centred on its bounding box, so no one gets a head-only box.
                        st.isProp = true
                        local pos, half = propBounds(char, st)
                        if pos and half then
                            minX, minY, minZ = pos.X - half.X, pos.Y - half.Y, pos.Z - half.Z
                            maxX, maxY, maxZ = pos.X + half.X, pos.Y + half.Y, pos.Z + half.Z
                            st.root = char.PrimaryPart or char:FindFirstChildWhichIsA("BasePart")
                        else
                            hidden = true
                        end
                    else
                        hidden = true
                    end
                elseif detectProps and not hum then
                    -- Morphed into a prop / no living humanoid: track the model or morph prop.
                    st.isProp = true
                    local prop = st.prop
                    if char and char:IsA("Model") and char:FindFirstChildWhichIsA("BasePart") then
                        prop = char
                    elseif not prop or prop.Parent == nil then
                        if nowScan >= (st.scanAt or 0) then
                            st.scanAt = nowScan + 2
                            prop = scanProp(plr)
                            if prop then
                                st.prop = prop
                                st.propSize = nil
                                st.propPivot = nil
                                st.propCenterLocal = nil
                            end
                        end
                    end
                    if prop and prop.Parent ~= nil then
                        local pos, half = propBounds(prop, st)
                        if pos and half then
                            minX, minY, minZ = pos.X - half.X, pos.Y - half.Y, pos.Z - half.Z
                            maxX, maxY, maxZ = pos.X + half.X, pos.Y + half.Y, pos.Z + half.Z
                            st.root = (prop:IsA("BasePart") and prop) or prop.PrimaryPart or prop:FindFirstChildWhichIsA("BasePart")
                        end
                    else
                        hidden = true
                    end
                else
                    hidden = true
                end
            end

            local root = st.root
            if hidden or not root or not minX then
                if st.drawn then hideAll(st) end
            else
                local rootPos = root.Position
                local dx, dy, dz = rootPos.X - camPos.X, rootPos.Y - camPos.Y, rootPos.Z - camPos.Z
                local dist = math.sqrt(dx * dx + dy * dy + dz * dz)

                local drawn = false
                if dist <= maxDist then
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
                            local frac = 1
                            if hum then frac = math.clamp(hum.Health / math.max(1, hum.MaxHealth), 0, 1) end
                            local color = WHITE
                            if st.isProp then
                                color = PROP_COLOR
                            elseif teamColorOn and plr.Team and plr.Team.TeamColor then
                                color = plr.Team.TeamColor.Color
                            elseif healthColorOn then
                                color = healthColor(frac)
                            end
                            st.color = color
                            local r = st.r
                            local cx = bx + math.floor(bw * 0.5)

                            if showBox then
                                r.setBox(color, bx, by, bw, bh, true)
                            else
                                r.setBox(color, 0, 0, 0, 0, false)
                            end

                            if showHealth and not st.isProp then
                                r.setHealth(healthColor(frac), bx - 6, by, 3, bh, frac, true)
                            else
                                r.setHealth(color, 0, 0, 0, 0, 1, false)
                            end

                            if showName then
                                r.setName(st.name .. (st.isProp and " [prop]" or ""), cx, by - 18, color, true)
                            else
                                r.setName("", 0, 0, color, false)
                            end

                            if showDist then
                                local studs = math.floor(dist + 0.5)
                                if st.distInt ~= studs then
                                    st.distInt = studs
                                    st.distStr = studs .. " studs"
                                end
                                r.setDistance(st.distStr, cx, by + bh + 3, color, true)
                            else
                                r.setDistance("", 0, 0, color, false)
                            end

                            if showTracer then
                                r.setTracer(Vector2.new(vp.X * 0.5, vp.Y), Vector2.new(cx, by + bh), color, true)
                            else
                                r.setTracer(Vector2.new(), Vector2.new(), color, false)
                            end

                            st.stamp = frame
                            st.drawn = true
                            drawn = true
                        end
                    end
                end

                if not drawn and st.drawn then
                    hideAll(st)
                end
            end
        end
    end
end

RunService.RenderStepped:Connect(render)

Library:OnUnload(function()
    for plr in pairs(states) do
        destroyState(plr)
    end
    if frameGui then
        pcall(function() frameGui:Destroy() end)
        frameGui = nil
    end
end)
