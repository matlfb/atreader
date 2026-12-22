-- Réglages d'atreader, stockés dans les réglages de KOReader (clé "shelfui_prefs").
-- Hors KOReader (tests), on retombe sur une table en mémoire.

local Settings = {}

local memory = {}

local function prefs()
    if G_reader_settings and G_reader_settings.readSetting then
        local t = G_reader_settings:readSetting("shelfui_prefs")
        if type(t) ~= "table" then
            t = {}
            G_reader_settings:saveSetting("shelfui_prefs", t)
        end
        return t
    end
    return memory
end

function Settings.get(key, default)
    local v = prefs()[key]
    if v == nil then return default end
    return v
end

function Settings.set(key, value)
    prefs()[key] = value
    if G_reader_settings and G_reader_settings.flush then
        G_reader_settings:flush()
    end
end

-- Marges de lecture : les mêmes en haut, en bas et sur les côtés (KOReader laisse seulement 10, le texte touche
-- presque le bord). La ligne du bas (% et heure) est comprise dans la marge du bas, comme sur la Kindle.
local MARGIN, FOOTER = 40, 20
local MARGINS_VERSION = 2

local function bottom(side) return math.max(10, side - FOOTER) end

local function save_default(side)
    Settings.ko_set("margins", "copt_h_page_margins", { side, side })
    Settings.ko_set("margins", "copt_t_page_margin", side)
    Settings.ko_set("margins", "copt_b_page_margin", bottom(side))
    Settings.ko_set("margins", "copt_sync_t_b_page_margins", 0)
end

-- Pour les prochains livres. Des marges déjà choisies dans KOReader ne sont pas changées.
function Settings.default_margins()
    local gs = G_reader_settings
    if not (gs and gs.readSetting and gs.saveSetting) or Settings.get("margins_set") == MARGINS_VERSION then return end
    local h, t = gs:readSetting("copt_h_page_margins"), gs:readSetting("copt_t_page_margin")
    if h == nil or (type(h) == "table" and t == 30) then save_default(type(h) == "table" and h[1] or MARGIN) end
    Settings.set("margins_set", MARGINS_VERSION)
end

-- Pour un livre déjà ouvert avant : une seule fois, et seulement s'il a les marges d'origine de KOReader
-- ou celles de la première version d'atreader.
function Settings.margins_for(ui)
    local conf, ds = ui.document and ui.document.configurable, ui.doc_settings
    if not (ui.rolling and conf and ds) or ds:readSetting("atreader_margins") == MARGINS_VERSION then return end
    ds:saveSetting("atreader_margins", MARGINS_VERSION)
    local h, t = conf.h_page_margins, conf.t_page_margin or 0
    if type(h) ~= "table" then return end
    if h[1] == 10 and h[2] == 10 and t <= 15 then
        Settings.apply_margins(ui, G_reader_settings:readSetting("copt_h_page_margins", { MARGIN, MARGIN })[1])
    elseif t == 30 and conf.b_page_margin == 30 then
        Settings.apply_margins(ui, h[1])
    end
end

function Settings.apply_margins(ui, side, as_default)
    local conf = ui.document.configurable
    conf.h_page_margins, conf.t_page_margin, conf.b_page_margin = { side, side }, side, bottom(side)
    conf.sync_t_b_page_margins = 0
    ui.typeset.sync_t_b_page_margins = false
    ui.typeset.unscaled_margins = { side, side, side, bottom(side) }
    ui:handleEvent(require("ui/event"):new("SetPageMargins", ui.typeset.unscaled_margins))
    if as_default then save_default(side) end
end

-- Mode sombre : c'est le mode nuit de KOReader (tout l'écran inversé, livres compris).
function Settings.dark()
    return G_reader_settings and G_reader_settings.isTrue and G_reader_settings:isTrue("night_mode") or false
end

-- Nettoyage complet de l'écran (bref clignotement) toutes les N pages. Le fond noir laisse beaucoup plus de traces :
-- à chaque page par défaut en mode sombre. Réglages séparés pour le mode clair et le mode sombre.
local DARK_CLEAN = 1
function Settings.default_cleaning()
    local gs = G_reader_settings
    if not (gs and gs.readSetting and gs.saveSetting) or Settings.get("cleaning_set", false) then return end
    if gs:readSetting("night_full_refresh_count") == nil then
        Settings.ko_set("cleaning", "night_full_refresh_count", DARK_CLEAN)
        require("ui/uimanager"):setRefreshRate(nil, DARK_CLEAN)
    end
    Settings.set("cleaning_set", true)
