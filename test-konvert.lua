--[[
    RAEL FARM + AUTO CLEAN
    Sumber acuan: Rael-Tricks/base.lua
    Fitur:
      - AUTO FARM: ambil kotoran ternak + isi pakan saat stok 0/100
      - AUTO CLEAN: membersihkan prompt "Bersihkan" di area sekitar
      - Anti-AFK aktif selama sesi script berjalan.
      - Tidak membawa Homework, pengambilan TrashBag, pembuangan sampah,
        atau sistem lain dari base.lua.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")
local PathfindingService = game:GetService("PathfindingService")
local VirtualUser = game:GetService("VirtualUser")

local player = Players.LocalPlayer
local backpack = player:WaitForChild("Backpack")
local playerGui = player:WaitForChild("PlayerGui")
local World = workspace
local env = getgenv()

-- Isolasi sesi script ini dari script Rael lain.
if env.RaelFarmCleanSession then
    env.RaelFarmCleanSession.running = false
    for _, connection in ipairs(env.RaelFarmCleanSession.connections or {}) do
        pcall(function() connection:Disconnect() end)
    end
    for _, object in ipairs(env.RaelFarmCleanSession.objects or {}) do
        pcall(function() object:Destroy() end)
    end
end

local SESSION = {
    running = true,
    connections = {},
    objects = {}
}
env.RaelFarmCleanSession = SESSION

local function alive()
    return SESSION.running and env.RaelFarmCleanSession == SESSION
end

local function connect(signal, callback)
    local connection = signal:Connect(callback)
    table.insert(SESSION.connections, connection)
    return connection
end

local function track(object)
    table.insert(SESSION.objects, object)
    return object
end

-- ANTI-AFK: cegah idle kick selama sesi script aktif.
connect(player.Idled, function()
    if not alive() then return end
    pcall(function()
        VirtualUser:CaptureController()
        VirtualUser:ClickButton2(Vector2.new(0, 0))
    end)
end)

-- Pengaturan inti diambil dari pola base.lua.
local CLEAN_RANGE = 100
local SCAN_DELAY = 0.2
local DROPPING_RETRY = 2
local FEED_RETRY = 8

local cleanEnabled = false
local farmEnabled = false
local feedEnabled = true
local convertEnabled = true
local converting = false
local CONVERT_LIMIT = 2000
local lastConvertAttempt = 0
local cleanBusy = false
local farmBusy = false
local actionBusy = false

local cleanPrompts = setmetatable({}, {__mode = "k"})
local cleanRetry = setmetatable({}, {__mode = "k"})
local droppingCooldown = setmetatable({}, {__mode = "k"})
local feedCooldown = {}
local teleportToFirstDropping = false
local statusLabel

local function setStatus(message)
    if statusLabel and statusLabel.Parent then
        statusLabel.Text = "STATUS: " .. tostring(message)
    end
end

local function getRoot()
    local character = player.Character
    return character and character:FindFirstChild("HumanoidRootPart")
end

-- ==========================================
-- DATA KANDANG
-- ==========================================

local function getCurrentKandang()
    local name = player:GetAttribute("Ternak_Kandang")
    if typeof(name) ~= "string" then return nil end
    if not name:match("^Kandang_%d+$") then return nil end
    return name
end

local function getKandangNumber()
    local name = getCurrentKandang()
    return name and name:match("Kandang_(%d+)")
end

local function getCurrentPen()
    local kandang = getCurrentKandang()
    if not kandang then return nil end
    local kawasan = World:FindFirstChild("Kawasan_Kos")
    local ternak = kawasan and kawasan:FindFirstChild("Lahan_Ternak")
    return ternak and ternak:FindFirstChild(kandang)
end

local function getDroppingFolder()
    local kandang = getCurrentKandang()
    if not kandang then return nil end
    local farm = World:FindFirstChild("TernakLokal")
    local owner = farm and farm:FindFirstChild("KotoranSaya_" .. kandang)
    return owner and owner:FindFirstChild("Kotoran")
end

local function getDroppingRoots()
    local roots, seen = {}, {}
    local function add(object)
        if object and not seen[object] then
            seen[object] = true
            table.insert(roots, object)
        end
    end
    local manureFolder = getDroppingFolder()
    add(manureFolder)
    -- Scan the owner's whole kandang container as well: special drops may be
    -- siblings of the Kotoran folder, not children of that folder.
    add(manureFolder and manureFolder.Parent)
    add(getCurrentPen())

    -- Also include sibling drop containers explicitly keyed to this kandang ID.
    local farm = World:FindFirstChild("TernakLokal")
    local kandang = getCurrentKandang()
    if farm and kandang then
        for _, child in ipairs(farm:GetChildren()) do
            if child.Name:find(kandang, 1, true) then
                add(child)
            end
        end
    end
    return roots
end

-- ==========================================
-- PROMPT / POSISI
-- ==========================================

local function isDroppingPrompt(prompt)
    if not prompt or not prompt:IsA("ProximityPrompt") then return false end
    local action = (prompt.ActionText or ""):lower()
    local object = (prompt.ObjectText or ""):lower()
    local name = (prompt.Name or ""):lower()
    local fullPath = ""
    pcall(function() fullPath = prompt:GetFullName():lower() end)

    local metadata = table.concat({action, object, name, fullPath}, " ")
    local isFarmDrop =
        metadata:find("kotoran", 1, true) ~= nil
        or metadata:find("kristal", 1, true) ~= nil
        or metadata:find("ice crystal", 1, true) ~= nil
        or metadata:find("kristales", 1, true) ~= nil

    local isPickupAction =
        action:find("ambil", 1, true) ~= nil
        or action:find("pickup", 1, true) ~= nil
        or action:find("collect", 1, true) ~= nil
        or name:find("ambil", 1, true) ~= nil
        or name:find("pickup", 1, true) ~= nil
        or name:find("collect", 1, true) ~= nil

    return isFarmDrop and isPickupAction
end

local function isCleanPrompt(prompt)
    if not prompt or not prompt:IsA("ProximityPrompt") then return false end
    local action = (prompt.ActionText or ""):lower()
    local object = (prompt.ObjectText or ""):lower()
    local name = (prompt.Name or ""):lower()
    local path = prompt:GetFullName():lower()

    -- Hindari prompt keranjang dan prompt sampah.
    if action:find("keranjang", 1, true)
        or object:find("keranjang", 1, true)
        or name:find("keranjang", 1, true)
        or path:find("keranjang", 1, true)
        or object:find("trash", 1, true)
        or name:find("trash", 1, true)
        or path:find("trashbag", 1, true) then
        return false
    end

    return action:find("bersihkan", 1, true) ~= nil
end

local function getPosition(prompt)
    if not prompt or not prompt.Parent then return nil end
    local parent = prompt.Parent

    if parent:IsA("Attachment") then
        return parent.WorldPosition
    elseif parent:IsA("BasePart") then
        return parent.Position
    end

    local model = parent:IsA("Model") and parent
        or parent:FindFirstAncestorWhichIsA("Model")
    if model then
        local part = model.PrimaryPart
            or model:FindFirstChildWhichIsA("BasePart", true)
        if part then return part.Position end
    end

    local part = parent:FindFirstChildWhichIsA("BasePart", true)
    return part and part.Position
end

local function getObjectPosition(object)
    if not object then return nil end
    if object:IsA("BasePart") then return object.Position end
    if object:IsA("Model") then
        local ok, pivot = pcall(function() return object:GetPivot() end)
        if ok then return pivot.Position end
    end
    local part = object:FindFirstChildWhichIsA("BasePart", true)
    return part and part.Position
end

local function activatePrompt(prompt)
    if not alive() or not prompt or not prompt.Parent or not prompt.Enabled then
        return false
    end

    if typeof(fireproximityprompt) == "function" then
        local ok = pcall(function() fireproximityprompt(prompt) end)
        if ok then return true end
    end

    local ok = pcall(function()
        prompt:InputHoldBegin()
        task.wait(math.max(prompt.HoldDuration, 0.2) + 0.15)
        prompt:InputHoldEnd()
    end)
    return ok
end

local function teleportNear(position, distance)
    if not alive() then return false end
    local root = getRoot()
    if not root or not position then return false end
    local target = position + Vector3.new(0, 1.5, distance or 2)
    root.CFrame = CFrame.lookAt(target, position)
    task.wait(0.35)
    return alive()
end

-- FARM menggunakan pathfinding adaptif: deteksi macet, lalu hitung ulang rute.
-- Aktifkan sprint melalui kontrol asli game (Shift / tombol Sprint UI).
local function setOriginalSprint(enabled, token)
    local keyCode = 0x10 -- LeftShift, input sprint Roblox yang umum
    if enabled then
        if typeof(keypress) == "function" and typeof(keyrelease) == "function" then
            local ok = pcall(function() keypress(keyCode) end)
            if ok then return "SHIFT" end
        end

        -- Mobile: cari tombol sprint milik game, bukan membuat kontrol baru.
        for _, object in ipairs(playerGui:GetDescendants()) do
            if object:IsA("GuiButton") then
                local name = (object.Name or ""):lower()
                local label = ""
                if object:IsA("TextButton") then label = (object.Text or ""):lower() end
                if name == "sprint" or name:find("sprint", 1, true)
                    or label == "sprint" or label:find("sprint", 1, true)
                    or name == "lari" or label == "lari" then
                    if object.Visible and object.Active and typeof(firesignal) == "function" then
                        local ok = pcall(function() firesignal(object.MouseButton1Click) end)
                        if ok then return object end
                    end
                end
            end
        end
    else
        if token == "SHIFT" and typeof(keyrelease) == "function" then
            pcall(function() keyrelease(keyCode) end)
            return true
        elseif typeof(token) == "Instance" and token.Parent
            and token:IsA("GuiButton") and typeof(firesignal) == "function" then
            pcall(function() firesignal(token.MouseButton1Click) end)
            return true
        end
    end
    return nil
end

local function pathfindToCore(position, prompt)
    if not alive() or not farmEnabled or not position then return false end

    local character = player.Character
    local humanoid = character and character:FindFirstChildOfClass("Humanoid")
    local root = getRoot()
    if not humanoid or not root then return false end

    local activationDistance = prompt and prompt.MaxActivationDistance or 10
    local arrivalDistance = math.max(2.5, math.min(activationDistance - 1, 8))
    local offsets = {
        Vector3.new(0, 0, 0),
        Vector3.new(3, 0, 0),
        Vector3.new(-3, 0, 0),
        Vector3.new(0, 0, 3),
        Vector3.new(0, 0, -3),
        Vector3.new(2.5, 0, 2.5),
        Vector3.new(-2.5, 0, 2.5),
        Vector3.new(2.5, 0, -2.5),
        Vector3.new(-2.5, 0, -2.5),
        Vector3.new(5, 0, 0),
        Vector3.new(-5, 0, 0),
        Vector3.new(0, 0, 5),
        Vector3.new(0, 0, -5)
    }

    -- Beri lebih banyak kesempatan untuk mencari jalur alternatif saat terhalang.
    for replan = 1, 10 do
        if not alive() or not farmEnabled then
            humanoid:MoveTo(root.Position)
            return false
        end

        root = getRoot()
        if not root then return false end
        if (root.Position - position).Magnitude <= arrivalDistance then
            return true
        end

        local bestPath, bestDistance
        for _, offset in ipairs(offsets) do
            local goal = position + offset
            local candidate = PathfindingService:CreatePath({
                AgentRadius = 2,
                AgentHeight = 5,
                AgentCanJump = true,
                AgentCanClimb = true,
                WaypointSpacing = 2.5
            })

            local ok = pcall(function()
                candidate:ComputeAsync(root.Position, goal)
            end)

            if ok and candidate.Status == Enum.PathStatus.Success then
                local waypoints = candidate:GetWaypoints()
                local distance = 0
                for i = 2, #waypoints do
                    distance = distance + (waypoints[i].Position - waypoints[i - 1].Position).Magnitude
                end
                if not bestDistance or distance < bestDistance then
                    bestPath = candidate
                    bestDistance = distance
                end
            end
        end

        if bestPath then
            local waypoints = bestPath:GetWaypoints()
            local blocked = false
            local activeWaypointIndex = 1
            local blockedConnection = bestPath.Blocked:Connect(function(blockedIndex)
                if blockedIndex >= activeWaypointIndex then
                    blocked = true
                end
            end)

            for index, waypoint in ipairs(waypoints) do
                activeWaypointIndex = index
                if not alive() or not farmEnabled then
                    blockedConnection:Disconnect()
                    humanoid:MoveTo(root.Position)
                    return false
                end

                root = getRoot()
                if not root then
                    blockedConnection:Disconnect()
                    return false
                end
                if (root.Position - position).Magnitude <= arrivalDistance then
                    blockedConnection:Disconnect()
                    return true
                end

                if (root.Position - waypoint.Position).Magnitude > 2.5 then
                    if waypoint.Action == Enum.PathWaypointAction.Jump then
                        humanoid.Jump = true
                    end

                    humanoid:MoveTo(waypoint.Position)
                    local lastPosition = root.Position
                    local lastProgress = os.clock()
                    local waypointStarted = os.clock()
                    local reached = false
                    local waypointTimeout = math.clamp(
                        (root.Position - waypoint.Position).Magnitude / 6 + 3,
                        4,
                        8
                    )

                    while alive() and farmEnabled
                        and os.clock() - waypointStarted < waypointTimeout
                        and os.clock() - lastProgress < 2 do
                        task.wait(0.15)
                        root = getRoot()
                        if not root then break end

                        if (root.Position - position).Magnitude <= arrivalDistance
                            or (root.Position - waypoint.Position).Magnitude <= 2.5 then
                            reached = true
                            break
                        end

                        if (root.Position - lastPosition).Magnitude >= 0.6 then
                            lastPosition = root.Position
                            lastProgress = os.clock()
                        end

                        if blocked then break end
                    end

                    if not alive() or not farmEnabled then
                        blockedConnection:Disconnect()
                        return false
                    end

                    root = getRoot()
                    if not root then
                        blockedConnection:Disconnect()
                        return false
                    end

                    if (root.Position - position).Magnitude <= arrivalDistance then
                        blockedConnection:Disconnect()
                        return true
                    end

                    if not reached and (root.Position - waypoint.Position).Magnitude > 3 then
                        blocked = true
                        break
                    end
                end
            end

            blockedConnection:Disconnect()
            root = getRoot()
            if root and (root.Position - position).Magnitude <= activationDistance then
                return true
            end
        end

        -- Hitung ulang dari posisi terbaru; jangan terpaku pada rute yang gagal.
        task.wait(0.2)
    end

    return false
end

local function pathfindTo(position, prompt)
    local sprintToken = setOriginalSprint(true)
    local ok, result = pcall(pathfindToCore, position, prompt)
    setOriginalSprint(false, sprintToken)
    if not ok then
        setStatus("PATHFIND ERROR: " .. tostring(result))
        return false
    end
    return result
end
-- ==========================================
-- AUTO CONVERT KOTORAN 2000 + KLAIM GOLD
-- ==========================================
local function findManureTools()
    local found, seen = {}, {}
    for _, container in ipairs({backpack, player.Character}) do
        if container then
            for _, object in ipairs(container:GetChildren()) do
                if object:IsA("Tool")
                    and object.Name:lower():find("kotoran", 1, true)
                    and not seen[object] then
                    seen[object] = true
                    table.insert(found, object)
                end
            end
        end
    end
    return found
end

local function parseStackNumber(value)
    if typeof(value) == "number" then
        return value >= 0 and value or nil
    end
    if typeof(value) ~= "string" then return nil end
    local digits = value:match("(%d[%d%.,]*)")
    if not digits then return nil end
    digits = digits:gsub("[^%d]", "")
    return digits ~= "" and tonumber(digits) or nil
end

local function getManureCount()
    local tools = findManureTools()
    local attributeNames = {
        "Amount", "Jumlah", "Count", "Stack", "Quantity",
        "JumlahKotoran", "Kotoran", "Total", "Value"
    }
    local valueNameMatches = {
        "jumlah", "count", "amount", "stack", "quantity", "total", "value", "kotoran"
    }
    local total = 0
    local foundAny = false

    for _, tool in ipairs(tools) do
        local bestForTool
        for _, attributeName in ipairs(attributeNames) do
            local value = parseStackNumber(tool:GetAttribute(attributeName))
            if value and (not bestForTool or value > bestForTool) then
                bestForTool = value
            end
        end

        for _, object in ipairs(tool:GetDescendants()) do
            if object:IsA("IntValue") or object:IsA("NumberValue") then
                local lowerName = object.Name:lower()
                for _, match in ipairs(valueNameMatches) do
                    if lowerName:find(match, 1, true) then
                        local value = parseStackNumber(object.Value)
                        if value and (not bestForTool or value > bestForTool) then
                            bestForTool = value
                        end
                        break
                    end
                end
            elseif object:IsA("TextLabel") or object:IsA("TextButton") then
                local lowerName = object.Name:lower()
                local lowerText = (object.Text or ""):lower()
                if lowerName:find("jumlah", 1, true)
                    or lowerName:find("count", 1, true)
                    or lowerName:find("amount", 1, true)
                    or lowerText:find("kotoran", 1, true) then
                    local value = parseStackNumber(object.Text)
                    if value and (not bestForTool or value > bestForTool) then
                        bestForTool = value
                    end
                end
            end
        end

        local fromName = parseStackNumber(tool.Name)
        if fromName and (not bestForTool or fromName > bestForTool) then
            bestForTool = fromName
        end
        local ok, tooltip = pcall(function() return tool.ToolTip end)
        if ok then
            local fromTooltip = parseStackNumber(tooltip)
            if fromTooltip and (not bestForTool or fromTooltip > bestForTool) then
                bestForTool = fromTooltip
            end
        end

        if bestForTool then
            total += bestForTool
            foundAny = true
        end
    end

    if foundAny then return total end

    -- Some versions store the stack counter on the player/backpack rather than the Tool.
    for _, container in ipairs({backpack, player}) do
        for _, attributeName in ipairs(attributeNames) do
            local value = parseStackNumber(container:GetAttribute(attributeName))
            if value and (not total or value > total) then
                total = value
                foundAny = true
            end
        end
        for _, object in ipairs(container:GetDescendants()) do
            if object:IsA("IntValue") or object:IsA("NumberValue") then
                local lowerName = object.Name:lower()
                if lowerName:find("kotoran", 1, true)
                    or lowerName:find("jumlah", 1, true)
                    or lowerName:find("count", 1, true)
                    or lowerName:find("amount", 1, true)
                    or lowerName:find("stack", 1, true) then
                    local value = parseStackNumber(object.Value)
                    if value and (not total or value > total) then
                        total = value
                        foundAny = true
                    end
                end
            end
        end
    end
    if foundAny then return total end

    -- Fallback: look for an inventory counter explicitly labelled as manure.
    for _, object in ipairs(playerGui:GetDescendants()) do
        if object:IsA("TextLabel") or object:IsA("TextButton") then
            local label = (object.Name or ""):lower()
            local content = (object.Text or ""):lower()
            if (label:find("kotoran", 1, true) or content:find("kotoran", 1, true))
                and (label:find("jumlah", 1, true)
                    or label:find("count", 1, true)
                    or label:find("amount", 1, true)
                    or content:find("%d", 1)) then
                local value = parseStackNumber(object.Text)
                if value then return value end
            end
        end
    end
end

local function isManureFull()
    local count = getManureCount()
    return count ~= nil and count >= CONVERT_LIMIT
end

-- Baca jumlah item dari Tool inventory; kristal es ikut memenuhi ambang 2.000.
local function getInventoryStackCount(matchNames)
    local total, foundAny = 0, false
    local containers = {backpack, player.Character}
    for _, container in ipairs(containers) do
        if container then
            for _, tool in ipairs(container:GetChildren()) do
                if tool:IsA("Tool") then
                    local toolName = (tool.Name or ""):lower()
                    local matched = false
                    for _, name in ipairs(matchNames) do
                        if toolName:find(name, 1, true) then
                            matched = true
                            break
                        end
                    end
                    if matched then
                        local best = parseStackNumber(tool.Name)
                        for _, attributeName in ipairs({
                            "Amount", "Jumlah", "Count", "Stack", "Quantity",
                            "JumlahKotoran", "Kotoran", "Total", "Value"
                        }) do
                            local value = parseStackNumber(tool:GetAttribute(attributeName))
                            if value and (not best or value > best) then best = value end
                        end
                        for _, object in ipairs(tool:GetDescendants()) do
                            if object:IsA("IntValue") or object:IsA("NumberValue") then
                                local lowerName = object.Name:lower()
                                if lowerName:find("jumlah",1,true) or lowerName:find("count",1,true)
                                    or lowerName:find("amount",1,true) or lowerName:find("stack",1,true)
                                    or lowerName:find("quantity",1,true) or lowerName:find("value",1,true) then
                                    local value = parseStackNumber(object.Value)
                                    if value and (not best or value > best) then best = value end
                                end
                            end
                        end
                        if best then total += best; foundAny = true
                        else total += 1; foundAny = true end
                    end
                end
            end
        end
    end
    if foundAny then return total end

    -- Inventory hotbar may expose stack text (for example "Kristal Es x16").
    for _, object in ipairs(playerGui:GetDescendants()) do
        if object:IsA("TextLabel") or object:IsA("TextButton") then
            local text = (object.Text or ""):lower()
            local label = (object.Name or ""):lower()
            for _, name in ipairs(matchNames) do
                if text:find(name,1,true) or label:find(name,1,true) then
                    local value = parseStackNumber(text)
                    if value then return value end
                end
            end
        end
    end
    return nil
end

local function getConvertTotal()
    local manure = getManureCount()
    if manure == nil then return nil end
    local ice = getInventoryStackCount({"kristal es", "kristales", "ice crystal"}) or 0
    return manure + ice
end

local function getConvertReadiness()
    local manure = getManureCount()
    local ice = getInventoryStackCount({"kristal es", "kristales", "ice crystal"})
    if manure == nil then
        return false, "JUMLAH KOTORAN INVENTORY TIDAK TERBACA"
    end
    ice = ice or 0
    local combinedBag = manure + ice
    if combinedBag < CONVERT_LIMIT then
        return false, "MENUNGGU TOTAL TAS " .. tostring(combinedBag) .. "/" .. CONVERT_LIMIT
    end

    -- Server juga menjumlah muatan traktor; cek atribut hanya jika tersedia.
    local tractor = tonumber(player:GetAttribute("Traktor_Muatan"))
    if tractor == nil then
        local tractorValue = player:FindFirstChild("Traktor_Muatan", true)
        if tractorValue and (tractorValue:IsA("IntValue") or tractorValue:IsA("NumberValue")) then
            tractor = tonumber(tractorValue.Value)
        end
    end
    if tractor and tractor ~= 0 then
        return false, "MUATAN TRAKTOR HARUS KOSONG"
    end

    -- Konversi tidak bergantung pada tren BursaGold: stabil, turun, atau naik tetap diproses.
    return true, "SIAP - TOTAL TAS " .. tostring(combinedBag)
end

local function getConvertUI()
    local gui = playerGui:FindFirstChild("ConvertUI")
    if not gui then
        for _, candidate in ipairs(playerGui:GetChildren()) do
            if candidate:IsA("ScreenGui") then
                local hasMasuk = candidate:FindFirstChild("MasukBtn", true)
                local hasKlaim = candidate:FindFirstChild("KlaimBtn", true)
                if hasMasuk and hasKlaim then
                    gui = candidate
                    break
                end
            end
        end
    end
    if not gui then return nil end

    -- Prioritaskan hierarki UI V18.3 yang sudah terbukti.
    local panel = gui:FindFirstChild("PanelConvert")
    local content = panel and panel:FindFirstChild("Content")
    if not content then
        panel = gui:FindFirstChild("PanelConvert", true)
        content = panel and panel:FindFirstChild("Content", true)
    end
    if not content then
        for _, object in ipairs(gui:GetDescendants()) do
            if object:FindFirstChild("MasukBtn") and object:FindFirstChild("KlaimBtn") then
                content = object
                panel = object.Parent
                break
            end
        end
    end
    if not content then return nil end

    local function findGuiButton(root, name)
        local object = root and root:FindFirstChild(name, true)
        return object and object:IsA("GuiButton") and object or nil
    end
    local function findTextObject(root, name)
        local object = root and root:FindFirstChild(name, true)
        if object and (object:IsA("TextLabel") or object:IsA("TextButton") or object:IsA("TextBox")) then
            return object
        end
        return nil
    end

    local process = content:FindFirstChild("Proses", true)
    local goldSlot = process and process:FindFirstChild("SlotGold", true)
    local gold = findTextObject(goldSlot, "Jumlah")
    return {
        masuk = findGuiButton(content, "MasukBtn"),
        klaim = findGuiButton(content, "KlaimBtn"),
        status = findTextObject(content, "StatusLbl"),
        gold = gold,
        panel = panel
    }
end

local function getGuiObjectText(object)
    if not object then return "" end
    if object:IsA("TextLabel") or object:IsA("TextButton") or object:IsA("TextBox") then
        return tostring(object.Text or "")
    end
    local label = object:FindFirstChildWhichIsA("TextLabel", true)
        or object:FindFirstChildWhichIsA("TextButton", true)
        or object:FindFirstChildWhichIsA("TextBox", true)
    return label and tostring(label.Text or "") or ""
end

local function clickConvertButton(button)
    if not button or not button.Parent or not button:IsA("GuiButton") then
        return false
    end
    if not button.Visible or not button.Active then return false end

    -- UI game ini mengikat aksi tombol melalui MouseButton1Click.
    -- Jangan mendahulukan Activated: event itu bisa terpanggil tanpa
    -- menjalankan handler transaksi yang dipakai game.
    if typeof(firesignal) == "function" then
        local okMouse = pcall(function()
            firesignal(button.MouseButton1Click)
        end)
        if okMouse then return true end

        local okActivated = pcall(function()
            firesignal(button.Activated)
        end)
        if okActivated then return true end
    end

    local ok = pcall(function() button:Activate() end)
    return ok
end

local function getNearestConvertPrompt()
    local root = getRoot()
    if not root then return nil end

    -- Struktur yang sudah terbukti bekerja di V18.3:
    -- workspace.MsinConvert > ConvertPrompt.
    local folder = World:FindFirstChild("MsinConvert")
    if folder then
        local nearest, shortest
        for _, object in ipairs(folder:GetDescendants()) do
            if object:IsA("ProximityPrompt")
                and object.Name == "ConvertPrompt"
                and object.Enabled then
                local position = getPosition(object)
                if position then
                    local distance = (root.Position - position).Magnitude
                    if not shortest or distance < shortest then
                        nearest, shortest = object, distance
                    end
                end
            end
        end
        if nearest then return nearest end
    end

    -- Fallback untuk variasi nama mesin.
    local best, bestDistance
    for _, object in ipairs(World:GetDescendants()) do
        if object:IsA("ProximityPrompt") and object.Enabled then
            local name = (object.Name or ""):lower()
            local action = (object.ActionText or ""):lower()
            local target = (object.ObjectText or ""):lower()
            local path = ""
            pcall(function() path = object:GetFullName():lower() end)
            local metadata = table.concat({name, action, target, path}, " ")
            local isConvert = metadata:find("convert", 1, true) ~= nil
                or metadata:find("konversi", 1, true) ~= nil
                or metadata:find("mesin emas", 1, true) ~= nil
            if isConvert then
                local position = getPosition(object)
                if position then
                    local distance = (root.Position - position).Magnitude
                    if not bestDistance or distance < bestDistance then
                        best, bestDistance = object, distance
                    end
                end
            end
        end
    end
    return best
end
local function readGold(ui)
    local attribute = tonumber(player:GetAttribute("Gold_Mesin"))
    if attribute then return attribute end

    local valueObject = player:FindFirstChild("Gold_Mesin", true)
    if valueObject and (valueObject:IsA("IntValue") or valueObject:IsA("NumberValue")) then
        return tonumber(valueObject.Value) or 0
    end

    if not ui or not ui.gold then return 0 end
    local raw = tostring(ui.gold.Text or ""):gsub(",", ".")
    return tonumber(raw:match("[%d%.]+")) or 0
end

local function getConvertRemote(remoteName)
    local nk = ReplicatedStorage:FindFirstChild("NKSystem")
    local packages = nk and nk:FindFirstChild("Packages")
    local knit = packages and packages:FindFirstChild("Knit")
    local services = knit and knit:FindFirstChild("Services")
    local service = services and services:FindFirstChild("ConvertService")
    local rf = service and service:FindFirstChild("RF")
    local remote = rf and rf:FindFirstChild(remoteName)
    if remote and remote:IsA("RemoteFunction") then return remote end
    return nil
end

local function invokeConvertRemote(remoteName)
    local remote = getConvertRemote(remoteName)
    if not remote then return false, "REMOTE_" .. remoteName .. "_TIDAK_DITEMUKAN" end

    local ok, result = pcall(function()
        return remote:InvokeServer()
    end)
    if not ok then return false, tostring(result) end
    return true, result
end
local function closeConvertMachine(panel)
    if not panel then return end
    for _, o in ipairs(panel:GetDescendants()) do
        if o:IsA("GuiButton") then
            local n=o.Name:lower()
            if n=="x" or n:find("close",1,true) or n:find("exit",1,true) or n:find("tutup",1,true) then clickConvertButton(o); return end
        end
    end
end
local function runAutoConvert()
    if converting or not alive() or not convertEnabled
        or os.clock() - lastConvertAttempt < 10 then
        return false
    end

    lastConvertAttempt = os.clock()
    converting = true
    actionBusy = true

    local function finish(message)
        converting = false
        actionBusy = false
        if alive() then setStatus(message) end
    end

    local ready, reason = getConvertReadiness()
    if not ready then
        finish(reason)
        return false
    end

    local initialTotal = getConvertTotal()
    setStatus("TOTAL TAS " .. tostring(initialTotal or "?") .. " - MENUJU MESIN")

    -- Reuse panel yang sedang terbuka; buka hanya jika belum ada.
    local ui = getConvertUI()
    if not (ui and ui.masuk and ui.klaim) then
        local prompt = getNearestConvertPrompt()
        if not prompt then
            finish("MESIN CONVERT TIDAK DITEMUKAN")
            return false
        end

        local position = getPosition(prompt)
        if not position or not teleportNear(position, 2) then
            finish("GAGAL MENUJU MESIN")
            return false
        end
        if not alive() or not convertEnabled then
            finish("CONVERT DIBATALKAN")
            return false
        end

        if not activatePrompt(prompt) then
            finish("GAGAL MEMBUKA MESIN")
            return false
        end

        local openedAt = os.clock()
        repeat
            task.wait(0.25)
            if not alive() or not convertEnabled then
                finish("CONVERT DIBATALKAN")
                return false
            end
            ui = getConvertUI()
        until (ui and ui.masuk and ui.klaim) or os.clock() - openedAt > 12
    end

    if not ui or not ui.masuk or not ui.klaim then
        finish("UI CONVERT TIDAK TERDETEKSI")
        return false
    end

    local stillReady, latestReason = getConvertReadiness()
    if not stillReady then
        finish(latestReason)
        return false
    end

    -- Simpan baseline sebelum transaksi. Tombol Klaim yang aktif dari saldo
    -- lama tidak boleh dianggap sebagai bukti bahwa Masukkan berhasil.
    local beforeTotal = getConvertTotal()
    local beforeGold = readGold(ui)

    setStatus("MASUKKAN KOTORAN - MENUNGGU KONFIRMASI SERVER")
    local remoteOK, remoteResult = invokeConvertRemote("Masukkan")

    if not remoteOK then
        -- Fallback UI hanya bila RemoteFunction tidak tersedia/gagal dipanggil.
        -- Event yang terpanggil tetap belum dianggap transaksi berhasil.
        if not clickConvertButton(ui.masuk) then
            finish("MASUKKAN GAGAL: " .. tostring(remoteResult))
            return false
        end
    end

    -- Server mengakumulasi Gold_Mesin setelah Masukkan. Konfirmasi hanya dari
    -- saldo mesin bertambah atau isi tas benar-benar berkurang.
    local deposited = false
    local lastGold = beforeGold
    local verifyStarted = os.clock()
    while alive() and convertEnabled and os.clock() - verifyStarted < 20 do
        task.wait(0.25)
        ui = getConvertUI() or ui
        local currentGold = readGold(ui)
        local currentTotal = getConvertTotal()

        if currentGold > beforeGold
            or (beforeTotal and currentTotal and currentTotal < beforeTotal) then
            deposited = true
            lastGold = currentGold
            break
        end
    end

    if not alive() or not convertEnabled then
        finish("CONVERT DIBATALKAN")
        return false
    end

    if not deposited then
        finish("MASUKKAN TIDAK TERKONFIRMASI - KLAIM DITAHAN")
        return false
    end

    -- Pastikan ada saldo yang bisa diklaim; jangan menekan Klaim hanya karena
    -- tombol aktif atau teksnya berubah.
    if lastGold <= beforeGold and readGold(ui) <= beforeGold then
        finish("SALDO MESIN BELUM BERTAMBAH - KLAIM DITAHAN")
        return false
    end

    setStatus("SETORAN TERVERIFIKASI - KLAIM GOLD")
    local claimOK, claimResult = invokeConvertRemote("Klaim")
    if not claimOK then
        ui = getConvertUI() or ui
        if not clickConvertButton(ui and ui.klaim) then
            finish("SETORAN MASUK, KLAIM GAGAL: " .. tostring(claimResult))
            return false
        end
    end

    local claimStarted = os.clock()
    while alive() and convertEnabled and os.clock() - claimStarted < 15 do
        task.wait(0.25)
        local currentTotal = getConvertTotal()
        local currentGold = readGold(getConvertUI() or ui)
        if (beforeTotal and currentTotal and currentTotal < beforeTotal)
            or currentGold < lastGold then
            closeConvertMachine((getConvertUI() or ui).panel)
            finish("CONVERT BERHASIL - SETORAN & KLAIM TERVERIFIKASI")
            return true
        end
    end

    finish("SETORAN MASUK - STATUS KLAIM BELUM TERKONFIRMASI")
    return false
end
-- AUTO CONVERT berjalan independen dari AUTO FARM.
task.spawn(function()
    while alive() do
        task.wait(0.5)
        if not convertEnabled or converting or actionBusy then
            continue
        end

        local ready, reason = getConvertReadiness()
        if ready then
            runAutoConvert()
        elseif reason ~= "DATA STOK BELUM TERBACA" then
            setStatus(reason)
        end
    end
end)

-- ==========================================
-- AUTO CLEAN: HANYA PROMPT BERSIHKAN
-- Tidak mengambil TrashBag dan tidak membuang sampah.
-- ==========================================

local function registerPrompt(object)
    if object:IsA("ProximityPrompt") and isCleanPrompt(object) then
        cleanPrompts[object] = true
    end
end

for _, object in ipairs(World:GetDescendants()) do
    registerPrompt(object)
end

connect(World.DescendantAdded, function(object)
    if alive() then registerPrompt(object) end
end)

local function getNearestClean(root)
    local nearest, nearestDistance
    local now = os.clock()

    for prompt in pairs(cleanPrompts) do
        if prompt.Parent and prompt.Enabled and isCleanPrompt(prompt) then
            local last = cleanRetry[prompt]
            if not last or now - last >= 1 then
                local position = getPosition(prompt)
                if position then
                    local distance = (root.Position - position).Magnitude
                    if distance <= CLEAN_RANGE
                        and (not nearestDistance or distance < nearestDistance) then
                        nearest = prompt
                        nearestDistance = distance
                    end
                end
            end
        end
    end

    return nearest
end

task.spawn(function()
    while alive() do
        task.wait(SCAN_DELAY)

        if not cleanEnabled or cleanBusy or actionBusy then
            continue
        end

        local root = getRoot()
        if not root then continue end

        local prompt = getNearestClean(root)
        if prompt and cleanEnabled and not actionBusy then
            cleanBusy = true
            actionBusy = true
            cleanRetry[prompt] = os.clock()

            setStatus("AUTO CLEAN: MEMBERSIHKAN")
            activatePrompt(prompt)

            task.wait(0.15)
            actionBusy = false
            cleanBusy = false
        end
    end
end)

-- ==========================================
-- AUTO FARM: KOTORAN TERNAK
-- ==========================================

local function findNextDropping()
    local roots = getDroppingRoots()
    if #roots == 0 then return nil, nil, false, false end

    local root = getRoot()
    if not root then return nil, nil, true, false end

    local now = os.clock()
    local nearest, nearestPosition
    local nearestDistance = math.huge
    local hasDroppings = false
    local hasReady = false
    local seen = {}

    for _, scanRoot in ipairs(roots) do
        for _, object in ipairs(scanRoot:GetDescendants()) do
            if object:IsA("ProximityPrompt")
                and not seen[object]
                and isDroppingPrompt(object)
                and object.Enabled then

                seen[object] = true
                hasDroppings = true
                local position = getPosition(object)
                if position then
                    local distance = (root.Position - position).Magnitude
                    local last = droppingCooldown[object]
                    local ready = not last or now - last >= DROPPING_RETRY
                    if ready then
                        hasReady = true
                        if distance < nearestDistance then
                            nearest = object
                            nearestPosition = position
                            nearestDistance = distance
                        end
                    end
                end
            end
        end
    end

    return nearest, nearestPosition, true, hasDroppings, hasReady
end

-- ==========================================
-- AUTO FEED: HANYA SAAT STOK 0/100
-- ==========================================

local function findCabai()
    local character = player.Character

    local function search(container)
        if not container then return nil end
        for _, tool in ipairs(container:GetChildren()) do
            local name = tool.Name:lower()
            if tool:IsA("Tool")
                and name:find("cabai", 1, true)
                and not name:find("bibit", 1, true) then
                return tool
            end
        end
    end

    return search(character) or search(backpack)
end

local function equipCabai()
    local tool = findCabai()
    local character = player.Character
    local humanoid = character and character:FindFirstChildOfClass("Humanoid")
    if not tool or not humanoid then return false end

    if tool.Parent ~= character then
        humanoid:EquipTool(tool)
        task.wait(0.6)
    end

    return tool.Parent == character
end

local function getStock(feeder)
    if not feeder then return nil end

    for _, object in ipairs(feeder:GetDescendants()) do
        if object:IsA("TextLabel") or object:IsA("TextButton") then
            local text = (object.Text or ""):lower()
            local name = object.Name:lower()
            if text:find("pakan", 1, true) or name:find("pakan", 1, true) then
                local amount = text:match("(%d+)%s*/%s*100")
                if amount then return tonumber(amount) end
            end
        end
    end

    for _, object in ipairs(feeder:GetDescendants()) do
        if object:IsA("TextLabel") or object:IsA("TextButton") then
            local amount = (object.Text or ""):match("(%d+)%s*/%s*100")
            if amount then return tonumber(amount) end
        end
    end

    return nil
end

local function findFeedPrompt(feeder)
    if not feeder then return nil end
    local direct = feeder:FindFirstChild("IsiPakanPrompt", true)
    if direct and direct:IsA("ProximityPrompt") then return direct end

    for _, object in ipairs(feeder:GetDescendants()) do
        if object:IsA("ProximityPrompt") then
            local action = (object.ActionText or ""):lower()
            local target = (object.ObjectText or ""):lower()
            local name = object.Name:lower()
            if action:find("isi", 1, true)
                or target:find("pakan", 1, true)
                or name:find("isi", 1, true)
                or name:find("pakan", 1, true) then
                return object
            end
        end
    end
end

local function getFeeders()
    local result = {}
    local kandang = getCurrentKandang()
    if not kandang then return result end

    local pen = getCurrentPen()
    if pen then
        for _, name in ipairs({"Palung_1", "Palung_2"}) do
            local feeder = pen:FindFirstChild(name, true)
            if feeder then
                table.insert(result, {name = name, object = feeder})
            end
        end
    end

    local number = getKandangNumber()
    local farm = World:FindFirstChild("TernakLokal")
    if farm and number then
        for _, name in ipairs({
            "Palung_Kandang_" .. number .. "_1",
            "Palung_Kandang_" .. number .. "_2"
        }) do
            local feeder = farm:FindFirstChild(name, true)
            if feeder then
                local exists = false
                for _, entry in ipairs(result) do
                    if entry.object == feeder then exists = true break end
                end
                if not exists then
                    table.insert(result, {name = name, object = feeder})
                end
            end
        end
    end

    return result
end

local function feedOne()
    if not feedEnabled then return end
    local feeders = getFeeders()
    if #feeders == 0 then
        setStatus("PALUNG TIDAK DITEMUKAN")
        return
    end

    local foundZero = false
    for _, entry in ipairs(feeders) do
        if not alive() or not farmEnabled then return end

        local stock = getStock(entry.object)
        if stock == 0 then
            foundZero = true
            local last = feedCooldown[entry.name]
            if last and os.clock() - last < FEED_RETRY then
                continue
            end

            if not equipCabai() then
                setStatus("CABAI TIDAK DITEMUKAN")
                return
            end

            local prompt = findFeedPrompt(entry.object)
            if not prompt or not prompt.Enabled then
                feedCooldown[entry.name] = os.clock()
                setStatus(entry.name .. ": PROMPT ISI TIDAK SIAP")
                continue
            end

            local position = getPosition(prompt) or getObjectPosition(entry.object)
            if not position then
                setStatus(entry.name .. ": POSISI PALUNG GAGAL")
                continue
            end

            setStatus(entry.name .. ": TELEPORT KE PALUNG")
            if not teleportNear(position, 2) then
                feedCooldown[entry.name] = os.clock()
                setStatus(entry.name .. ": TELEPORT KE PALUNG GAGAL")
                continue
            end
            if not alive() or not farmEnabled then return end

            setStatus(entry.name .. ": MENGISI PAKAN")
            if activatePrompt(prompt) then
                local started = os.clock()
                local newStock = getStock(entry.object)
                while alive() and farmEnabled and os.clock() - started < 6 do
                    task.wait(0.25)
                    newStock = getStock(entry.object)
                    if newStock ~= nil and newStock > 0 then break end
                end

                if newStock ~= nil and newStock > 0 then
                    feedCooldown[entry.name] = nil
                    teleportToFirstDropping = true
                    setStatus(entry.name .. ": PAKAN " .. newStock .. "/100")
                else
                    feedCooldown[entry.name] = os.clock()
                    setStatus(entry.name .. ": PENGISIAN BELUM BERHASIL")
                end
            else
                feedCooldown[entry.name] = os.clock()
                setStatus(entry.name .. ": INTERAKSI GAGAL")
            end
        end
    end

    if not foundZero then
        setStatus("PAKAN BELUM 0/100")
    end
end

task.spawn(function()
    local emptyScans = 0

    while alive() do
        task.wait(0.35)

        if not farmEnabled or farmBusy or actionBusy then
            continue
        end

        -- Hentikan pickup ketika gabungan kotoran + kristal es sudah mencapai 2.000.
        local convertTotal = getConvertTotal()
        if convertTotal and convertTotal >= CONVERT_LIMIT then
            setStatus("FARM JEDA - TOTAL TAS " .. tostring(convertTotal) .. "/" .. CONVERT_LIMIT)
            continue
        end

        if not getCurrentKandang() then
            setStatus("FARM: MEMBACA DATA KANDANG")
            continue
        end

        local roots = getDroppingRoots()
        if #roots == 0 then
            emptyScans += 1
            if emptyScans >= 3 then
                actionBusy = true
                farmBusy = true
                setStatus("AREA TERNAK TIDAK DITEMUKAN - CEK PAKAN")
                feedOne()
                farmBusy = false
                actionBusy = false
                emptyScans = 0
            end
            continue
        end

        local prompt, position, scanReady, hasDroppings, hasReady =
            findNextDropping()

        if not scanReady then
            emptyScans += 1
            if emptyScans >= 3 then
                actionBusy = true
                farmBusy = true
                setStatus("SCAN KOTORAN GAGAL - CEK PAKAN")
                feedOne()
                farmBusy = false
                actionBusy = false
                emptyScans = 0
            end
            continue
        end

        if hasDroppings and hasReady and prompt and position then
            emptyScans = 0
            farmBusy = true
            actionBusy = true
            setStatus("FARM: MENUJU KOTORAN TERNAK")

            local reachedDropping = false
            if teleportToFirstDropping then
                -- Satu kali teleport setelah pakan berhasil; kotoran berikutnya tetap pathfinding.
                teleportToFirstDropping = false
                setStatus("FARM: TELEPORT PERTAMA KE KOTORAN")
                reachedDropping = teleportNear(position, 2)
            else
                reachedDropping = pathfindTo(position, prompt)
            end

            if reachedDropping and alive() and farmEnabled then
                local activated = activatePrompt(prompt)
                if activated then
                    setStatus("FARM: MENGAMBIL KOTORAN")
                    local started = os.clock()
                    local collected = false

                    while alive() and farmEnabled and os.clock() - started < 4 do
                        task.wait(0.15)
                        if not prompt.Parent or not prompt.Enabled then
                            collected = true
                            break
                        end
                    end

                    if collected then
                        droppingCooldown[prompt] = nil
                        setStatus("FARM: KOTORAN TERAMBIL")
                    else
                        droppingCooldown[prompt] = os.clock()
                        setStatus("FARM: KOTORAN BELUM TERAMBIL")
                    end
                else
                    droppingCooldown[prompt] = os.clock()
                    setStatus("FARM: INTERAKSI KOTORAN GAGAL")
                end
            else
                droppingCooldown[prompt] = os.clock()
            end

            actionBusy = false
            farmBusy = false
            continue
        end

        if hasDroppings and not hasReady then
            setStatus("FARM: KOTORAN MENUNGGU COOLDOWN")
            continue
        end

        emptyScans += 1
        if emptyScans >= 3 then
            farmBusy = true
            actionBusy = true
            setStatus("FARM: KOTORAN HABIS - CEK PAKAN")
            feedOne()
            actionBusy = false
            farmBusy = false
            emptyScans = 0
        end
    end
end)

-- ==========================================
-- GUI
-- ==========================================

local oldGui = playerGui:FindFirstChild("RaelFarmClean")
if oldGui then oldGui:Destroy() end

local gui = track(Instance.new("ScreenGui"))
gui.Name = "RaelFarmClean"
gui.ResetOnSpawn = false
gui.DisplayOrder = 999
gui.Parent = playerGui

local frame = Instance.new("Frame")
frame.Size = UDim2.fromOffset(210, 151)
frame.Position = UDim2.new(1, -225, 0, 110)
frame.BackgroundColor3 = Color3.fromRGB(25, 25, 30)
frame.BorderSizePixel = 0
frame.Active = true
frame.Parent = gui
Instance.new("UICorner", frame).CornerRadius = UDim.new(0, 8)

local title = Instance.new("TextLabel")
title.Size = UDim2.new(1, -64, 0, 22)
title.Position = UDim2.fromOffset(7, 0)
title.BackgroundTransparency = 1
title.Text = "RAEL FARM + CLEAN | AFK ON"
title.TextColor3 = Color3.new(1, 1, 1)
title.TextSize = 11
title.Font = Enum.Font.GothamBold
title.TextXAlignment = Enum.TextXAlignment.Left
title.Parent = frame

local minimize = Instance.new("TextButton")
minimize.Size = UDim2.fromOffset(25, 19)
minimize.Position = UDim2.new(1, -29, 0, 2)
minimize.BackgroundColor3 = Color3.fromRGB(65, 65, 75)
minimize.Text = "-"
minimize.TextColor3 = Color3.new(1, 1, 1)
minimize.Font = Enum.Font.GothamBold
minimize.TextSize = 15
minimize.Parent = frame
Instance.new("UICorner", minimize).CornerRadius = UDim.new(0, 5)

local stopButton = Instance.new("TextButton")
stopButton.Name = "StopAllButton"
stopButton.Size = UDim2.fromOffset(25, 19)
stopButton.Position = UDim2.new(1, -58, 0, 2)
stopButton.BackgroundColor3 = Color3.fromRGB(155, 40, 48)
stopButton.Text = "X"
stopButton.TextColor3 = Color3.new(1, 1, 1)
stopButton.Font = Enum.Font.GothamBold
stopButton.TextSize = 12
stopButton.Parent = frame
Instance.new("UICorner", stopButton).CornerRadius = UDim.new(0, 5)

local mini = Instance.new("TextButton")
mini.Name = "RaelFarmMini"
mini.Size = UDim2.fromOffset(42, 42)
mini.Position = UDim2.new(1, -55, 0, 110)
mini.BackgroundColor3 = Color3.fromRGB(35, 100, 65)
mini.Text = "RF"
mini.TextColor3 = Color3.new(1, 1, 1)
mini.TextSize = 15
mini.Font = Enum.Font.GothamBold
mini.Visible = false
mini.Active = true
mini.Parent = gui
Instance.new("UICorner", mini).CornerRadius = UDim.new(1, 0)

local function makeButton(name, text, x, color)
    local button = Instance.new("TextButton")
    button.Name = name
    button.Size = UDim2.fromOffset(96, 29)
    button.Position = UDim2.fromOffset(x, 28)
    button.BackgroundColor3 = color
    button.TextColor3 = Color3.new(1, 1, 1)
    button.TextSize = 10
    button.Font = Enum.Font.GothamBold
    button.Text = text
    button.Parent = frame
    Instance.new("UICorner", button).CornerRadius = UDim.new(0, 6)
    return button
end

local cleanButton = makeButton("CleanButton", "CLEAN: OFF", 6, Color3.fromRGB(150, 45, 45))
local farmButton = makeButton("FarmButton", "FARM: OFF", 108, Color3.fromRGB(35, 100, 65))
local feedButton = makeButton("FeedButton", "FEED: ON", 6, Color3.fromRGB(35, 145, 70))
local convertButton = makeButton("ConvertButton", "CONVERT: ON", 108, Color3.fromRGB(35, 145, 70))
feedButton.Position = UDim2.fromOffset(6, 62)
convertButton.Position = UDim2.fromOffset(108, 62)

statusLabel = Instance.new("TextLabel")
statusLabel.Size = UDim2.new(1, -12, 0, 37)
statusLabel.Position = UDim2.fromOffset(6, 101)
statusLabel.BackgroundTransparency = 1
statusLabel.Text = "STATUS: READY"
statusLabel.TextColor3 = Color3.fromRGB(255, 220, 120)
statusLabel.TextSize = 9
statusLabel.Font = Enum.Font.Gotham
statusLabel.TextXAlignment = Enum.TextXAlignment.Left
statusLabel.TextYAlignment = Enum.TextYAlignment.Center
statusLabel.TextWrapped = true
statusLabel.Parent = frame

local function updateButtons()
    cleanButton.Text = cleanEnabled and "CLEAN: ON" or "CLEAN: OFF"
    cleanButton.BackgroundColor3 = cleanEnabled
        and Color3.fromRGB(35, 145, 70) or Color3.fromRGB(150, 45, 45)

    farmButton.Text = farmEnabled and "FARM: ON" or "FARM: OFF"
    farmButton.BackgroundColor3 = farmEnabled
        and Color3.fromRGB(35, 145, 70) or Color3.fromRGB(35, 100, 65)
    feedButton.Text = feedEnabled and "FEED: ON" or "FEED: OFF"
    feedButton.BackgroundColor3 = feedEnabled and Color3.fromRGB(35, 145, 70) or Color3.fromRGB(150, 45, 45)
    convertButton.Text = convertEnabled and "CONVERT: ON" or "CONVERT: OFF"
    convertButton.BackgroundColor3 = convertEnabled and Color3.fromRGB(35, 145, 70) or Color3.fromRGB(150, 45, 45)
end

connect(cleanButton.MouseButton1Click, function()
    if not alive() then return end
    cleanEnabled = not cleanEnabled
    updateButtons()
    setStatus(cleanEnabled and "AUTO CLEAN AKTIF" or "AUTO CLEAN NONAKTIF")
end)

connect(farmButton.MouseButton1Click, function()
    if not alive() then return end
    farmEnabled = not farmEnabled
    updateButtons()
    setStatus(farmEnabled and "AUTO FARM AKTIF" or "AUTO FARM NONAKTIF")
end)

connect(feedButton.MouseButton1Click, function()
    if not alive() then return end
    feedEnabled = not feedEnabled
    updateButtons()
    setStatus(feedEnabled and "AUTO FEED AKTIF" or "AUTO FEED NONAKTIF")
end)

connect(convertButton.MouseButton1Click, function()
    if not alive() then return end
    convertEnabled = not convertEnabled
    updateButtons()
    setStatus(convertEnabled and "AUTO CONVERT AKTIF" or "AUTO CONVERT NONAKTIF")
end)

connect(stopButton.MouseButton1Click, function()
    if not alive() then return end
    SESSION.running = false
    cleanEnabled, farmEnabled, feedEnabled, convertEnabled = false, false, false, false
    converting, actionBusy = false, false
    for _, connection in ipairs(SESSION.connections) do pcall(function() connection:Disconnect() end) end
    table.clear(SESSION.connections)
    for _, object in ipairs(SESSION.objects) do pcall(function() object:Destroy() end) end
    table.clear(SESSION.objects)
end)

connect(minimize.MouseButton1Click, function()
    frame.Visible = false
    mini.Visible = true
end)

connect(mini.MouseButton1Click, function()
    mini.Visible = false
    frame.Visible = true
end)

-- Drag support untuk layar sentuh dan mouse.
local function makeDraggable(object)
    local dragging = false
    local dragInput, dragStart, startPosition

    connect(object.InputBegan, function(input)
        if input.UserInputType == Enum.UserInputType.Touch
            or input.UserInputType == Enum.UserInputType.MouseButton1 then
            dragging = true
            dragStart = input.Position
            startPosition = object.Position
            dragInput = input

            connect(input.Changed, function()
                if input.UserInputState == Enum.UserInputState.End then
                    dragging = false
                end
            end)
        end
    end)

    connect(UserInputService.InputChanged, function(input)
        if dragging and (
            input.UserInputType == Enum.UserInputType.Touch
            or input.UserInputType == Enum.UserInputType.MouseMovement
        ) then
            local delta = input.Position - dragStart
            object.Position = UDim2.new(
                startPosition.X.Scale, startPosition.X.Offset + delta.X,
                startPosition.Y.Scale, startPosition.Y.Offset + delta.Y
            )
        end
    end)
end

makeDraggable(frame)
makeDraggable(mini)

connect(gui.Destroying, function()
    if env.RaelFarmCleanSession == SESSION then
        SESSION.running = false
    end
end)

updateButtons()
setStatus("READY - FARM & CLEAN OFF")