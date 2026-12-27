--[[
    esp.lua — universal ESP add-on for gui-library (iOS 26 liquid glass UI).
    No game-specific offsets: reads Character, Humanoid, Head, HumanoidRootPart
    and the active Camera, so it works in any Roblox place.

    Load:
        loadstring(game:HttpGet("https://raw.githubusercontent.com/kirty65/esp/main/esp.lua"))()

    Requires gui-library (fetched below from its own repo, never modified):
        https://raw.githubusercontent.com/kirty65/gui-library/main/gui_library.lua

    Perf: no per-frame GetBoundingBox scan, per-player part cache, dirty-checked
    renderer setters (Drawing properties are only written when a value actually
    changes), integer-rounded coordinates, hide pass only touches stale states.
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
    MaxDistance = 1000,
    HealthColor = false,
    TeamColor = false,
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

Visuals:AddToggle("ESP_HealthColor", { Text = "Health colouring", Default = false }):OnChanged(function(v) Cfg.HealthColor = v == true end)
Visuals:AddToggle("ESP_TeamColor", { Text = "Team colouring", Default = false }):OnChanged(function(v) Cfg.TeamColor = v == true end)

Extra:AddSlider("ESP_MaxDistance", { Text = "Max distance", Default = 1000, Min = 50, Max = 5000, Rounding = 0, Suffix = " studs" })
    :OnChanged(function(v) Cfg.MaxDistance = tonumber(v) or 1000 end)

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
    local hx, hy, hh, hfrac, hcol, hvis, hbgx, hbgy, hbgh, hbgvis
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
    local hx, hy, hw, hh, hfrac, hcol, hvis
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

local function refreshChar(st, char)
    st.char = char
    st.hum = nil
    st.head = nil
    st.root = nil
    st.topOffset = nil
    st.botOffset = nil
    if not char then return end
    local hum = char:FindFirstChildOfClass("Humanoid")
    local head = char:FindFirstChild("Head")
    local root = char:FindFirstChild("HumanoidRootPart") or char.PrimaryPart
    st.hum, st.head, st.root = hum, head, root
    if head then
        st.topOffset = Vector3.new(0, head.Size.Y * 0.5 + 0.2, 0)
    end
    if root and hum then
        st.botOffset = Vector3.new(0, root.Size.Y * 0.5 + math.max(hum.HipHeight or 0, 2), 0)
    end
end

local function ensureParts(st, char)
    local dirty = false
    if not st.hum or st.hum.Parent ~= char then
        st.hum = char:FindFirstChildOfClass("Humanoid")
        dirty = true
    end
    if not st.head or st.head.Parent ~= char then
        st.head = char:FindFirstChild("Head")
        dirty = true
    end
    if not st.root or st.root.Parent ~= char then
        st.root = char:FindFirstChild("HumanoidRootPart") or char.PrimaryPart
        dirty = true
    end
    if dirty then
        if st.head then st.topOffset = Vector3.new(0, st.head.Size.Y * 0.5 + 0.2, 0) end
        if st.root and st.hum then
            st.botOffset = Vector3.new(0, st.root.Size.Y * 0.5 + math.max(st.hum.HipHeight or 0, 2), 0)
        end
    end
end

local frame = 0
local cleared = true
local WHITE = Color3.fromRGB(255, 255, 255)

local function render()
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
    local maxDist = Cfg.MaxDistance
    local teamCheck = Cfg.TeamCheck
    local showBox, showHealth = Cfg.Box, Cfg.Health
    local showName, showDist, showTracer = Cfg.Name, Cfg.Distance, Cfg.Tracer
    local healthColorOn, teamColorOn = Cfg.HealthColor, Cfg.TeamColor

    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LocalPlayer then
            local char = plr.Character
            local st = states[plr]
            if st and st.char ~= char then
                refreshChar(st, char)
            end

            local drawn = false
            local hideNow = char == nil
            if not hideNow and teamCheck and lpTeam ~= nil and plr.Team == lpTeam then
                hideNow = true
            end

            if not hideNow then
                if not st then
                    st = { r = createRenderer(), char = nil, drawn = false, color = WHITE }
                    states[plr] = st
                    refreshChar(st, char)
                elseif st.char ~= char then
                    refreshChar(st, char)
                end

                local hum, head, root = st.hum, st.head, st.root
                if not hum or hum.Parent ~= char or not head or head.Parent ~= char or not root or root.Parent ~= char then
                    ensureParts(st, char)
                    hum, head, root = st.hum, st.head, st.root
                end

                if hum and head and root and hum.Health > 0 and st.topOffset and st.botOffset then
                    local rootPos = root.Position
                    local dx, dy, dz = rootPos.X - camPos.X, rootPos.Y - camPos.Y, rootPos.Z - camPos.Z
                    local dist = math.sqrt(dx * dx + dy * dy + dz * dz)

                    if dist <= maxDist then
                        local topWorld = head.Position + st.topOffset
                        local botWorld = rootPos - st.botOffset
                        local relTop = camCF:PointToObjectSpace(topWorld)
                        local relBot = camCF:PointToObjectSpace(botWorld)

                        if relTop.Z < 0 and relBot.Z < 0 then
                            local topPos = cam:WorldToViewportPoint(topWorld)
                            local botPos = cam:WorldToViewportPoint(botWorld)
                            local h = botPos.Y - topPos.Y
                            local w = h * 0.52
                            if h > 2 and w > 2 then
                                local minX = math.floor(topPos.X - w * 0.5 + 0.5)
                                local minY = math.floor(topPos.Y + 0.5)
                                local boxW = math.max(1, math.floor(w + 0.5))
                                local boxH = math.max(1, math.floor(h + 0.5))
                                if minX < vp.X and minX + boxW > 0 and minY < vp.Y and minY + boxH > 0 then
                                    local frac = math.clamp(hum.Health / math.max(1, hum.MaxHealth), 0, 1)
                                    local color = WHITE
                                    if teamColorOn and plr.Team and plr.Team.TeamColor then
                                        color = plr.Team.TeamColor.Color
                                    elseif healthColorOn then
                                        color = healthColor(frac)
                                    end
                                    st.color = color
                                    local r = st.r
                                    local cx = math.floor(minX + boxW * 0.5)

                                    if showBox then
                                        r.setBox(color, minX, minY, boxW, boxH, true)
                                    else
                                        r.setBox(color, 0, 0, 0, 0, false)
                                    end

                                    if showHealth then
                                        r.setHealth(healthColor(frac), minX - 6, minY, 3, boxH, frac, true)
                                    else
                                        r.setHealth(color, 0, 0, 0, 0, 1, false)
                                    end

                                    if showName then
                                        r.setName(plr.DisplayName, cx, minY - 18, color, true)
                                    else
                                        r.setName("", 0, 0, color, false)
                                    end

                                    if showDist then
                                        r.setDistance(string.format("%d studs", math.floor(dist + 0.5)), cx, minY + boxH + 3, color, true)
                                    else
                                        r.setDistance("", 0, 0, color, false)
                                    end

                                    if showTracer then
                                        r.setTracer(Vector2.new(vp.X * 0.5, vp.Y), Vector2.new(cx, minY + boxH), color, true)
                                    else
                                        r.setTracer(Vector2.new(), Vector2.new(), color, false)
                                    end

                                    st.stamp = frame
                                    st.drawn = true
                                    drawn = true
                                end
                            end
                        end
                    end
                end

                if not drawn and st.drawn then
                    hideAll(st)
                end
            else
                if st and st.drawn then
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