end

function Settings.cleaning()
    local gs = G_reader_settings
    local rate = gs and gs:readSetting("full_refresh_count") or 6
    if Settings.dark() then rate = gs:readSetting("night_full_refresh_count") or rate end
    return rate
end

function Settings.next_cleaning()
    local cur, nxt = Settings.cleaning(), nil
    for _, n in ipairs({ 1, 3, 6, 12 }) do if n > cur then nxt = n break end end
    nxt = nxt or 1
    if Settings.dark() then require("ui/uimanager"):setRefreshRate(nil, nxt) else require("ui/uimanager"):setRefreshRate(nxt, nil) end
end

function Settings.toggle_dark(ui)
    if ui and ui.handleEvent then ui:handleEvent(require("ui/event"):new("ToggleNightMode")) end
end

-- Intégration à KOReader ----------------------------------------------------------
-- Rien n'est changé dans KOReader avant ton choix au premier lancement (« setup »), chaque changement se coupe
-- séparément, et les valeurs d'avant sont gardées pour pouvoir tout remettre.
--   setup : nil (pas encore choisi), "full" (interface atreader), "light" (KOReader reste tel quel)

Settings.PARTS = {
    { id = "reader_bar", label = "Barre de lecture d'atreader", hint = "À la place des menus de KOReader pendant la lecture." },
    { id = "icons", label = "Icônes", hint = "Dans les fenêtres de KOReader aussi." },
    { id = "margins", label = "Marges de lecture", hint = "Plus larges par défaut pour les nouveaux livres." },
    { id = "footer", label = "Ligne du bas", hint = "Seulement le pourcentage et l'heure." },
    { id = "keyboard", label = "Touches du clavier", hint = "La touche devient noire quand on appuie." },
    { id = "cleaning", label = "Nettoyage en mode sombre", hint = "Écran nettoyé à chaque page." },
}

-- Installations d'avant ce choix : tout était actif, en français.
function Settings.migrate()
    if Settings.get("setup") ~= nil then return end
    if Settings.get("handle") == nil and Settings.get("last_sync") == nil then return end
    if Settings.get("lang") == nil then Settings.set("lang", "fr") end
    Settings.set("setup", "full")
end

-- La synchro de la progression était déjà active avec le mot de passe BookHive : on la garde.
function Settings.migrate_progress()
    if Settings.get("progress_sync") == nil and Settings.get("kosync_ready", false) and Settings.get("progress_asked") == nil then
        Settings.set("progress_sync", true)
    end
    Settings.set("progress_asked", true)
end

function Settings.use(part)
    local v = Settings.get("use_" .. part)
    if v == nil then return Settings.get("setup") == "full" end
    return v
end

local function copy(v)
    if type(v) ~= "table" then return v end
    local t = {}
    for k, x in pairs(v) do t[k] = copy(x) end
    return t
end

-- Change un réglage de KOReader en gardant sa valeur d'origine (la première fois seulement).
function Settings.ko_set(part, key, value)
    local gs = G_reader_settings
    if not (gs and gs.saveSetting) then return end
    local backup = Settings.get("ko_backup", {})
    if backup[key] == nil then
        backup[key] = { part = part, value = copy(gs:readSetting(key)) }
        Settings.set("ko_backup", backup)
    end
    gs:saveSetting(key, value)
end

-- Remet les réglages d'origine : ceux d'une partie, ou tous.
function Settings.ko_restore(part)
    local gs, backup = G_reader_settings, Settings.get("ko_backup", {})
    for key, b in pairs(copy(backup)) do
        if part == nil or b.part == part then
            if b.value ~= nil then gs:saveSetting(key, b.value) else gs:delSetting(key) end
            backup[key] = nil
        end
    end
    Settings.set("ko_backup", backup)
end

function Settings.set_part(part, on)
    Settings.set("use_" .. part, on)
    if not on then
        Settings.ko_restore(part)
        if part == "margins" then Settings.set("margins_set", nil) end
        if part == "cleaning" then Settings.set("cleaning_set", nil) end
        if part == "icons" then require("shelfui/icons").remove_theme(Settings) end
    end
    Settings.apply_all()
end

