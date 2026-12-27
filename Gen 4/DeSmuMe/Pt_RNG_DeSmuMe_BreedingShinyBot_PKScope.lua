-- =============================================================================
-- PKScope + Breeding Shiny Soft-Reset Bot (Gen 4: Platin / Platinum - DeSmuME)
-- Ultra-schlanke Version: Nur das Nötigste (ohne PokeLua-RNG-Tabellen & HUD-Ballast)
--
-- Setup im Spiel:
--   1. 2 Eltern in der Pension in Trostu (Solaceon Town) abgeben.
--   2. Kurz vor dem 255.-Schritt-Check auf der vertikalen Hauptstraße speichern.
--   3. Hinweis: DAYCARE_EGG_PID_OFFSET ist in BOT_CONFIG konfigurierbar (Standard: 0x1794),
--      falls deine Platin-Version einen anderen DayCare-Offset nutzt.
--
-- Steuerung:
--   Taste '9' / 'Numpad 9' -> Breeding Shiny Bot AN / AUS
--   Taste 'H'              -> Ziel-Hunt wechseln (AUTO / Hunt 1..N)
--   Taste 'R'              -> Hunt-Liste aus PKScope neu laden
--   Taste 'X'              -> Laufachse wechseln (VERTICAL / HORIZONTAL)
-- =============================================================================

local PKSCOPE_CONFIG = {
 ENABLED = true,

 -- Standardwerte (werden automatisch aus server_session.json überschrieben)
 API_HOST = "127.0.0.1",
 API_PORT = 59123,

 -- Optionaler expliziter Pfad zur server_session.json (leer = Auto-Erkennung)
 SESSION_FILE = "",

 -- Manueller Bearer-Token Fallback (nur nötig im LAN-Modus oder ohne Session-Datei)
 AUTH_TOKEN = "",

 -- Automatischer Offline-Fallback über pkscope.exe --offline, falls PKScope Desktop geschlossen ist
 OFFLINE_CLI_FALLBACK = true,
 CLI_PATH = "", -- leer = Auto-Erkennung (z.B. C:/Portable/PKScope/bin/pkscope.exe)
 DB_DIR = "",   -- leer = Auto-Erkennung (z.B. C:/Portable/PKScope/database)

 -- Eindeutige Fenster-ID für Multi-Instance Hunting (z.B. "emu_1" .. "emu_4")
 INSTANCE_ID = "emu_1",

 -- Optionale Hunt-ID (leer = PKScope nutzt automatisch den einzigen aktiven Hunt)
 HUNT_ID = "",

 -- Optionale Dex-ID für automatisches Fangen-Sync (z.B. "dex_sinnoh")
 DEX_ID = "",

 -- Automatisierungs-Optionen
 AUTO_PAUSE_ON_SHINY = true,
 STOP_ALL_INSTANCES_ON_SHINY = true,

 -- Ziel-Spezies (National-Dex-ID, 0 = beliebig)
 TARGET_SPECIES_ID = 0,
}

local BOT_CONFIG = {
 -- Laufachse für Pensions-Breeding:
 -- "VERTICAL"   = UP/DOWN (Standard für Trostu / Solaceon Town)
 -- "HORIZONTAL" = LEFT/RIGHT
 WALK_AXIS = "VERTICAL",

 -- Wartezeiten in Frames (60 Frames ≈ 1 Sekunde)
 OVERWORLD_SETTLE_FRAMES = 45,
 WALK_LEG_FRAMES = 40,
 EGG_WAIT_FRAMES = 15,
 RESET_DELAY_FRAMES = 30,
 MAX_RANDOM_BOOT_DELAY = 120,
 MAX_PHASE_FRAMES = 1800,

 -- Wenn true, nutzt der Bot emu.reset() (sofort & zuverlässig).
 USE_HARD_RESET = true,

 -- Wenn false, wird beim Laden des Skripts KEIN automatischer Reset ausgeführt.
 RESET_ON_SCRIPT_LOAD = false,

 -- Offset der DayCare-Egg-PID relativ zu partyAddr (= read32Bit(pidPointerAddr) + 0xD094)
 -- Entspricht SaveData + 0x1834 in Platin. Beim ersten Live-Test im HUD prüfen!
 DAYCARE_EGG_PID_OFFSET = 0x1794,

 -- Mindestabstand zwischen zwei passiven Ei-Erkennungen
 DEBOUNCE_FRAMES = 45,
}

-- =============================================================================
-- PKScope Live-API Helper (Socket / exec_hidden / curl / Offline-CLI + Cache)
-- =============================================================================
local pkscopeLastStatus = "WAIT"
local pkscopeLastError = ""
local pkscopeTotalSynced = 0
local pkscopeLastSyncedPID = 0

local pkscopeHunts = {}
local pkscopeSelectedHuntIndex = 0 -- 0 = AUTO
local pkscopeCustomHuntId = ""

local function pkscopeJsonEscape(s)
 return tostring(s)
  :gsub("\\", "\\\\")
  :gsub('"', '\\"')
  :gsub("\n", "\\n")
  :gsub("\r", "\\r")
  :gsub("\t", "\\t")
end

local function pkscopeJsonEncode(tbl)
 local parts = {}
 for k, v in pairs(tbl) do
  if v ~= nil then
   local key = '"' .. pkscopeJsonEscape(k) .. '":'
   local t = type(v)
   local val
   if t == "boolean" then
    val = v and "true" or "false"
   elseif t == "number" then
    val = tostring(math.floor(v))
   else
    val = '"' .. pkscopeJsonEscape(v) .. '"'
   end
   table.insert(parts, key .. val)
  end
 end
 return "{" .. table.concat(parts, ",") .. "}"
end

local function pkscopeReadFile(path)
 if not path or path == "" then return nil end
 local f = io.open(path, "r")
 if not f then return nil end
 local content = f:read("*a")
 f:close()
 return content
end

local function pkscopeFileExists(path)
 if not path or path == "" then return false end
 local f = io.open(path, "rb")
 if not f then return false end
 f:close()
 return true
end

local function pkscopeExtractJsonString(jsonText, key)
 if not jsonText then return nil end
 return jsonText:match('"' .. key .. '"%s*:%s*"([^"]*)"')
end

local function pkscopeExtractJsonNumber(jsonText, key)
 if not jsonText then return nil end
 local n = jsonText:match('"' .. key .. '"%s*:%s*(%d+)')
 return n and tonumber(n) or nil
end

