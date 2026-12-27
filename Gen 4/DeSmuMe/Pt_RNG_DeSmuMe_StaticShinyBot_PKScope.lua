-- =============================================================================
-- PKScope + Static Shiny Soft-Reset Bot (Gen 4: Platin / Platinum - DeSmuME)
-- Basis: PokeLua Pt_RNG_DeSmuMe.lua (unverändert belassen)
-- Lizenz: GNU GPL v3 (siehe LICENSE) | Modifiziert für PKScope-Integration
-- Sprache: Automatische Erkennung (inkl. Deutsch 0x44 / GER)
-- Steuerung:
--   Taste '9' / 'Numpad 9' -> Shiny Bot AN / AUS
--   Taste 'H'              -> Ziel-Hunt wechseln (AUTO / Hunt 1..N)
--   Taste 'R'              -> Hunt-Liste aus PKScope neu laden
--   Tasten '1'-'8'         -> RNG-HUD wie im Original-Skript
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
 AUTO_MARK_CAUGHT = true,
 AUTO_LOG_PHASE = true,
 AUTO_PAUSE_ON_SHINY = true,
 STOP_ALL_INSTANCES_ON_SHINY = true,

 -- Ziel-Spezies (National-Dex-ID, z.B. 487 für Giratina, 491 Darkrai, 492 Shaymin).
 -- 0 = keine Phasen-Unterscheidung
 TARGET_SPECIES_ID = 0,
}

local BOT_CONFIG = {
 -- Wenn true, spult der Bot den RNG beim Laden des Spielstands zusätzlich um 0 bis 30 Schritte vor
 -- (simuliert 0-15x Tagebuch blättern, damit selbst identische Initial Seeds andere Pokémon erzeugen)
 USE_RANDOM_LCRNG_STEPS = true,

 -- Wartezeiten in Frames (60 Frames ≈ 1 Sekunde)
 BATTLE_WAIT_FRAMES = 150,
 RESET_DELAY_FRAMES = 60,
 MAX_RANDOM_BOOT_DELAY = 350,
 MAX_PHASE_FRAMES = 1800,

 -- Wenn true, nutzt der Bot emu.reset() (sofort & zuverlässig in jedem Bildschirm).
 -- Wenn false, hält er klassisch L+R+Start+Select gedrückt.
 USE_HARD_RESET = false,

 -- Wenn false, wird beim Laden des Skripts KEIN automatischer Reset ausgeführt,
 -- damit du das Skript direkt vor dem statischen Pokémon laden kannst.
 RESET_ON_SCRIPT_LOAD = false,

 -- Mindestabstand zwischen zwei passiven Encounter-Erkennungen (manuelle Resets)
 DEBOUNCE_FRAMES = 45,
}

-- =============================================================================
-- PKScope Live-API Helper (JSON + Auto-Discovery von server_session.json)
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

 local activeHunts = {}
 local pausedHunts = {}
 local i = arrStart + 1
 local len = #jsonBody
 local inString = false
 local escaped = false
 local depth = 0
 local objStart = nil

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
    if depth == 0 then
     objStart = i
    end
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
  species = raw:match("species=([^\r\n]+)") or "Shiny",
  dex = tonumber(raw:match("dex=(%d+)") or "0") or 0,
  pid = raw:match("pid=([^\r\n]+)") or "00000000",
 }
end

local function pkscopeWriteShinySignal(speciesName, dexNumber, pid, foundTimeStr)
 if not PKSCOPE_CONFIG.STOP_ALL_INSTANCES_ON_SHINY then return false end
 local path = pkscopeGetShinySignalPath()
 local f = io.open(path, "w")
 if not f then return false end
 local nowEpoch = os.time()
 f:write(string.format(
  "epoch=%d\ntime=%s\ninstance=%s\nspecies=%s\ndex=%d\npid=%08X\n",
  nowEpoch,
  tostring(foundTimeStr or os.date("%Y-%m-%d %H:%M:%S")),
  tostring(PKSCOPE_CONFIG.INSTANCE_ID or "emu"),
  tostring(speciesName or "Shiny"),
  tonumber(dexNumber) or 0,
  tonumber(pid) or 0
 ))
 f:close()
 return true
end

local function pkscopeGetSelectedHuntLabel()
 local total = #pkscopeHunts
 if pkscopeSelectedHuntIndex >= 1 and pkscopeHunts[pkscopeSelectedHuntIndex] then
  local h = pkscopeHunts[pkscopeSelectedHuntIndex]
  local name = h.title
  if #name > 18 then name = name:sub(1, 16) .. ".." end
  return string.format("[%d/%d] %s", pkscopeSelectedHuntIndex, total, name)
 end
 if pkscopeCustomHuntId ~= "" then
  local shortId = #pkscopeCustomHuntId > 14 and (pkscopeCustomHuntId:sub(1, 12) .. "..") or pkscopeCustomHuntId
  return "ID:" .. shortId
 end
 if PKSCOPE_CONFIG.HUNT_ID and PKSCOPE_CONFIG.HUNT_ID ~= "" then
  local shortId = #PKSCOPE_CONFIG.HUNT_ID > 14 and (PKSCOPE_CONFIG.HUNT_ID:sub(1, 12) .. "..") or PKSCOPE_CONFIG.HUNT_ID
  return "CFG:" .. shortId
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

