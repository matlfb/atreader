-- Réglages de l'étagère, stockés dans les réglages de KOReader (clé "shelfui_prefs").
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
    local f = gs:readSetting("footer", RF.default_settings)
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
    if mode == nil or mode == 0 then gs:saveSetting("reader_footer_mode", 1) end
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