local function pkscopeParseHunts(jsonBody)
 if not jsonBody or jsonBody == "" then return {} end
 local _, arrStart = jsonBody:find('"hunts"%s*:%s*%[')
 if not arrStart then return {} end

 local activeHunts, pausedHunts = {}, {}
 local i, len = arrStart + 1, #jsonBody
 local inString, escaped, depth, objStart = false, false, 0, nil

 while i <= len do
  local ch = jsonBody:sub(i, i)
  if inString then
   if escaped then
    escaped = false
   elseif ch == "\\" then
    escaped = true
   elseif ch == '"' then
    inString = false
   end
  else
   if ch == '"' then
    inString = true
   elseif ch == "{" then
    if depth == 0 then objStart = i end
    depth = depth + 1
   elseif ch == "}" then
    if depth > 0 then
     depth = depth - 1
     if depth == 0 and objStart then
      local obj = jsonBody:sub(objStart, i)
      objStart = nil
      local id = pkscopeExtractJsonString(obj, "id") or ""
      local status = pkscopeExtractJsonString(obj, "status") or "active"
      if id ~= "" and status ~= "completed" then
       local hunt = {
        id = id,
        title = pkscopeExtractJsonString(obj, "title") or "",
        pokemonName = pkscopeExtractJsonString(obj, "pokemon_name") or "",
        game = pkscopeExtractJsonString(obj, "game") or "",
        status = status,
        encounters = pkscopeExtractJsonNumber(obj, "current_encounters") or 0,
       }
       if hunt.title == "" then
        hunt.title = hunt.pokemonName ~= "" and hunt.pokemonName or id
       end
       if status == "active" then
        table.insert(activeHunts, hunt)
       elseif status == "paused" then
        table.insert(pausedHunts, hunt)
       end
      end
     end
    end
   elseif ch == "]" and depth == 0 then
    break
   end
  end
  i = i + 1
 end

 local result = {}
 for _, h in ipairs(activeHunts) do table.insert(result, h) end
 for _, h in ipairs(pausedHunts) do table.insert(result, h) end
 return result
end

local function pkscopeCountActiveHunts()
 local c = 0
 for _, h in ipairs(pkscopeHunts) do
  if h.status == "active" then c = c + 1 end
 end
 return c
end

local function pkscopeGetActiveHuntId()
 if pkscopeSelectedHuntIndex >= 1 and pkscopeHunts[pkscopeSelectedHuntIndex] then
  return pkscopeHunts[pkscopeSelectedHuntIndex].id
 end
 if pkscopeCustomHuntId ~= "" then
  return pkscopeCustomHuntId
 end
 if PKSCOPE_CONFIG.HUNT_ID and PKSCOPE_CONFIG.HUNT_ID ~= "" then
  return PKSCOPE_CONFIG.HUNT_ID
 end
 return nil
end

local function pkscopeResolveTargetHuntId()
 local explicit = pkscopeGetActiveHuntId()
 if explicit and explicit ~= "" then return explicit end
 if pkscopeCountActiveHunts() == 1 then
  for _, h in ipairs(pkscopeHunts) do
   if h.status == "active" then return h.id end
  end
 end
 return nil
end

local function pkscopeGetShinySignalPath()
 local tmpDir = os.getenv("TEMP") or os.getenv("TMP") or "."
 local key = pkscopeResolveTargetHuntId() or "auto"
 key = tostring(key):gsub("[^%w_-]", "_")
 return tmpDir .. "\\pkscope_shiny_found_" .. key .. ".txt"
end

local function pkscopeReadShinySignal()
 local path = pkscopeGetShinySignalPath()
 local raw = pkscopeReadFile(path)
 if not raw or raw == "" then return nil end
 local epoch = tonumber(raw:match("epoch=(%d+)") or "0") or 0
 if epoch <= 0 then return nil end
 return {
  epoch = epoch,
  time = raw:match("time=([^\r\n]+)") or "",
  instance = raw:match("instance=([^\r\n]+)") or "unknown",
  species = raw:match("species=([^\r\n]+)") or "Egg",
  dex = tonumber(raw:match("dex=(%d+)") or "0") or 0,
  pid = raw:match("pid=([^\r\n]+)") or "00000000",
 }
end

local function pkscopeWriteShinySignal(speciesName, dexNumber, pid, foundTimeStr)
 if not PKSCOPE_CONFIG.STOP_ALL_INSTANCES_ON_SHINY then return false end
 local path = pkscopeGetShinySignalPath()
 local f = io.open(path, "w")
 if not f then return false end
 f:write(string.format(
  "epoch=%d\ntime=%s\ninstance=%s\nspecies=%s\ndex=%d\npid=%08X\n",
  os.time(),
  tostring(foundTimeStr or os.date("%Y-%m-%d %H:%M:%S")),
  tostring(PKSCOPE_CONFIG.INSTANCE_ID or "emu"),
  tostring(speciesName or "Egg"),
  tonumber(dexNumber) or 0,
  tonumber(pid) or 0
 ))
 f:close()
 return true
end

local function pkscopeGetSelectedHuntLabel()
 local total = #pkscopeHunts
 if pkscopeSelectedHuntIndex >= 1 and pkscopeHunts[pkscopeSelectedHuntIndex] then
  local name = pkscopeHunts[pkscopeSelectedHuntIndex].title
  if #name > 18 then name = name:sub(1, 16) .. ".." end
  return string.format("[%d/%d] %s", pkscopeSelectedHuntIndex, total, name)
 end
 if pkscopeCustomHuntId ~= "" then
  local s = #pkscopeCustomHuntId > 14 and (pkscopeCustomHuntId:sub(1, 12) .. "..") or pkscopeCustomHuntId
  return "ID:" .. s
 end
 if PKSCOPE_CONFIG.HUNT_ID and PKSCOPE_CONFIG.HUNT_ID ~= "" then
  local s = #PKSCOPE_CONFIG.HUNT_ID > 14 and (PKSCOPE_CONFIG.HUNT_ID:sub(1, 12) .. "..") or PKSCOPE_CONFIG.HUNT_ID
  return "CFG:" .. s
 end
 local activeCount = pkscopeCountActiveHunts()
 if activeCount > 1 then
  return string.format("AUTO (!%d aktiv->H)", activeCount)
 end
 return "AUTO"
end

local function pkscopeApplyHuntsList(newHunts)
 local prevId = nil
 if pkscopeSelectedHuntIndex >= 1 and pkscopeHunts[pkscopeSelectedHuntIndex] then
  prevId = pkscopeHunts[pkscopeSelectedHuntIndex].id
 elseif pkscopeCustomHuntId ~= "" then
  prevId = pkscopeCustomHuntId
 elseif PKSCOPE_CONFIG.HUNT_ID and PKSCOPE_CONFIG.HUNT_ID ~= "" then
  prevId = PKSCOPE_CONFIG.HUNT_ID
 end

 pkscopeHunts = newHunts or {}
 pkscopeSelectedHuntIndex = 0
 if prevId and prevId ~= "" then
  for idx, h in ipairs(pkscopeHunts) do
   if h.id == prevId then
    pkscopeSelectedHuntIndex = idx
    break
   end
  end
 end
