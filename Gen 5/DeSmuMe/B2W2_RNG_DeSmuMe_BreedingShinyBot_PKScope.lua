-- =============================================================================
-- PKScope + Breeding Shiny Soft-Reset Bot (Gen 5: Schwarz 2 / Weiß 2 - DeSmuME)
-- Ultra-schlanke Version: Nur das Nötigste (ohne PokeLua-RNG-Tabellen & HUD-Ballast)
--
-- Setup im Spiel:
--   1. Auf Route 3 direkt vor dem Pensionsleiter speichern, SOBALD er ein Ei hat.
--   2. Mindestens 1 freier Platz im Team (max. 5/6 Pokémon beim Speichern).
--   3. Funktioniert vollautomatisch mit Masuda-Methode & Schillerpin!
--
-- Steuerung:
--   Taste '9' / 'Numpad 9' -> Breeding Shiny Bot AN / AUS
--   Taste 'H'              -> Ziel-Hunt wechseln (AUTO / Hunt 1..N)
--   Taste 'R'              -> Hunt-Liste aus PKScope neu laden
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

 -- Optionale Dex-ID für automatisches Fangen-Sync (z.B. "dex_unova")
 DEX_ID = "",

 -- Automatisierungs-Optionen
 AUTO_PAUSE_ON_SHINY = true,
 STOP_ALL_INSTANCES_ON_SHINY = true,

 -- Ziel-Spezies (National-Dex-ID, 0 = beliebig)
 TARGET_SPECIES_ID = 0,
}

