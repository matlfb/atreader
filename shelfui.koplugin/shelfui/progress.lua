-- Progression de lecture, seulement si tu as accepté de la synchroniser (elle est publique sur ton compte) :
--  - en fermant un livre ou à la mise en veille, elle est écrite sur ton PDS (outbox.lua : tout de suite, ou au
--    retour du réseau avec sa vraie date) ;
--  - si le mot de passe de synchro BookHive est renseigné, elle part aussi par KOSync, qui garde la position exacte.
--    KOSync seul ne suffit pas : BookHive ne la recopie sur le compte que quand on ouvre son site ou son appli.
--  - elle est relue à l'ouverture d'atreader (voir ShelfView:_refreshBooks).
-- On n'active pas la synchro automatique de KOSync : elle rallume le Wi-Fi à chaque ouverture et mise en veille.

local ok_log, logger = pcall(require, "logger")
if not ok_log then logger = { warn = function() end } end
local Settings = require("shelfui/settings")

local Progress = {}

local SERVER = "https://bookhive.buzz/kosync"
local OPDS_URL = "https://bookhive.buzz/opds"

-- La classe du module KOSync, même quand aucun livre n'est ouvert (il n'est alors pas instancié).
local function kosync_class()
    local ok, PluginLoader = pcall(require, "pluginloader")
    for _, p in ipairs(ok and type(PluginLoader) == "table" and PluginLoader.enabled_plugins or {}) do
        if p.name == "kosync" then return p end
    end
end

-- Applique fn aux réglages de KOSync et les enregistre. Renvoie true si c'est fait.
local function with_settings(ui, fn)
    local ks = ui and ui.kosync
    if ks and ks.settings then
        fn(ks.settings)
        if ks.settings_obj then
            ks.settings_obj:saveSetting("settings", ks.settings)
            ks.settings_obj:flush()
        end
        return true
    end
    local ok, err = pcall(function()
        local class = kosync_class()
        local obj = class and class.settings_obj
        if not obj then
            obj = require("luasettings"):open(require("datastorage"):getSettingsDir() .. "/kosync.lua")
        end
        local s = obj:readSetting("settings")
        if type(s) ~= "table" then
            s = {}
            for k, v in pairs(class and class.default_settings or {}) do s[k] = v end
        end
        fn(s)
        obj:saveSetting("settings", s)
        obj:flush()
    end)
    if not ok then logger.warn("shelfui: réglages KOSync :", err) end
    return ok
end

function Progress.configure(ui, handle, password)
    local ok_sha, sha2 = pcall(require, "ffi/sha2")
    if not ok_sha then return false end
    return with_settings(ui, function(s)
        s.custom_server, s.username, s.userkey = SERVER, handle, sha2.md5(password)
    end)
end

function Progress.unconfigure(ui)
    return with_settings(ui, function(s) s.username, s.userkey, s.custom_server = nil, nil, nil end)
end

-- Réparation : une version précédente disait « Configuré » sans enregistrer ces identifiants.
-- Le mot de passe de synchro BookHive est le même que celui du catalogue, déjà saisi.
function Progress.ensure(ui)
    if not Settings.get("bookhive_configured", false) or Settings.get("kosync_ready", false) then return end
    local ok, err = pcall(function()
        local servers
        if ui and ui.opds and ui.opds.servers then servers = ui.opds.servers
        else
            servers = require("luasettings"):open(require("datastorage"):getSettingsDir() .. "/opds.lua"):readSetting("servers")
        end
        for _, srv in ipairs(servers or {}) do
            if srv.url == OPDS_URL and srv.username and srv.password then
                if Progress.configure(ui, srv.username, srv.password) then Settings.set("kosync_ready", true) end
                return
            end
        end
    end)
    if not ok then logger.warn("shelfui: synchro BookHive :", err) end
end

local function online()
    local ok, r = pcall(function()
        local N = require("ui/network/manager")
        return N:isWifiOn() and N:isOnline()
    end)
    return ok and r or false
end
Progress.online = online

local function usable(ui)
    local ks = ui and ui.kosync
    return ks and ks.settings and ks.settings.custom_server == SERVER and ks.settings.userkey
        and not ks.settings.auto_sync and ks or nil
end

-- Livre de ta bibliothèque BookHive correspondant au fichier ouvert.
local function hive_book(file)
    local View, Data = require("shelfui/view"), require("shelfui/data")
    for _, b in ipairs(Data.get_books()) do
        if type(b.id) == "string" and b.id:match("^bk_") then
            local match = View._matcher(View, b.title)
            if match and match(file) then return b.id, b end
        end
    end
end
Progress.hive_book = hive_book

-- Choix de synchroniser : nil tant qu'il n'a pas été proposé.
function Progress.enabled() return Settings.get("progress_sync") == true end

-- À proposer : compte connecté, un livre BookHive en cours, et jamais demandé.
function Progress.should_ask(books)
    if Settings.get("progress_sync") ~= nil or not require("shelfui/session").ready() then return false end
    for _, b in ipairs(books) do if b.status == "reading" and type(b.id) == "string" then return true end end
    return false
end

-- Envoie la position du livre ouvert ; sans réseau, elle attend avec sa date (voir outbox.lua).
function Progress.push(ui)
    if not Progress.enabled() then return end
    -- police ou marges tout juste changées : KOReader recompte les pages, son pourcentage est faux pour l'instant
    if ui.rolling and ui.rolling.rendering_state ~= nil then return end
    local ok, err = pcall(function()
        local id = hive_book(ui.document.file)
        local pct = ui.rolling and ui.rolling:getLastPercent() or ui.paging and ui.paging:getLastPercent()
        if not (id and pct) then return end
        local percent = math.max(0, math.min(100, math.floor(pct * 100 + 0.5)))
        -- livre seulement entrouvert : rien à dire
        if percent > 0 then
            local Outbox = require("shelfui/outbox")
            Outbox.add{ kind = "progress", key = "progress:" .. id, hiveId = id, percent = percent, at = os.time() }
            Outbox.flush()
        end
        local ks = usable(ui)
        if ks and online() then ks:updateProgress(false, false) end
    end)
    if not ok then logger.warn("shelfui: envoi de la progression :", err) end
end

-- Envoie ce qui attendait dans la file.
function Progress.drain(ui)
    local ks = usable(ui)
    if not (ks and ks.drainQueue and online()) then return end
    local ok, err = pcall(function() ks:drainQueue() end)
    if not ok then logger.warn("shelfui: file de progression :", err) end
end

return Progress