end

local function pkscopeLog(msg)
 print(string.format("[PKScope:%s] %s", PKSCOPE_CONFIG.INSTANCE_ID, tostring(msg)))
end

local function pkscopePrintHunts()
 pkscopeLog(string.format("PKScope Hunts geladen (%d):", #pkscopeHunts))
 pkscopeLog("  [0] AUTO (nutzt einzelnen aktiven Hunt)")
 for idx, h in ipairs(pkscopeHunts) do
  local marker = (idx == pkscopeSelectedHuntIndex) and "*" or " "
  pkscopeLog(string.format(" %s[%d] %s | %s | %s | Enc: %d | id=%s",
   marker, idx, h.title, h.game ~= "" and h.game or "-", h.status, h.encounters, h.id))
 end
 pkscopeLog("Taste 'H': Hunt wechseln | Taste 'R': Liste neu laden | Taste 'X': Achse")
end

local function pkscopeSessionCandidates()
 local candidates = {}
 if PKSCOPE_CONFIG.SESSION_FILE and PKSCOPE_CONFIG.SESSION_FILE ~= "" then
  table.insert(candidates, PKSCOPE_CONFIG.SESSION_FILE)
 end
 local envDir = os.getenv("PKSCOPE_DB_DIR")
 if envDir and envDir ~= "" then
  table.insert(candidates, envDir .. "/.runtime/server_session.json")
 end
 table.insert(candidates, "C:/Portable/PKScope/database/.runtime/server_session.json")
 table.insert(candidates, "C:/Marvin/Projekte/Code/pkscope/database/.runtime/server_session.json")
 table.insert(candidates, "database/.runtime/server_session.json")
 table.insert(candidates, "../PKScope/database/.runtime/server_session.json")
 table.insert(candidates, "../../PKScope/database/.runtime/server_session.json")
 table.insert(candidates, "../../../PKScope/database/.runtime/server_session.json")
 return candidates
end

local pkscopeCachedHost, pkscopeCachedPort, pkscopeCachedToken, pkscopeCachedFile = nil, nil, nil, nil

local function pkscopeInvalidateSessionCache()
 pkscopeCachedHost, pkscopeCachedPort, pkscopeCachedToken, pkscopeCachedFile = nil, nil, nil, nil
end

local function pkscopeLoadSession(forceRefresh)
 if not forceRefresh and pkscopeCachedToken and pkscopeCachedToken ~= "" then
  return pkscopeCachedHost, pkscopeCachedPort, pkscopeCachedToken, pkscopeCachedFile
 end
 local token = PKSCOPE_CONFIG.AUTH_TOKEN
 local host = PKSCOPE_CONFIG.API_HOST
 local port = PKSCOPE_CONFIG.API_PORT
 for _, candidate in ipairs(pkscopeSessionCandidates()) do
  local raw = pkscopeReadFile(candidate)
  if raw then
   local foundToken = pkscopeExtractJsonString(raw, "token")
   local foundHost = pkscopeExtractJsonString(raw, "host")
   local foundPort = pkscopeExtractJsonNumber(raw, "port")
   if (not token or token == "") and foundToken then token = foundToken end
   if foundHost and foundHost ~= "" then host = foundHost end
   if foundPort then port = foundPort end
   if token and token ~= "" then
    pkscopeCachedHost, pkscopeCachedPort, pkscopeCachedToken, pkscopeCachedFile = host, port, token, candidate
    return host, port, token, candidate
   end
  end
 end
 return host, port, token, nil
end

local function pkscopeSanitizeArg(s)
 return tostring(s or ""):gsub('["\r\n&|<>^%%]', "")
end

local function pkscopeResolveCliPath()
 local candidates = {}
 if PKSCOPE_CONFIG.CLI_PATH and PKSCOPE_CONFIG.CLI_PATH ~= "" then
  table.insert(candidates, PKSCOPE_CONFIG.CLI_PATH)
 end
 table.insert(candidates, "C:/Portable/PKScope/bin/pkscope.exe")
 table.insert(candidates, "../PKScope/bin/pkscope.exe")
 table.insert(candidates, "../../PKScope/bin/pkscope.exe")
 table.insert(candidates, "../../../PKScope/bin/pkscope.exe")
 for _, candidate in ipairs(candidates) do
  if pkscopeFileExists(candidate) then return candidate end
 end
 return nil
end

local function pkscopeResolveDbDir()
 local candidates = {}
 if PKSCOPE_CONFIG.DB_DIR and PKSCOPE_CONFIG.DB_DIR ~= "" then
  table.insert(candidates, PKSCOPE_CONFIG.DB_DIR)
 end
 local envDir = os.getenv("PKSCOPE_DB_DIR")
 if envDir and envDir ~= "" then table.insert(candidates, envDir) end
 table.insert(candidates, "C:/Portable/PKScope/database")
 table.insert(candidates, "C:/Marvin/Projekte/Code/pkscope/database")
 table.insert(candidates, "database")
 table.insert(candidates, "../PKScope/database")
 table.insert(candidates, "../../PKScope/database")
 table.insert(candidates, "../../../PKScope/database")
 for _, candidate in ipairs(candidates) do
  if pkscopeFileExists(candidate .. "/user_data.sqlite") then return candidate end
 end
 return nil
end

local function pkscopeRunCli(argsStr)
 local cliPath = pkscopeResolveCliPath()
 if not cliPath then
  pkscopeLastStatus = "NO CLI"
  pkscopeLastError = "pkscope.exe nicht gefunden"
  return false, ""
 end
 local dbDir = pkscopeResolveDbDir()
 if not dbDir then
  pkscopeLastStatus = "NO DB"
  pkscopeLastError = "user_data.sqlite nicht gefunden"
  return false, ""
 end
 local cmd = string.format('""%s" --offline --db-dir "%s" %s 2>&1"', cliPath:gsub("/", "\\"), dbDir:gsub("/", "\\"), argsStr)
 local pipe = io.popen(cmd, "r")
 if not pipe then
  pkscopeLastStatus = "CLI ERR"
  pkscopeLastError = "io.popen fehlgeschlagen"
  return false, ""
 end
 local output = pipe:read("*a") or ""
 pipe:close()
 local trimmed = output:match("^%s*(.-)%s*$") or ""
 if trimmed:sub(1, 1) == "{" and not trimmed:match('"error"%s*:') then
  return true, trimmed
 end
 pkscopeLastStatus = "CLI ERR"
 pkscopeLastError = trimmed:gsub("[\r\n]+", " "):sub(1, 60)
 return false, trimmed
end

local function pkscopeCliPostFallback(path, payloadTable)
 if not PKSCOPE_CONFIG.OFFLINE_CLI_FALLBACK then return false end
 local argsStr = nil
 if path == "/api/shiny/inc" then
  local parts = { "shiny inc" }
  if payloadTable.huntId and tostring(payloadTable.huntId) ~= "" then
   table.insert(parts, string.format('--id "%s"', pkscopeSanitizeArg(payloadTable.huntId)))
  end
  if payloadTable.instanceId and tostring(payloadTable.instanceId) ~= "" then
   table.insert(parts, string.format('--instance "%s"', pkscopeSanitizeArg(payloadTable.instanceId)))
  end
  table.insert(parts, string.format("--step %d --json", math.floor(tonumber(payloadTable.step) or 1)))
  argsStr = table.concat(parts, " ")
 end
 if not argsStr then return false end
 local ok = pkscopeRunCli(argsStr)
 if ok then
  pkscopeLastStatus = "OFFLINE OK"
  pkscopeLastError = ""
  if path == "/api/shiny/inc" then pkscopeTotalSynced = pkscopeTotalSynced + 1 end
  return true
 end
 return false
end

local pkscopeCachedSocketMod = false

local function pkscopeGetSocketMod()
 if pkscopeCachedSocketMod ~= false then return pkscopeCachedSocketMod end
 local sockMod = socket
 if not (sockMod and sockMod.tcp) then
  local okReq, loaded = pcall(require, "socket")
  if okReq and type(loaded) == "table" and loaded.tcp then sockMod = loaded end
 end
 if not (sockMod and sockMod.tcp) and package and package.loadlib then
  local loader = package.loadlib("C:\\Portable\\desmume\\socket.dll", "luaopen_socket")
  if loader then
   local okLoad, loaded = pcall(loader)
   if okLoad and type(loaded) == "table" and loaded.tcp then sockMod = loaded end
  end
 end
 pkscopeCachedSocketMod = sockMod
 return sockMod
end

local function pkscopeRequest(method, path, payloadTable, isRetry)
 if not PKSCOPE_CONFIG.ENABLED then return false end
 local host, port, token = pkscopeLoadSession()
 if not token or token == "" then
  if method == "POST" and pkscopeCliPostFallback(path, payloadTable) then return true end
  pkscopeLastStatus = "NO TOKEN"
  pkscopeLastError = "server_session.json nicht gefunden"
  return false
 end

 local body = pkscopeJsonEncode(payloadTable)
 local sockMod = pkscopeGetSocketMod()
 if sockMod and sockMod.tcp then
  local sock = sockMod.tcp()
  if sock then
   if sock.settimeout then sock:settimeout(1.5) end
   local ok, err = sock:connect(host, port)
   if ok then
    local req = table.concat({
     string.format("%s %s HTTP/1.1", method, path),
     string.format("Host: %s:%d", host, port),
     "Authorization: Bearer " .. token,
     "Content-Type: application/json",
     string.format("Content-Length: %d", #body),
     "Connection: close",
     "",
     body,
    }, "\r\n")
    sock:send(req)
    local resp = sock:receive(1024)
    sock:close()
    local statusCode = resp and resp:match("HTTP/1%.[01]%s+(%d%d%d)")
    local code = statusCode and tonumber(statusCode)
    if code and code >= 200 and code < 300 then
     pkscopeLastStatus = "OK"
     pkscopeLastError = ""
     if path == "/api/shiny/inc" then pkscopeTotalSynced = pkscopeTotalSynced + 1 end
     return true
    elseif code == 401 and not isRetry then
     pkscopeInvalidateSessionCache()
     pkscopeLog("Token abgelaufen (HTTP 401) -> Lade server_session.json neu und wiederhole Request...")
     return pkscopeRequest(method, path, payloadTable, true)
    end
    pkscopeLastStatus = statusCode and ("HTTP " .. statusCode) or "ERR"
    pkscopeLastError = tostring(resp and resp:match("^[^\r\n]+") or "empty")
    return false
   else
    if sock.close then sock:close() end
    pkscopeInvalidateSessionCache()
    if method == "POST" and pkscopeCliPostFallback(path, payloadTable) then return true end
    pkscopeLastStatus = "ERR"
    pkscopeLastError = "connect: " .. tostring(err)
    return false
   end
  end
 end

 -- Transport 2: curl.exe Fallback (versteckt via exec_hidden falls verfügbar)
 local safeId = tostring(PKSCOPE_CONFIG.INSTANCE_ID):gsub("[^%w_-]", "_")
 local tmpDir = os.getenv("TEMP") or "."
 local tmpFile = tmpDir .. "\\pkscope_req_" .. safeId .. ".json"
 local f = io.open(tmpFile, "wb")
 if not f then
  pkscopeLastStatus = "TMP ERR"
  pkscopeLastError = "Temp-Datei nicht schreibbar"
  return false
 end
 f:write(body)
 f:close()

 local curlPath = pkscopeFileExists("C:\\Windows\\System32\\curl.exe") and "C:\\Windows\\System32\\curl.exe" or "curl.exe"
 local safeToken = tostring(token):gsub('["\r\n&|<>^%%]', "")
 local url = string.format("http://%s:%d%s", host, port, path)
 local output = ""
 if sockMod and sockMod.exec_hidden then
  local directCmd = string.format(
   '"%s" -s -S --connect-timeout 1 --max-time 2 -w "\n%%{http_code}" -X %s -H "Authorization: Bearer %s" -H "Content-Type: application/json" --data-binary @"%s" "%s"',
   curlPath, method, safeToken, tmpFile, url
  )
  output = sockMod.exec_hidden(directCmd) or ""
  os.remove(tmpFile)
 else
  local cmd = string.format(
   '""%s" -s -S --connect-timeout 1 --max-time 2 -w "\\n%%{http_code}" -X %s -H "Authorization: Bearer %s" -H "Content-Type: application/json" --data-binary @"%s" "%s" 2>&1"',
   curlPath, method, safeToken, tmpFile, url
  )
  local pipe = io.popen(cmd, "r")
  if pipe then
   output = pipe:read("*a") or ""
   pipe:close()
  end
  os.remove(tmpFile)
 end

 local statusStr = output:match("(%d%d%d)%s*$")
 local code = statusStr and tonumber(statusStr) or 0
 if code >= 200 and code < 300 then
  pkscopeLastStatus = "OK"
  pkscopeLastError = ""
  if path == "/api/shiny/inc" then pkscopeTotalSynced = pkscopeTotalSynced + 1 end
  return true
 elseif code == 401 and not isRetry then
  pkscopeInvalidateSessionCache()
  pkscopeLog("Token abgelaufen (HTTP 401) -> Lade server_session.json neu und wiederhole Request...")
  return pkscopeRequest(method, path, payloadTable, true)
 end
 if code == 0 then
  pkscopeInvalidateSessionCache()
  if method == "POST" and pkscopeCliPostFallback(path, payloadTable) then return true end
 end
 pkscopeLastStatus = code > 0 and ("HTTP " .. tostring(code)) or "ERR"
 pkscopeLastError = output:gsub("[\r\n]+", " "):sub(1, 60)
 return false
end

local function pkscopePost(path, payloadTable)
 return pkscopeRequest("POST", path, payloadTable)
end

local function pkscopePatch(path, payloadTable)
 return pkscopeRequest("PATCH", path, payloadTable)
end

local function pkscopePauseActiveHunt()
 if not PKSCOPE_CONFIG.ENABLED or not PKSCOPE_CONFIG.AUTO_PAUSE_ON_SHINY then return false end
 local huntId = pkscopeResolveTargetHuntId()
 if not huntId or huntId == "" then
  pkscopeLog("Hinweis: Konnte Hunt nicht automatisch pausieren (keine eindeutige Hunt-ID).")
  return false
 end
 local ok = pkscopePatch("/api/shiny/hunts/" .. huntId, { status = "paused" })
 if ok then pkscopeLog("PKScope Hunt automatisch pausiert (id=" .. huntId .. ").") end
 return ok
end

local function pkscopeGet(path, isRetry)
 if not PKSCOPE_CONFIG.ENABLED then return false, "", 0 end
 local host, port, token = pkscopeLoadSession()
 if not token or token == "" then
  if path == "/api/shiny/hunts" and PKSCOPE_CONFIG.OFFLINE_CLI_FALLBACK then
   local okCli, cliBody = pkscopeRunCli("shiny list --json")
   if okCli then pkscopeLastStatus = "OFFLINE OK"; return true, cliBody, 200 end
  end
  pkscopeLastStatus = "NO TOKEN"
  return false, "", 0
 end

 local sockMod = pkscopeGetSocketMod()
 if sockMod and sockMod.tcp then
  local sock = sockMod.tcp()
  if sock then
   if sock.settimeout then sock:settimeout(1.5) end
   local ok = sock:connect(host, port)
   if ok then
    local req = table.concat({
     string.format("GET %s HTTP/1.1", path),
     string.format("Host: %s:%d", host, port),
     "Authorization: Bearer " .. token,
     "Connection: close",
     "",
     "",
    }, "\r\n")
    sock:send(req)
    local chunks = {}
    while true do
     local chunk = sock:receive(4096)
     if not chunk or #chunk == 0 then break end
     table.insert(chunks, chunk)
    end
    sock:close()
    local raw = table.concat(chunks)
    local headerEnd = raw:find("\r\n\r\n", 1, true)
    local headers = headerEnd and raw:sub(1, headerEnd - 1) or raw
    local respBody = headerEnd and raw:sub(headerEnd + 4) or ""
    local statusCode = tonumber(headers:match("HTTP/1%.[01]%s+(%d%d%d)") or "0") or 0
    if statusCode >= 200 and statusCode < 300 then
     pkscopeLastStatus = "OK"
     pkscopeLastError = ""
     return true, respBody, statusCode
    elseif statusCode == 401 and not isRetry then
     pkscopeInvalidateSessionCache()
     return pkscopeGet(path, true)
    end
    pkscopeLastStatus = statusCode > 0 and ("HTTP " .. tostring(statusCode)) or "ERR"
    return false, respBody, statusCode
   else
    if sock.close then sock:close() end
    pkscopeInvalidateSessionCache()
   end
  end
 end

 local curlPath = pkscopeFileExists("C:\\Windows\\System32\\curl.exe") and "C:\\Windows\\System32\\curl.exe" or "curl.exe"
 local safeToken = tostring(token):gsub('["\r\n&|<>^%%]', "")
 local url = string.format("http://%s:%d%s", host, port, path)
 local output = ""
 if sockMod and sockMod.exec_hidden then
  output = sockMod.exec_hidden(string.format('"%s" -s -S --connect-timeout 1 --max-time 2 -w "\n%%{http_code}" -X GET -H "Authorization: Bearer %s" "%s"', curlPath, safeToken, url)) or ""
 else
  local pipe = io.popen(string.format('""%s" -s -S --connect-timeout 1 --max-time 2 -w "\\n%%{http_code}" -X GET -H "Authorization: Bearer %s" "%s" 2>&1"', curlPath, safeToken, url), "r")
  if pipe then
   output = pipe:read("*a") or ""
   pipe:close()
  end
 end
 local respBody, statusStr = output:match("^(.*)\r?\n(%d%d%d)%s*$")
 if not statusStr then statusStr = output:match("(%d%d%d)%s*$"); respBody = "" end
 local code = statusStr and tonumber(statusStr) or 0
 if code >= 200 and code < 300 then
  pkscopeLastStatus = "OK"
  pkscopeLastError = ""
  return true, respBody or "", code
 elseif code == 401 and not isRetry then
  pkscopeInvalidateSessionCache()
  return pkscopeGet(path, true)
 end
 if code == 0 then
  pkscopeInvalidateSessionCache()
  if path == "/api/shiny/hunts" and PKSCOPE_CONFIG.OFFLINE_CLI_FALLBACK then
   local okCli, cliBody = pkscopeRunCli("shiny list --json")
   if okCli then pkscopeLastStatus = "OFFLINE OK"; return true, cliBody, 200 end
  end
 end
 return false, respBody or "", code
end

local function pkscopeRefreshHunts()
 local ok, body, statusCode = pkscopeGet("/api/shiny/hunts")
 if not ok then
  pkscopeLog("Konnte Hunts nicht laden (HTTP " .. tostring(statusCode) .. ")")
  return false
 end
 pkscopeApplyHuntsList(pkscopeParseHunts(body))
 pkscopePrintHunts()
 return true
end

-- =============================================================================
-- Gen 4 (Platin) Minimal-RAM-Adressen & DayCare-Egg-Check
-- =============================================================================
local read32Bit = memory.readdwordunsigned
local read8Bit = memory.readbyte
local rshift = bit.rshift
local band = bit.band
local bxor = bit.bxor

if BOT_CONFIG.RESET_ON_SCRIPT_LOAD then emu.reset() end

local gameCode = read32Bit(0x2FFFE0C)
local gameVersionCode = band(gameCode, 0xFFFFFF)
local gameVersion = ""
local gameLanguageCode = rshift(gameCode, 24)
local gameLanguage = ""
local wrongGameVersion = true

if gameVersionCode == 0x414441 then
 gameVersion = "Diamond"
elseif gameVersionCode == 0x415041 then
 gameVersion = "Pearl"
elseif gameVersionCode == 0x555043 then
 gameVersion = "Platinum"
elseif gameVersionCode == 0x475049 then
 gameVersion = "SoulSilver"
elseif gameVersionCode == 0x4B5049 then
 gameVersion = "HeartGold"
end

local pidPointerAddr, currentSeedAddr, trainerIDsPointerAddr

if gameLanguageCode == 0x44 then
 gameLanguage = "GER"
 pidPointerAddr = 0x2101ECC
 currentSeedAddr = 0x21BFCB4
 trainerIDsPointerAddr = 0x21C0934
elseif gameLanguageCode == 0x45 then
 gameLanguage = "EUR/USA"
 pidPointerAddr = 0x2101D2C
 currentSeedAddr = 0x21BFB14
 trainerIDsPointerAddr = 0x21C0794
elseif gameLanguageCode == 0x46 then
 gameLanguage = "FRE"
 pidPointerAddr = 0x2101F0C
 currentSeedAddr = 0x21BFCF4
 trainerIDsPointerAddr = 0x21C0974
elseif gameLanguageCode == 0x49 then
 gameLanguage = "ITA"
 pidPointerAddr = 0x2101E8C
 currentSeedAddr = 0x21BFC74
 trainerIDsPointerAddr = 0x21C08F4
elseif gameLanguageCode == 0x4A then
 gameLanguage = "JPN"
 pidPointerAddr = 0x210112C
 currentSeedAddr = 0x21BEF14
 trainerIDsPointerAddr = 0x21BFB94
elseif gameLanguageCode == 0x4B then
 gameLanguage = "KOR"
 pidPointerAddr = 0x2102C2C
 currentSeedAddr = 0x21C0A14
 trainerIDsPointerAddr = 0x21C1694
elseif gameLanguageCode == 0x53 then
 gameLanguage = "SPA"
 pidPointerAddr = 0x2101F2C
 currentSeedAddr = 0x21BFD14
 trainerIDsPointerAddr = 0x21C0994
end

if gameVersion == "Platinum" then
 if gameLanguage ~= "" then
  wrongGameVersion = false
  pkscopeLog(string.format("Version: %s (%s)", gameVersion, gameLanguage))
 else
  pkscopeLog("Version: " .. gameVersion .. " | Unbekannte Sprache!")
 end
else
 pkscopeLog("WARN: Falsche Spielversion (" .. tostring(gameVersion) .. ")! Bitte Platin nutzen.")
end

local function getTrainerIDs()
 local ptr = trainerIDsPointerAddr and read32Bit(trainerIDsPointerAddr) or 0
 if ptr == 0 then return 0, 0 end
 local trainerIDs = read32Bit(ptr + 0x8C)
 return band(trainerIDs, 0xFFFF), rshift(trainerIDs, 16)
end

local function shinyCheck(PID)
 local trainerTID, trainerSID = getTrainerIDs()
 local lowPID = band(PID, 0xFFFF)
 local highPID = rshift(PID, 16)
 local shinyTypeValue = bxor(bxor(trainerTID, trainerSID), bxor(lowPID, highPID))
 if shinyTypeValue < 8 then
  return true, shinyTypeValue == 0 and " (Square)" or " (Star)"
 end
 return false, ""
end

local function getPartyAddr()
 local base = pidPointerAddr and read32Bit(pidPointerAddr) or 0
 if base == 0 then return 0, 0 end
 return base + 0xD094, base + 0xD090
end

local function readDayCareEggSnapshot()
 local partyAddr = getPartyAddr()
 if partyAddr == 0 then
  return false, 0, false, ""
 end
 local eggPID = read32Bit(partyAddr + (BOT_CONFIG.DAYCARE_EGG_PID_OFFSET or 0x1794))
 if eggPID == 0 or eggPID == 0xFFFFFFFF then
  return false, 0, false, ""
 end
 local isShiny, shinyType = shinyCheck(eggPID)
 return true, eggPID, isShiny, shinyType
end

-- =============================================================================
-- Breeding Shiny Soft-Reset Bot State Machine (Platin DayCare)
-- =============================================================================
local botEnabled = false
local botState = "IDLE"
local botTimer = 0
local botEncounters = 0
local prevBotKey = {}
local lastCheckedPID = 0
local pendingEggPID = 0
local sawNoEgg = false
local randomBootDelay = 0
local aSpamMod = 12
local botFrameCounter = 0
local botStartedAt = 0
local botSignalIgnoreEpoch = 0
local botShinyFoundTime = ""
local botShinyFoundInfo = ""
local botLastSeenPID = 0
local passiveLastEggPID = 0
local passiveLastCheckFrame = -999
local currentPartyCount = 0

local function resolveWalkAxisKeys()
 local raw = tostring(BOT_CONFIG.WALK_AXIS or "VERTICAL"):upper()
 if raw == "HORIZONTAL" or raw == "H" or raw == "LR" or raw == "LEFT" or raw == "RIGHT" then
  return { left = true }, { right = true }, "HORIZONTAL"
 end
 return { up = true }, { down = true }, "VERTICAL"
end

local function seedBotRng(key)
 local ptrStr = tostring({})
 local ptrVal = tonumber((ptrStr:match("0x([%x]+)") or ptrStr:match("([%x]+)$") or "0"), 16) or 0
 local curSeed = currentSeedAddr and read32Bit(currentSeedAddr) or 0
 local mouseMix = key and ((key.xmouse or 0) * 131 + (key.ymouse or 0)) or 0
 local uniqueSeed = (
  os.time() * 1103515245
  + math.floor(os.clock() * 1000000)
  + ptrVal
  + curSeed
  + botFrameCounter * 2654435761
  + mouseMix
 ) % 2147483647
 math.randomseed(uniqueSeed)
 for _ = 1, 5 do math.random() end
end

local function checkExternalShinyStop()
 if not PKSCOPE_CONFIG.STOP_ALL_INSTANCES_ON_SHINY then return false end
 if botState == "SHINY_FOUND" or botState == "OTHER_SHINY_FOUND" then return true end
 local sig = pkscopeReadShinySignal()
 if sig and sig.epoch > botSignalIgnoreEpoch and sig.epoch >= botStartedAt then
  botState = "OTHER_SHINY_FOUND"
  botTimer = 0
  botShinyFoundTime = sig.time
  botShinyFoundInfo = string.format("%s | %s | %s", sig.species, sig.instance, sig.time)
  joypad.set(1, {})
  pkscopeLog(string.format("=== SHINY VON ANDERER INSTANZ GEFUNDEN! (%s | PID: %s | %s | %s) -> BOT GESTOPPT! ===",
   sig.species, sig.pid, sig.instance, sig.time))
  return true
 end
 return false
end

local function syncEggToPKScope(eggPID, isShiny, shinyType)
 if eggPID == 0 or eggPID == pkscopeLastSyncedPID then return end
 if not isShiny and botEnabled and checkExternalShinyStop() then return end
 pkscopeLastSyncedPID = eggPID
 botLastSeenPID = eggPID

 pkscopeLog(string.format("Ei erkannt | PID: %08X -> PKScope +1", eggPID))
 local activeHuntId = pkscopeGetActiveHuntId()
 pkscopePost("/api/shiny/inc", {
  huntId = activeHuntId,
  instanceId = PKSCOPE_CONFIG.INSTANCE_ID,
  step = 1,
 })

 if isShiny then
  local foundTime = os.date("%Y-%m-%d %H:%M:%S")
  botShinyFoundTime = foundTime
  local targetSpecies = (PKSCOPE_CONFIG.TARGET_SPECIES_ID and PKSCOPE_CONFIG.TARGET_SPECIES_ID > 0) and PKSCOPE_CONFIG.TARGET_SPECIES_ID or 0
  pkscopeWriteShinySignal("Egg", targetSpecies, eggPID, foundTime)
  pkscopeLog(string.format("SHINY-EI GEFUNDEN am %s!%s - PID: %08X", foundTime, shinyType, eggPID))
  pkscopePauseActiveHunt()
 end
end

local function resetRunState()
 botState = "BOOT"
 botTimer = 0
 randomBootDelay = math.random(0, BOT_CONFIG.MAX_RANDOM_BOOT_DELAY)
 aSpamMod = math.random(10, 14)
 sawNoEgg = false
 lastCheckedPID = 0
 pendingEggPID = 0
 pkscopeLastSyncedPID = 0
end

local function runShinyBotTick()
 if wrongGameVersion then return end
 botFrameCounter = botFrameCounter + 1
 local key = input.get()

 local partyAddr, partyCountAddr = getPartyAddr()
 local partyCount = (partyCountAddr ~= 0) and read8Bit(partyCountAddr) or 0
 if partyCount > 6 then partyCount = 0 end
 currentPartyCount = partyCount

 local hasEgg, eggPID, isShiny, sType = readDayCareEggSnapshot()

 -- Taste '9': Bot AN / AUS
 if (key["9"] or key["numpad9"]) and not (prevBotKey["9"] or prevBotKey["numpad9"]) then
  botEnabled = not botEnabled
  if botEnabled then
   seedBotRng(key)
   randomBootDelay = math.random(0, BOT_CONFIG.MAX_RANDOM_BOOT_DELAY)
   aSpamMod = math.random(10, 14)
   botTimer = 0
   botStartedAt = os.time()
   local existingSig = pkscopeReadShinySignal()
   botSignalIgnoreEpoch = existingSig and existingSig.epoch or 0
   botShinyFoundTime = ""
   botShinyFoundInfo = ""
   sawNoEgg = (not hasEgg or eggPID == 0)
   lastCheckedPID = eggPID
   pendingEggPID = 0
   local curSeed = currentSeedAddr and read32Bit(currentSeedAddr) or 1
   local _, _, axisName = resolveWalkAxisKeys()
   if curSeed == 0 then
    botState = "BOOT"
   elseif partyCount == 0 then
    botState = "TITLE_SCREEN"
   else
    botState = "OVERWORLD_WALK"
   end
   pkscopeLog("Breeding Shiny Bot: GESTARTET! (Platin " .. gameLanguage .. ", Start-Phase: " .. botState .. ", Achse: " .. axisName .. ")")
  else
   botState = "IDLE"
   botTimer = 0
   pendingEggPID = 0
   joypad.set(1, {})
   pkscopeLog("Breeding Shiny Bot: GESTOPPT!")
  end
 end

 -- Taste 'H': Hunt wechseln
 if (key["H"] or key["h"]) and not (prevBotKey["H"] or prevBotKey["h"]) then
  if #pkscopeHunts == 0 then
   pkscopeRefreshHunts()
  else
   pkscopeSelectedHuntIndex = pkscopeSelectedHuntIndex + 1
   if pkscopeSelectedHuntIndex > #pkscopeHunts then pkscopeSelectedHuntIndex = 0 end
   pkscopeCustomHuntId = ""
   pkscopeLog("Aktiver Ziel-Hunt: " .. pkscopeGetSelectedHuntLabel())
  end
 end

 -- Taste 'R': Hunts neu laden
 if (key["R"] or key["r"]) and not (prevBotKey["R"] or prevBotKey["r"]) then
  pkscopeRefreshHunts()
 end

 -- Taste 'X': Laufachse umschalten
 if (key["X"] or key["x"]) and not (prevBotKey["X"] or prevBotKey["x"]) then
  local _, _, curAxis = resolveWalkAxisKeys()
  BOT_CONFIG.WALK_AXIS = (curAxis == "VERTICAL") and "HORIZONTAL" or "VERTICAL"
  pkscopeLog("Laufachse umgeschaltet auf: " .. BOT_CONFIG.WALK_AXIS)
 end
 prevBotKey = key

 -- Passives Tracking (wenn Bot AUS)
 if not botEnabled then
  if hasEgg and eggPID ~= 0 and eggPID ~= passiveLastEggPID and (botFrameCounter - passiveLastCheckFrame) >= BOT_CONFIG.DEBOUNCE_FRAMES then
   passiveLastCheckFrame = botFrameCounter
   passiveLastEggPID = eggPID
   botLastSeenPID = eggPID
  end
  return
 end

 -- Externe Shiny-Stopp-Koordination
 if botState == "OTHER_SHINY_FOUND" then
  botTimer = botTimer + 1
  joypad.set(1, {})
  if botTimer == 2 then emu.pause() end
  return
 elseif botState ~= "SHINY_FOUND" and (botFrameCounter % 60 == 0) and checkExternalShinyStop() then
  return
 end

 if not hasEgg or eggPID == 0 then
  sawNoEgg = true
 end

 local currentSeed = currentSeedAddr and read32Bit(currentSeedAddr) or 1

 if botState == "SHINY_FOUND" then
  botTimer = botTimer + 1
  joypad.set(1, {})
  if botTimer == 2 then emu.pause() end

 elseif botState == "BOOT" then
  botTimer = botTimer + 1
  joypad.set(1, {})
  if currentSeed ~= 0 then
   botState = "TITLE_SCREEN"
   botTimer = 0
  elseif botTimer > BOT_CONFIG.MAX_PHASE_FRAMES then
   pkscopeLog("Timeout in BOOT -> Sicherheits-Reset!")
   botState = "SOFT_RESET"
   botTimer = 0
  end

 elseif botState == "TITLE_SCREEN" then
  botTimer = botTimer + 1
  if partyCount >= 1 and partyCount <= 6 then
   joypad.set(1, {})
   botState = "OVERWORLD_WALK"
   botTimer = 0
  elseif botTimer > randomBootDelay then
   joypad.set(1, {A = (botTimer % aSpamMod < 5)})
  end
  if botState == "TITLE_SCREEN" and botTimer > BOT_CONFIG.MAX_PHASE_FRAMES then
   joypad.set(1, {})
   pkscopeLog("Timeout in TITLE_SCREEN -> Sicherheits-Reset!")
   botState = "SOFT_RESET"
   botTimer = 0
  end

 elseif botState == "OVERWORLD_WALK" then
  botTimer = botTimer + 1
  if sawNoEgg and hasEgg and eggPID ~= 0 and eggPID ~= lastCheckedPID then
   joypad.set(1, {})
   pendingEggPID = eggPID
   botState = "EGG_CHECK_WAIT"
   botTimer = 0
   return
  end
  if botTimer <= BOT_CONFIG.OVERWORLD_SETTLE_FRAMES then
   joypad.set(1, {})
  else
   local dir1, dir2 = resolveWalkAxisKeys()
   local leg = (BOT_CONFIG.WALK_LEG_FRAMES and BOT_CONFIG.WALK_LEG_FRAMES > 0) and BOT_CONFIG.WALK_LEG_FRAMES or 40
   local cycleLen = (leg + 4) * 2
   local cycle = (botTimer - BOT_CONFIG.OVERWORLD_SETTLE_FRAMES - 1) % cycleLen
   if cycle < leg then
    joypad.set(1, dir1)
   elseif cycle >= (leg + 4) and cycle < (leg + 4 + leg) then
    joypad.set(1, dir2)
   else
    joypad.set(1, {})
   end
  end
  if botTimer > BOT_CONFIG.MAX_PHASE_FRAMES then
   joypad.set(1, {})
   pkscopeLog(string.format("Timeout in OVERWORLD_WALK (offset=0x%X, pid=%08X) -> Sicherheits-Reset!", BOT_CONFIG.DAYCARE_EGG_PID_OFFSET or 0x1794, eggPID))
   botState = "SOFT_RESET"
   botTimer = 0
  end

 elseif botState == "EGG_CHECK_WAIT" then
  botTimer = botTimer + 1
  joypad.set(1, {})
  if not hasEgg or eggPID == 0 then
   pendingEggPID = 0
   botState = "OVERWORLD_WALK"
   botTimer = 0
  elseif eggPID ~= pendingEggPID then
   pendingEggPID = eggPID
   botTimer = 0
  elseif botTimer > BOT_CONFIG.EGG_WAIT_FRAMES then
   lastCheckedPID = eggPID
   syncEggToPKScope(eggPID, isShiny, sType)
   if isShiny then
    botState = "SHINY_FOUND"
    botTimer = 0
    if botShinyFoundTime == "" then botShinyFoundTime = os.date("%Y-%m-%d %H:%M:%S") end
    joypad.set(1, {})
    pkscopeLog("=== SHINY-EI GEFUNDEN am " .. botShinyFoundTime .. "! EMULATOR WIRD PAUSIERT! ===")
   else
    botEncounters = botEncounters + 1
    botState = "WAIT_BEFORE_RESET"
    botTimer = 0
   end
  end

 elseif botState == "WAIT_BEFORE_RESET" then
  botTimer = botTimer + 1
  joypad.set(1, {})
  if botTimer > BOT_CONFIG.RESET_DELAY_FRAMES then
   botState = "SOFT_RESET"
   botTimer = 0
  end

 elseif botState == "SOFT_RESET" then
  if BOT_CONFIG.USE_HARD_RESET then
   joypad.set(1, {})
   emu.reset()
   resetRunState()
  else
   joypad.set(1, {L = true, R = true, start = true, select = true})
   botTimer = botTimer + 1
   if botTimer > 60 then
    resetRunState()
   end
  end
 end
end

local function drawShinyBotHud()
 if wrongGameVersion then return end
 local _, _, axisName = resolveWalkAxisKeys()
 local statusLabel, statusColor
 if botState == "SHINY_FOUND" then
  statusLabel = "SHINY! " .. (botShinyFoundTime ~= "" and botShinyFoundTime:sub(12, 19) or "")
  statusColor = "green"
 elseif botState == "OTHER_SHINY_FOUND" then
  statusLabel = "STOPP (" .. (botShinyFoundTime ~= "" and botShinyFoundTime:sub(12, 19) or "anderes") .. ")"
  statusColor = "yellow"
 else
  statusLabel = botState
  statusColor = "white"
 end
 gui.box(1, 104, 244, 174, "#000000C0", "#000000C0")
 gui.text(3, 107, "Breeding Bot (9): " .. (botEnabled and "AN" or "AUS"), botEnabled and "green" or "red")
 gui.text(162, 107, gameLanguage, "yellow")
 gui.text(3, 118, "Hunt (H/R): " .. pkscopeGetSelectedHuntLabel(), pkscopeSelectedHuntIndex > 0 and "green" or "white")
 gui.text(3, 129, "Achse (X): " .. axisName .. string.format(" | Off: 0x%X", BOT_CONFIG.DAYCARE_EGG_PID_OFFSET or 0x1794))
 gui.text(3, 140, "Status: " .. statusLabel, statusColor)
 gui.text(3, 151, string.format("Eier: %d | Team: %d/6 | %s", botEncounters, currentPartyCount, pkscopeLastStatus))
 gui.text(3, 162, string.format("DayCare PID: %08X | Sync: %d", botLastSeenPID, pkscopeTotalSynced))
end

emu.registerbefore(runShinyBotTick)
gui.register(drawShinyBotHud)
pkscopeLog("PKScope Gen 4 Platin Breeding Bot geladen! '9'=Bot, 'H'=Hunt, 'R'=Neu laden, 'X'=Achse.")
pkscopeRefreshHunts()
