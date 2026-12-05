-- RAEL INVENTORY DIAGNOSTIC
-- Read-only: tidak mengubah inventory, GUI game, posisi, atau state farm/convert.
-- Jalankan saat tas TERTUTUP, tekan tombol SALIN LAPORAN.
-- Buka tas, tekan tombol SALIN LAPORAN lagi.
-- Laporan dicopy ke clipboard jika executor menyediakan setclipboard.

local Players = game:GetService("Players")
local player = Players.LocalPlayer
local backpack = player:WaitForChild("Backpack")
local playerGui = player:WaitForChild("PlayerGui")

local old = playerGui:FindFirstChild("RaelInventoryDiagnostic")
if old then old:Destroy() end

local function safe(v)
    local ok, result = pcall(function() return tostring(v) end)
    return ok and result or "<error>"
end

local function collect()
    local out = {}
    local function add(s) out[#out + 1] = s end
    add("=== RAEL INVENTORY DIAGNOSTIC ===")
    add("Player: " .. player.Name)
    add("Backpack children:")
    for _, obj in ipairs(backpack:GetChildren()) do
        add("- " .. obj.ClassName .. " | " .. obj.Name)
        if obj:IsA("Tool") then
            add("  Tool Attributes:")
            for k,v in pairs(obj:GetAttributes()) do add("    " .. k .. " = " .. safe(v)) end
            for _, child in ipairs(obj:GetDescendants()) do
                if child:IsA("IntValue") or child:IsA("NumberValue") or child:IsA("StringValue") or child:IsA("BoolValue") then
                    add("    " .. child.ClassName .. " " .. child:GetFullName() .. " = " .. safe(child.Value))
                end
            end
        end
    end
    add("Character children:")
    local char = player.Character
    if char then
        for _, obj in ipairs(char:GetChildren()) do
            add("- " .. obj.ClassName .. " | " .. obj.Name)
            if obj:IsA("Tool") then
                add("  Tool Attributes:")
                for k,v in pairs(obj:GetAttributes()) do add("    " .. k .. " = " .. safe(v)) end
                for _, child in ipairs(obj:GetDescendants()) do
                    if child:IsA("IntValue") or child:IsA("NumberValue") or child:IsA("StringValue") or child:IsA("BoolValue") then
                        add("    " .. child.ClassName .. " " .. child:GetFullName() .. " = " .. safe(child.Value))
                    end
                end
            end
        end
    else
        add("<no character>")
    end
    add("Player attributes:")
    for k,v in pairs(player:GetAttributes()) do
        if k:lower():find("kotor") or k:lower():find("tas") or k:lower():find("invent") or k:lower():find("manure") or k:lower():find("krist") then
            add("- " .. k .. " = " .. safe(v))
        end
    end
    add("Player value objects:")
    for _, obj in ipairs(player:GetDescendants()) do
        if (obj:IsA("IntValue") or obj:IsA("NumberValue") or obj:IsA("StringValue"))
            and (obj.Name:lower():find("kotor") or obj.Name:lower():find("tas") or obj.Name:lower():find("invent") or obj.Name:lower():find("manure") or obj.Name:lower():find("krist")) then
            add("- " .. obj:GetFullName() .. " = " .. safe(obj.Value))
        end
    end
    add("Visible/UI text mentioning Kotoran or Kristal:")
    for _, obj in ipairs(playerGui:GetDescendants()) do
        if obj:IsA("TextLabel") or obj:IsA("TextButton") or obj:IsA("TextBox") then
            local txt = obj.Text or ""
            local low = txt:lower()
            if low:find("kotor") or low:find("krist") then
                local visible = true
                local p = obj
                while p and p ~= playerGui do
                    if p:IsA("GuiObject") and not p.Visible then visible = false end
                    if p:IsA("ScreenGui") and not p.Enabled then visible = false end
                    p = p.Parent
                end
                add("- [" .. (visible and "VISIBLE" or "HIDDEN") .. "] " .. obj:GetFullName() .. " = " .. txt)
            end
        end
    end
    return table.concat(out, "\n")
end

local gui = Instance.new("ScreenGui")
gui.Name = "RaelInventoryDiagnostic"
gui.ResetOnSpawn = false
gui.DisplayOrder = 10000
gui.Parent = playerGui

local frame = Instance.new("Frame")
frame.Size = UDim2.fromOffset(230, 76)
frame.Position = UDim2.new(0.5, -115, 0.75, 0)
frame.BackgroundColor3 = Color3.fromRGB(28,28,34)
frame.Parent = gui
Instance.new("UICorner", frame).CornerRadius = UDim.new(0,8)

local button = Instance.new("TextButton")
button.Size = UDim2.new(1,-12,0,34)
button.Position = UDim2.fromOffset(6,6)
button.Text = "SALIN LAPORAN INVENTORY"
button.TextSize = 12
button.Font = Enum.Font.GothamBold
button.TextColor3 = Color3.new(1,1,1)
button.BackgroundColor3 = Color3.fromRGB(40,110,170)
button.Parent = frame
Instance.new("UICorner", button).CornerRadius = UDim.new(0,6)

local hint = Instance.new("TextLabel")
hint.Size = UDim2.new(1,-12,0,24)
hint.Position = UDim2.fromOffset(6,44)
hint.BackgroundTransparency = 1
hint.Text = "Tekan saat tas tertutup, lalu terbuka"
hint.TextSize = 9
hint.TextColor3 = Color3.new(1,1,1)
hint.Parent = frame

button.MouseButton1Click:Connect(function()
    local report = collect()
    if typeof(setclipboard) == "function" then
        local ok = pcall(setclipboard, report)
        hint.Text = ok and "Laporan tersalin. Tempel di chat." or "Clipboard gagal. Cek executor."
    else
        hint.Text = "Executor tidak punya setclipboard."
        warn(report)
    end
end)

print("RAEL INVENTORY DIAGNOSTIC READY")
