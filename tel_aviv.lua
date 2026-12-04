task.spawn(function()
pcall(function()
    local Players = game:GetService("Players")
    local RunService = game:GetService("RunService")
    local UserInputService = game:GetService("UserInputService")
    local CoreGui = game:GetService("CoreGui")
    local LocalPlayer = Players.LocalPlayer
    local Camera = workspace.CurrentCamera

    -- Clean up previous instance + connections if re-executed
    if type(gato.__tel_cleanup) == "function" then
        pcall(gato.__tel_cleanup)
        gato.__tel_cleanup = nil
    end
    local old = CoreGui:FindFirstChild("GatoMagnetUI")
    if old then old:Destroy() end

    -- Part claim
    pcall(function()
        settings().Physics.AllowSleep = false
    end)

    local alive = true
    local connections = {}
    local function track(conn)
        table.insert(connections, conn)
        return conn
    end

    -- State
    local selectedPlayer = nil
    local pickMode = false
    local active = false
    local ctrlCursorEnabled = true
    local noclipChar = false
    local charSavedCollide = {}
    local charSavedTouch = {}
    local noclipConstraints = {}
    local currentMode = "Magnet" -- Magnet | Orbit | Tornado | Rain | Fling
    local orbitRadius = 10
    local orbitSpeed = 4

    local activeParts = {}
    local activePartList = {} -- cached for raycast exclusion
    local activeConn = nil

    -- Non-flooding SimulationRadius keeper (avoids 60Hz HTTP bridge calls)
    local unlockedSimRad, unlockedMaxSimRad = false, false
    task.spawn(function()
        if setscriptable then
            local ok1, prev1 = pcall(setscriptable, LocalPlayer, "SimulationRadius", true)
            if ok1 and prev1 == false then unlockedSimRad = true end
            local ok2, prev2 = pcall(setscriptable, LocalPlayer, "MaxSimulationRadius", true)
            if ok2 and prev2 == false then unlockedMaxSimRad = true end
        end

        local directSimRad = pcall(function()
            LocalPlayer.SimulationRadius = math.huge
            LocalPlayer.MaxSimulationRadius = math.huge
        end)

        if directSimRad then
            track(RunService.Heartbeat:Connect(function()
                if not alive then return end
                pcall(function()
                    LocalPlayer.SimulationRadius = math.huge
                    LocalPlayer.MaxSimulationRadius = math.huge
                end)
            end))
            return
        end

        -- Restore scriptable flags if capabilities still blocked direct writes
        if unlockedSimRad and setscriptable then
            pcall(setscriptable, LocalPlayer, "SimulationRadius", false)
            unlockedSimRad = false
        end
        if unlockedMaxSimRad and setscriptable then
            pcall(setscriptable, LocalPlayer, "MaxSimulationRadius", false)
            unlockedMaxSimRad = false
        end

        -- Fallback when capabilities require sethiddenproperty: set once, then refresh every 2s while active
        if sethiddenproperty then
            pcall(sethiddenproperty, LocalPlayer, "SimulationRadius", math.huge)
            pcall(sethiddenproperty, LocalPlayer, "MaxSimulationRadius", math.huge)
            while alive do
                task.wait(2)
                if not alive then break end
                if active then
                    pcall(sethiddenproperty, LocalPlayer, "SimulationRadius", math.huge)
                    pcall(sethiddenproperty, LocalPlayer, "MaxSimulationRadius", math.huge)
                end
            end
        end
    end)

    -- Character NoClip + Anti-Kill (NoCollisionConstraint against activeParts + CanTouch=false + CanCollide=false)
    local function clearNoClipConstraints()
        for _, c in ipairs(noclipConstraints) do
            if c and c.Parent then
                c:Destroy()
            end
        end
        table.clear(noclipConstraints)
    end

    local function attachNoClipToPart(part)
        if not noclipChar or not part or not part.Parent then return end
        local char = LocalPlayer.Character
        if not char then return end
        for _, desc in ipairs(char:GetDescendants()) do
            if desc:IsA("BasePart") then
                local ncc = Instance.new("NoCollisionConstraint")
                ncc.Part0 = desc
                ncc.Part1 = part
                ncc.Parent = part
                table.insert(noclipConstraints, ncc)
            end
        end
    end

    local function rebuildNoClipConstraints()
        clearNoClipConstraints()
        if not noclipChar then return end
        for _, entry in ipairs(activeParts) do
            if entry.part and entry.part.Parent then
                entry.part.CanTouch = false
                attachNoClipToPart(entry.part)
            end
        end
    end

    local function restoreCharCollisions()
        clearNoClipConstraints()
        for _, entry in ipairs(activeParts) do
            if entry.part and entry.part.Parent then
                entry.part.CanTouch = entry.oldTouch
            end
        end
        for part, oldCollide in pairs(charSavedCollide) do
            if part and part.Parent then
                part.CanCollide = oldCollide
            end
        end
        table.clear(charSavedCollide)
        for part, oldTouch in pairs(charSavedTouch) do
            if part and part.Parent then
                part.CanTouch = oldTouch
            end
        end
        table.clear(charSavedTouch)
    end

    track(LocalPlayer.CharacterAdded:Connect(function(newChar)
        table.clear(charSavedCollide)
        table.clear(charSavedTouch)
        if noclipChar then
            task.defer(function()
                if not alive or not noclipChar then return end
                newChar:WaitForChild("HumanoidRootPart", 5)
                rebuildNoClipConstraints()
            end)
        end
    end))

    track(RunService.Stepped:Connect(function()
        if not noclipChar then return end
        local char = LocalPlayer.Character
        if char then
            for _, desc in ipairs(char:GetDescendants()) do
                if desc:IsA("BasePart") then
                    if charSavedCollide[desc] == nil then
                        charSavedCollide[desc] = desc.CanCollide
                    end
                    if charSavedTouch[desc] == nil then
                        charSavedTouch[desc] = desc.CanTouch
                    end
                    desc.CanCollide = false
                    desc.CanTouch = false
                end
            end
        end
        for _, entry in ipairs(activeParts) do
            if entry.part and entry.part.Parent then
                entry.part.CanTouch = false
            end
        end
    end))

    -- Hover highlight for click-to-target
    local hoverHighlight = Instance.new("Highlight")
    hoverHighlight.FillColor = Color3.fromRGB(124, 92, 255)
    hoverHighlight.FillTransparency = 0.65
    hoverHighlight.OutlineColor = Color3.fromRGB(180, 160, 255)
    hoverHighlight.OutlineTransparency = 0
    hoverHighlight.Enabled = false
    hoverHighlight.Parent = CoreGui

    -- Helpers
    local function isCharacterPart(part)
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr.Character and part:IsDescendantOf(plr.Character) then
                return true
            end
        end
        return false
    end

    local function findPlayerByText(input)
        local q = string.lower(input or "")
        if q == "" then return nil end
        for _, plr in ipairs(Players:GetPlayers()) do
            if string.find(string.lower(plr.DisplayName), q, 1, true)
                or string.find(string.lower(plr.Name), q, 1, true) then
                return plr
            end
        end
        return nil
    end

    local function getPlayerFromMouse()
        local mouseLoc = UserInputService:GetMouseLocation()
        local ray = Camera:ViewportPointToRay(mouseLoc.X, mouseLoc.Y)
        local params = RaycastParams.new()
        params.FilterType = Enum.RaycastFilterType.Exclude
        params.FilterDescendantsInstances = LocalPlayer.Character and { LocalPlayer.Character } or {}
        local hit = workspace:Raycast(ray.Origin, ray.Direction * 1000, params)
        if not hit or not hit.Instance then return nil end

        local model = hit.Instance:FindFirstAncestorOfClass("Model")
        if model then
            local plr = Players:GetPlayerFromCharacter(model)
            if plr then return plr end
        end
        return nil
    end

    local function getCursorWorldPos()
        local mouseLoc = UserInputService:GetMouseLocation()
        local ray = Camera:ViewportPointToRay(mouseLoc.X, mouseLoc.Y)
        local params = RaycastParams.new()
        params.FilterType = Enum.RaycastFilterType.Exclude

        local exclude = table.clone(activePartList)
        if LocalPlayer.Character then
            table.insert(exclude, LocalPlayer.Character)
        end
        params.FilterDescendantsInstances = exclude

        local hit = workspace:Raycast(ray.Origin, ray.Direction * 1000, params)
        if hit then
            return hit.Position
        end
        return ray.Origin + ray.Direction * 60
    end

    local function isCtrlHeld()
        return UserInputService:IsKeyDown(Enum.KeyCode.LeftControl)
            or UserInputService:IsKeyDown(Enum.KeyCode.RightControl)
    end

    local function stopMagnet()
        active = false
        if activeConn then
            activeConn:Disconnect()
            activeConn = nil
        end
        clearNoClipConstraints()
        for _, entry in ipairs(activeParts) do
            if entry.ap and entry.ap.Parent then entry.ap:Destroy() end
            if entry.torque and entry.torque.Parent then entry.torque:Destroy() end
            if entry.att and entry.att.Parent then entry.att:Destroy() end
            if entry.part and entry.part.Parent then
                entry.part.CanCollide = entry.oldCollide
                entry.part.CanTouch = entry.oldTouch
            end
        end
        table.clear(activeParts)
        table.clear(activePartList)
    end

    -- UI Setup
    local gui = Instance.new("ScreenGui")
    gui.Name = "GatoMagnetUI"
    gui.ResetOnSpawn = false
    gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
    gui.Parent = CoreGui

    local main = Instance.new("Frame")
    main.Size = UDim2.fromOffset(300, 344)
    main.Position = UDim2.new(0.5, -150, 0.5, -172)
    main.BackgroundColor3 = Color3.fromRGB(20, 20, 25)
    main.BorderSizePixel = 0
    main.Parent = gui
    Instance.new("UICorner", main).CornerRadius = UDim.new(0, 8)
    local mainStroke = Instance.new("UIStroke", main)
    mainStroke.Color = Color3.fromRGB(45, 45, 58)
    mainStroke.Thickness = 1

    -- Header
    local header = Instance.new("Frame")
    header.Size = UDim2.new(1, 0, 0, 34)
    header.BackgroundColor3 = Color3.fromRGB(26, 26, 33)
    header.BorderSizePixel = 0
    header.Parent = main
    Instance.new("UICorner", header).CornerRadius = UDim.new(0, 8)

    local headerFix = Instance.new("Frame")
    headerFix.Size = UDim2.new(1, 0, 0, 8)
    headerFix.Position = UDim2.new(0, 0, 1, -8)
    headerFix.BackgroundColor3 = Color3.fromRGB(26, 26, 33)
    headerFix.BorderSizePixel = 0
    headerFix.Parent = header

    local title = Instance.new("TextLabel")
    title.Size = UDim2.new(1, -40, 1, 0)
    title.Position = UDim2.fromOffset(12, 0)
    title.BackgroundTransparency = 1
    title.Text = "Part Magnet"
    title.TextColor3 = Color3.fromRGB(235, 235, 245)
    title.Font = Enum.Font.GothamBold
    title.TextSize = 13
    title.TextXAlignment = Enum.TextXAlignment.Left
    title.Parent = header

    local closeBtn = Instance.new("TextButton")
    closeBtn.Size = UDim2.fromOffset(26, 26)
    closeBtn.Position = UDim2.new(1, -30, 0, 4)
    closeBtn.BackgroundTransparency = 1
    closeBtn.Text = "×"
    closeBtn.TextColor3 = Color3.fromRGB(160, 160, 175)
    closeBtn.Font = Enum.Font.GothamBold
    closeBtn.TextSize = 18
    closeBtn.Parent = header

    -- Body container
    local body = Instance.new("Frame")
    body.Size = UDim2.new(1, -24, 1, -46)
    body.Position = UDim2.fromOffset(12, 42)
    body.BackgroundTransparency = 1
    body.Parent = main

    local function makeLabel(text, y)
        local lbl = Instance.new("TextLabel")
        lbl.Size = UDim2.new(1, 0, 0, 16)
        lbl.Position = UDim2.fromOffset(0, y)
        lbl.BackgroundTransparency = 1
        lbl.Text = text
        lbl.TextColor3 = Color3.fromRGB(150, 150, 168)
        lbl.Font = Enum.Font.GothamMedium
        lbl.TextSize = 11
        lbl.TextXAlignment = Enum.TextXAlignment.Left
        lbl.Parent = body
        return lbl
    end

    -- Target Row
    makeLabel("TARGET PLAYER", 0)

    local targetBox = Instance.new("TextBox")
    targetBox.Size = UDim2.new(1, -78, 0, 30)
    targetBox.Position = UDim2.fromOffset(0, 18)
    targetBox.BackgroundColor3 = Color3.fromRGB(30, 30, 38)
    targetBox.BorderSizePixel = 0
    targetBox.PlaceholderText = "Name or click Pick..."
    targetBox.PlaceholderColor3 = Color3.fromRGB(105, 105, 122)
    targetBox.Text = ""
    targetBox.TextColor3 = Color3.fromRGB(235, 235, 245)
    targetBox.Font = Enum.Font.Gotham
    targetBox.TextSize = 12
    targetBox.ClearTextOnFocus = false
    targetBox.Parent = body
    Instance.new("UICorner", targetBox).CornerRadius = UDim.new(0, 5)
    local tbPad = Instance.new("UIPadding", targetBox)
    tbPad.PaddingLeft = UDim.new(0, 8)

    local pickBtn = Instance.new("TextButton")
    pickBtn.Size = UDim2.fromOffset(72, 30)
    pickBtn.Position = UDim2.new(1, -72, 0, 18)
    pickBtn.BackgroundColor3 = Color3.fromRGB(40, 40, 52)
    pickBtn.BorderSizePixel = 0
    pickBtn.Text = "Pick"
    pickBtn.TextColor3 = Color3.fromRGB(230, 230, 240)
    pickBtn.Font = Enum.Font.GothamBold
    pickBtn.TextSize = 12
    pickBtn.Parent = body
    Instance.new("UICorner", pickBtn).CornerRadius = UDim.new(0, 5)

    -- Mode Selector
    makeLabel("MOVEMENT MODE", 58)

    local modes = { "Magnet", "Orbit", "Tornado", "Rain", "Fling" }
    local modeButtons = {}

    local modeFrame = Instance.new("Frame")
    modeFrame.Size = UDim2.new(1, 0, 0, 56)
    modeFrame.Position = UDim2.fromOffset(0, 76)
    modeFrame.BackgroundTransparency = 1
    modeFrame.Parent = body

    local modeGrid = Instance.new("UIGridLayout", modeFrame)
    modeGrid.CellSize = UDim2.new(0.333, -4, 0, 25)
    modeGrid.CellPadding = UDim2.fromOffset(5, 5)

    local function updateModeVisuals()
        for name, btn in pairs(modeButtons) do
            if name == currentMode then
                btn.BackgroundColor3 = Color3.fromRGB(124, 92, 255)
                btn.TextColor3 = Color3.fromRGB(255, 255, 255)
            else
                btn.BackgroundColor3 = Color3.fromRGB(30, 30, 38)
                btn.TextColor3 = Color3.fromRGB(180, 180, 198)
            end
        end
    end

    for _, modeName in ipairs(modes) do
        local btn = Instance.new("TextButton")
        btn.BackgroundColor3 = Color3.fromRGB(30, 30, 38)
        btn.BorderSizePixel = 0
        btn.Text = modeName
        btn.Font = Enum.Font.GothamMedium
        btn.TextSize = 11
        btn.Parent = modeFrame
        Instance.new("UICorner", btn).CornerRadius = UDim.new(0, 5)
        btn.MouseButton1Click:Connect(function()
            currentMode = modeName
            updateModeVisuals()
        end)
        modeButtons[modeName] = btn
    end
    updateModeVisuals()

    -- Settings Row (Duration, Radius, Speed)
    makeLabel("DURATION (0 = INF) / RADIUS / SPEED", 142)

    local function makeSmallInput(placeholder, defaultVal, xScale, xOffset, wScale, wOffset)
        local box = Instance.new("TextBox")
        box.Size = UDim2.new(wScale, wOffset, 0, 28)
        box.Position = UDim2.new(xScale, xOffset, 0, 160)
        box.BackgroundColor3 = Color3.fromRGB(30, 30, 38)
        box.BorderSizePixel = 0
        box.PlaceholderText = placeholder
        box.PlaceholderColor3 = Color3.fromRGB(105, 105, 122)
        box.Text = defaultVal
        box.TextColor3 = Color3.fromRGB(235, 235, 245)
        box.Font = Enum.Font.Gotham
        box.TextSize = 12
        box.ClearTextOnFocus = false
        box.Parent = body
        Instance.new("UICorner", box).CornerRadius = UDim.new(0, 5)
        return box
    end

    local durationBox = makeSmallInput("Dur (0=inf)", "0", 0, 0, 0.333, -4)
    local radiusBox = makeSmallInput("Radius", "10", 0.333, 2, 0.333, -4)
    local speedBox = makeSmallInput("Speed", "4", 0.666, 4, 0.333, -4)

    -- Toggles Row (Ctrl Cursor + NoClip Char)
    local ctrlBtn = Instance.new("TextButton")
    ctrlBtn.Size = UDim2.new(0.5, -3, 0, 26)
    ctrlBtn.Position = UDim2.fromOffset(0, 196)
    ctrlBtn.BorderSizePixel = 0
    ctrlBtn.Font = Enum.Font.GothamMedium
    ctrlBtn.TextSize = 11
    ctrlBtn.Parent = body
    Instance.new("UICorner", ctrlBtn).CornerRadius = UDim.new(0, 5)

    local noclipBtn = Instance.new("TextButton")
    noclipBtn.Size = UDim2.new(0.5, -3, 0, 26)
    noclipBtn.Position = UDim2.new(0.5, 3, 0, 196)
    noclipBtn.BorderSizePixel = 0
    noclipBtn.Font = Enum.Font.GothamMedium
    noclipBtn.TextSize = 11
    noclipBtn.Parent = body
    Instance.new("UICorner", noclipBtn).CornerRadius = UDim.new(0, 5)

    local function updateToggleVisuals()
        if ctrlCursorEnabled then
            ctrlBtn.BackgroundColor3 = Color3.fromRGB(48, 38, 86)
            ctrlBtn.TextColor3 = Color3.fromRGB(220, 210, 255)
            ctrlBtn.Text = "Ctrl Cursor [ON]"
        else
            ctrlBtn.BackgroundColor3 = Color3.fromRGB(30, 30, 38)
            ctrlBtn.TextColor3 = Color3.fromRGB(150, 150, 168)
            ctrlBtn.Text = "Ctrl Cursor [OFF]"
        end

        if noclipChar then
            noclipBtn.BackgroundColor3 = Color3.fromRGB(48, 38, 86)
            noclipBtn.TextColor3 = Color3.fromRGB(220, 210, 255)
            noclipBtn.Text = "NoClip Char [ON]"
        else
            noclipBtn.BackgroundColor3 = Color3.fromRGB(30, 30, 38)
            noclipBtn.TextColor3 = Color3.fromRGB(150, 150, 168)
            noclipBtn.Text = "NoClip Char [OFF]"
        end
    end
    updateToggleVisuals()

    ctrlBtn.MouseButton1Click:Connect(function()
        ctrlCursorEnabled = not ctrlCursorEnabled
        updateToggleVisuals()
    end)

    noclipBtn.MouseButton1Click:Connect(function()
        noclipChar = not noclipChar
        updateToggleVisuals()
        if noclipChar then
            rebuildNoClipConstraints()
        else
            restoreCharCollisions()
        end
    end)

    -- Status Label
    local statusLabel = Instance.new("TextLabel")
    statusLabel.Size = UDim2.new(1, 0, 0, 18)
    statusLabel.Position = UDim2.fromOffset(0, 230)
    statusLabel.BackgroundTransparency = 1
    statusLabel.Text = "Idle — select a target or hold Ctrl"
    statusLabel.TextColor3 = Color3.fromRGB(130, 130, 150)
    statusLabel.Font = Enum.Font.Gotham
    statusLabel.TextSize = 11
    statusLabel.TextXAlignment = Enum.TextXAlignment.Left
    statusLabel.Parent = body

    -- Start / Stop Button
    local toggleBtn = Instance.new("TextButton")
    toggleBtn.Size = UDim2.new(1, 0, 0, 34)
    toggleBtn.Position = UDim2.fromOffset(0, 254)
    toggleBtn.BackgroundColor3 = Color3.fromRGB(124, 92, 255)
    toggleBtn.BorderSizePixel = 0
    toggleBtn.Text = "Start"
    toggleBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
    toggleBtn.Font = Enum.Font.GothamBold
    toggleBtn.TextSize = 13
    toggleBtn.Parent = body
    Instance.new("UICorner", toggleBtn).CornerRadius = UDim.new(0, 6)

    local function setRunningUI(isRunning)
        if isRunning then
            toggleBtn.Text = "Stop"
            toggleBtn.BackgroundColor3 = Color3.fromRGB(220, 68, 85)
        else
            toggleBtn.Text = "Start"
            toggleBtn.BackgroundColor3 = Color3.fromRGB(124, 92, 255)
            statusLabel.Text = selectedPlayer and ("Target: " .. selectedPlayer.Name) or "Idle — select a target or hold Ctrl"
        end
    end

    -- Pick Player Logic
    local function setPickMode(state)
        pickMode = state
        if pickMode then
            pickBtn.BackgroundColor3 = Color3.fromRGB(124, 92, 255)
            pickBtn.Text = "Click..."
            statusLabel.Text = "Click any player in the world..."
        else
            pickBtn.BackgroundColor3 = Color3.fromRGB(40, 40, 52)
            pickBtn.Text = "Pick"
            hoverHighlight.Enabled = false
            hoverHighlight.Adornee = nil
        end
    end

    pickBtn.MouseButton1Click:Connect(function()
        setPickMode(not pickMode)
    end)

    track(RunService.RenderStepped:Connect(function()
        if not pickMode then return end
        local hovered = getPlayerFromMouse()
        if hovered and hovered.Character then
            hoverHighlight.Adornee = hovered.Character
            hoverHighlight.Enabled = true
        else
            hoverHighlight.Enabled = false
            hoverHighlight.Adornee = nil
        end
    end))

    track(UserInputService.InputBegan:Connect(function(input, gameProcessed)
        if gameProcessed then return end
        if input.KeyCode == Enum.KeyCode.Insert then
            main.Visible = not main.Visible
            return
        end
        if pickMode and input.UserInputType == Enum.UserInputType.MouseButton1 then
            local clicked = getPlayerFromMouse()
            if clicked then
                selectedPlayer = clicked
                targetBox.Text = clicked.Name
                statusLabel.Text = "Target: " .. clicked.Name
                setPickMode(false)
            end
        end
    end))

    -- Start Magnet Logic
    local function startMagnet()
        if targetBox.Text ~= "" then
            selectedPlayer = findPlayerByText(targetBox.Text) or selectedPlayer
        end

        local hasPlayer = selectedPlayer and selectedPlayer.Parent ~= nil
        if not hasPlayer and not ctrlCursorEnabled then
            statusLabel.Text = "Player not found!"
            return
        end

        local initialPos = nil
        if hasPlayer then
            local char = selectedPlayer.Character
            local root = char and (char:FindFirstChild("HumanoidRootPart") or char:FindFirstChild("Head"))
            if root then initialPos = root.Position end
        end
        if not initialPos then
            initialPos = getCursorWorldPos()
        end

        stopMagnet()
        active = true
        setRunningUI(true)

        local duration = tonumber(durationBox.Text) or 0
        local count = 0

        for _, desc in ipairs(workspace:GetDescendants()) do
            if desc:IsA("BasePart") and not desc.Anchored and not isCharacterPart(desc) then
                for _, c in ipairs(desc:GetChildren()) do
                    if c:IsA("BodyMover") or c:IsA("AlignPosition") or c:IsA("Torque") then
                        c:Destroy()
                    end
                end

                local oldCollide = desc.CanCollide
                local oldTouch = desc.CanTouch
                -- desc.CanCollide = false
                if noclipChar then
                    desc.CanTouch = false
                    attachNoClipToPart(desc)
                end

                local att = Instance.new("Attachment")
                att.Parent = desc

                local ap = Instance.new("AlignPosition")
                ap.Mode = Enum.PositionAlignmentMode.OneAttachment
                ap.Attachment0 = att
                ap.MaxForce = math.huge
                ap.MaxVelocity = math.huge
                ap.Responsiveness = 200
                ap.Position = initialPos
                ap.Parent = desc

                local torque = Instance.new("Torque")
                torque.Attachment0 = att
                torque.Torque = Vector3.new(100000, 100000, 100000)
                torque.Parent = desc

                count += 1
                table.insert(activePartList, desc)
                table.insert(activeParts, {
                    part = desc,
                    att = att,
                    ap = ap,
                    torque = torque,
                    oldCollide = oldCollide,
                    oldTouch = oldTouch,
                    phase = (count * 0.7) % (math.pi * 2),
                    heightOffset = (count % 12) * 1.5,
                })
            end
        end

        local targetName = hasPlayer and selectedPlayer.Name or "Cursor (Ctrl)"
        statusLabel.Text = string.format("%s -> %s (%d parts)", currentMode, targetName, count)

        local startTime = os.clock()
        activeConn = RunService.Heartbeat:Connect(function()
            if not active then return end
            local elapsed = os.clock() - startTime
            if duration > 0 and elapsed >= duration then
                stopMagnet()
                setRunningUI(false)
                return
            end

            local basePos = nil
            if ctrlCursorEnabled and isCtrlHeld() then
                basePos = getCursorWorldPos()
            elseif selectedPlayer and selectedPlayer.Character then
                local tRoot = selectedPlayer.Character:FindFirstChild("HumanoidRootPart")
                    or selectedPlayer.Character:FindFirstChild("Head")
                if tRoot then
                    basePos = tRoot.Position
                end
            end

            if not basePos then return end

            orbitRadius = tonumber(radiusBox.Text) or 10
            orbitSpeed = tonumber(speedBox.Text) or 4

            for _, entry in ipairs(activeParts) do
                local ap = entry.ap
                if ap and ap.Parent then
                    if currentMode == "Magnet" then
                        ap.Position = basePos
                    elseif currentMode == "Orbit" then
                        local angle = elapsed * orbitSpeed + entry.phase
                        ap.Position = basePos + Vector3.new(
                            math.cos(angle) * orbitRadius,
                            math.sin(elapsed * 2 + entry.phase) * 2,
                            math.sin(angle) * orbitRadius
                        )
                    elseif currentMode == "Tornado" then
                        local h = ((elapsed * orbitSpeed * 3 + entry.heightOffset) % 24) - 2
                        local r = math.max(2, orbitRadius * (0.4 + (h / 24)))
                        local angle = elapsed * orbitSpeed * 1.8 + entry.phase + h * 0.3
                        ap.Position = basePos + Vector3.new(
                            math.cos(angle) * r,
                            h,
                            math.sin(angle) * r
                        )
                    elseif currentMode == "Rain" then
                        local cycle = (elapsed * (orbitSpeed * 0.5) + (entry.phase / (math.pi * 2))) % 1
                        if cycle < 0.5 then
                            ap.Position = basePos + Vector3.new(
                                math.cos(entry.phase) * (orbitRadius * 0.4),
                                35,
                                math.sin(entry.phase) * (orbitRadius * 0.4)
                            )
                        else
                            ap.Position = basePos + Vector3.new(0, -2, 0)
                        end
                    elseif currentMode == "Fling" then
                        local cycle = (elapsed * orbitSpeed) % 2
                        if cycle < 1 then
                            ap.Position = basePos
                        else
                            local angle = entry.phase + elapsed * 12
                            ap.Position = basePos + Vector3.new(
                                math.cos(angle) * (orbitRadius * 8),
                                40,
                                math.sin(angle) * (orbitRadius * 8)
                            )
                        end
                    end
                end
            end
        end)
    end

    toggleBtn.MouseButton1Click:Connect(function()
        if active then
            stopMagnet()
            setRunningUI(false)
        else
            startMagnet()
        end
    end)

    -- Dragging
    local dragging, dragInput, dragStart, startPos
    header.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragging = true
            dragStart = input.Position
            startPos = main.Position
            input.Changed:Connect(function()
                if input.UserInputState == Enum.UserInputState.End then
                    dragging = false
                end
            end)
        end
    end)
    header.InputChanged:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch then
            dragInput = input
        end
    end)
    track(UserInputService.InputChanged:Connect(function(input)
        if input == dragInput and dragging then
            local delta = input.Position - dragStart
            main.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + delta.X, startPos.Y.Scale, startPos.Y.Offset + delta.Y)
        end
    end))

    -- Full cleanup on close or re-exec
    local function fullCleanup()
        if not alive then return end
        alive = false
        stopMagnet()
        noclipChar = false
        restoreCharCollisions()
        setPickMode(false)
        if unlockedSimRad and setscriptable then
            task.spawn(pcall, setscriptable, LocalPlayer, "SimulationRadius", false)
            unlockedSimRad = false
        end
        if unlockedMaxSimRad and setscriptable then
            task.spawn(pcall, setscriptable, LocalPlayer, "MaxSimulationRadius", false)
            unlockedMaxSimRad = false
        end
        if hoverHighlight and hoverHighlight.Parent then
            hoverHighlight:Destroy()
        end
        for _, c in ipairs(connections) do
            if c then c:Disconnect() end
        end
        table.clear(connections)
        if gui and gui.Parent then
            gui:Destroy()
        end
    end
    gato.__tel_cleanup = fullCleanup

    closeBtn.MouseButton1Click:Connect(fullCleanup)
end)
end)
