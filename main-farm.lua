-- RAEL TRICKS | protected distribution loader
local endpoint = "https://rael-tricks-telemetry.mrifkyaliefpratama-15a.workers.dev/script/rael-tricks"

local ok, payload = pcall(function()
    return game:HttpGet(endpoint)
end)

if not ok or type(payload) ~= "string" or #payload < 100 then
    warn("[Rael Tricks] Gagal mengambil payload dari server.")
    return
end

local chunk, compileError = loadstring(payload)
if type(chunk) ~= "function" then
    warn("[Rael Tricks] Payload gagal dimuat: " .. tostring(compileError))
    return
end

local ran, runtimeError = pcall(chunk)
if not ran then
    warn("[Rael Tricks] Eksekusi gagal: " .. tostring(runtimeError))
end
