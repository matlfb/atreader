-- Session atproto. Le mot de passe d'application sert une seule fois, à la connexion, et n'est jamais enregistré :
-- on garde les jetons de session, renouvelés tout seuls, dans un fichier à part :
--  - Kindle : /var/local/atreader, invisible quand on branche la liseuse en USB, lisible par le système seulement ;
--  - ailleurs : dossier de réglages de KOReader (visible en USB), jamais dans settings.reader.lua, qu'on joint
--    parfois à un rapport de bug.
-- Le fichier est relu à chaque usage : les envois se font dans des processus séparés, qui peuvent le renouveler.

local Settings = require("shelfui/settings")

local Session = {}

-- « Rester connecté » : durée en jours, 0 = jusqu'à la déconnexion (le serveur a aussi sa propre limite).
Session.DURATIONS = { 0, 30, 7, 1 }

local memory                                  -- hors KOReader (tests)
local PRIVATE = "/var/local/atreader"
local file_path
local function path()
    if file_path ~= nil then return file_path or nil end
    local ok, DataStorage = pcall(require, "datastorage")
    if not (ok and DataStorage.getSettingsDir) then file_path = false return nil end
    file_path = DataStorage:getSettingsDir() .. "/atreader_session.lua"
    local ok_dev, Device = pcall(require, "device")
    if ok_dev and Device.isKindle and Device:isKindle() then
        os.execute("mkdir -p " .. PRIVATE .. " 2>/dev/null && chmod 700 " .. PRIVATE)
        local probe = io.open(PRIVATE .. "/.probe", "wb")
        if probe then
            probe:close()
            os.remove(PRIVATE .. "/.probe")
            file_path = PRIVATE .. "/session.lua"
        end
    end
    return file_path
end

local function load()
    local file = path()
    if not file then return memory end
    local chunk = loadfile(file)
    local ok, t = false, nil
    if chunk then ok, t = pcall(chunk) end
    return ok and type(t) == "table" and t.refresh and t or nil
end