function Settings.apply_all()
    if Settings.use("icons") then require("shelfui/icons").install_theme(Settings) end
    if Settings.use("margins") then Settings.default_margins() end
    if Settings.use("cleaning") then pcall(Settings.default_cleaning) end
    if Settings.use("footer") then Settings.apply_footer() end
end

-- « Restaurer KOReader » : tout remettre comme avant atreader.
function Settings.restore_koreader()
    for _, p in ipairs(Settings.PARTS) do Settings.set("use_" .. p.id, nil) end
    Settings.set("sleep_cover", false)
    Settings.set("setup", "light")
    require("shelfui/icons").remove_theme(Settings)
    Settings.ko_restore()
    Settings.set("margins_set", nil)
    Settings.set("cleaning_set", nil)
    Settings.set_autostart(false)
end

-- Langue : ton choix, sinon celle de KOReader (français, ou anglais pour toutes les autres).
function Settings.lang()
    local l = Settings.get("lang")
    if l then return l end
    local ko = G_reader_settings and G_reader_settings.readSetting and G_reader_settings:readSetting("language")
    return tostring(ko or ""):match("^fr") and "fr" or "en"
end

-- Dossiers où chercher les livres : celui de KOReader, puis l'espace de la liseuse.
function Settings.book_roots()
    local roots = {}
    local home = G_reader_settings and G_reader_settings.readSetting and G_reader_settings:readSetting("home_dir")
    if home then roots[#roots + 1] = home end
    local ok, Device = pcall(require, "device")
    if ok and Device.isKindle and Device:isKindle() then roots[#roots + 1] = "/mnt/us/documents"
    elseif ok and type(Device.home_dir) == "string" and Device.home_dir ~= home then roots[#roots + 1] = Device.home_dir end
    return roots
end

-- « Ouvrir au démarrage » partage sa clé avec main.lua.
function Settings.autostart()
    return not G_reader_settings or G_reader_settings:nilOrTrue("shelfui_autostart")
end

function Settings.set_autostart(on)
    if G_reader_settings then
        G_reader_settings:saveSetting("shelfui_autostart", on and true or false)
    end
end

-- Barre d'état du lecteur : % de progression en bas à gauche, heure en bas à droite
-- (le « remplissage dynamique » de KOReader pousse l'heure à droite). Sans barre de progression.
function Settings.apply_footer()
    local gs = G_reader_settings
    if not (gs and gs.readSetting and gs.saveSetting) then return end
    local ok, RF = pcall(require, "apps/reader/modules/readerfooter")
    if not (ok and type(RF) == "table" and RF.default_settings) then return end
    local f = copy(gs:readSetting("footer") or RF.default_settings)
    for k, v in pairs(RF.default_settings) do
        if f[k] == nil then f[k] = v end
    end
    for _, k in ipairs({ "page_progress", "pages_left_book", "pages_left", "battery", "book_time_to_read",
                         "chapter_time_to_read", "frontlight", "mem_usage", "wifi_status", "page_turning_inverted",
                         "book_author", "book_title", "book_chapter", "bookmark_count", "chapter_progress" }) do
        f[k] = false
    end
    f.percentage, f.time, f.dynamic_filler = true, true, true
    f.all_at_once = true
    f.disable_progress_bar = true
    f.item_prefix = "compact_items"
    f.progress_pct_format = "0"
    f.order = { [0] = "off", "percentage", "dynamic_filler", "time" }
    local mode = gs:readSetting("reader_footer_mode")
    Settings.ko_set("footer", "footer", f)
    if mode == nil or mode == 0 then Settings.ko_set("footer", "reader_footer_mode", 1) end
end

-- Les articles ne doivent pas apparaître dans l'historique de KOReader (ni servir de « dernier livre »
-- pour l'écran de veille) : on les en retire, puis on réaffirme le dernier vrai livre.
function Settings.clean_history(articles_dir)
    local ok, RH = pcall(require, "readhistory")
    if not (ok and type(RH) == "table" and RH.hist and articles_dir) then return end
    local changed = false
    for i = #RH.hist, 1, -1 do
        local item = RH.hist[i]
        if item.file and item.file:sub(1, #articles_dir) == articles_dir then
            table.remove(RH.hist, i)
            changed = true
        end
    end
    if changed then
        if RH._flush then RH:_flush() end
        if RH.ensureLastFile then RH:ensureLastFile() end
    end
end

return Settings