local BOT_CONFIG = {
 -- Wartezeiten in Frames (60 Frames ≈ 1 Sekunde)
 EGG_WAIT_FRAMES = 30,
 RESET_DELAY_FRAMES = 30,
 MAX_RANDOM_BOOT_DELAY = 120,
 MAX_PHASE_FRAMES = 1800,

 -- Wenn true, nutzt der Bot emu.reset() (sofort & zuverlässig).
 USE_HARD_RESET = true,

 -- Wenn false, wird beim Laden des Skripts KEIN automatischer Reset ausgeführt.
 RESET_ON_SCRIPT_LOAD = false,

 -- C-Gear-Popup nach dem Reset überspringen (Standard: false)
 SKIP_CGEAR = false,
 CGEAR_SKIP_FRAMES = 220,

 -- Mindestabstand zwischen zwei passiven Ei-Erkennungen (manuelle Resets)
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
 pkscopeLog("Taste 'H': Hunt wechseln | Taste 'R': Liste neu laden")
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
-- Gen 5 (Schwarz 2 / Weiß 2) Minimal-RAM-Adressen & Entschlüsselung
-- =============================================================================
local read32Bit = memory.readdwordunsigned
local read16Bit = memory.readword
local read8Bit = memory.readbyte
local rshift = bit.rshift
local lshift = bit.lshift
local band = bit.band
local bxor = bit.bxor

if BOT_CONFIG.RESET_ON_SCRIPT_LOAD then emu.reset() end

local gameCode = read32Bit(0x2FFFE0C)
local gameVersionCode = band(rshift(gameCode, 16), 0xFF)
local gameVersion = ""
local gameLanguageCode = rshift(gameCode, 24)
local gameLanguage = ""
local wrongGameVersion = true

if gameVersionCode == 0x41 then
 gameVersion = "White"
elseif gameVersionCode == 0x42 then
 gameVersion = "Black"
elseif gameVersionCode == 0x44 then
 gameVersion = "White 2"
elseif gameVersionCode == 0x45 then
 gameVersion = "Black 2"
end

local function getGameAddrOffset(offset)
 return gameVersion == "White 2" and offset or 0
end

local currentSeedAddr, partySlotsCounterAddr, partyAddr, trainerIDsAddr

if gameLanguageCode == 0x44 then
 gameLanguage = "GER"
 currentSeedAddr = 0x21FFB58 + getGameAddrOffset(0x20)
 partySlotsCounterAddr = 0x221E328 + getGameAddrOffset(0x20)
 partyAddr = 0x221E32C + getGameAddrOffset(0x20)
 trainerIDsAddr = 0x221E938 + getGameAddrOffset(0x20)
elseif gameLanguageCode == 0x46 then
 gameLanguage = "FRE"
 currentSeedAddr = 0x21FFC38 + getGameAddrOffset(0x20)
 partySlotsCounterAddr = 0x221E408 + getGameAddrOffset(0x20)
 partyAddr = 0x221E40C + getGameAddrOffset(0x20)
 trainerIDsAddr = 0x221EA18 + getGameAddrOffset(0x20)
elseif gameLanguageCode == 0x49 then
 gameLanguage = "ITA"
 currentSeedAddr = 0x21FFB18 + getGameAddrOffset(0x40)
 partySlotsCounterAddr = 0x221E2E8 + getGameAddrOffset(0x40)
 partyAddr = 0x221E2EC + getGameAddrOffset(0x40)
 trainerIDsAddr = 0x221E8F8 + getGameAddrOffset(0x40)
elseif gameLanguageCode == 0x4A then
 gameLanguage = "JPN"
 currentSeedAddr = 0x21FF5B8 + getGameAddrOffset(0x20)
 partySlotsCounterAddr = 0x221DD88 + getGameAddrOffset(0x20)
 partyAddr = 0x221DD8C + getGameAddrOffset(0x20)
 trainerIDsAddr = 0x221E398 + getGameAddrOffset(0x20)
elseif gameLanguageCode == 0x4B then
 gameLanguage = "KOR"
 currentSeedAddr = 0x2200358 + getGameAddrOffset(0x20)
 partySlotsCounterAddr = 0x221EB28 + getGameAddrOffset(0x20)
 partyAddr = 0x221EB2C + getGameAddrOffset(0x20)
 trainerIDsAddr = 0x221F138 + getGameAddrOffset(0x20)
elseif gameLanguageCode == 0x4F then
 gameLanguage = "USA"
 currentSeedAddr = 0x21FFC18 + getGameAddrOffset(0x40)
 partySlotsCounterAddr = 0x221E3E8 + getGameAddrOffset(0x40)
 partyAddr = 0x221E3EC + getGameAddrOffset(0x40)
 trainerIDsAddr = 0x221E9F8 + getGameAddrOffset(0x40)
elseif gameLanguageCode == 0x53 then
 gameLanguage = "SPA"
 currentSeedAddr = 0x21FFBD8 + getGameAddrOffset(0x20)
 partySlotsCounterAddr = 0x221E3A8 + getGameAddrOffset(0x20)
 partyAddr = 0x221E3AC + getGameAddrOffset(0x20)
 trainerIDsAddr = 0x221E9B8 + getGameAddrOffset(0x20)
end

if gameVersion == "Black 2" or gameVersion == "White 2" then
 if gameLanguage ~= "" then
  wrongGameVersion = false
  pkscopeLog(string.format("Version: %s (%s)", gameVersion, gameLanguage))
 else
  pkscopeLog("Version: " .. gameVersion .. " | Unbekannte Sprache!")
 end
else
 pkscopeLog("WARN: Falsche Spielversion (" .. tostring(gameVersion) .. ")! Bitte Schwarz 2 / Weiß 2 nutzen.")
end

local function LCRNG(s, mul, sum)
 local a = (rshift(mul, 16) * (s % 0x10000)) + (rshift(s, 16) * (mul % 0x10000))
 local b = ((mul % 0x10000) * (s % 0x10000)) + ((a % 0x10000) * 0x10000) + sum
 return b % 0x100000000
end

local function getBits(a, b, d)
 return rshift(a, b) % lshift(1, d)
end

local GROWTH_OFFSETS = {0,0,0,0,0,0, 1,1,2,3,2,3, 1,1,2,3,2,3, 1,1,2,3,2,3}
local ATTACK_OFFSETS = {1,1,2,3,2,3, 0,0,0,0,0,0, 2,3,1,1,3,2, 2,3,1,1,3,2}

local function getTrainerIDs()
 local trainerIDs = read32Bit(trainerIDsAddr)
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

local function readPartyEggSnapshot(slotIndex)
 if not partyAddr or slotIndex < 0 or slotIndex > 5 then
  return false, 0, 0, false, ""
 end
 local addr = partyAddr + (slotIndex * 0xDC)
 local pid = read32Bit(addr)
 if pid == 0 or pid == 0xFFFFFFFF then
  return false, 0, 0, false, ""
 end
 local sanity = read16Bit(addr + 0x4)
 local checksum = read16Bit(addr + 0x6)
 if sanity ~= 0 or checksum == 0 then
  return false, 0, 0, false, ""
 end

 local prng = checksum
 local calcSum = 0
 local words = {}
 for w = 0, 63 do
  prng = LCRNG(prng, 0x41C64E6D, 0x6073)
  local dec = bxor(read16Bit(addr + 0x8 + w * 2), rshift(prng, 16))
  words[w] = dec
  calcSum = (calcSum + dec) % 0x10000
 end
 if calcSum ~= checksum then
  return false, 0, 0, false, ""
 end

 local orderIndex = (rshift(band(pid, 0x3E000), 0xD) % 24) + 1
 local growthBlock = GROWTH_OFFSETS[orderIndex]
 local attacksBlock = ATTACK_OFFSETS[orderIndex]
 local speciesId = words[growthBlock * 16] or 0
 local ivsLow = words[attacksBlock * 16 + 8] or 0
 local ivsHigh = words[attacksBlock * 16 + 9] or 0
 local ivsValue = lshift(ivsHigh, 16) + ivsLow
 local isEgg = getBits(ivsValue, 30, 1) == 1
 if not isEgg then
  return false, speciesId, pid, false, ""
 end
 local isShiny, shinyType = shinyCheck(pid)
 return true, speciesId, pid, isShiny, shinyType
end

-- =============================================================================
-- Breeding Shiny Soft-Reset Bot State Machine
-- =============================================================================
local botEnabled = false
local botState = "IDLE"
local botTimer = 0
local botEncounters = 0
local prevBotKey = {}
local lastCheckedPID = 0
local pendingEggPID = 0
local startPartyCount = -1
local randomBootDelay = 0
local aSpamMod = 12
local botFrameCounter = 0
local bootKeypresses = {}
local botStartedAt = 0
local botSignalIgnoreEpoch = 0
local botShinyFoundTime = ""
local botShinyFoundInfo = ""
local botLastSeenPID = 0
local passiveLastEggPID = 0
local passiveLastCheckFrame = -999
local currentPartyCount = 0

local function pickRandomBootKeypresses()
 local keys = {}
 if math.random(0, 1) == 1 then keys.L = true end
 if math.random(0, 1) == 1 then keys.R = true end
 if math.random(0, 1) == 1 then keys.X = true end
 if math.random(0, 1) == 1 then keys.Y = true end
 local v = math.random(1, 3)
 if v == 2 then keys.up = true elseif v == 3 then keys.down = true end
 local h = math.random(1, 3)
 if h == 2 then keys.left = true elseif h == 3 then keys.right = true end
 return keys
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

local function syncEggToPKScope(speciesId, pid, isShiny, shinyType)
 if pid == 0 or pid == pkscopeLastSyncedPID then return end
 if not isShiny and botEnabled and checkExternalShinyStop() then return end
 pkscopeLastSyncedPID = pid
 botLastSeenPID = pid

 pkscopeLog(string.format("Ei erkannt (#%d) | PID: %08X -> PKScope +1", speciesId or 0, pid))
 local activeHuntId = pkscopeGetActiveHuntId()
 pkscopePost("/api/shiny/inc", {
  huntId = activeHuntId,
  instanceId = PKSCOPE_CONFIG.INSTANCE_ID,
  step = 1,
 })

 if isShiny then
  local foundTime = os.date("%Y-%m-%d %H:%M:%S")
  botShinyFoundTime = foundTime
  pkscopeWriteShinySignal("Egg #" .. tostring(speciesId or 0), speciesId or 0, pid, foundTime)
  pkscopeLog(string.format("SHINY-EI GEFUNDEN am %s! (#%d)%s - PID: %08X", foundTime, speciesId or 0, shinyType, pid))
  pkscopePauseActiveHunt()
 end
end

local function resetRunState()
 botState = "BOOT"
 botTimer = 0
 bootKeypresses = pickRandomBootKeypresses()
 randomBootDelay = math.random(0, BOT_CONFIG.MAX_RANDOM_BOOT_DELAY)
 aSpamMod = math.random(10, 14)
 lastCheckedPID = 0
 pendingEggPID = 0
 startPartyCount = -1
 pkscopeLastSyncedPID = 0
end

local function runShinyBotTick()
 if wrongGameVersion then return end
 botFrameCounter = botFrameCounter + 1
 local key = input.get()

 local partyCount = partySlotsCounterAddr and read8Bit(partySlotsCounterAddr) or 0
 if partyCount > 6 then partyCount = 0 end
 currentPartyCount = partyCount

 -- Taste '9': Bot AN / AUS
 if (key["9"] or key["numpad9"]) and not (prevBotKey["9"] or prevBotKey["numpad9"]) then
  botEnabled = not botEnabled
  if botEnabled then
   seedBotRng(key)
   bootKeypresses = pickRandomBootKeypresses()
   randomBootDelay = math.random(0, BOT_CONFIG.MAX_RANDOM_BOOT_DELAY)
   aSpamMod = math.random(10, 14)
   botTimer = 0
   botStartedAt = os.time()
   local existingSig = pkscopeReadShinySignal()
   botSignalIgnoreEpoch = existingSig and existingSig.epoch or 0
   botShinyFoundTime = ""
   botShinyFoundInfo = ""
   lastCheckedPID = 0
   pendingEggPID = 0
   startPartyCount = partyCount
   local curSeed = currentSeedAddr and read32Bit(currentSeedAddr) or 1
   if curSeed == 0 then
    botState = "BOOT"
   elseif partyCount == 0 then
    botState = "TITLE_SCREEN"
   else
    if partyCount >= 6 then
     pkscopeLog("WARN: Team ist voll (6/6)! Mindestens 1 freier Platz nötig.")
    end
    botState = "OVERWORLD"
   end
   pkscopeLog("Breeding Shiny Bot: GESTARTET! (" .. gameVersion .. " " .. gameLanguage .. ", Start-Phase: " .. botState .. ", Team: " .. partyCount .. "/6)")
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
 prevBotKey = key

 -- Passives Ei-Tracking (wenn Bot AUS)
 if not botEnabled then
  if botFrameCounter % 15 == 0 and partyCount >= 1 and partyCount <= 6 then
   local isEgg, spId, pid, isShiny, sType = readPartyEggSnapshot(partyCount - 1)
   if isEgg and pid ~= 0 and pid ~= passiveLastEggPID and (botFrameCounter - passiveLastCheckFrame) >= BOT_CONFIG.DEBOUNCE_FRAMES then
    passiveLastCheckFrame = botFrameCounter
    passiveLastEggPID = pid
    syncEggToPKScope(spId, pid, isShiny, sType)
   end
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

 local currentSeed = currentSeedAddr and read32Bit(currentSeedAddr) or 1

 if botState == "SHINY_FOUND" then
  botTimer = botTimer + 1
  joypad.set(1, {})
  if botTimer == 2 then emu.pause() end

 elseif botState == "BOOT" then
  botTimer = botTimer + 1
  if currentSeed ~= 0 then
   joypad.set(1, {})
   botState = "TITLE_SCREEN"
   botTimer = 0
  else
   joypad.set(1, bootKeypresses)
   if botTimer > BOT_CONFIG.MAX_PHASE_FRAMES then
    joypad.set(1, {})
    pkscopeLog("Timeout in BOOT -> Sicherheits-Reset!")
    botState = "SOFT_RESET"
    botTimer = 0
   end
  end

 elseif botState == "TITLE_SCREEN" then
  botTimer = botTimer + 1
  if partyCount >= 1 and partyCount <= 6 then
   joypad.set(1, {})
   startPartyCount = partyCount
   if partyCount >= 6 then
    pkscopeLog("WARN: Team ist voll (6/6)! Mindestens 1 freier Platz nötig.")
   end
   botState = BOT_CONFIG.SKIP_CGEAR and "CGEAR_SKIP" or "OVERWORLD"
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

 elseif botState == "CGEAR_SKIP" then
  botTimer = botTimer + 1
  if botTimer <= 30 then
   joypad.set(1, (botTimer % 10 < 4) and {A = true} or {})
  elseif botTimer <= 160 then
   joypad.set(1, (botTimer % 12 < 5) and {B = true} or {})
  else
   joypad.set(1, {})
  end
  if botTimer > BOT_CONFIG.CGEAR_SKIP_FRAMES then
   joypad.set(1, {})
   botState = "OVERWORLD"
   botTimer = 0
  end

 elseif botState == "OVERWORLD" then
  botTimer = botTimer + 1
  if startPartyCount < 0 and partyCount >= 1 and partyCount <= 6 then
   startPartyCount = partyCount
  end
  if startPartyCount >= 0 and partyCount > startPartyCount then
   local isEgg, spId, pid = readPartyEggSnapshot(partyCount - 1)
   if isEgg and pid ~= 0 and pid ~= lastCheckedPID then
    joypad.set(1, {})
    pendingEggPID = pid
    botState = "EGG_CHECK_WAIT"
    botTimer = 0
    return
   end
  end
  joypad.set(1, {A = (botTimer % aSpamMod < 5)})
  if botTimer > BOT_CONFIG.MAX_PHASE_FRAMES then
   joypad.set(1, {})
   pkscopeLog(string.format("Timeout in OVERWORLD (party=%d/%d) -> Sicherheits-Reset!", partyCount, startPartyCount))
   botState = "SOFT_RESET"
   botTimer = 0
  end

 elseif botState == "EGG_CHECK_WAIT" then
  botTimer = botTimer + 1
  joypad.set(1, {})
  local isEgg, spId, pid, isShiny, sType = readPartyEggSnapshot(partyCount - 1)
  if not isEgg or pid == 0 then
   pendingEggPID = 0
   botState = "OVERWORLD"
   botTimer = 0
  elseif pid ~= pendingEggPID then
   pendingEggPID = pid
   botTimer = 0
  elseif botTimer > BOT_CONFIG.EGG_WAIT_FRAMES then
   lastCheckedPID = pid
   syncEggToPKScope(spId, pid, isShiny, sType)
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
 gui.box(1, 115, 240, 174, "#000000C0", "#000000C0")
 gui.text(3, 118, "Breeding Bot (9): " .. (botEnabled and "AN" or "AUS"), botEnabled and "green" or "red")
 gui.text(158, 118, gameLanguage, "yellow")
 gui.text(3, 129, "Hunt (H/R): " .. pkscopeGetSelectedHuntLabel(), pkscopeSelectedHuntIndex > 0 and "green" or "white")
 gui.text(3, 140, "Status: " .. statusLabel, statusColor)
 gui.text(3, 151, string.format("Eier: %d | Team: %d/6 | %s", botEncounters, currentPartyCount, pkscopeLastStatus))
 gui.text(3, 162, string.format("PID: %08X | Sync: %d", botLastSeenPID, pkscopeTotalSynced))
end

emu.registerbefore(runShinyBotTick)
gui.register(drawShinyBotHud)
pkscopeLog("PKScope Gen 5 B2W2 Breeding Bot geladen! '9'=Bot, 'H'=Hunt, 'R'=Neu laden.")
pkscopeRefreshHunts()