local function save(t)
    local file = path()
    if not file then memory = t return end
    if not t then os.remove(file) return end
    local f = assert(io.open(file .. ".new", "wb"))
    f:write("return ", require("shelfui/sync").serialize(t), "\n")
    f:close()
    if file:sub(1, #PRIVATE) == PRIVATE then os.execute("chmod 600 " .. file .. ".new") end
    assert(os.rename(file .. ".new", file))
end

local function expired(t)
    local days = Settings.get("session_days", 0)
    return days > 0 and os.time() - (t.since or 0) >= days * 86400
end

-- Efface le mot de passe des réglages, et de la copie de secours que KOReader en fait.
local function forget_password()
    if Settings.get("app_password") == nil then return end
    Settings.set("app_password", nil)
    local ok, DataStorage = pcall(require, "datastorage")
    if ok and DataStorage.getDataDir then os.remove(DataStorage:getDataDir() .. "/settings.reader.lua.old") end
end

-- Ancienne version : mot de passe gardé en clair dans les réglages. Effacé dès qu'une session existe.
local function legacy()
    local pw = Settings.get("app_password")
    if not pw or pw == "" then return nil end
    if load() then forget_password() return nil end
    return pw
end

function Session.ready()
    if (Settings.get("handle") or "") == "" then return false end
    if legacy() then return true end
    local t = load()
    return t ~= nil and not expired(t)
end

local function post(url, token, body)
    local Sync = require("shelfui/sync")
    local headers = { ["Content-Type"] = body and "application/json" or nil, Authorization = token and ("Bearer " .. token) or nil }
    return Sync.http(url, { method = "POST", headers = headers, body = body or "" })
end

local function store(pds, d, since)
    if type(d) ~= "table" or type(d.accessJwt) ~= "string" or type(d.refreshJwt) ~= "string" then error("réponse inattendue du serveur", 0) end
    local t = { did = d.did, pds = pds, access = d.accessJwt, refresh = d.refreshJwt, since = since or os.time() }
    save(t)
    return t
end

local function json() return require("shelfui/sync").json or require("json") end

-- Connexion. Renvoie true, ou false et la raison.
function Session.login(handle, password)
    local Sync = require("shelfui/sync")
    local ok, err = pcall(function()
        handle = tostring(handle):gsub("^@", "")
        local pds = Sync.pds_of(Sync.resolve(handle))
        local res, code = post(pds .. "/xrpc/com.atproto.server.createSession", nil,
            json().encode({ identifier = handle, password = password }))
        if not res or code ~= 200 then error("HTTP " .. tostring(code), 0) end
        store(pds, json().decode(res))
    end)
    if ok then forget_password() end
    return ok, (not ok) and tostring(err) or nil
end

-- Fin de validité d'un jeton (JWT), 0 si illisible.
local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
function Session.expiry(jwt)
    local part = tostring(jwt):match("^[^.]*%.([^.]+)%.")
    if not part then return 0 end
    local bits, n, out = 0, 0, {}
    for c in part:gmatch(".") do
        local v = B64:find(c, 1, true)
        if v then
            bits, n = bits * 64 + v - 1, n + 6
            if n >= 8 then
                n = n - 8
                out[#out + 1] = string.char(math.floor(bits / 2 ^ n) % 256)
                bits = bits % 2 ^ n
            end
        end
    end
    return tonumber(table.concat(out):match('"exp"%s*:%s*(%d+)')) or 0
end

local function renew(t)
    local res, code = post(t.pds .. "/xrpc/com.atproto.server.refreshSession", t.refresh)
    if res and code == 200 then return store(t.pds, json().decode(res), t.since) end
    -- un autre processus vient peut-être de le renouveler
    local now = load()
    if now and now.refresh ~= t.refresh then return now end
    if code == 400 or code == 401 then                 -- révoquée ou trop ancienne : il faudra se reconnecter
        save(nil)
        error("session terminée, reconnecte-toi dans Réglages > Comptes", 0)
    end
    error("connexion refusée (" .. tostring(code) .. ")", 0)
end

-- Session valide : { did, pds, accessJwt }. Se renouvelle si besoin ; erreur s'il faut se reconnecter.
function Session.open()
    local pw = legacy()
    if pw then
        local ok, err = Session.login(Settings.get("handle"), pw)
        if not ok then error("connexion refusée (" .. tostring(err) .. ")", 0) end
    end
    local t = load()
    if not t or expired(t) then error("session terminée, reconnecte-toi dans Réglages > Comptes", 0) end
    if Session.expiry(t.access) < os.time() + 60 then t = renew(t) end
    return { did = t.did, pds = t.pds, accessJwt = t.access }
end

-- Déconnexion : la session est aussi révoquée sur le serveur, tout de suite ou au prochain passage en ligne.
function Session.close()
    forget_password()
    local t = load()
    if not t then return end
    save(nil)
    local revoke = Settings.get("session_revoke", {})
    revoke[#revoke + 1] = { pds = t.pds, refresh = t.refresh }
    Settings.set("session_revoke", revoke)
    Session.maintain()
end

-- À l'ouverture d'atreader et au retour du réseau : révoque ce qui doit l'être, échange l'ancien mot de passe.
function Session.maintain()
    local t = load()
    if t and expired(t) then return Session.close() end
    local revoke = Settings.get("session_revoke", {})
    if (#revoke == 0 and not legacy()) or not require("shelfui/progress").online() then return end
    local left = {}
    for _, r in ipairs(revoke) do
        local _, code = post(r.pds .. "/xrpc/com.atproto.server.deleteSession", r.refresh)
        if type(code) ~= "number" or code >= 500 then left[#left + 1] = r end
    end
    Settings.set("session_revoke", left)
    if legacy() then pcall(Session.open) end
end

return Session