local function pkscopePrintHunts(logFn, hintText)
 logFn(string.format("PKScope Hunts geladen (%d):", #pkscopeHunts))
 logFn("  [0] AUTO (nutzt einzelnen aktiven Hunt)")
 for idx, h in ipairs(pkscopeHunts) do
  local marker = (idx == pkscopeSelectedHuntIndex) and "*" or " "
  local gameStr = h.game ~= "" and h.game or "-"
  logFn(string.format(" %s[%d] %s | %s | %s | Enc: %d | id=%s",
   marker, idx, h.title, gameStr, h.status, h.encounters, h.id))
 end
 if hintText and hintText ~= "" then
  logFn(hintText)
 end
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
 table.insert(candidates, "../database/.runtime/server_session.json")
 table.insert(candidates, "../../database/.runtime/server_session.json")
 return candidates
end

local function pkscopeLoadSession()
 local token = PKSCOPE_CONFIG.AUTH_TOKEN
 local host = PKSCOPE_CONFIG.API_HOST
 local port = PKSCOPE_CONFIG.API_PORT

 for _, candidate in ipairs(pkscopeSessionCandidates()) do
  local raw = pkscopeReadFile(candidate)
  if raw then
   local foundToken = pkscopeExtractJsonString(raw, "token")
   local foundHost = pkscopeExtractJsonString(raw, "host")
   local foundPort = pkscopeExtractJsonNumber(raw, "port")
   if (not token or token == "") and foundToken then
    token = foundToken
   end
   if foundHost and foundHost ~= "" then host = foundHost end
   if foundPort then port = foundPort end
   if token and token ~= "" then
    return host, port, token, candidate
   end
  end
 end
 return host, port, token, nil
end

-- =============================================================================
-- Offline CLI Fallback (pkscope.exe --offline --db-dir ...)
-- Greift automatisch, wenn PKScope Desktop komplett geschlossen ist.
-- =============================================================================
local function pkscopeFileExists(path)
 if not path or path == "" then return false end
 local f = io.open(path, "rb")
 if not f then return false end
 f:close()
 return true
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
  if pkscopeFileExists(candidate) then
   return candidate
  end
 end
 return nil
end

local function pkscopeResolveDbDir()
 local candidates = {}
 if PKSCOPE_CONFIG.DB_DIR and PKSCOPE_CONFIG.DB_DIR ~= "" then
  table.insert(candidates, PKSCOPE_CONFIG.DB_DIR)
 end
 local envDir = os.getenv("PKSCOPE_DB_DIR")
 if envDir and envDir ~= "" then
  table.insert(candidates, envDir)
 end
 table.insert(candidates, "C:/Portable/PKScope/database")
 table.insert(candidates, "C:/Marvin/Projekte/Code/pkscope/database")
 table.insert(candidates, "database")
 table.insert(candidates, "../PKScope/database")
 table.insert(candidates, "../../PKScope/database")
 table.insert(candidates, "../../../PKScope/database")
 for _, candidate in ipairs(candidates) do
  if pkscopeFileExists(candidate .. "/user_data.sqlite") then
   return candidate
  end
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

 local cliWin = cliPath:gsub("/", "\\")
 local dbWin = dbDir:gsub("/", "\\")
 local cmd = string.format(
  '""%s" --offline --db-dir "%s" %s 2>&1"',
  cliWin, dbWin, argsStr
 )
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

local function pkscopeCliPostFallback(path, payloadTable, logFn)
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
  local step = tonumber(payloadTable.step) or 1
  table.insert(parts, string.format("--step %d --json", math.floor(step)))
  argsStr = table.concat(parts, " ")
 elseif path == "/api/shiny/phase" then
  if not payloadTable.huntId or tostring(payloadTable.huntId) == "" then return false end
  local pokeId = tonumber(payloadTable.caughtPokemonId) or 0
  if pokeId <= 0 then return false end
  argsStr = string.format('shiny phase --id "%s" --pokemon %d --json', pkscopeSanitizeArg(payloadTable.huntId), math.floor(pokeId))
 elseif path == "/api/dex/mark" then
  if not payloadTable.dexId or tostring(payloadTable.dexId) == "" then return false end
  local pokeId = tonumber(payloadTable.pokemonId) or 0
  if pokeId <= 0 then return false end
  local shinyFlag = payloadTable.shiny and " --shiny" or ""
  argsStr = string.format('mark --dex "%s" --pokemon %d --caught%s --json', pkscopeSanitizeArg(payloadTable.dexId), math.floor(pokeId), shinyFlag)
 end

 if not argsStr then return false end
 local ok, out = pkscopeRunCli(argsStr)
 if ok then
  pkscopeLastStatus = "OFFLINE OK"
  pkscopeLastError = ""
  if path == "/api/shiny/inc" then
   pkscopeTotalSynced = pkscopeTotalSynced + 1
  end
  return true
 end
 if logFn then
  logFn("Offline-CLI Fehler (" .. path .. "): " .. tostring(pkscopeLastError) .. " " .. tostring(out):gsub("[\r\n]+", " "):sub(1, 120))
 end
 return false
end

local function pkscopeCliListHunts(logFn)
 if not PKSCOPE_CONFIG.OFFLINE_CLI_FALLBACK then return false, "" end
 local ok, out = pkscopeRunCli("shiny list --json")
 if ok then
  pkscopeLastStatus = "OFFLINE OK"
  pkscopeLastError = ""
  return true, out
 end
 if logFn then
  logFn("Offline-CLI Fehler (shiny list): " .. tostring(pkscopeLastError))
 end
 return false, out
end

local function pkscopeLog(msg)
 print(string.format("[PKScope:%s] %s", PKSCOPE_CONFIG.INSTANCE_ID, tostring(msg)))
end

local function pkscopeRequest(method, path, payloadTable)
 if not PKSCOPE_CONFIG.ENABLED then return false end

 local host, port, token = pkscopeLoadSession()
 if not token or token == "" then
  if method == "POST" and pkscopeCliPostFallback(path, payloadTable, pkscopeLog) then return true end
  pkscopeLastStatus = "NO TOKEN"
  pkscopeLastError = "server_session.json nicht gefunden"
  pkscopeLog("WARN: Kein API-Token gefunden (PKScope Desktop starten oder AUTH_TOKEN setzen).")
  return false
 end

 local body = pkscopeJsonEncode(payloadTable)

 -- Transport 1: LuaSocket (falls in der DeSmuME-Installation vorhanden)
 local sockMod = socket
 if not (sockMod and sockMod.tcp) then
  local okReq, loaded = pcall(require, "socket")
  if okReq and loaded and loaded.tcp then sockMod = loaded end
 end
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
    end
    pkscopeLastStatus = statusCode and ("HTTP " .. statusCode) or "ERR"
    pkscopeLastError = tostring(resp and resp:match("^[^\r\n]+") or "empty")
    pkscopeLog("API Fehler: " .. pkscopeLastError)
    return false
   else
    if sock.close then sock:close() end
    pkscopeLog("Socket connect failed (" .. tostring(err) .. "), versuche curl.exe...")
   end
  end
 end

 -- Transport 2: Windows curl.exe Fallback (Standard für DeSmuME 0.9.13)
 local safeId = tostring(PKSCOPE_CONFIG.INSTANCE_ID):gsub("[^%w_-]", "_")
 local tmpDir = os.getenv("TEMP") or "."
 local tmpFile = tmpDir .. "\\pkscope_req_" .. safeId .. ".json"
 local f = io.open(tmpFile, "wb")
 if not f then
  pkscopeLastStatus = "TMP ERR"
  pkscopeLastError = "Temp-Datei nicht schreibbar"
  pkscopeLog("WARN: Konnte Temp-Datei nicht schreiben: " .. tmpFile)
  return false
 end
 f:write(body)
 f:close()

 local curlPath = "C:\\Windows\\System32\\curl.exe"
 local chk = io.open(curlPath, "rb")
 if chk then
  chk:close()
 else
  curlPath = "curl.exe"
 end

 local safeToken = tostring(token):gsub('["\r\n&|<>^%%]', "")
 local url = string.format("http://%s:%d%s", host, port, path)
 local cmd = string.format(
  '""%s" -s -S --connect-timeout 1 --max-time 2 -w "\\n%%{http_code}" -X %s -H "Authorization: Bearer %s" -H "Content-Type: application/json" --data-binary @"%s" "%s" 2>&1"',
  curlPath, method, safeToken, tmpFile, url
 )

 local pipe = io.popen(cmd, "r")
 if not pipe then
  os.remove(tmpFile)
  pkscopeLastStatus = "CURL ERR"
  pkscopeLastError = "io.popen fehlgeschlagen"
  return false
 end

 local output = pipe:read("*a") or ""
 pipe:close()
 os.remove(tmpFile)

 local statusStr = output:match("(%d%d%d)%s*$")
 local code = statusStr and tonumber(statusStr) or 0
 if code >= 200 and code < 300 then
  pkscopeLastStatus = "OK"
  pkscopeLastError = ""
  if path == "/api/shiny/inc" then pkscopeTotalSynced = pkscopeTotalSynced + 1 end
  return true
 end

 if code == 0 then
  if method == "POST" and pkscopeCliPostFallback(path, payloadTable, pkscopeLog) then return true end
 end

 pkscopeLastStatus = code > 0 and ("HTTP " .. tostring(code)) or "ERR"
 pkscopeLastError = output:gsub("[\r\n]+", " "):sub(1, 60)
 pkscopeLog("API Fehler (" .. path .. "): " .. tostring(pkscopeLastStatus) .. " " .. pkscopeLastError)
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
  pkscopeLog("Hinweis: Konnte Hunt nicht automatisch pausieren (keine eindeutige Hunt-ID). Erst listHunts() oder setHunt() nutzen.")
  return false
 end
 local ok = pkscopePatch("/api/shiny/hunts/" .. huntId, { status = "paused" })
 if ok then
  pkscopeLog("PKScope Hunt automatisch pausiert (id=" .. huntId .. ").")
 end
 return ok
end

local function pkscopeGet(path)
 if not PKSCOPE_CONFIG.ENABLED then return false, "", 0 end

 local host, port, token = pkscopeLoadSession()
 if not token or token == "" then
  if path == "/api/shiny/hunts" then
   local okCli, cliBody = pkscopeCliListHunts(pkscopeLog)
   if okCli then return true, cliBody, 200 end
  end
  pkscopeLastStatus = "NO TOKEN"
  pkscopeLastError = "server_session.json nicht gefunden"
  pkscopeLog("WARN: Kein API-Token gefunden (PKScope Desktop starten oder AUTH_TOKEN setzen).")
  return false, "", 0
 end

 -- Transport 1: LuaSocket (falls vorhanden)
 local sockMod = socket
 if not (sockMod and sockMod.tcp) then
  local okReq, loaded = pcall(require, "socket")
  if okReq and loaded and loaded.tcp then sockMod = loaded end
 end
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
    end
    pkscopeLastStatus = statusCode > 0 and ("HTTP " .. tostring(statusCode)) or "ERR"
    pkscopeLastError = tostring(headers:match("^[^\r\n]+") or "GET failed")
    return false, respBody, statusCode
   else
    if sock.close then sock:close() end
   end
  end
 end

 -- Transport 2: Windows curl.exe Fallback
 local curlPath = "C:\\Windows\\System32\\curl.exe"
 local chk = io.open(curlPath, "rb")
 if chk then
  chk:close()
 else
  curlPath = "curl.exe"
 end

 local safeToken = tostring(token):gsub('["\r\n&|<>^%%]', "")
 local url = string.format("http://%s:%d%s", host, port, path)
 local cmd = string.format(
  '""%s" -s -S --connect-timeout 1 --max-time 2 -w "\\n%%{http_code}" -X GET -H "Authorization: Bearer %s" "%s" 2>&1"',
  curlPath, safeToken, url
 )

 local pipe = io.popen(cmd, "r")
 if not pipe then
  pkscopeLastStatus = "CURL ERR"
  pkscopeLastError = "io.popen fehlgeschlagen"
  return false, "", 0
 end

 local output = pipe:read("*a") or ""
 pipe:close()

 local respBody, statusStr = output:match("^(.*)\r?\n(%d%d%d)%s*$")
 if not statusStr then
  statusStr = output:match("(%d%d%d)%s*$")
  respBody = ""
 end
 local code = statusStr and tonumber(statusStr) or 0
 if code >= 200 and code < 300 then
  pkscopeLastStatus = "OK"
  pkscopeLastError = ""
  return true, respBody or "", code
 end

 if code == 0 and path == "/api/shiny/hunts" then
  local okCli, cliBody = pkscopeCliListHunts(pkscopeLog)
  if okCli then return true, cliBody, 200 end
 end

 pkscopeLastStatus = code > 0 and ("HTTP " .. tostring(code)) or "ERR"
 pkscopeLastError = output:gsub("[\r\n]+", " "):sub(1, 60)
 pkscopeLog("API Fehler (GET " .. path .. "): " .. tostring(pkscopeLastStatus) .. " " .. pkscopeLastError)
 return false, respBody or "", code
end

local function pkscopeRefreshHunts()
 local ok, body, statusCode = pkscopeGet("/api/shiny/hunts")
 if not ok then
  pkscopeLog("Konnte Hunts nicht laden (HTTP " .. tostring(statusCode) .. "): " .. tostring(pkscopeLastError))
  return false
 end
 local hunts = pkscopeParseHunts(body)
 pkscopeApplyHuntsList(hunts)
 pkscopePrintHunts(pkscopeLog, "Taste 'H': Hunt wechseln | Taste 'R': Liste neu laden")
 return true
end


read32Bit = memory.readdwordunsigned
read16Bit = memory.readword
read8Bit = memory.readbyte
rshift = bit.rshift
lshift = bit.lshift
band = bit.band
bxor = bit.bxor
bor = bit.bor
floor = math.floor

local JUMP_DATA = {
 {0x41C64E6D, 0x6073}, {0xC2A29A69, 0xE97E7B6A}, {0xEE067F11, 0x31B0DDE4}, {0xCFDDDF21, 0x67DBB608},
 {0x5F748241, 0xCBA72510}, {0x8B2E1481, 0x1D29AE20}, {0x76006901, 0xBA84EC40}, {0x1711D201, 0x79F01880},
 {0xBE67A401, 0x8793100}, {0xDDDF4801, 0x6B566200}, {0x3FFE9001, 0x803CC400}, {0x90FD2001, 0xA6B98800},
 {0x65FA4001, 0xE6731000}, {0xDBF48001, 0x30E62000}, {0xF7E90001, 0xF1CC4000}, {0xEFD20001, 0x23988000},
 {0xDFA40001, 0x47310000}, {0xBF480001, 0x8E620000}, {0x7E900001, 0x1CC40000}, {0xFD200001, 0x39880000},
 {0xFA400001, 0x73100000}, {0xF4800001, 0xE6200000}, {0xE9000001, 0xCC400000}, {0xD2000001, 0x98800000},
 {0xA4000001, 0x31000000}, {0x48000001, 0x62000000}, {0x90000001, 0xC4000000}, {0x20000001, 0x88000000},
 {0x40000001, 0x10000000}, {0x80000001, 0x20000000}, {0x1, 0x40000000}, {0x1, 0x80000000}}

local natureNamesList = {
 "Hardy", "Lonely", "Brave", "Adamant", "Naughty",
 "Bold", "Docile", "Relaxed", "Impish", "Lax",
 "Timid", "Hasty", "Serious", "Jolly", "Naive",
 "Modest", "Mild", "Quiet", "Bashful", "Rash",
 "Calm", "Gentle", "Sassy", "Careful", "Quirky"}

local HPTypeNamesList = {
 "Fighting", "Flying", "Poison", "Ground",
 "Rock", "Bug", "Ghost", "Steel",
 "Fire", "Water", "Grass", "Electric",
 "Psychic", "Ice", "Dragon", "Dark"}

local speciesNamesList = {
 -- Gen 1
 "Bulbasaur", "Ivysaur", "Venusaur", "Charmander", "Charmeleon", "Charizard", "Squirtle", "Wartortle", "Blastoise",
 "Caterpie", "Metapod", "Butterfree", "Weedle", "Kakuna", "Beedrill", "Pidgey", "Pidgeotto", "Pidgeot", "Rattata",
 "Raticate", "Spearow", "Fearow", "Ekans", "Arbok", "Pikachu", "Raichu", "Sandshrew", "Sandslash", "Nidoran♀",
 "Nidorina", "Nidoqueen", "Nidoran♂", "Nidorino", "Nidoking", "Clefairy", "Clefable", "Vulpix", "Ninetales",
 "Jigglypuff", "Wigglytuff", "Zubat", "Golbat", "Oddish", "Gloom", "Vileplume", "Paras", "Parasect", "Venonat",
 "Venomoth", "Diglett", "Dugtrio", "Meowth", "Persian", "Psyduck", "Golduck", "Mankey", "Primeape", "Growlithe",
 "Arcanine", "Poliwag", "Poliwhirl", "Poliwrath", "Abra", "Kadabra", "Alakazam", "Machop", "Machoke", "Machamp",
 "Bellsprout", "Weepinbell", "Victreebel", "Tentacool", "Tentacruel", "Geodude", "Graveler", "Golem", "Ponyta",
 "Rapidash", "Slowpoke", "Slowbro", "Magnemite", "Magneton", "Farfetch'd", "Doduo", "Dodrio", "Seel", "Dewgong",
 "Grimer", "Muk", "Shellder", "Cloyster", "Gastly", "Haunter", "Gengar", "Onix", "Drowzee", "Hypno", "Krabby",
 "Kingler", "Voltorb", "Electrode", "Exeggcute", "Exeggutor", "Cubone", "Marowak", "Hitmonlee", "Hitmonchan",
 "Lickitung", "Koffing", "Weezing", "Rhyhorn", "Rhydon", "Chansey", "Tangela", "Kangaskhan", "Horsea", "Seadra",
 "Goldeen", "Seaking", "Staryu", "Starmie", "Mr. Mime", "Scyther", "Jynx", "Electabuzz", "Magmar", "Pinsir",
 "Tauros", "Magikarp", "Gyarados", "Lapras", "Ditto", "Eevee", "Vaporeon", "Jolteon", "Flareon", "Porygon",
 "Omanyte", "Omastar", "Kabuto", "Kabutops", "Aerodactyl", "Snorlax", "Articuno", "Zapdos", "Moltres", "Dratini",
 "Dragonair", "Dragonite", "Mewtwo", "Mew",
 -- Gen 2
 "Chikorita", "Bayleef", "Meganium", "Cyndaquil", "Quilava", "Typhlosion", "Totodile", "Croconaw", "Feraligatr",
 "Sentret", "Furret", "Hoothoot", "Noctowl", "Ledyba", "Ledian", "Spinarak", "Ariados", "Crobat", "Chinchou",
 "Lanturn", "Pichu", "Cleffa", "Igglybuff", "Togepi", "Togetic", "Natu", "Xatu", "Mareep", "Flaaffy", "Ampharos",
 "Bellossom", "Marill", "Azumarill", "Sudowoodo", "Politoed", "Hoppip", "Skiploom", "Jumpluff", "Aipom", "Sunkern",
 "Sunflora", "Yanma", "Wooper", "Quagsire", "Espeon", "Umbreon", "Murkrow", "Slowking", "Misdreavus", "Unown",
 "Wobbuffet", "Girafarig", "Pineco", "Forretress", "Dunsparce", "Gligar", "Steelix", "Snubbull", "Granbull",
 "Qwilfish", "Scizor", "Shuckle", "Heracross", "Sneasel", "Teddiursa", "Ursaring", "Slugma", "Magcargo", "Swinub",
 "Piloswine", "Corsola", "Remoraid", "Octillery", "Delibird", "Mantine", "Skarmory", "Houndour", "Houndoom",
 "Kingdra", "Phanpy", "Donphan", "Porygon2", "Stantler", "Smeargle", "Tyrogue", "Hitmontop", "Smoochum", "Elekid",
 "Magby", "Miltank", "Blissey", "Raikou", "Entei", "Suicune", "Larvitar", "Pupitar", "Tyranitar", "Lugia", "Ho-Oh",
 "Celebi",
 -- Gen 3
 "Treecko", "Grovyle", "Sceptile", "Torchic", "Combusken", "Blaziken", "Mudkip", "Marshtomp", "Swampert",
 "Poochyena", "Mightyena", "Zigzagoon", "Linoone", "Wurmple", "Silcoon", "Beautifly", "Cascoon", "Dustox", "Lotad",
 "Lombre", "Ludicolo", "Seedot", "Nuzleaf", "Shiftry", "Taillow", "Swellow", "Wingull", "Pelipper", "Ralts",
 "Kirlia", "Gardevoir", "Surskit", "Masquerain", "Shroomish", "Breloom", "Slakoth", "Vigoroth", "Slaking",
 "Nincada", "Ninjask", "Shedinja", "Whismur", "Loudred", "Exploud", "Makuhita", "Hariyama", "Azurill", "Nosepass",
 "Skitty", "Delcatty", "Sableye", "Mawile", "Aron", "Lairon", "Aggron", "Meditite", "Medicham", "Electrike",
 "Manectric", "Plusle", "Minun", "Volbeat", "Illumise", "Roselia", "Gulpin", "Swalot", "Carvanha", "Sharpedo",
 "Wailmer", "Wailord", "Numel", "Camerupt", "Torkoal", "Spoink", "Grumpig", "Spinda", "Trapinch", "Vibrava",
 "Flygon", "Cacnea", "Cacturne", "Swablu", "Altaria", "Zangoose", "Seviper", "Lunatone", "Solrock", "Barboach",
 "Whiscash", "Corphish", "Crawdaunt", "Baltoy", "Claydol", "Lileep", "Cradily", "Anorith", "Armaldo", "Feebas",
 "Milotic", "Castform", "Kecleon", "Shuppet", "Banette", "Duskull", "Dusclops", "Tropius", "Chimecho", "Absol",
 "Wynaut", "Snorunt", "Glalie", "Spheal", "Sealeo", "Walrein", "Clamperl", "Huntail", "Gorebyss", "Relicanth",
 "Luvdisc", "Bagon", "Shelgon", "Salamence", "Beldum", "Metang", "Metagross", "Regirock", "Regice", "Registeel",
 "Latias", "Latios",  "Kyogre", "Groudon", "Rayquaza", "Jirachi", "Deoxys",
 -- Gen 4
 "Turtwig", "Grotle", "Torterra", "Chimchar", "Monferno", "Infernape", "Piplup", "Prinplup", "Empoleon", "Starly",
 "Staravia", "Staraptor", "Bidoof", "Bibarel", "Kricketot", "Kricketune", "Shinx", "Luxio", "Luxray", "Budew",
 "Roserade", "Cranidos", "Rampardos", "Shieldon", "Bastiodon", "Burmy", "Wormadam", "Mothim", "Combee", "Vespiquen",
 "Pachirisu", "Buizel", "Floatzel", "Cherubi", "Cherrim", "Shellos", "Gastrodon", "Ambipom", "Drifloon", "Drifblim",
 "Buneary", "Lopunny", "Mismagius", "Honchkrow", "Glameow", "Purugly", "Chingling", "Stunky", "Skuntank", "Bronzor",
 "Bronzong", "Bonsly", "Mime Jr.", "Happiny", "Chatot", "Spiritomb", "Gible", "Gabite", "Garchomp", "Munchlax",
 "Riolu", "Lucario", "Hippopotas", "Hippowdon", "Skorupi", "Drapion", "Croagunk", "Toxicroak", "Carnivine", "Finneon",
 "Lumineon", "Mantyke", "Snover", "Abomasnow", "Weavile", "Magnezone", "Lickilicky", "Rhyperior", "Tangrowth",
 "Electivire", "Magmortar", "Togekiss", "Yanmega", "Leafeon", "Glaceon", "Gliscor", "Mamoswine", "Porygon-Z",
 "Gallade", "Probopass", "Dusknoir", "Froslass", "Rotom", "Uxie", "Mesprit", "Azelf", "Dialga", "Palkia", "Heatran",
 "Regigigas", "Giratina", "Cresselia", "Phione", "Manaphy", "Darkrai", "Shaymin", "Arceus"}

local abilityNamesList = {
 -- Gen 3
 "Stench", "Drizzle", "Speed Boost", "Battle Armor", "Sturdy", "Damp", "Limber", "Sand Veil", "Static",
 "Volt Absorb", "Water Absorb", "Oblivious", "Cloud Nine", "Compound Eyes", "Insomnia", "Color Change", "Immunity",
 "Flash Fire", "Shield Dust", "Own Tempo", "Suction Cups", "Intimidate", "Shadow Tag", "Rough Skin", "Wonder Guard",
 "Levitate", "Effect Spore", "Synchronize", "Clear Body", "Natural Cure", "Lightning Rod", "Serene Grace",
 "Swift Swim", "Chlorophyll", "Illuminate", "Trace", "Huge Power", "Poison Point", "Inner Focus", "Magma Armor",
 "Water Veil", "Magnet Pull", "Soundproof", "Rain Dish", "Sand Stream", "Pressure", "Thick Fat", "Early Bird",
 "Flame Body", "Run Away", "Keen Eye", "Hyper Cutter", "Pickup", "Truant", "Hustle", "Cute Charm", "Plus", "Minus",
 "Forecast", "Sticky Hold", "Shed Skin", "Guts", "Marvel Scale", "Liquid Ooze", "Overgrow", "Blaze", "Torrent",
 "Swarm", "Rock Head", "Drought", "Arena Trap", "Vital Spirit", "White Smoke", "Pure Power", "Shell Armor",
 "Air Lock",
 -- Gen 4
 "Tangled Feet", "Motor Drive", "Rivalry", "Steadfast", "Snow Cloak", "Gluttony", "Anger Point", "Unburden",
 "Heatproof", "Simple", "Dry Skin", "Download", "Iron Fist", "Poison Heal", "Adaptability", "Skill Link", "Hydration",
 "Solar Power", "Quick Feet", "Normalize", "Sniper", "Magic Guard", "No Guard", "Stall", "Technician", "Leaf Guard",
 "Klutz", "Mold Breaker", "Super Luck", "Aftermath", "Anticipation", "Forewarn", "Unaware", "Tinted Lens", "Filter",
 "Slow Start", "Scrappy", "Storm Drain", "Ice Body", "Solid Rock", "Snow Warning", "Honey Gather", "Frisk", "Reckless",
 "Multitype", "Flower Gift", "Bad Dreams"}

local pokemonAbilities = {
 [1] = {65}, [2] = {65}, [3] = {65}, [4] = {66}, [5] = {66}, [6] = {66}, [7] = {67}, [8] = {67},
 [9] = {67}, [10] = {19}, [11] = {61}, [12] = {14}, [13] = {19}, [14] = {61}, [15] = {68}, [16] = {51, 77},
 [17] = {51, 77}, [18] = {51, 77}, [19] = {50, 62}, [20] = {50, 62}, [21] = {51}, [22] = {51}, [23] = {22, 61},
 [24] = {22, 61}, [25] = {9}, [26] = {9}, [27] = {8}, [28] = {8}, [29] = {38, 79}, [30] = {38, 79},
 [31] = {38, 79}, [32] = {38, 79}, [33] = {38, 79}, [34] = {38, 79}, [35] = {56, 98}, [36] = {56, 98}, [37] = {18},
 [38] = {18}, [39] = {56}, [40] = {56}, [41] = {39}, [42] = {39}, [43] = {34}, [44] = {34}, [45] = {34},
 [46] = {27, 87}, [47] = {27, 87}, [48] = {14, 110}, [49] = {19, 110}, [50] = {8, 71}, [51] = {8, 71}, [52] = {53, 101},
 [53] = {7, 101}, [54] = {6, 13}, [55] = {6, 13}, [56] = {72, 83}, [57] = {72, 83}, [58] = {22, 18}, [59] = {22, 18},
 [60] = {11, 6}, [61] = {11, 6}, [62] = {11, 6}, [63] = {28, 39}, [64] = {28, 39}, [65] = {28, 39}, [66] = {62, 99},
 [67] = {62, 99}, [68] = {62, 99}, [69] = {34}, [70] = {34}, [71] = {34}, [72] = {29, 64}, [73] = {29, 64}, [74] = {69, 5},
 [75] = {69, 5}, [76] = {69, 5}, [77] = {50, 18}, [78] = {50, 18}, [79] = {12, 20}, [80] = {12, 20}, [81] = {42, 5},
 [82] = {42, 5}, [83] = {51, 39}, [84] = {50, 48}, [85] = {50, 48}, [86] = {47, 93}, [87] = {47, 93}, [88] = {1, 60},
 [89] = {1, 60}, [90] = {75, 92}, [91] = {75, 92}, [92] = {26}, [93] = {26}, [94] = {26}, [95] = {69, 5}, [96] = {15, 108},
 [97] = {15, 108}, [98] = {52, 75}, [99] = {52, 75}, [100] = {43, 9}, [101] = {43, 9}, [102] = {34}, [103] = {34}, [104] = {69, 31},
 [105] = {69, 31}, [106] = {7, 120}, [107] = {51, 89}, [108] = {20, 12}, [109] = {26}, [110] = {26}, [111] = {31, 69}, [112] = {31, 69},
 [113] = {30, 32}, [114] = {34, 102}, [115] = {48, 113}, [116] = {33, 97}, [117] = {38, 97}, [118] = {33, 41}, [119] = {33, 41},
 [120] = {35, 30}, [121] = {35, 30}, [122] = {43, 111}, [123] = {68, 101}, [124] = {12, 108}, [125] = {9}, [126] = {49}, [127] = {52, 104},
 [128] = {22, 83}, [129] = {33}, [130] = {22}, [131] = {11, 75}, [132] = {7}, [133] = {50, 91}, [134] = {11}, [135] = {10}, [136] = {18},
 [137] = {36, 88}, [138] = {33, 75}, [139] = {33, 75}, [140] = {33, 4}, [141] = {33, 4}, [142] = {69, 46}, [143] = {17, 47}, [144] = {46},
 [145] = {46}, [146] = {46}, [147] = {61}, [148] = {61}, [149] = {39}, [150] = {46}, [151] = {28}, [152] = {65}, [153] = {65}, [154] = {65},
 [155] = {66}, [156] = {66}, [157] = {66}, [158] = {67}, [159] = {67}, [160] = {67}, [161] = {50, 51}, [162] = {50, 51}, [163] = {15, 51},
 [164] = {15, 51}, [165] = {68, 48}, [166] = {68, 48}, [167] = {68, 15}, [168] = {68, 15}, [169] = {39}, [170] = {10, 35}, [171] = {10, 35},
 [172] = {9}, [173] = {56, 98}, [174] = {56}, [175] = {55, 32}, [176] = {55, 32}, [177] = {28, 48}, [178] = {28, 48}, [179] = {9},
 [180] = {9}, [181] = {9}, [182] = {34}, [183] = {47, 37}, [184] = {47, 37}, [185] = {5, 69}, [186] = {11, 6}, [187] = {34, 102},
 [188] = {34, 102}, [189] = {34, 102}, [190] = {50, 53}, [191] = {34, 94}, [192] = {34, 94}, [193] = {3, 14}, [194] = {6, 11}, [195] = {6, 11},
 [196] = {28}, [197] = {28}, [198] = {15, 105}, [199] = {12, 20}, [200] = {26}, [201] = {26}, [202] = {23}, [203] = {39, 48}, [204] = {5},
 [205] = {5}, [206] = {32, 50}, [207] = {52, 8}, [208] = {69, 5}, [209] = {22, 50}, [210] = {22, 95}, [211] = {38, 33}, [212] = {68, 101},
 [213] = {5, 82}, [214] = {68, 62}, [215] = {39, 51}, [216] = {53, 95}, [217] = {62, 95}, [218] = {40, 49}, [219] = {40, 49}, [220] = {12, 81},
 [221] = {12, 81}, [222] = {55, 30}, [223] = {55, 97}, [224] = {21, 97}, [225] = {72, 55}, [226] = {33, 11}, [227] = {51, 5}, [228] = {48, 18},
 [229] = {48, 18}, [230] = {33, 97}, [231] = {53}, [232] = {5}, [233] = {36, 88}, [234] = {22, 119}, [235] = {20, 101}, [236] = {62, 80},
 [237] = {22, 101}, [238] = {12, 108}, [239] = {9}, [240] = {49}, [241] = {47, 113}, [242] = {30, 32}, [243] = {46}, [244] = {46}, [245] = {46},
 [246] = {62}, [247] = {61}, [248] = {45}, [249] = {46}, [250] = {46}, [251] = {30}, [252] = {65}, [253] = {65}, [254] = {65}, [255] = {66},
 [256] = {66}, [257] = {66}, [258] = {67}, [259] = {67}, [260] = {67}, [261] = {50, 95}, [262] = {22, 95}, [263] = {53, 82}, [264] = {53, 82},
 [265] = {19}, [266] = {61}, [267] = {68}, [268] = {61}, [269] = {19}, [270] = {33, 44}, [271] = {33, 44}, [272] = {33, 44}, [273] = {34, 48},
 [274] = {34, 48}, [275] = {34, 48}, [276] = {62}, [277] = {62}, [278] = {51}, [279] = {51}, [280] = {28, 36}, [281] = {28, 36}, [282] = {28, 36},
 [283] = {33}, [284] = {22}, [285] = {27, 90}, [286] = {27, 90}, [287] = {54}, [288] = {72}, [289] = {54}, [290] = {14}, [291] = {3}, [292] = {25},
 [293] = {43}, [294] = {43}, [295] = {43}, [296] = {47, 62}, [297] = {47, 62}, [298] = {47, 37}, [299] = {5, 42}, [300] = {56, 96}, [301] = {56, 96},
 [302] = {51, 100}, [303] = {52, 22}, [304] = {5, 69}, [305] = {5, 69}, [306] = {5, 69}, [307] = {74}, [308] = {74}, [309] = {9, 31}, [310] = {9, 31},
 [311] = {57}, [312] = {58}, [313] = {35, 68}, [314] = {12, 110}, [315] = {30, 38}, [316] = {64, 60}, [317] = {64, 60}, [318] = {24}, [319] = {24},
 [320] = {41, 12}, [321] = {41, 12}, [322] = {12, 86}, [323] = {40, 116}, [324] = {73}, [325] = {47, 20}, [326] = {47, 20}, [327] = {20, 77},
 [328] = {52, 71}, [329] = {26}, [330] = {26}, [331] = {8}, [332] = {8}, [333] = {30}, [334] = {30}, [335] = {17}, [336] = {61}, [337] = {26},
 [338] = {26}, [339] = {12, 107}, [340] = {12, 107}, [341] = {52, 75}, [342] = {52, 75}, [343] = {26}, [344] = {26}, [345] = {21}, [346] = {21},
 [347] = {4}, [348] = {4}, [349] = {33}, [350] = {63}, [351] = {59}, [352] = {16}, [353] = {15, 119}, [354] = {15, 119}, [355] = {26}, [356] = {46},
 [357] = {34, 94}, [358] = {26}, [359] = {46, 105}, [360] = {23}, [361] = {39, 115}, [362] = {39, 115}, [363] = {47, 115}, [364] = {47, 115},
 [365] = {47, 115}, [366] = {75}, [367] = {33}, [368] = {33}, [369] = {33, 69}, [370] = {33}, [371] = {69}, [372] = {69}, [373] = {22}, [374] = {29},
 [375] = {29}, [376] = {29}, [377] = {29}, [378] = {29}, [379] = {29}, [380] = {26}, [381] = {26}, [382] = {2}, [383] = {70}, [384] = {76},
 [385] = {32}, [386] = {46}, [387] = {65}, [388] = {65}, [389] = {65}, [390] = {66}, [391] = {66}, [392] = {66}, [393] = {67}, [394] = {67},
 [395] = {67}, [396] = {51}, [397] = {22}, [398] = {22}, [399] = {86, 109}, [400] = {86, 109}, [401] = {61}, [402] = {68}, [403] = {79, 22},
 [404] = {79, 22}, [405] = {79, 22}, [406] = {30, 38}, [407] = {30, 38}, [408] = {104}, [409] = {104}, [410] = {5}, [411] = {5}, [412] = {61},
 [413] = {107}, [414] = {68}, [415] = {118}, [416] = {46}, [417] = {50, 53}, [418] = {33}, [419] = {33}, [420] = {34}, [421] = {122},
 [422] = {60, 114}, [423] = {60, 114}, [424] = {101, 53}, [425] = {106, 84}, [426] = {106, 84}, [427] = {50, 103}, [428] = {56, 103}, [429] = {26},
 [430] = {15, 105}, [431] = {7, 20}, [432] = {47, 20}, [433] = {26}, [434] = {1, 106}, [435] = {1, 106}, [436] = {26, 85}, [437] = {26, 85},
 [438] = {5, 69}, [439] = {43, 111}, [440] = {30, 32}, [441] = {51, 77}, [442] = {46}, [443] = {8}, [444] = {8}, [445] = {8}, [446] = {53, 47},
 [447] = {80, 39}, [448] = {80, 39}, [449] = {45}, [450] = {45}, [451] = {4, 97}, [452] = {4, 97}, [453] = {107, 87}, [454] = {107, 87}, [455] = {26},
 [456] = {33, 114}, [457] = {33, 114}, [458] = {33, 11}, [459] = {117}, [460] = {117}, [461] = {46}, [462] = {42, 5}, [463] = {20, 12},
 [464] = {31, 116}, [465] = {34, 102}, [466] = {78}, [467] = {49}, [468] = {55, 32}, [469] = {3, 110}, [470] = {102}, [471] = {81}, [472] = {52, 8},
 [473] = {12, 81}, [474] = {91, 88}, [475] = {80}, [476] = {5, 42}, [477] = {46}, [478] = {81}, [479] = {26}, [480] = {26}, [481] = {26}, [482] = {26},
 [483] = {46}, [484] = {46}, [485] = {18}, [486] = {112}, [487] = {46}, [488] = {26}, [489] = {93}, [490] = {93}, [491] = {123}, [492] = {30},
 [493] = {121}}

local moveNamesList = {
 -- Gen 1
 "--", "Pound", "Karate Chop", "Double Slap", "Comet Punch", "Mega Punch", "Pay Day", "Fire Punch", "Ice Punch",
 "Thunder Punch", "Scratch", "Vice Grip", "Guillotine", "Razor Wind", "Swords Dance", "Cut", "Gust", "Wing Attack",
 "Whirlwind", "Fly", "Bind", "Slam", "Vine Whip", "Stomp", "Double Kick", "Mega Kick", "Jump Kick", "Rolling Kick",
 "Sand Attack", "Headbutt", "Horn Attack", "Fury Attack", "Horn Drill", "Tackle", "Body Slam", "Wrap", "Take Down",
 "Thrash", "Double-Edge", "Tail Whip", "Poison Sting", "Twineedle", "Pin Missile", "Leer", "Bite", "Growl", "Roar",
 "Sing", "Supersonic", "Sonic Boom", "Disable", "Acid", "Ember", "Flamethrower", "Mist", "Water Gun", "Hydro Pump",
 "Surf", "Ice Beam", "Blizzard", "Psybeam", "Bubble Beam", "Aurora Beam", "Hyper Beam", "Peck", "Drill Peck",
 "Submission", "Low Kick", "Counter", "Seismic Toss", "Strength", "Absorb", "Mega Drain", "Leech Seed", "Growth",
 "Razor Leaf", "Solar Beam", "Poison Powder", "Stun Spore", "Sleep Powder", "Petal Dance", "String Shot",
 "Dragon Rage", "Fire Spin", "Thunder Shock", "Thunderbolt", "Thunder Wave", "Thunder", "Rock Throw", "Earthquake",
 "Fissure", "Dig", "Toxic", "Confusion", "Psychic", "Hypnosis", "Meditate", "Agility", "Quick Attack", "Rage",
 "Teleport", "Night Shade", "Mimic", "Screech", "Double Team", "Recover", "Harden", "Minimize", "Smokescreen",
 "Confuse Ray", "Withdraw", "Defense Curl", "Barrier", "Light Screen", "Haze", "Reflect", "Focus Energy", "Bide",
 "Metronome", "Mirror Move", "Self-Destruct", "Egg Bomb", "Lick", "Smog", "Sludge", "Bone Club", "Fire Blast",
 "Waterfall", "Clamp", "Swift", "Skull Bash", "Spike Cannon", "Constrict", "Amnesia", "Kinesis", "Soft-Boiled",
 "High Jump Kick", "Glare", "Dream Eater", "Poison Gas", "Barrage", "Leech Life", "Lovely Kiss", "Sky Attack",
 "Transform", "Bubble", "Dizzy Punch", "Spore", "Flash", "Psywave", "Splash", "Acid Armor", "Crabhammer",
 "Explosion", "Fury Swipes", "Bonemerang", "Rest", "Rock Slide", "Hyper Fang", "Sharpen", "Conversion", "Tri Attack",
 "Super Fang", "Slash", "Substitute", "Struggle",
 -- Gen 2
 "Sketch", "Triple Kick", "Thief", "Spider Web", "Mind Reader",
 "Nightmare", "Flame Wheel", "Snore", "Curse", "Flail", "Conversion 2", "Aeroblast", "Cotton Spore", "Reversal",
 "Spite", "Powder Snow", "Protect", "Mach Punch", "Scary Face", "Feint Attack", "Sweet Kiss", "Belly Drum",
 "Sludge Bomb", "Mud-Slap", "Octazooka", "Spikes", "Zap Cannon", "Foresight", "Destiny Bond", "Perish Song",
 "Icy Wind", "Detect", "Bone Rush", "Lock-On", "Outrage", "Sandstorm", "Giga Drain", "Endure", "Charm", "Rollout",
 "False Swipe", "Swagger", "Milk Drink", "Spark", "Fury Cutter", "Steel Wing", "Mean Look", "Attract", "Sleep Talk",
 "Heal Bell", "Return", "Present", "Frustration", "Safeguard", "Pain Split", "Sacred Fire", "Magnitude",
 "Dynamic Punch", "Megahorn", "Dragon Breath", "Baton Pass", "Encore", "Pursuit", "Rapid Spin", "Sweet Scent",
 "Iron Tail", "Metal Claw", "Vital Throw", "Morning Sun", "Synthesis", "Moonlight", "Hidden Power", "Cross Chop",
 "Twister", "Rain Dance", "Sunny Day", "Crunch", "Mirror Coat", "Psych Up", "Extreme Speed", "Ancient Power",
 "Shadow Ball", "Future Sight", "Rock Smash", "Whirlpool", "Beat Up",
 -- Gen 3
 "Fake Out", "Uproar", "Stockpile", "Spit Up", "Swallow", "Heat Wave", "Hail", "Torment", "Flatter", "Will-O-Wisp",
 "Memento", "Facade", "Focus Punch", "Smelling Salts", "Follow Me", "Nature Power", "Charge", "Taunt", "Helping Hand",
 "Trick", "Role Play", "Wish", "Assist", "Ingrain", "Superpower", "Magic Coat", "Recycle", "Revenge", "Brick Break",
 "Yawn", "Knock Off", "Endeavor", "Eruption", "Skill Swap", "Imprison", "Refresh", "Grudge", "Snatch", "Secret Power",
 "Dive", "Arm Thrust", "Camouflage", "Tail Glow", "Luster Purge", "Mist Ball", "Feather Dance", "Teeter Dance",
 "Blaze Kick", "Mud Sport", "Ice Ball", "Needle Arm", "Slack Off", "Hyper Voice", "Poison Fang", "Crush Claw",
 "Blast Burn", "Hydro Cannon", "Meteor Mash", "Astonish", "Weather Ball", "Aromatherapy", "Fake Tears", "Air Cutter",
 "Overheat", "Odor Sleuth", "Rock Tomb", "Silver Wind", "Metal Sound", "Grass Whistle", "Tickle", "Cosmic Power",
 "Water Spout", "Signal Beam", "Shadow Punch", "Extrasensory", "Sky Uppercut", "Sand Tomb", "Sheer Cold", "Muddy Water",
 "Bullet Seed", "Aerial Ace", "Icicle Spear", "Iron Defense", "Block", "Howl", "Dragon Claw", "Frenzy Plant", "Bulk Up",
 "Bounce", "Mud Shot", "Poison Tail", "Covet", "Volt Tackle", "Magical Leaf", "Water Sport", "Calm Mind", "Leaf Blade",
 "Dragon Dance", "Rock Blast", "Shock Wave", "Water Pulse", "Doom Desire", "Psycho Boost",
 -- Gen 4
 "Roost", "Gravity", "Miracle Eye", "Wake-Up Slap", "Hammer Arm", "Gyro Ball", "Healing Wish", "Brine", "Natural Gift",
 "Feint", "Pluck", "Tailwind", "Acupressure", "Metal Burst", "U-turn", "Close Combat", "Payback", "Assurance", "Embargo",
 "Fling", "Psycho Shift", "Trump Card", "Heal Block", "Wring Out", "Power Trick", "Gastro Acid", "Lucky Chant", "Me First",
 "Copycat", "Power Swap", "Guard Swap", "Punishment", "Last Resort", "Worry Seed", "Sucker Punch", "Toxic Spikes",
 "Heart Swap", "Aqua Ring", "Magnet Rise", "Flare Blitz", "Force Palm", "Aura Sphere", "Rock Polish", "Poison Jab",
 "Dark Pulse", "Night Slash", "Aqua Tail", "Seed Bomb", "Air Slash", "X-Scissor", "Bug Buzz", "Dragon Pulse", "Dragon Rush",
 "Power Gem", "Drain Punch", "Vacuum Wave", "Focus Blast", "Energy Ball", "Brave Bird", "Earth Power", "Switcheroo",
 "Giga Impact", "Nasty Plot", "Bullet Punch", "Avalanche", "Ice Shard", "Shadow Claw", "Thunder Fang", "Ice Fang",
 "Fire Fang", "Shadow Sneak", "Mud Bomb", "Psycho Cut", "Zen Headbutt", "Mirror Shot", "Flash Cannon", "Rock Climb",
 "Defog", "Trick Room", "Draco Meteor", "Discharge", "Lava Plume", "Leaf Storm", "Power Whip", "Rock Wrecker",
 "Cross Poison", "Gunk Shot", "Iron Head", "Magnet Bomb", "Stone Edge", "Captivate", "Stealth Rock", "Grass Knot", "Chatter",
 "Judgment", "Bug Bite", "Charge Beam", "Wood Hammer", "Aqua Jet", "Attack Order", "Defend Order", "Heal Order", "Head Smash",
 "Double Hit", "Roar of Time", "Spacial Rend", "Lunar Dance", "Crush Grip", "Magma Storm", "Dark Void", "Seed Flare",
 "Ominous Wind", "Shadow Force"}

local itemNamesList = {
 "None", "Master Ball", "Ultra Ball", "Great Ball", "Poké Ball", "Safari Ball", "Net Ball", "Dive Ball",
 "Nest Ball", "Repeat Ball", "Timer Ball", "Luxury Ball", "Premier Ball", "Dusk Ball", "Heal Ball",
 "Quick Ball", "Cherish Ball", "Potion", "Antidote", "Burn Heal", "Ice Heal", "Awakening", "Parlyz Heal",
 "Full Restore", "Max Potion", "Hyper Potion", "Super Potion", "Full Heal", "Revive", "Max Revive",
 "Fresh Water", "Soda Pop", "Lemonade", "Moomoo Milk", "EnergyPowder", "Energy Root", "Heal Powder",
 "Revival Herb", "Ether", "Max Ether", "Elixir", "Max Elixir", "Lava Cookie", "Berry Juice",
 "Sacred Ash", "HP Up", "Protein", "Iron", "Carbos", "Calcium", "Rare Candy", "PP Up", "Zinc",
 "PP Max", "Old Gateau", "Guard Spec.", "Dire Hit", "X Attack", "X Defend", "X Speed", "X Accuracy",
 "X Special", "X Sp. Def", "Poké Doll", "Fluffy Tail", "Blue Flute", "Yellow Flute", "Red Flute",
 "Black Flute", "White Flute", "Shoal Salt", "Shoal Shell", "Red Shard", "Blue Shard", "Yellow Shard",
 "Green Shard", "Super Repel", "Max Repel", "Escape Rope", "Repel", "Sun Stone", "Moon Stone",
 "Fire Stone", "Thunderstone", "Water Stone", "Leaf Stone", "TinyMushroom", "Big Mushroom", "Pearl",
 "Big Pearl", "Stardust", "Star Piece", "Nugget", "Heart Scale", "Honey", "Growth Mulch",
 "Damp Mulch", "Stable Mulch", "Gooey Mulch", "Root Fossil", "Claw Fossil", "Helix Fossil", "Dome Fossil",
 "Old Amber", "Armor Fossil", "Skull Fossil", "Rare Bone", "Shiny Stone", "Dusk Stone", "Dawn Stone",
 "Oval Stone", "Odd Keystone", "Griseous Orb", "unknown1", "unknown2", "unknown3", "unknown4", "unknown5",
 "unknown6", "unknown7", "unknown8", "unknown9", "unknown10", "unknown11", "unknown12", "unknown13",
 "unknown14", "unknown15", "unknown16", "unknown17", "unknown18", "unknown19", "unknown20", "unknown21",
 "unknown22", "Adamant Orb", "Lustrous Orb", "Grass Mail", "Flame Mail", "Bubble Mail", "Bloom Mail",
 "Tunnel Mail", "Steel Mail", "Heart Mail", "Snow Mail", "Space Mail", "Air Mail", "Mosaic Mail", "Brick Mail",
 "Cheri Berry", "Chesto Berry", "Pecha Berry", "Rawst Berry", "Aspear Berry", "Leppa Berry", "Oran Berry",
 "Persim Berry", "Lum Berry", "Sitrus Berry", "Figy Berry", "Wiki Berry", "Mago Berry", "Aguav Berry",
 "Iapapa Berry", "Razz Berry", "Bluk Berry", "Nanab Berry", "Wepear Berry", "Pinap Berry", "Pomeg Berry",
 "Kelpsy Berry", "Qualot Berry", "Hondew Berry", "Grepa Berry", "Tamato Berry", "Cornn Berry", "Magost Berry",
 "Rabuta Berry", "Nomel Berry", "Spelon Berry", "Pamtre Berry", "Watmel Berry", "Durin Berry",
 "Belue Berry", "Occa Berry", "Passho Berry", "Wacan Berry", "Rindo Berry", "Yache Berry",
 "Chople Berry", "Kebia Berry", "Shuca Berry", "Coba Berry", "Payapa Berry", "Tanga Berry",
 "Charti Berry", "Kasib Berry", "Haban Berry", "Colbur Berry", "Babiri Berry", "Chilan Berry", "Liechi Berry",
 "Ganlon Berry", "Salac Berry", "Petaya Berry", "Apicot Berry", "Lansat Berry", "Starf Berry",
 "Enigma Berry", "Micle Berry", "Custap Berry", "Jaboca Berry", "Rowap Berry", "BrightPowder",
 "White Herb", "Macho Brace", "Exp. Share", "Quick Claw", "Soothe Bell", "Mental Herb", "Choice Band",
 "King's Rock", "SilverPowder", "Amulet Coin", "Cleanse Tag", "Soul Dew", "DeepSeaTooth",
 "DeepSeaScale", "Smoke Ball", "Everstone", "Focus Band", "Lucky Egg", "Scope Lens", "Metal Coat",
 "Leftovers", "Dragon Scale", "Light Ball", "Soft Sand", "Hard Stone", "Miracle Seed", "BlackGlasses",
 "Black Belt", "Magnet", "Mystic Water", "Sharp Beak", "Poison Barb", "NeverMeltIce", "Spell Tag",
 "TwistedSpoon", "Charcoal", "Dragon Fang", "Silk Scarf", "Up-Grade", "Shell Bell", "Sea Incense",
 "Lax Incense", "Lucky Punch", "Metal Powder", "Thick Club", "Stick", "Red Scarf", "Blue Scarf",
 "Pink Scarf", "Green Scarf", "Yellow Scarf", "Wide Lens", "Muscle Band", "Wise Glasses", "Expert Belt",
 "Light Clay", "Life Orb", "Power Herb", "Toxic Orb", "Flame Orb", "Quick Powder", "Focus Sash",
 "Zoom Lens", "Metronome", "Iron Ball", "Lagging Tail", "Destiny Knot", "Black Sludge", "Icy Rock",
 "Smooth Rock", "Heat Rock", "Damp Rock", "Grip Claw", "Choice Scarf", "Sticky Barb", "Power Bracer",
 "Power Belt", "Power Lens", "Power Band", "Power Anklet", "Power Weight", "Shed Shell",
 "Big Root", "Choice Specs", "Flame Plate", "Splash Plate", "Zap Plate", "Meadow Plate", "Icicle Plate",
 "Fist Plate", "Toxic Plate", "Earth Plate", "Sky Plate", "Mind Plate", "Insect Plate",
 "Stone Plate", "Spooky Plate", "Draco Plate", "Dread Plate", "Iron Plate", "Odd Incense",
 "Rock Incense", "Full Incense", "Wave Incense", "Rose Incense", "Luck Incense", "Pure Incense",
 "Protector", "Electirizer", "Magmarizer", "Dubious Disc", "Reaper Cloth", "Razor Claw", "Razor Fang",
 "TM01", "TM02", "TM03", "TM04", "TM05", "TM06", "TM07", "TM08", "TM09", "TM10", "TM11", "TM12",
 "TM13", "TM14", "TM15", "TM16", "TM17", "TM18", "TM19", "TM20", "TM21", "TM22", "TM23", "TM24",
 "TM25", "TM26", "TM27", "TM28", "TM29", "TM30", "TM31", "TM32", "TM33", "TM34", "TM35", "TM36",
 "TM37", "TM38", "TM39", "TM40", "TM41", "TM42", "TM43", "TM44", "TM45", "TM46", "TM47", "TM48",
 "TM49", "TM50", "TM51", "TM52", "TM53", "TM54", "TM55", "TM56", "TM57", "TM58", "TM59", "TM60",
 "TM61", "TM62", "TM63", "TM64", "TM65", "TM66", "TM67", "TM68", "TM69", "TM70", "TM71", "TM72",
 "TM73", "TM74", "TM75", "TM76", "TM77", "TM78", "TM79", "TM80", "TM81", "TM82", "TM83", "TM84",
 "TM85", "TM86", "TM87", "TM88", "TM89", "TM90", "TM91", "TM92", "HM01", "HM02", "HM03", "HM04",
 "HM05", "HM06", "HM07", "HM08", "Explorer Kit", "Loot Sack", "Rule Book", "Poké Radar", "Point Card",
 "Journal", "Seal Case", "Fashion Case", "Seal Bag", "Pal Pad", "Works Key", "Old Charm",
 "Galactic Key", "Red Chain", "Town Map", "Vs. Seeker", "Coin Case", "Old Rod", "Good Rod", "Super Rod",
 "Sprayduck", "Poffin Case", "Bicycle", "Suite Key", "Oak's Letter", "Lunar Wing", "Member Card",
 "Azure Flute", "S.S. Ticket", "Contest Pass", "Magma Stone", "Parcel", "Coupon 1", "Coupon 2",
 "Coupon 3", "Storage Key", "SecretPotion", "Vs. Recorder", "Gracidea", "Secret Key",
 "Apricorn Box", "Unown Report", "Berry Pots", "Dowsing MCHN", "Blue Card", "Slowpoke Tail",
 "Clear Bell", "Card Key", "Basement Key", "SquirtBottle", "Red Scale", "Lost Item", "Pass",
 "Machine Part", "Silver Wing", "Rainbow Wing", "Mystery Egg", "Red Apricorn", "Yellow Apricorn",
 "Blue Apricorn", "Green Apricorn", "Pink Apricorn", "White Apricorn", "Black Apricorn", "Fast Ball",
 "Level Ball", "Lure Ball", "Heavy Ball", "Love Ball", "Friend Ball", "Moon Ball",
 "Sport Ball", "Park Ball", "Photo Album", "GB Sounds", "Tidal Bell", "RageCandyBar", "Data Card 01",
 "Data Card 02", "Data Card 03", "Data Card 04", "Data Card 05", "Data Card 06", "Data Card 07",
 "Data Card 08", "Data Card 09", "Data Card 10", "Data Card 11", "Data Card 12", "Data Card 13",
 "Data Card 14", "Data Card 15", "Data Card 16", "Data Card 17", "Data Card 18", "Data Card 19",
 "Data Card 20", "Data Card 21", "Data Card 22", "Data Card 23", "Data Card 24", "Data Card 25",
 "Data Card 26", "Data Card 27", "Jade Orb", "Lock Capsule", "Red Orb", "Blue Orb", "Enigma Stone"}

local locationNamesList = {
 "Mystery Zone", "Mystery Zone", "Mystery Zone", "Jubilife City", "Jubilife City", "Jubilife City",
 "Jubilife City", "Jubilife City", "Pokétch Co.", "Pokétch Co.", "Pokétch Co.", "Jubilife TV",
 "Jubilife TV", "Jubilife TV", "Jubilife TV", "Jubilife TV", "Jubilife TV", "Jubilife TV",
 "Jubilife TV", "Jubilife City", "Jubilife City", "Jubilife City", "Jubilife City", "Jubilife City",
 "Jubilife City", "Jubilife City", "Jubilife City", "Jubilife City", "Global Terminal",
 "Trainers’ School", "Jubilife City", "Jubilife City", "Jubilife City", "Canalave City",
 "Canalave City", "Canalave City", "Canalave City", "Canalave City", "Canalave Library",
 "Canalave Library", "Canalave Library", "Canalave City", "Canalave City", "Canalave City",
 "Canalave City", "Oreburgh City", "Oreburgh City", "Oreburgh City", "Oreburgh City", "Oreburgh City",
 "Oreburgh City", "Oreburgh City", "Oreburgh City", "Oreburgh City", "Oreburgh City", "Oreburgh City",
 "Oreburgh City", "Oreburgh City", "Oreburgh City", "Mining Museum", "Oreburgh City", "Oreburgh City",
 "Oreburgh City", "Oreburgh City", "Oreburgh City", "Eterna City", "Eterna City", "Eterna City",
 "Eterna City", "Eterna City", "Eterna City", "Cycle Shop", "T.G. Eterna Bldg", "T.G. Eterna Bldg",
 "T.G. Eterna Bldg", "T.G. Eterna Bldg", "Eterna City", "Eterna City", "Eterna City", "Eterna City",
 "Route 206", "Eterna City", "Eterna City", "Eterna City", "Eterna City", "Eterna City", "Hearthome City",
 "Hearthome City", "Hearthome City", "Hearthome City", "Hearthome City", "Hearthome City",
 "Hearthome City", "Hearthome City", "Hearthome City", "Hearthome City", "Hearthome City",
 "Hearthome City", "Hearthome City", "Hearthome City", "Hearthome City", "Hearthome City",
 "Hearthome City", "Hearthome City", "Hearthome City", "Hearthome City", "Hearthome City",
 "Hearthome City", "Hearthome City", "Route 208", "Route 209", "Route 212", "Hearthome City",
 "Hearthome City", "Hearthome City", "Hearthome City", "Poffin House", "Contest Hall", "Contest Hall",
 "Foreign Building", "Pastoria City", "Pastoria City", "Pastoria City", "Pastoria City", "Pastoria City",
 "Pastoria City", "Pastoria City", "Pastoria City", "Pastoria City", "Pastoria City", "Pastoria City",
 "Pastoria City", "Veilstone City", "Veilstone City", "Veilstone City", "Veilstone City", "Game Corner",
 "Veilstone Store", "Veilstone Store", "Veilstone Store", "Veilstone Store", "Veilstone Store",
 "Veilstone Store", "Veilstone City", "Veilstone City", "Veilstone City", "Veilstone City", "Veilstone City",
 "Veilstone City", "Route 215", "Sunyshore City", "Sunyshore City", "Sunyshore City", "Sunyshore City",
 "Sunyshore City", "Sunyshore City", "Sunyshore City", "Sunyshore Market", "Sunyshore City", "Sunyshore City",
 "Sunyshore City", "Sunyshore City", "Sunyshore City", "Sunyshore City", "Vista Lighthouse", "Snowpoint City",
 "Snowpoint City", "Snowpoint City", "Snowpoint City", "Snowpoint City", "Snowpoint City", "Snowpoint City",
 "Pokémon League", "Pokémon League", "Pokémon League", "Pokémon League", "Pokémon League", "Pokémon League",
 "Pokémon League", "Pokémon League", "Pokémon League", "Pokémon League", "Pokémon League", "Pokémon League",
 "Pokémon League", "Pokémon League", "Pokémon League", "Pokémon League", "Fight Area", "Fight Area",
 "Fight Area", "Fight Area", "Battle Park", "Route 225", "Fight Area", "Fight Area", "Mystery Zone",
 "Oreburgh Mine", "Oreburgh Mine", "Oreburgh Mine", "Valley Windworks", "Valley Windworks", "Eterna Forest",
 "Eterna Forest", "Fuego Ironworks", "Fuego Ironworks", "Mystery Zone", "Mt. Coronet", "Mt. Coronet",
 "Mt. Coronet", "Mt. Coronet", "Mt. Coronet", "Mt. Coronet", "Mt. Coronet", "Mt. Coronet", "Mt. Coronet",
 "Mt. Coronet", "Mt. Coronet", "Mt. Coronet", "Mt. Coronet", "Spear Pillar", "Spear Pillar", "Mystery Zone",
 "Pastoria City", "Mystery Zone", "Solaceon Ruins", "Solaceon Ruins", "Solaceon Ruins", "Solaceon Ruins",
 "Solaceon Ruins", "Solaceon Ruins", "Solaceon Ruins", "Solaceon Ruins", "Solaceon Ruins", "Solaceon Ruins",
 "Solaceon Ruins", "Solaceon Ruins", "Solaceon Ruins", "Solaceon Ruins", "Solaceon Ruins", "Solaceon Ruins",
 "Solaceon Ruins", "Solaceon Ruins", "Mystery Zone", "Victory Road", "Victory Road", "Victory Road",
 "Victory Road", "Victory Road", "Victory Road", "Mystery Zone", "Pal Park", "Mystery Zone", "Amity Square",
 "Ravaged Path", "Mystery Zone", "Floaroma Meadow", "Floaroma Meadow", "Oreburgh Gate", "Oreburgh Gate",
 "Fullmoon Island", "Fullmoon Island", "Stark Mountain", "Stark Mountain", "Stark Mountain", "Stark Mountain",
 "Mystery Zone", "Sendoff Spring", "Turnback Cave", "Turnback Cave", "Turnback Cave", "Turnback Cave",
 "Turnback Cave", "Turnback Cave", "Flower Paradise", "Mystery Zone", "Mystery Zone", "Mystery Zone",
 "Snowpoint Temple", "Snowpoint Temple", "Snowpoint Temple", "Snowpoint Temple", "Snowpoint Temple",
 "Snowpoint Temple", "Wayward Cave", "Wayward Cave", "Ruin Maniac Cave", "Trophy Garden", "Iron Island",
 "Iron Island", "Iron Island", "Iron Island", "Iron Island", "Iron Island", "Iron Island", "Old Chateau",
 "Old Chateau", "Old Chateau", "Old Chateau", "Old Chateau", "Old Chateau", "Old Chateau", "Old Chateau",
 "Old Chateau", "Mystery Zone", "Galactic HQ", "Galactic HQ", "Galactic HQ", "Galactic HQ", "Galactic HQ",
 "Galactic HQ", "Lake Verity", "Lake Verity", "Verity Cavern", "Lake Valor", "Lake Valor", "Valor Cavern",
 "Lake Acuity", "Lake Acuity", "Acuity Cavern", "Newmoon Island", "Newmoon Island", "Battle Park", "Battle Park",
 "Mystery Zone", "Mystery Zone", "Battle Tower", "Battle Tower", "Battle Tower", "Battle Tower", "Battle Tower",
 "Battle Tower", "Mystery Zone", "Mystery Zone", "Verity Lakefront", "Verity Lakefront", "Valor Lakefront",
 "Restaurant", "Grand Lake", "Grand Lake", "Acuity Lakefront", "Spring Path", "Route 201", "Route 202",
 "Route 203", "Route 204", "Route 204", "Route 205", "Route 205", "Route 205", "Route 206", "Route 206",
 "Mystery Zone", "Route 207", "Route 208", "Route 208", "Route 209", "Route 209", "Route 209", "Route 209",
 "Route 209", "Route 209", "Route 210", "Route 210", "Route 210", "Route 211", "Route 211", "Route 212",
 "Pokémon Mansion", "Pokémon Mansion", "Pokémon Mansion", "Route 212", "Route 212", "Route 213", "Route 213",
 "Footstep House", "Grand Lake", "Grand Lake", "Grand Lake", "Grand Lake", "Route 214", "Route 214", "Route 215",
 "Route 216", "Route 216", "Route 217", "Route 217", "Route 217", "Route 218", "Route 218", "Route 218",
 "Route 219", "Route 221", "Pal Park", "Route 221", "Route 222", "Route 222", "Route 222", "Route 222",
 "Route 224", "Route 225", "Mystery Zone", "Mystery Zone", "Route 227", "Mystery Zone", "Mystery Zone",
 "Route 228", "Route 229", "Mystery Zone", "Mystery Zone", "Mystery Zone", "Twinleaf Town", "Twinleaf Town",
 "Twinleaf Town", "Twinleaf Town", "Twinleaf Town", "Twinleaf Town", "Twinleaf Town", "Sandgem Town",
 "Sandgem Town", "Sandgem Town", "Sandgem Town", "Sandgem Town", "Sandgem Town", "Sandgem Town", "Sandgem Town",
 "Floaroma Town", "Floaroma Town", "Floaroma Town", "Floaroma Town", "Flower Shop", "Floaroma Town",
 "Floaroma Town", "Solaceon Town", "Solaceon Town", "Solaceon Town", "Solaceon Town", "Pokémon Day Care",
 "Solaceon Town", "Solaceon Town", "Solaceon Town", "Solaceon Town", "Celestic Town", "Celestic Town",
 "Celestic Town", "Celestic Town", "Celestic Town", "Celestic Town", "Celestic Town", "Celestic Town",
 "Survival Area", "Survival Area", "Survival Area", "Survival Area", "Battleground", "Survival Area",
 "Survival Area", "Resort Area", "Resort Area", "Resort Area", "Resort Area", "Resort Area", "Resort Area",
 "Resort Area", "Villa", "Resort Area", "Mystery Zone", "Route 220", "Route 223", "Route 226", "Mystery Zone",
 "Route 230", "Seabreak Path", "Mystery Zone", "Jubilife City", "Canalave City", "Oreburgh City", "Eterna City",
 "Hearthome City", "Pastoria City", "Veilstone City", "Sunyshore City", "Snowpoint City", "Pokémon League",
 "Fight Area", "Sandgem Town", "Floaroma Town", "Solaceon Town", "Celestic Town", "Survival Area", "Resort Area",
 "Canalave City", "Café", "Battle Tower", "Galactic HQ", "Pokémon League", "Pokémon League", "Galactic HQ",
 "Route 225", "Route 226", "Route 227", "Route 228", "Route 228", "Route 228", "Great Marsh", "Great Marsh",
 "Great Marsh", "Great Marsh", "Great Marsh", "Great Marsh", "Hall of Origin", "Hall of Origin",
 "Ruin Maniac Cave", "Maniac Tunnel", "Iron Island", "Solaceon Ruins", "Vista Lighthouse", "Jubilife City",
 "Turnback Cave", "Turnback Cave", "Turnback Cave", "Turnback Cave", "Turnback Cave", "Turnback Cave",
 "Turnback Cave", "Turnback Cave", "Turnback Cave", "Turnback Cave", "Turnback Cave", "Turnback Cave",
 "Turnback Cave", "Turnback Cave", "Turnback Cave", "Turnback Cave", "Turnback Cave", "Turnback Cave",
 "Turnback Cave", "Turnback Cave", "Turnback Cave", "Turnback Cave", "Turnback Cave", "Turnback Cave",
 "Turnback Cave", "Turnback Cave", "Turnback Cave", "Turnback Cave", "Turnback Cave", "Turnback Cave",
 "Turnback Cave", "Turnback Cave", "Turnback Cave", "Turnback Cave", "Turnback Cave", "Turnback Cave",
 "Turnback Cave", "Turnback Cave", "Turnback Cave", "Turnback Cave", "Contest Hall", "Battle Frontier",
 "Battle Frontier", "Battle Tower", "Battle Factory", "Battle Hall", "Battle Castle", "Battle Arcade",
 "Veilstone Store", "Global Terminal", "Global Terminal", "Galactic HQ", "Distortion World", "ROTOM’s Room",
 "T.G. Eterna Bldg", "Distortion World", "Distortion World", "Distortion World", "Distortion World",
 "Distortion World", "Distortion World", "Distortion World", "Distortion World", "Distortion World",
 "Distortion World", "Distortion World", "Spear Pillar", "Spear Pillar", "Jubilife City", "Iron Island",
 "Iron Ruins", "Mt. Coronet", "Iceberg Ruins", "Route 228", "Rock Peak Ruins"}

local statusConditionNamesList = {"None", "SLP", "PSN", "BRN", "FRZ", "PAR", "PSN"}

local mapAttributeData = {
 0, 0, 2, 2, 0, 2, 2, 0, 2, 0, 0, 2, 0, 0, 0, 0,
 3, 3, 3, 1, 1, 3, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0,
 0, 0, 3, 0, 2, 2, 0, 0, 0, 0, 3, 0, 0, 0, 0, 0,
 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
 0, 0, 2, 1, 0, 0, 0, 2, 1, 0, 0, 2, 1, 0, 0, 0,
 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
 0, 0, 0, 0, 0, 0, 2, 2, 0, 0, 0, 0, 0, 0, 0, 0,
 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0}

emu.reset()

local gameCode = read32Bit(0x2FFFE0C)
local gameVersionCode = band(gameCode, 0xFFFFFF)
local gameVersion = ""
local gameLanguageCode = rshift(gameCode, 24)
local gameLanguage = ""
local wrongGameVersion = true

if gameVersionCode == 0x414441 then  -- Check game version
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

local mtIndexAddr, pidPointerAddr, delayAddr, currentSeedAddr, mtSeedAddr, trainerIDsPointerAddr, tempCurrentSeedDuringBattleAddr
local koreanOffset = 0

if gameLanguageCode == 0x44 then  -- Check game language and set addresses
 gameLanguage = "GER"
 mtIndexAddr = 0x21009D0
 pidPointerAddr = 0x2101ECC
 delayAddr = 0x21BF848
 currentSeedAddr = 0x21BFCB4
 mtSeedAddr = 0x21BFCB8
 trainerIDsPointerAddr = 0x21C0934
 tempCurrentSeedDuringBattleAddr = 0x27E3634
elseif gameLanguageCode == 0x45 then
 gameLanguage = "EUR/USA"
 mtIndexAddr = 0x2100834
 pidPointerAddr = 0x2101D2C
 delayAddr = 0x21BF6A8
 currentSeedAddr = 0x21BFB14
 mtSeedAddr = 0x21BFB18
 trainerIDsPointerAddr = 0x21C0794
 tempCurrentSeedDuringBattleAddr = 0x27E3634
elseif gameLanguageCode == 0x46 then
 gameLanguage = "FRE"
 mtIndexAddr = 0x2100A10
 pidPointerAddr = 0x2101F0C
 delayAddr = 0x21BF888
 currentSeedAddr = 0x21BFCF4
 mtSeedAddr = 0x21BFCF8
 trainerIDsPointerAddr = 0x21C0974
 tempCurrentSeedDuringBattleAddr = 0x27E3634
elseif gameLanguageCode == 0x49 then
 gameLanguage = "ITA"
 mtIndexAddr = 0x2100990
 pidPointerAddr = 0x2101E8C
 delayAddr = 0x21BF808
 currentSeedAddr = 0x21BFC74
 mtSeedAddr = 0x21BFC78
 trainerIDsPointerAddr = 0x21C08F4
 tempCurrentSeedDuringBattleAddr = 0x27E3634
elseif gameLanguageCode == 0x4A then
 gameLanguage = "JPN"
 mtIndexAddr = 0x20FFC28
 pidPointerAddr = 0x210112C
 delayAddr = 0x21BEAA8
 currentSeedAddr = 0x21BEF14
 mtSeedAddr = 0x21BEF18
 trainerIDsPointerAddr = 0x21BFB94
 tempCurrentSeedDuringBattleAddr = 0x27E3634
elseif gameLanguageCode == 0x4B then
 gameLanguage = "KOR"
 koreanOffset = 0x44
 mtIndexAddr = 0x2101710
 pidPointerAddr = 0x2102C2C
 delayAddr = 0x21C05A8
 currentSeedAddr = 0x21C0A14
 mtSeedAddr = 0x21C0A18
 trainerIDsPointerAddr = 0x21C1694
 tempCurrentSeedDuringBattleAddr = 0x27E3634
elseif gameLanguageCode == 0x53 then
 gameLanguage = "SPA"
 mtIndexAddr = 0x2100A30
 pidPointerAddr = 0x2101F2C
 delayAddr = 0x21BF8A8
 currentSeedAddr = 0x21BFD14
 mtSeedAddr = 0x21BFD18
 trainerIDsPointerAddr = 0x21C0994
 tempCurrentSeedDuringBattleAddr = 0x27E3634
end

function printGameInfo()
 if gameVersion == "" then  -- Print game info
  print("Version: Unknown game")
 elseif gameVersion ~= "Platinum" then
  print(string.format("Version: %s - Wrong game version! Use Platinum instead\n", gameVersion))
 elseif gameLanguage == "" then
  print("Version: "..gameVersion)
  print("Language: Unknown language\n")
 else
  wrongGameVersion = false
  print("Version: "..gameVersion)
  print(string.format("Language: %s\n", gameLanguage))
 end
end

printGameInfo()

local mode, index = {"None", "Capture", "Breeding", "Roamer", "Pandora", "Pokemon Info"}, 1

function setBackgroundBoxes()  -- Set transparent black boxes
 if mode[index] == "Capture" or mode[index] == "Breeding" or mode[index] == "Pokemon Info" then
  gui.box(1, -191, 156, -59, "#0000007F", "#0000007F")
 elseif mode[index] == "Roamer" then
  gui.box(1, -191, 156, -70, "#0000007F", "#0000007F")
 end

 gui.box(1, 55, 164, 66, "#0000007F", "#0000007F")

 if mode[index] ~= "None" then
  gui.box(151, 180, 254, 190, "#0000007F", "#0000007F")
  gui.box(193, -24, 254, -2, "#0000007F", "#0000007F")
 end
end

local dateTime = {["month"] = 1, ["day"] = 1, ["year"] = 0, ["hour"] = 0, ["minute"] = 0, ["second"] = 0}

function setDateTime()
 local dateTimeAddr = 0x23FFDE8

 dateTime["year"] = string.format("%02X", read8Bit(dateTimeAddr))
 dateTime["month"] = string.format("%02X", read8Bit(dateTimeAddr + 0x1))
 dateTime["day"] = string.format("%02X", read8Bit(dateTimeAddr + 0x2))
 dateTime["hour"] = string.format("%02X", read8Bit(dateTimeAddr + 0x4) % 0x40)
 dateTime["minute"] = string.format("%02X", read8Bit(dateTimeAddr + 0x5))
 dateTime["second"] = string.format("%02X", read8Bit(dateTimeAddr + 0x6))
end

function drawArrowLeft(a, b, c)
 gui.line(a, b + 3, a + 2, b + 5, c)
 gui.line(a, b + 3, a + 2, b + 1, c)
 gui.line(a, b + 3, a + 6, b + 3, c)
end

function drawArrowRight(a, b, c)
 gui.line(a, b + 3, a - 2, b + 5, c)
 gui.line(a, b + 3, a - 2, b + 1, c)
 gui.line(a, b + 3, a - 6, b + 3, c)
end

local prevKey = {}

function getTabInput()
 local leftArrowColor = "gray"
 local rightArrowColor = "gray"
 local key = input.get()

 if (key["1"] or key["numpad1"]) and (not prevKey["1"] and not prevKey["numpad1"]) then
  leftArrowColor = "orange"
  index = index - 1 < 1 and 6 or index - 1
 elseif (key["2"] or key["numpad2"]) and (not prevKey["2"] and not prevKey["numpad2"]) then
  rightArrowColor = "orange"
  index = index + 1 > 6 and 1 or index + 1
 end

 prevKey = key
 gui.text(2, 57, "Mode: "..mode[index])
 drawArrowLeft(113, 57, leftArrowColor)
 gui.text(121, 57, "1 - 2")
 drawArrowRight(159, 57, rightArrowColor)
end

function buildSeedFromDelay(delay)
 local ab = ((dateTime["month"] * dateTime["day"]) + dateTime["minute"] + dateTime["second"]) % 0x100
 local cd = dateTime["hour"]
 local efgh = dateTime["year"] + delay

 return ((ab * 0x1000000) + (cd * 0x10000) + efgh) % 0x100000000
end

local prevMTSeed, initialSeed, tempCurrentSeed, mtCounter, hitDelay , hitDate, battleStartJumpFlag = 0, 0, 0, 0, 0, "2000/01/01\n00:00:00", false

function setInitialSeed(mtSeed, delay)
 if prevMTSeed ~= mtSeed and delay ~= 0 then
  prevMTSeed = mtSeed
  initialSeed = mtSeed
  tempCurrentSeed = mtSeed
  local mtSeedTest = buildSeedFromDelay(delay)
  local mtSeedTest2 = buildSeedFromDelay(delay - 1)
  local mtSeedTest3 = buildSeedFromDelay(delay - 2)
  local initilSeedGenerationFlag = mtSeed == mtSeedTest and 0 or mtSeed == mtSeedTest2 and 1 or
                                   mtSeed == mtSeedTest3 and 2 or nil

  if initilSeedGenerationFlag then
   print(string.format("Initial Seed: %08X", initialSeed))
   hitDelay = delay - initilSeedGenerationFlag
   hitDate = string.format("20%s/%s/%s\n%s:%s:%s", dateTime["year"], dateTime["month"], dateTime["day"],
                           dateTime["hour"], dateTime["minute"], dateTime["second"])
  end
 elseif delay == 0 then
  prevMTSeed = 0
  initialSeed = 0
  tempCurrentSeed = 0
  mtCounter = 0
  hitDelay = 0
  hitDate = "2000/01/01\n00:00:00"
  battleStartJumpFlag = false
 end
end

function LCRNG(s, mul, sum)
 local a = rshift(mul, 16) * (s % 0x10000) + rshift(s, 16) * (mul % 0x10000)
 local b = (mul % 0x10000) * (s % 0x10000) + (a % 0x10000) * 0x10000 + sum

 return b % 0x100000000
end

function LCRNGDistance(state0, state1)
 local mask = 1
 local dist = 0

 if state0 ~= state1 then
  for _, data in ipairs(JUMP_DATA) do
   local mult, add = unpack(data)

   if state0 == state1 then
    break
   end

   if band(bxor(state0, state1), mask) ~= 0 then
    state0 = LCRNG(state0, mult, add)
    dist = dist + mask
   end

   mask = lshift(mask, 1)
  end

  tempCurrentSeed = state1
 end

 return dist > 999 and dist - 0x100000000 or dist
end

local lastCurrentSeedBeforeBattle, advances = 0, 0

function getRngInfo()
 local mtSeed = read32Bit(mtSeedAddr)
 local current = read32Bit(currentSeedAddr)
 local delay = read32Bit(delayAddr)
 local mtIndex = read32Bit(mtIndexAddr)

 if mtSeed == current then  -- Set the initial seed when the MT seed is equal to the LCRNG current seed
  setInitialSeed(mtSeed, delay)
 elseif prevMTSeed ~= mtSeed then  -- Check when the value of the MT seed changes in RAM
  if mtIndex ~= 624 and initialSeed ~= 0 then  -- Avoid advancing the MT counter when the MT seed changes the first time
   mtCounter = mtCounter + 1
  end

  prevMTSeed = mtSeed
 elseif tempCurrentSeed == read32Bit(tempCurrentSeedDuringBattleAddr) and tempCurrentSeed ~= 0 then  -- Check when current seed is set on battle temp current seed address
  lastCurrentSeedBeforeBattle = tempCurrentSeed
  battleStartJumpFlag = true
 elseif current == lastCurrentSeedBeforeBattle then  -- Check when battle ends
  battleStartJumpFlag = false
 end

 if not battleStartJumpFlag then  -- Calculate prng jumps only when not in battle
  advances = mtSeed == current and 0 or advances + LCRNGDistance(tempCurrentSeed, current)
 end

 local mtAdvances = (mtIndex - 624) + (mtCounter * 624)

 if mtAdvances < 0 and initialSeed ~= 0 then  -- Avoid negative MT advances (this may happens in korean games)
  mtCounter = mtCounter + 1
 end

 return current, mtAdvances, delay
end

local showInitialSeedInfoText = true

function getInitialSeedInfoInput()
 local key = input.get()

 if key["7"] or key["numpad7"] then
  showInitialSeedInfoText = false
 elseif key["8"] or key["numpad8"] then
  showInitialSeedInfoText = true
 end

 gui.box(1, 180, 110, 190, "#0000007F", "#0000007F")
 gui.text(2, 182, showInitialSeedInfoText and "7 - Hide Seed info" or "8 - Show Seed info")
end

function showInitialSeedInfo(delay)
 local delayOffset = mode[index] == "Pandora" and 43 or 21

 gui.box(1, 67, 164, 141, "#0000007F", "#0000007F")
 gui.text(2, 68, string.format("Next Initial Seed: %08X", buildSeedFromDelay(delay + delayOffset, true)))
 gui.text(2, 79, string.format("Next Delay: %d", delay + delayOffset))
 gui.text(2, 90, string.format("Delay: %d", delay))
 gui.text(2, 101, string.format("Hit Delay: %d", hitDelay))
 gui.text(2, 112, string.format("Hit Date/Hour:\n%s", hitDate))
end

function showDateTime()
 if mode[index] ~= "None" then
  gui.box(193, 0, 254, 22, "#0000007F", "#0000007F")
  gui.text(194, 2, string.format("20%s/%s/%s", dateTime["year"], dateTime["month"], dateTime["day"]))
  gui.text(194, 13, string.format("%s:%s:%s", dateTime["hour"], dateTime["minute"], dateTime["second"]))
 end
end

local showRngInfoText = true

function showRngInfo()
 local currentSeed, mtAdvances, delay = getRngInfo()

 if showRngInfoText and mode[index] ~= "None" then
  gui.box(1, 0, 134, 44, "#0000007F", "#0000007F")
  gui.text(2, 2, string.format("Initial Seed: %08X", initialSeed))
  gui.text(2, 13, string.format("Current Seed: %08X", currentSeed))
  gui.text(2, 24, string.format("LCRNG Advances: %d", advances))
  gui.text(2, 35, string.format("MT Advances: %d", mtAdvances))

  getInitialSeedInfoInput()

  if showInitialSeedInfoText then
   showInitialSeedInfo(delay)
   showDateTime()
  end
 end
end

function getRngInfoInput()
 local key = input.get()

 if key["6"] or key["numpad6"] then
  showRngInfoText = true
 elseif key["5"] or key["numpad5"] then
  showRngInfoText = false
 end

 gui.text(152, 182, showRngInfoText and "5 - Hide RNG info" or "6 - Show RNG info")
end

function getTrainerIDs()
 local trainerIDsAddr = read32Bit(trainerIDsPointerAddr) + 0x8C
 local trainerIDs = read32Bit(trainerIDsAddr)
 local TID = band(trainerIDs, 0xFFFF)
 local SID = rshift(trainerIDs, 16)

 return TID, SID
end

function showTrainerIDs()
 local trainerTID, trainerSID = getTrainerIDs()

 gui.text(194, -22, string.format("TID: %d", trainerTID))
 gui.text(194, -11, string.format("SID: %d", trainerSID))
end

local prevKeySlot, slotIndex = {}, 0

function getSlotInput()
 local leftSlotArrowColor = "gray"
 local rightSlotArrowColor = "gray"
 local key = input.get()

 if (key["3"] or key["numpad3"]) and (not prevKeySlot["3"] and not prevKeySlot["numpad3"]) then
  leftSlotArrowColor = "orange"
  slotIndex = slotIndex - 1 < 0 and 1 or slotIndex - 1
 elseif (key["4"] or key["numpad4"]) and (not prevKeySlot["4"] and not prevKeySlot["numpad4"]) then
  rightSlotArrowColor = "orange"
  slotIndex = slotIndex + 1 > 1 and 0 or slotIndex + 1
 end

 prevKeySlot = key
 gui.box(160, -191, 254, -180, "#0000007F", "#0000007F")
 drawArrowLeft(161, -189, leftSlotArrowColor)
 gui.text(169, -189, "3 - 4")
 drawArrowRight(207, -189, rightSlotArrowColor)
 gui.text(212, -189, "Slot: "..slotIndex + 1)

 return slotIndex
end

function getOffset(offsetType, orderIndex)
 local offsets = {["growth"] = {0,0,0,0,0,0, 1,1,2,3,2,3, 1,1,2,3,2,3, 1,1,2,3,2,3},
                  ["attack"] = {1,1,2,3,2,3, 0,0,0,0,0,0, 2,3,1,1,3,2, 2,3,1,1,3,2}}

 return offsets[offsetType][orderIndex]
end

function shinyCheck(PID, trainerTID, trainerSID)
 trainerTID = trainerTID or nil
 trainerSID = trainerSID or nil

 if not trainerTID then
  trainerTID, trainerSID = getTrainerIDs()
 end

 local lowPID = band(PID, 0xFFFF)
 local highPID = rshift(PID, 16)
 local shinyTypeValue = bxor(bxor(trainerTID, trainerSID), bxor(lowPID, highPID))

 if shinyTypeValue < 8 then
  return "green", shinyTypeValue == 0 and " (Square)" or " (Star)"
 end

 return nil, ""
end

function getBits(a, b, d)
 return rshift(a, b) % lshift(1, d)
end

function getIVs(ivsValue)
 local hpIV  = getBits(ivsValue, 0, 5)
 local atkIV = getBits(ivsValue, 5, 5)
 local defIV = getBits(ivsValue, 10, 5)
 local spdIV = getBits(ivsValue, 15, 5)
 local spAtkIV = getBits(ivsValue, 20, 5)
 local spDefIV = getBits(ivsValue, 25, 5)

 return hpIV, atkIV, defIV, spAtkIV, spDefIV, spdIV
end

function getHPTypeAndPower(hpIV, atkIV, defIV, spAtkIV, spDefIV, spdIV)
 local hpType = floor(((band(hpIV, 1) + (2 * band(atkIV, 1)) + (4 * band(defIV, 1)) + (8 * band(spdIV, 1)) + (16 * band(spAtkIV, 1))
                + (32 * band(spDefIV, 1))) * 15) / 63)
 local hpPower = floor((((band(rshift(hpIV, 1), 1) + (2 * band(rshift(atkIV, 1), 1)) + (4 * band(rshift(defIV, 1), 1)) + (8 * band(rshift(spdIV, 1), 1))
                 + (16 * band(rshift(spAtkIV, 1), 1)) + (32 * band(rshift(spDefIV, 1), 1))) * 40) / 63)) + 30

 return hpType, hpPower
end

function getIVColor(value)
 if value >= 30 then
  return "green"
 elseif value >= 1 and value <= 5 then
  return "orange"
 elseif value < 1 then
  return "red"
 end

 return nil  -- IV value from 6 to 29
end

function showIVsAndHP(ivsValue)
 local hpIV, atkIV, defIV, spAtkIV, spDefIV, spdIV = getIVs(ivsValue)
 local hpType, hpPower = getHPTypeAndPower(hpIV, atkIV, defIV, spAtkIV, spDefIV, spdIV)

 gui.text(2, -145, "IVs:")
 gui.text(32, -145, string.format("%02d", hpIV), getIVColor(hpIV))
 gui.text(44, -145, "/")
 gui.text(50, -145, string.format("%02d", atkIV), getIVColor(atkIV))
 gui.text(62, -145, "/")
 gui.text(68, -145, string.format("%02d", defIV), getIVColor(defIV))
 gui.text(80, -145, "/")
 gui.text(86, -145, string.format("%02d", spAtkIV), getIVColor(spAtkIV))
 gui.text(98, -145, "/")
 gui.text(104, -145, string.format("%02d", spDefIV), getIVColor(spDefIV))
 gui.text(116, -145, "/")
 gui.text(122, -145, string.format("%02d", spdIV), getIVColor(spdIV))

 gui.text(2, -134, "HPower: "..HPTypeNamesList[hpType + 1].." "..hpPower)
end

function showMoves(moveIndexesList)
 gui.text(2, -101, "Move: "..moveNamesList[moveIndexesList[1] > 468 and 1 or moveIndexesList[1]])
 gui.text(2, -90, "Move: "..moveNamesList[moveIndexesList[2] > 468 and 1 or moveIndexesList[2]])
 gui.text(2, -79, "Move: "..moveNamesList[moveIndexesList[3] > 468 and 1 or moveIndexesList[3]])
 gui.text(2, -68, "Move: "..moveNamesList[moveIndexesList[4] > 468 and 1 or moveIndexesList[4]])
end

function showPP(movePPList)
 gui.text(120, -101, "PP: "..(movePPList[1] < 100 and movePPList[1] or 0))
 gui.text(120, -90, "PP: "..(movePPList[2] < 100 and movePPList[2] or 0))
 gui.text(120, -79, "PP: "..(movePPList[3] < 100 and movePPList[3] or 0))
 gui.text(120, -68, "PP: "..(movePPList[4] < 100 and movePPList[4] or 0))
end

function showPokemonIDs(trainerTID, trainerSID)
 gui.text(194, -22, string.format("TID: %d", trainerTID))
 gui.text(194, -11, string.format("SID: %d", trainerSID))
end

function showInfo(pidAddr)
 local pokemonPID = read32Bit(pidAddr)
 local checksum = read16Bit(pidAddr + 0x6)
 local orderIndex = (rshift(band(pokemonPID, 0x3E000), 0xD) % 24) + 1
 local move = {}
 local movePP = {}
 local ivsPart = {}

 local growthOffset = getOffset("growth", orderIndex) * 32
 local attacksOffset = getOffset("attack", orderIndex) * 32
 local prng = checksum

 for i = 1, getOffset("growth", orderIndex) do
  prng = LCRNG(prng, 0x5F748241, 0xCBA72510)  -- 16 cycles
 end

 prng = LCRNG(prng, 0x41C64E6D, 0x6073)
 local speciesDexIndex = bxor(read16Bit(pidAddr + growthOffset + 0x8), rshift(prng, 16))

 prng = LCRNG(prng, 0x41C64E6D, 0x6073)
 local heldItemIndex = bxor(read16Bit(pidAddr + growthOffset + 0xA), rshift(prng, 16)) + 1

 local OTID, OTSID = nil, nil

 if mode[index] == "Pokemon Info" then
  prng = LCRNG(prng, 0x41C64E6D, 0x6073)
  OTID = bxor(read16Bit(pidAddr + growthOffset + 0xC), rshift(prng, 16))
  prng = LCRNG(prng, 0x41C64E6D, 0x6073)
  OTSID = bxor(read16Bit(pidAddr + growthOffset + 0xE), rshift(prng, 16))
 else
  prng = LCRNG(prng, 0xC2A29A69, 0xE97E7B6A)  -- 2 cycles
 end

 local shinyTypeTextColor, shinyType = shinyCheck(pokemonPID, OTID, OTSID)

 prng = LCRNG(prng, 0x807DBCB5, 0x52713895)  -- 3 cycles
 local abilityIndex = bxor(read16Bit(pidAddr + growthOffset + 0x14), rshift(prng, 16))
 abilityIndex = getBits(abilityIndex, 8, 8)

 prng = checksum

 for i = 1, getOffset("attack", orderIndex) do
  prng = LCRNG(prng, 0x5F748241, 0xCBA72510)  -- 16 cycles
 end

 prng = LCRNG(prng, 0x41C64E6D, 0x6073)
 move[1] = bxor(read16Bit(pidAddr + attacksOffset + 0x8), rshift(prng, 16)) + 1
 prng = LCRNG(prng, 0x41C64E6D, 0x6073)
 move[2] = bxor(read16Bit(pidAddr + attacksOffset + 0xA), rshift(prng, 16)) + 1
 prng = LCRNG(prng, 0x41C64E6D, 0x6073)
 move[3] = bxor(read16Bit(pidAddr + attacksOffset + 0xC), rshift(prng, 16)) + 1
 prng = LCRNG(prng, 0x41C64E6D, 0x6073)
 move[4] = bxor(read16Bit(pidAddr + attacksOffset + 0xE), rshift(prng, 16)) + 1

 prng = LCRNG(prng, 0x41C64E6D, 0x6073)
 local movePPAux = bxor(read16Bit(pidAddr + attacksOffset + 0x10), rshift(prng, 16))
 movePP[1] = getBits(movePPAux, 0, 8)
 movePP[2] = getBits(movePPAux, 8, 8)
 prng = LCRNG(prng, 0x41C64E6D, 0x6073)
 movePPAux = bxor(read16Bit(pidAddr + attacksOffset + 0x12), rshift(prng, 16))
 movePP[3] = getBits(movePPAux, 0, 8)
 movePP[4] = getBits(movePPAux, 8, 8)

 prng = LCRNG(prng, 0x807DBCB5, 0x52713895)  -- 3 cycles
 ivsPart[1] = bxor(read16Bit(pidAddr + attacksOffset + 0x18), rshift(prng, 16))
 prng = LCRNG(prng, 0x41C64E6D, 0x6073)
 ivsPart[2] = bxor(read16Bit(pidAddr + attacksOffset + 0x1A), rshift(prng, 16))
 local ivsValue = lshift(ivsPart[2], 16) + ivsPart[1]

 local isEgg = getBits(ivsValue, 30, 1) == 1
 local natureIndex = (pokemonPID % 25) + 1

 if mode[index] ~= "Breeding" or isEgg then
  gui.text(2, -189, "Species: "..speciesNamesList[(speciesDexIndex > 493 or speciesDexIndex < 1) and 1 or speciesDexIndex])
  gui.text(2, -178, "PID:")
  gui.text(32, -178, string.format("%08X%s", pokemonPID, shinyType), shinyTypeTextColor)
  gui.text(2, -167, "Nature: "..natureNamesList[(natureIndex > 25 or natureIndex == nil) and 1 or natureIndex])
  gui.text(2, -156, string.format("Ability: %s (%s)", abilityNamesList[(abilityIndex > 123 or abilityIndex < 1) and 1 or abilityIndex],
           abilityIndex == pokemonAbilities[(speciesDexIndex > 493 or speciesDexIndex < 1) and 1 or speciesDexIndex][1] and "0" or "1"))

  showIVsAndHP(ivsValue)

  gui.text(2, -123, "Held item: "..itemNamesList[(heldItemIndex > 537) and 1 or heldItemIndex])

  showMoves(move)
  showPP(movePP)

  if mode[index] == "Pokemon Info" then
   showPokemonIDs(OTID, OTSID)
  end
 end
end

function getHighGrassMod(matr)
 local isPlayerOnLongGrass = matr == 0x3

 return isPlayerOnLongGrass and 30 or 0
end

function getBikeMod()
 local isPlayerOnBike = read8Bit(read32Bit(pidPointerAddr) + 0xE304) == 0x1

 return isPlayerOnBike and 30 or 0
end

function setMovementRate(matr)
 local rate = 40  -- Base wild encounter rate is 40
 rate = rate + getHighGrassMod(matr)
 rate = rate + getBikeMod()

 return rate
end

function getTileRate(matr)
 local isWaterArea = band(mapAttributeData[matr + 1], 0x1) ~= 0
 local isCaveArea = matr == 0x8

 return (isWaterArea or isCaveArea) and 10 or 30
end

function getLeadAbility(pidAddr)
 local pokemonPID = read32Bit(pidAddr)
 local checksum = read16Bit(pidAddr + 0x6)
 local orderIndex = (rshift(band(pokemonPID, 0x3E000), 0xD) % 24) + 1

 local growthOffset = getOffset("growth", orderIndex) * 32
 local prng = checksum

 for i = 1, getOffset("growth", orderIndex) do
  prng = LCRNG(prng, 0x5F748241, 0xCBA72510)  -- 16 cycles
 end

 prng = LCRNG(prng, 0x9B355305, 0xAFC58AC9)  -- 7 cycles
 local abilityIndex = bxor(read16Bit(pidAddr + growthOffset + 0x14), rshift(prng, 16))

 return getBits(abilityIndex, 8, 8)
end

function getAbilityEffectType(pidAddr)
 local partyLeadAbility = getLeadAbility(pidAddr)

 if partyLeadAbility == 0x23 or partyLeadAbility == 0x47 or partyLeadAbility == 0x63 then  -- Illuminate / Arena Trap / No Guard
  return 2
 elseif partyLeadAbility == 0x8 then  -- Sand Veil
  local weatherIndex = read8Bit(read32Bit(pidPointerAddr) + 0xE2DA)

  if weatherIndex == 0xA then  -- Sand Veil effect is active only during the sandstorm
   return 1
  end
 elseif partyLeadAbility == 0x51 then  -- Snow Cloak
  local weatherIndex = read8Bit(read32Bit(pidPointerAddr) + 0xE2DA)

  if weatherIndex >= 0x5 and weatherIndex <= 0x7 then  -- Snow Cloak effect is active only during the snowing and the snowstorms
   return 1
  end
 elseif partyLeadAbility == 0x1 or partyLeadAbility == 0x49 or partyLeadAbility == 0x5F then  -- Stench / White Smoke / Quick Feet
  return 1
 end

 return 0
end

function getAbilityEffectMod(rate, pidAddr)
 local partyLeadAbilityEffectType = getAbilityEffectType(pidAddr)

 return partyLeadAbilityEffectType == 1 and floor(rate / 2) or partyLeadAbilityEffectType == 2 and rate * 2 or rate
end

function getActiveFluteType()
 local fluteFlagsAddr = read32Bit(pidPointerAddr) + 0x15069
 local fluteActiveEffectFlag = read8Bit(fluteFlagsAddr)

 return fluteActiveEffectFlag
end

function getFluteEffectMod(rate)
 local activeFluteType = getActiveFluteType()
 local isBlackFluteActive = activeFluteType == 1
 local isWhiteFluteActive = activeFluteType == 2

 return isBlackFluteActive and floor(rate / 2) or isWhiteFluteActive and rate + floor(rate / 2) or rate
end

function getLeadHeldItem(pidAddr)
 local pokemonPID = read32Bit(pidAddr)
 local checksum = read16Bit(pidAddr + 0x6)
 local orderIndex = (rshift(band(pokemonPID, 0x3E000), 0xD) % 24) + 1

 local growthOffset = getOffset("growth", orderIndex) * 32
 local prng = checksum

 for i = 1, getOffset("growth", orderIndex) do
  prng = LCRNG(prng, 0x5F748241, 0xCBA72510)  -- 16 cycles
 end

 prng = LCRNG(prng, 0xC2A29A69, 0xE97E7B6A)  -- 2 cycles
 return bxor(read16Bit(pidAddr + growthOffset + 0xA), rshift(prng, 16))
end

function getTagOrIncenseEffectMod(rate, pidAddr)
 local partyLeadHeldItem = getLeadHeldItem(pidAddr)
 local isPartyLeadHoldingCleanseTag = partyLeadHeldItem == 0xE0
 local isPartyLeadHoldingPureIncense = partyLeadHeldItem == 0x140

 return (isPartyLeadHoldingCleanseTag or isPartyLeadHoldingPureIncense) and floor((rate * 2) / 3) or rate
end

function setEncounterRate(matr, pidAddr)
 local partyAddr = pidAddr + 0xD094
 local rate = getTileRate(matr)
 rate = getAbilityEffectMod(rate, partyAddr)
 rate = getFluteEffectMod(rate)
 rate = getTagOrIncenseEffectMod(rate, partyAddr)

 return rate
end

function coolDownEndCheck(rate, steps, currentSteps)
 local mapRate = 8 - rshift(floor(lshift(rate, 8) / 10), 8)

 return steps + currentSteps >= mapRate and true or false
end

function getEncounterCheckValue(seed)
 return floor(rshift(seed, 16) / 0x290)
end

function getEncounterMissingSteps(movement, encounter)
 local currentCoolDownStepsAddr = read32Bit(pidPointerAddr) + 0x2E834 + koreanOffset
 local currentCoolDownSteps = read8Bit(currentCoolDownStepsAddr)
 local wildEncounterSeed = read32Bit(currentSeedAddr)
 local missingSteps, coolDownSteps = 0, 0

 while not battleStartJumpFlag do
  local isCoolDownEnded = true

  if not coolDownEndCheck(encounter, coolDownSteps, currentCoolDownSteps) then
   wildEncounterSeed = LCRNG(wildEncounterSeed, 0x41C64E6D, 0x6073)

   if getEncounterCheckValue(wildEncounterSeed) >= 5 then
    coolDownSteps = coolDownSteps + 1
    isCoolDownEnded = false
   end
  end

  if isCoolDownEnded then
   wildEncounterSeed = LCRNG(wildEncounterSeed, 0x41C64E6D, 0x6073)
   missingSteps = missingSteps + 1

   if getEncounterCheckValue(wildEncounterSeed) < movement then
    wildEncounterSeed = LCRNG(wildEncounterSeed, 0x41C64E6D, 0x6073)

    if getEncounterCheckValue(wildEncounterSeed) < encounter then
     break
    end
   end
  end
 end

 return missingSteps + coolDownSteps, coolDownSteps
end

function showEncounterMissingSteps(pidAddr)
 local mapAttributeAddr = read32Bit(pidPointerAddr) + 0x30908 + koreanOffset
 local mapAttribute = read8Bit(mapAttributeAddr)
 local isEncounterArea = band(mapAttributeData[mapAttribute + 1], 0x2) ~= 0
 local encounterMissingSteps, coolDownSteps = 0, 0

 if isEncounterArea then
  local movementRate = setMovementRate(mapAttribute)
  local encounterRate = setEncounterRate(mapAttribute, pidAddr)
  encounterMissingSteps, coolDownSteps = getEncounterMissingSteps(movementRate, encounterRate)
 end

 gui.box(1, -48, 176, -26, "#0000007F", "#0000007F")
 gui.text(2, -46, ("Encounters cooldown? "..(coolDownSteps == 0 and "No" or "Yes")))
 gui.text(2, -35, ("Steps for wild encounter: "..encounterMissingSteps))
end

function showPartyEggInfo(pidAddr)
 local partyAddr = pidAddr + 0xD094
 local partySlotsCounterAddr = pidAddr + 0xD090
 local partySlotsCounter = read8Bit(partySlotsCounterAddr) - 1
 local lastPartySlotAddr = partyAddr + (partySlotsCounter * 0xEC)

 showInfo(lastPartySlotAddr)
end

local prevKeyRoamerSlot, roamerSlotIndex = {}, 0

function getRoamerSlotInput()
 local leftRoamerSlotArrowColor = "gray"
 local rightRoamerSlotArrowColor = "gray"
 local key = input.get()

 if (key["3"] or key["numpad3"]) and (not prevKeyRoamerSlot["3"] and not prevKeyRoamerSlot["numpad3"]) then
  leftRoamerSlotArrowColor = "orange"
  roamerSlotIndex = roamerSlotIndex - 1 < 0 and 4 or roamerSlotIndex - 1
 elseif (key["4"] or key["numpad4"]) and (not prevKeyRoamerSlot["4"] and not prevKeyRoamerSlot["numpad4"]) then
  rightRoamerSlotArrowColor = "orange"
  roamerSlotIndex = roamerSlotIndex + 1 > 4 and 0 or roamerSlotIndex + 1
 end

 prevKeyRoamerSlot = key
 gui.box(160, -191, 254, -180, "#0000007F", "#0000007F")
 drawArrowLeft(161, -189, leftRoamerSlotArrowColor)
 gui.text(169, -189, "3 - 4")
 drawArrowRight(207, -189, rightRoamerSlotArrowColor)
 gui.text(212, -189, "Slot: "..roamerSlotIndex + 1)

 return roamerSlotIndex > 1 and roamerSlotIndex + 1 or roamerSlotIndex
end

function getRoamerInfo(roamerAddr)
 local isRoamerActive = read8Bit(roamerAddr + 0x12) == 1

 if isRoamerActive then
  local roamerMapIndex = read16Bit(roamerAddr)
  local roamerIVsValue = read32Bit(roamerAddr + 0x4)
  local roamerPID = read32Bit(roamerAddr + 0x8)
  local roamerShinyTypeTextColor, roamerShinyType = shinyCheck(roamerPID)
  local roamerSpeciesIndex = read16Bit(roamerAddr + 0xC)
  local roamerHP = read16Bit(roamerAddr + 0xE)
  local roamerLevel = read8Bit(roamerAddr + 0x10)
  local roamerStatusIndex = read8Bit(roamerAddr + 0x11)
  local roamerStatus = statusConditionNamesList[1]  -- No altered status condition by default
  local roamerNatureIndex = (roamerPID % 25) + 1
  local playerMapIndexAddr = read32Bit(trainerIDsPointerAddr) + 0x1294
  local playerMapIndex = read16Bit(playerMapIndexAddr)

  if roamerStatusIndex > 0 and roamerStatusIndex < 0x8 then  -- Sleeping status condition
   roamerStatus = statusConditionNamesList[2]
  elseif roamerStatusIndex == 0x8 then  -- Poisoned status condition
   roamerStatus = statusConditionNamesList[3]
  elseif roamerStatusIndex == 0x10 then  -- Burned status condition
   roamerStatus = statusConditionNamesList[4]
  elseif roamerStatusIndex == 0x20 then  -- Freezed status condition
   roamerStatus = statusConditionNamesList[5]
  elseif roamerStatusIndex == 0x40 then  -- Paralyzed status condition
   roamerStatus = statusConditionNamesList[6]
  elseif roamerStatusIndex == 0x80 then  -- Badly poisoned status condition
   roamerStatus = statusConditionNamesList[7]
  end

  return isRoamerActive, roamerMapIndex, roamerIVsValue, roamerPID, roamerShinyTypeTextColor, roamerShinyType,
         (roamerSpeciesIndex > 493 or roamerSpeciesIndex < 1) and 1 or roamerSpeciesIndex, roamerHP, roamerLevel, 
         roamerStatus, (roamerNatureIndex > 25 or roamerNatureIndex == nil) and 1 or roamerNatureIndex,
         playerMapIndex
 end

 return nil
end

function showRoamerInfo(roamerAddr)
 local isRoamerActive, roamerMapIndex, roamerIVsValue, roamerPID, roamerShinyTypeTextColor, roamerShinyType,
       roamerSpeciesIndex, roamerHP, roamerLevel, roamerStatus, roamerNatureIndex, playerMapIndex = getRoamerInfo(roamerAddr)

 if isRoamerActive then
  gui.text(2, -189, "Active Roamer? Yes")
  gui.text(2, -178, "Species: "..speciesNamesList[roamerSpeciesIndex])
  gui.text(2, -167, "PID:")
  gui.text(32, -167, string.format("%08X%s", roamerPID, roamerShinyType), roamerShinyTypeTextColor)
  gui.text(2, -156, "Nature: "..natureNamesList[roamerNatureIndex])
  showIVsAndHP(roamerIVsValue)
  gui.text(2, -123, "Level: "..roamerLevel)
  gui.text(2, -112, "HP: "..roamerHP)
  gui.text(2, -101, "Status condition: "..roamerStatus)
  gui.text(2, -90, "Current position:")
  gui.text(2, -79, locationNamesList[roamerMapIndex + 1], roamerMapIndex == playerMapIndex and "green" or nil)
 else
  gui.text(2, -189, "Active Roamer? No")
 end
end

local prevKeyInfo, infoIndex, infoMode = {}, 1, {"Gift", "Party", "Party Stats", "Box", "Box Stats"}

function getInfoInput()
 local leftInfoArrowColor = "gray"
 local rightInfoArrowColor = "gray"
 local key = input.get()

 if (key["3"] or key["numpad3"]) and (not prevKeyInfo["3"] and not prevKeyInfo["numpad3"]) then
  leftInfoArrowColor = "orange"
  infoIndex = infoIndex - 1 < 1 and 5 or infoIndex - 1
 elseif (key["4"] or key["numpad4"]) and (not prevKeyInfo["4"] and not prevKeyInfo["numpad4"]) then
  rightInfoArrowColor = "orange"
  infoIndex = infoIndex + 1 > 5 and 1 or infoIndex + 1
 end

 prevKeyInfo = key
 gui.box(1, 154, 134, 176, "#0000007F", "#0000007F")
 gui.text(2, 156, "Info Mode: "..infoMode[infoIndex])
 drawArrowLeft(2, 167, leftInfoArrowColor)
 gui.text(10, 167, "3 - 4")
 drawArrowRight(48, 167, rightInfoArrowColor)
end

function showPokemonInfo(pidAddr)
 local partyAddr = pidAddr + 0xD094
 local boxAddr = pidAddr + 0x19F24
 local currBoxIndexAddr = pidAddr + 0x19F20
 local currBoxIndex = read8Bit(currBoxIndexAddr)

 if infoMode[infoIndex] == "Gift" then
  local partySlotsCounterAddr = pidAddr + 0xD090
  local partySlotsCounter = read8Bit(partySlotsCounterAddr) - 1
  local lastPartySlotAddr = partyAddr + (partySlotsCounter * 0xEC)

  showInfo(lastPartySlotAddr)
 elseif infoMode[infoIndex] == "Party" then
  local partySelectedSlotIndexAddr = pidAddr + 0x4F379 + koreanOffset
  local partySelectedSlotIndex = read8Bit(partySelectedSlotIndexAddr)
  local partySelectedPokemonAddr = partyAddr + (partySelectedSlotIndex * 0xEC)

  showInfo(partySelectedPokemonAddr)
 elseif infoMode[infoIndex] == "Party Stats" then
  local partyStatsSelectedSlotIndexAddr = pidAddr + 0x35558 + koreanOffset
  local partyStatsSelectedSlotIndex = read8Bit(partyStatsSelectedSlotIndexAddr)
  local pokemonPartyStatsAddr = partyAddr + (partyStatsSelectedSlotIndex * 0xEC)

  showInfo(pokemonPartyStatsAddr)
 elseif infoMode[infoIndex] == "Box" then
  local boxSelectedSlotIndexAddr = pidAddr + 0x4E7EB + koreanOffset
  local boxSelectedSlotIndex = read8Bit(boxSelectedSlotIndexAddr)
  local boxSelectedPokemonAddr = boxAddr + (0x88 * boxSelectedSlotIndex) + ((0xFF0 * currBoxIndex))

  showInfo(boxSelectedPokemonAddr)
 elseif infoMode[infoIndex] == "Box Stats" then
  local boxStatsSelectedSlotIndexAddr = pidAddr + 0x4E91C + koreanOffset
  local boxStatsSelectedSlotIndex = read8Bit(boxStatsSelectedSlotIndexAddr)
  local pokemonBoxStatsAddr = boxAddr + (0x88 * boxStatsSelectedSlotIndex) + ((0xFF0 * currBoxIndex))

  showInfo(pokemonBoxStatsAddr)
 end
end

function createStateFile(statesFileName, stateSlot)
 os.execute("mkdir states")
 local statesFile = io.open(statesFileName, "w")

 if statesFile then  -- Check if the state file has been created correctly
  for slotNumber = 1, 10 do
   if slotNumber == stateSlot then  -- Write only in the line of the saved slot
    statesFile:write(string.format("%08X %08X %d %d %d %s %08X %s\n", initialSeed, tempCurrentSeed, advances, mtCounter,
                                   hitDelay, (hitDate:gsub("\n", " ")), lastCurrentSeedBeforeBattle, tostring(battleStartJumpFlag)))
   else  -- Fill with empty data the lines of not saved state
    statesFile:write("00000000 00000000 0 0 0 2000/01/01 00:00:00 00000000 false\n")
   end
  end

  statesFile:close()
  gui.text(2, 145, string.format("Saved state on slot %s", stateSlot))
 end
end

function writeStateFile(statesFileName, stateSlot)
 local statesFile = io.open(statesFileName, "r")
 local line_num = 1
 local lines = ""

 for line in statesFile:lines() do
  if line_num == stateSlot then  -- Overwrite only the line of the saved slot
   line = string.format("%08X %08X %d %d %d %s %08X %s", initialSeed, tempCurrentSeed, advances, mtCounter,
                        hitDelay, (hitDate:gsub("\n", " ")), lastCurrentSeedBeforeBattle, tostring(battleStartJumpFlag))
  end

  lines = lines..line.."\n"
  line_num = line_num + 1
 end

 statesFile:close()
 statesFile = io.open(statesFileName, "w")
 statesFile:write(lines)
 statesFile:close()
 gui.text(2, 145, string.format("Saved state on slot %s", stateSlot))
end

function writeSaveStateValues(statesFileName, stateSlot)
 local statesFileCheck = io.open(statesFileName, "r")

 if not statesFileCheck then  -- Check if the states file does not exist
  createStateFile(statesFileName, stateSlot)
 else  -- States file already exists
  statesFileCheck:close()
  writeStateFile(statesFileName, stateSlot)
 end
end

function setSaveStateValues(statesFileName, stateSlot)
 local statesFile = io.open(statesFileName, "r")

 if statesFile then
  local line_num = 1
  local values = {}

  for line in statesFile:lines() do
   if line_num == stateSlot then  -- Load values from the line of the loaded slot only
    for value in line:gmatch("%S+") do
     table.insert(values, value)
    end

    break
   end

   line_num = line_num + 1
  end

  statesFile:close()
  local prevInitialSeed = initialSeed
  initialSeed = tonumber(values[1], 16)
  tempCurrentSeed = tonumber(values[2], 16)
  advances = tonumber(values[3])
  mtCounter = tonumber(values[4])
  hitDelay = tonumber(values[5])
  hitDate = string.format("%s\n%s", values[6], values[7])
  lastCurrentSeedBeforeBattle = tonumber(values[8], 16)
  battleStartJumpFlag = values[9] ~= "false"
  prevMTSeed = read32Bit(mtSeedAddr)

  if prevInitialSeed ~= initialSeed and initialSeed ~= 0 then
   print(string.format("Initial Seed: %08X", initialSeed))
  end

  gui.text(2, 145, string.format("Loaded State %s", stateSlot))
 end
end

local prevStateKey = {}

function getSaveStateInput()
 local Fbuttons = {"F1", "F2", "F3", "F4", "F5", "F6", "F7", "F8", "F9", "F10"}
 local key = input.get()

 for slotNumber = 1, table.getn(Fbuttons) do
  if (key[Fbuttons[slotNumber]] and not prevStateKey[Fbuttons[slotNumber]]) then
   local statesFileName = string.format("states/%s_%s_states_values.txt", gameVersion, string.gsub(gameLanguage, "/", "_"))

   if (key["shift"]) then  -- Check if a save state is being created
    writeSaveStateValues(statesFileName, slotNumber)
   else  -- Loading a state
    setSaveStateValues(statesFileName, slotNumber)
   end

   break
  end
 end

 prevStateKey = key
end

-- =============================================================================
-- Static Shiny Soft-Reset Bot & PKScope Encounter Sync (Gen 4 Platinum / DeSmuME)
-- =============================================================================
local botEnabled = false
local botState = "IDLE"
local botTimer = 0
local botEncounters = 0
local prevBotKey = {}
local lastCheckedPID = 0
local pendingBattlePID = 0
local sawClearedEnemyRAM = false
local randomBootDelay = 0
local aSpamMod = 6
local seedAdvancedForRun = false
local botFrameCounter = 0
local botStartedAt = 0
local botSignalIgnoreEpoch = 0
local botShinyFoundTime = ""
local botShinyFoundInfo = ""

local passiveLastPID = 0
local passiveLastPartyCount = -1
local passiveLastEncounterFrame = -999
local passiveActiveBattleSpecies = 0
local passiveActiveBattleShiny = false

local function getPlatinumAddresses()
 local pidAddr = read32Bit(pidPointerAddr)
 if not pidAddr or pidAddr == 0 then
  return 0, nil, nil
 end
 local enemyAddr = pidAddr + 0x58E3C + koreanOffset
 local partySlotsCounterAddr = pidAddr + 0xD090
 return pidAddr, enemyAddr, partySlotsCounterAddr
end

local function readEnemyPokemonInfo(enemyAddr)
 if not enemyAddr then
  return 0, 0, false, "", "--"
 end

 local pid = read32Bit(enemyAddr)
 if pid == 0 or pid == 0xFFFFFFFF then
  return 0, 0, false, "", "--"
 end

 local sanity = read16Bit(enemyAddr + 0x4)
 local checksum = read16Bit(enemyAddr + 0x6)
 if sanity ~= 0 or checksum == 0 then
  return 0, 0, false, "", "--"
 end

 local orderIndex = (rshift(band(pid, 0x3E000), 0xD) % 24) + 1
 local growthOffset = getOffset("growth", orderIndex) * 32
 local prng = checksum

 for _ = 1, getOffset("growth", orderIndex) do
  prng = LCRNG(prng, 0x5F748241, 0xCBA72510) -- 16 cycles
 end

 prng = LCRNG(prng, 0x41C64E6D, 0x6073)
 local speciesDexIndex = bxor(read16Bit(enemyAddr + growthOffset + 0x8), rshift(prng, 16))
 local speciesName
 if speciesDexIndex >= 1 and speciesDexIndex <= 493 then
  speciesName = speciesNamesList[speciesDexIndex] or ("#" .. tostring(speciesDexIndex))
 else
  speciesDexIndex = (PKSCOPE_CONFIG.TARGET_SPECIES_ID and PKSCOPE_CONFIG.TARGET_SPECIES_ID > 0) and PKSCOPE_CONFIG.TARGET_SPECIES_ID or 0
  speciesName = (speciesDexIndex > 0 and speciesNamesList[speciesDexIndex]) or "Static/Enemy"
 end

 local shinyColor, shinyType = shinyCheck(pid)
 local isShiny = shinyColor ~= nil
 return speciesDexIndex, pid, isShiny, shinyType, speciesName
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

local function syncEncounterToPKScope(speciesDexIndex, pid, isShiny, shinyType, speciesName)
 if pid == 0 or pid == pkscopeLastSyncedPID then return end
 if not isShiny and botEnabled and checkExternalShinyStop() then return end
 pkscopeLastSyncedPID = pid

 local spLabel = (speciesDexIndex and speciesDexIndex > 0) and string.format("%s (#%d)", speciesName, speciesDexIndex) or speciesName
 pkscopeLog(string.format("Encounter erkannt: %s | PID: %08X -> PKScope +1", spLabel, pid))

 local activeHuntId = pkscopeGetActiveHuntId()
 pkscopePost("/api/shiny/inc", {
  huntId = activeHuntId,
  instanceId = PKSCOPE_CONFIG.INSTANCE_ID,
  step = 1,
 })

 if isShiny then
  local foundTime = os.date("%Y-%m-%d %H:%M:%S")
  botShinyFoundTime = foundTime
  pkscopeWriteShinySignal(speciesName, speciesDexIndex, pid, foundTime)
  pkscopeLog(string.format("SHINY GEFUNDEN am %s! %s%s - PID: %08X", foundTime, spLabel, shinyType, pid))
  pkscopePauseActiveHunt()
  if PKSCOPE_CONFIG.AUTO_LOG_PHASE and speciesDexIndex and speciesDexIndex > 0 and PKSCOPE_CONFIG.TARGET_SPECIES_ID > 0 and speciesDexIndex ~= PKSCOPE_CONFIG.TARGET_SPECIES_ID then
   pkscopePost("/api/shiny/phase", {
    huntId = activeHuntId or "",
    caughtPokemonId = speciesDexIndex,
    caught = false,
   })
  end
 end
end

local function resetBotCycleState()
 sawClearedEnemyRAM = false
 lastCheckedPID = 0
 pendingBattlePID = 0
 pkscopeLastSyncedPID = 0
 passiveLastPID = 0
 seedAdvancedForRun = false
 randomBootDelay = math.random(0, BOT_CONFIG.MAX_RANDOM_BOOT_DELAY)
 aSpamMod = math.random(5, 8)
end

function runShinyBotTick()
 if wrongGameVersion then return end
 botFrameCounter = botFrameCounter + 1
 local key = input.get()

 local pidAddr, enemyAddr, partySlotsCounterAddr = getPlatinumAddresses()
 local currentSpecies, currentPID, isShiny, shinyType, speciesName = readEnemyPokemonInfo(enemyAddr)
 local rawEnemyPID = enemyAddr and read32Bit(enemyAddr) or 0
 local partyCount = partySlotsCounterAddr and read8Bit(partySlotsCounterAddr) or 0
 if partyCount > 6 then partyCount = 0 end
 if passiveLastPartyCount < 0 then passiveLastPartyCount = partyCount end

 -- Bot an/aus mit Taste '9' / 'Numpad 9'
 if (key["9"] or key["numpad9"]) and not (prevBotKey["9"] or prevBotKey["numpad9"]) then
  botEnabled = not botEnabled
  if botEnabled then
   local uniqueSeed = os.time() + read32Bit(currentSeedAddr) + read32Bit(delayAddr) + (key.xmouse or 0) * 100 + (key.ymouse or 0)
   math.randomseed(uniqueSeed)
   math.random(); math.random(); math.random()

   sawClearedEnemyRAM = (rawEnemyPID == 0 or currentPID == 0)
   lastCheckedPID = currentPID
   pendingBattlePID = (currentPID ~= 0) and currentPID or 0
   randomBootDelay = math.random(0, BOT_CONFIG.MAX_RANDOM_BOOT_DELAY)
   aSpamMod = math.random(5, 8)
   seedAdvancedForRun = false
   botTimer = 0
   botStartedAt = os.time()
   local existingSig = pkscopeReadShinySignal()
   botSignalIgnoreEpoch = existingSig and existingSig.epoch or 0
   botShinyFoundTime = ""
   botShinyFoundInfo = ""
   botState = BOT_CONFIG.RESET_ON_SCRIPT_LOAD and "SOFT_RESET" or "OVERWORLD"
   pkscopeLog("Shiny Bot: GESTARTET! (" .. gameVersion .. " " .. gameLanguage .. ", Start-Phase: " .. botState .. ", Hunt: " .. pkscopeGetSelectedHuntLabel() .. ")")
  else
   botState = "IDLE"
   botTimer = 0
   pendingBattlePID = 0
   joypad.set(1, {})
   pkscopeLog("Shiny Bot: GESTOPPT!")
  end
 end

 -- Taste 'H': Hunt durchschalten (0 = AUTO, 1..N = geladene Hunts)
 if (key["H"] or key["h"]) and not (prevBotKey["H"] or prevBotKey["h"]) then
  if #pkscopeHunts == 0 then
   pkscopeRefreshHunts()
  else
   pkscopeSelectedHuntIndex = pkscopeSelectedHuntIndex + 1
   if pkscopeSelectedHuntIndex > #pkscopeHunts then
    pkscopeSelectedHuntIndex = 0
   end
   pkscopeCustomHuntId = ""
   pkscopeLog("Aktiver Ziel-Hunt: " .. pkscopeGetSelectedHuntLabel())
  end
 end

 -- Taste 'R': Hunt-Liste live aus PKScope neu laden
 if (key["R"] or key["r"]) and not (prevBotKey["R"] or prevBotKey["r"]) then
  pkscopeRefreshHunts()
 end
 prevBotKey = key

 -- Optionale Fang-Synchronisation
 if PKSCOPE_CONFIG.AUTO_MARK_CAUGHT and PKSCOPE_CONFIG.DEX_ID ~= "" and partyCount > passiveLastPartyCount then
  local caughtSpecies = currentSpecies > 0 and currentSpecies or passiveActiveBattleSpecies
  if caughtSpecies > 0 then
   pkscopePost("/api/dex/mark", {
    dexId = PKSCOPE_CONFIG.DEX_ID,
    pokemonId = caughtSpecies,
    shiny = passiveActiveBattleShiny or isShiny,
    caught = true,
   })
  end
 end
 passiveLastPartyCount = partyCount

 -- Passives Tracking für manuelle Resets (wenn Bot AUS)
 if not botEnabled then
  if botFrameCounter % 10 == 0 then
   local newEncounter = partyCount >= 1 and partyCount <= 6 and currentPID ~= 0 and (
    (passiveLastPID == 0) or (currentPID ~= passiveLastPID)
   )
   if newEncounter and (botFrameCounter - passiveLastEncounterFrame) >= BOT_CONFIG.DEBOUNCE_FRAMES then
    passiveLastEncounterFrame = botFrameCounter
    passiveActiveBattleSpecies = currentSpecies
    passiveActiveBattleShiny = isShiny
    syncEncounterToPKScope(currentSpecies, currentPID, isShiny, shinyType, speciesName)
   end
   passiveLastPID = currentPID
  end
  return
 end

 -- Cross-Instance Shiny-Stop prüfen
 if botState == "OTHER_SHINY_FOUND" then
  botTimer = botTimer + 1
  joypad.set(1, {})
  if botTimer == 2 then
   emu.pause()
  end
  return
 elseif botState ~= "SHINY_FOUND" and (botFrameCounter % 60 == 0) and checkExternalShinyStop() then
  return
 end

 if rawEnemyPID == 0 or currentPID == 0 then
  sawClearedEnemyRAM = true
 end

 if botState == "SHINY_FOUND" then
  botTimer = botTimer + 1
  joypad.set(1, {})
  if botTimer == 60 then
   emu.pause()
  end

 elseif botState == "OVERWORLD" then
  botTimer = botTimer + 1
  if botTimer % aSpamMod < 3 then
   joypad.set(1, {A = true})
  else
   joypad.set(1, {A = false})
  end

  if currentPID ~= 0 and currentPID ~= lastCheckedPID then
   joypad.set(1, {})
   pendingBattlePID = currentPID
   botState = "IN_BATTLE_WAIT"
   botTimer = 0
  elseif botTimer > BOT_CONFIG.MAX_PHASE_FRAMES then
   joypad.set(1, {})
   pkscopeLog(string.format("Timeout in OVERWORLD (%d Frames | party=%d | enemyPID=%08X) -> Sicherheits-Reset!", botTimer, partyCount, rawEnemyPID))
   botState = "SOFT_RESET"
   botTimer = 0
  end

 elseif botState == "IN_BATTLE_WAIT" then
  botTimer = botTimer + 1
  joypad.set(1, {})

  if currentPID == 0 then
   pendingBattlePID = 0
   botState = "OVERWORLD"
   botTimer = 0
  elseif currentPID ~= pendingBattlePID then
   pendingBattlePID = currentPID
   botTimer = 0
  elseif botTimer > BOT_CONFIG.BATTLE_WAIT_FRAMES then
   lastCheckedPID = currentPID
   passiveActiveBattleSpecies = currentSpecies
   passiveActiveBattleShiny = isShiny
   syncEncounterToPKScope(currentSpecies, currentPID, isShiny, shinyType, speciesName)

   if isShiny then
    botState = "SHINY_FOUND"
    botTimer = 0
    if botShinyFoundTime == "" then botShinyFoundTime = os.date("%Y-%m-%d %H:%M:%S") end
    joypad.set(1, {})
    pkscopeLog("=== SHINY GEFUNDEN am " .. botShinyFoundTime .. "! EMULATOR WIRD PAUSIERT! ===")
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
   botState = "WAIT_REBOOT"
   botTimer = 0
   resetBotCycleState()
  else
   joypad.set(1, {L = true, R = true, start = true, select = true})
   botTimer = botTimer + 1
   if botTimer > 60 then
    joypad.set(1, {})
    botState = "WAIT_REBOOT"
    botTimer = 0
    resetBotCycleState()
   end
  end

 elseif botState == "WAIT_REBOOT" then
  botTimer = botTimer + 1

  -- Die ersten ~500 Frames sind das unüberspringbare Boot-Intro.
  -- Erst nach 500 + randomBootDelay beginnt der A-Spam im Titelbildschirm.
  if botTimer > (500 + randomBootDelay) then
   if botTimer % aSpamMod < 3 then
    joypad.set(1, {A = true})
   else
    joypad.set(1, {A = false})
   end
  end

  -- Sobald ein gültiger Initial Seed gesetzt wurde, RNG optional um 0..30 Schritte weiterdrehen
  if BOT_CONFIG.USE_RANDOM_LCRNG_STEPS and initialSeed ~= 0 and not seedAdvancedForRun then
   local steps = math.random(0, 30)
   local s = read32Bit(currentSeedAddr)
   for _ = 1, steps do
    s = LCRNG(s, 0x41C64E6D, 0x6073)
   end
   memory.writedword(currentSeedAddr, s)
   seedAdvancedForRun = true
  end

  if botTimer > (1100 + randomBootDelay) then
   joypad.set(1, {})
   botState = "OVERWORLD"
   botTimer = 0
   lastCheckedPID = currentPID
  elseif botTimer > (BOT_CONFIG.MAX_PHASE_FRAMES + randomBootDelay) then
   joypad.set(1, {})
   pkscopeLog(string.format("Timeout in WAIT_REBOOT (%d Frames) -> Sicherheits-Reset!", botTimer))
   botState = "SOFT_RESET"
   botTimer = 0
  end
 end
end

function drawShinyBotHud()
 local statusLabel
 local statusColor
 if botState == "SHINY_FOUND" then
  statusLabel = "SHINY! " .. (botShinyFoundTime ~= "" and botShinyFoundTime:sub(12, 19) or "")
  statusColor = "green"
 elseif botState == "OTHER_SHINY_FOUND" then
  statusLabel = "STOPP (" .. (botShinyFoundTime ~= "" and botShinyFoundTime:sub(12, 19) or "anderes Fenster") .. ")"
  statusColor = "yellow"
 else
  statusLabel = botState
  statusColor = "white"
 end
 gui.box(1, 115, 224, 172, "#000000C0", "#000000C0")
 gui.text(3, 118, "Shiny Bot (9): " .. (botEnabled and "AN" or "AUS"), botEnabled and "green" or "red")
 gui.text(146, 118, gameLanguage, "yellow")
 gui.text(3, 129, "Hunt (H/R): " .. pkscopeGetSelectedHuntLabel(), pkscopeSelectedHuntIndex > 0 and "green" or "white")
 gui.text(3, 140, "Status: " .. statusLabel, statusColor)
 gui.text(3, 151, "Enc: " .. botEncounters .. " | PKScope: " .. pkscopeLastStatus)
 gui.text(3, 162, "Timer: " .. botTimer .. " (+" .. randomBootDelay .. ") | Sync: " .. pkscopeTotalSynced)
end

function main()
 if not wrongGameVersion then
  getSaveStateInput()
  setBackgroundBoxes()
  setDateTime()
  getTabInput()
  showRngInfo()
  drawShinyBotHud()
  local pidAddr = read32Bit(pidPointerAddr)

  if mode[index] ~= "None" then
   getRngInfoInput()

   if mode[index] ~= "Pokemon Info" then
    showTrainerIDs()
   end
  end

  if mode[index] == "Capture" then
   local enemyAddr = pidAddr + 0x58E3C + koreanOffset
   showInfo(enemyAddr + (0xEC * getSlotInput()))
   showEncounterMissingSteps(pidAddr)
  elseif mode[index] == "Breeding" then
   showPartyEggInfo(pidAddr)
  elseif mode[index] == "Roamer" then
   local roamerAddr = pidAddr + 0x14FE8
   showRoamerInfo(roamerAddr + (0x14 * getRoamerSlotInput()))
  elseif mode[index] == "Pokemon Info" then
   getInfoInput()
   showPokemonInfo(pidAddr)
  end
 end
end

emu.registerbefore(runShinyBotTick)
gui.register(main)
pkscopeLog("PKScope Static Shiny Bot (Gen 4 Platin) geladen! Taste '9'=Bot, 'H'=Hunt wechseln, 'R'=Hunts neu laden.")
pkscopeRefreshHunts()
