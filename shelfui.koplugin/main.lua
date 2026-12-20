local Dispatcher = require("dispatcher")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local _ = require("gettext")

local ShelfUI = WidgetContainer:extend{
    name = "shelfui",
    is_doc_only = false,
}

function ShelfUI:onDispatcherRegisterActions()
    Dispatcher:registerAction("shelfui_open", {
        category = "none",
        event = "ShelfUIOpen",
        title = _("Ouvrir Étagère"),
        general = true,
    })
end

local SETTING = "shelfui_autostart"

local function autostart_enabled()
    return not G_reader_settings or G_reader_settings:nilOrTrue(SETTING)
end

function ShelfUI:init()
    self:onDispatcherRegisterActions()
    if self.ui and self.ui.menu then
        self.ui.menu:registerToMainMenu(self)
    end
    -- Écran principal : l'étagère s'ouvre à chaque fois que le gestionnaire de fichiers
    -- apparaît (lancement de KOReader, ou retour après la lecture d'un livre).
    -- (au moment du chargement des plugins, le FileManager n'a ni nom ni file_chooser :
    --  on le reconnaît à l'absence de document ouvert et à sa liste postInitCallback)
    local in_file_manager = self.ui and not self.ui.document and self.ui.postInitCallback ~= nil
    if in_file_manager and autostart_enabled() then
        -- Au prochain tour de boucle, avant le premier affichage de l'explorateur : l'étagère
        -- passe au-dessus tout de suite, pour qu'on ne voie jamais l'explorateur de fichiers.
        local function go() self:open() end
        if UIManager.nextTick then
            UIManager:nextTick(go)
        else
            UIManager:scheduleIn(0, go)
        end
    end
end

-- Lecture d'un article de l'étagère : défilement vertical continu, et un balayage horizontal
-- passe à l'article suivant (de droite à gauche) ou précédent (de gauche à droite).
local function article_dir()
    local ok, Data = pcall(require, "shelfui/data")
    return ok and (Data.cache_dir .. "/articles/") or nil
end

function ShelfUI:_isArticle()
    local doc = self.ui and self.ui.document
    local dir = article_dir()
    return doc and dir and doc.file and doc.file:sub(1, #dir) == dir
end

function ShelfUI:_neighbour(step)
    local Data = require("shelfui/data")
    local dir = article_dir()
    local list = {}
    for _, a in ipairs(Data.get_articles()) do
        if a.file then
            local fh = io.open(a.file, "rb")
            if fh then
                fh:close()
                list[#list + 1] = a
            end
        end
    end
    for i, a in ipairs(list) do
        if a.file == self.ui.document.file then
            return list[i + step]
        end
    end
end

function ShelfUI:_gotoArticle(step)
    local nxt = self:_neighbour(step)
    if not nxt then
        local Notification = require("ui/widget/notification")
        UIManager:show(Notification:new{ text = step > 0 and _("Dernier article") or _("Premier article") })
        return true
    end
    local Settings = require("shelfui/settings")
    local t = Settings.get("articles_read", {})
    t[nxt.id] = true
    Settings.set("articles_read", t)
    self.ui:switchDocument(nxt.file)
    return true
end

-- Un surlignage ou une note vient d'être créé : on laisse 8 s pour ajouter une note, puis on publie sur Semble.
function ShelfUI:onAnnotationsModified(items)
    if self:_isArticle() or not self.ui.document then return end
    local H = require("shelfui/highlights")
    H.log("événement AnnotationsModified reçu")
    -- suppression d'un surlignage ou d'une note (index négatif) : on retirera aussi la carte, sans message
    if type(items) == "table" and ((items.index_modified or 0) < 0 or items.nb_highlights_added == -1) then
        self._check_removed = true
    end
    if not H.enabled() then return end
    if self._flush_task then UIManager:unschedule(self._flush_task) end
    self._flush_task = function()
        self._flush_task = nil
        local Notification = require("ui/widget/notification")
        -- surlignage supprimé OU modifié (texte ajusté) : l'ancienne carte est retirée en silence
        local removal = self._check_removed
        self._check_removed = nil
        pcall(H.prune, self.ui, removal)
        local ok, err = pcall(H.flush, self.ui, function(text) UIManager:show(Notification:new{ text = text }) end)
        if not ok then
            H.log("ERREUR : " .. tostring(err))
            UIManager:show(Notification:new{ text = "Semble : " .. tostring(err):sub(1, 80) })
        end
    end
    UIManager:scheduleIn(8, self._flush_task)
end

function ShelfUI:onCloseDocument()
    if self:_isArticle() then
        local dir = article_dir()
        UIManager:scheduleIn(0.5, function()
            require("shelfui/settings").clean_history(dir)
        end)
    end
end

local RAIL_W = 44   -- largeur de la colonne de défilement et des marges, en unités KOReader

-- Colonne de défilement à droite, comme sur les autres pages de l'étagère : ▲ en haut, ▼ en bas,
-- une piste avec la position de lecture au milieu. Toucher ▲ / ▼ fait défiler d'un écran.
function ShelfUI:_installRail()
    local ok = pcall(function()
        local Device = require("device")
        local Screen = Device.screen
        local Blitbuffer = require("ffi/blitbuffer")
        local TextWidget = require("ui/widget/textwidget")
        local Font = require("ui/font")
        local Event = require("ui/event")
        local ui = self.ui
        local function geometry()
            local W, H = Screen:getWidth(), Screen:getHeight()
            local rw = Screen:scaleBySize(RAIL_W)
            return W, H, rw, W - rw
        end
        local function progress()
            local rolling, doc = ui.rolling, ui.document
            local total = doc and doc.info and doc.info.doc_height
            if rolling and rolling.current_pos and total and total > Screen:getHeight() then
                return math.max(0, math.min(1, rolling.current_pos / (total - Screen:getHeight())))
            end
            return 0
        end
        local rail = {}
        function rail:paintTo(bb, x, y)
            local W, H, rw, x0 = geometry()
            local p = progress()
            local face = Font:getFace("cfont", 22)
            local function arrow(txt, ay)
                local tw = TextWidget:new{ text = txt, face = face, bold = true }
                local sz = tw:getSize()
                tw:paintTo(bb, x + x0 + math.floor((rw - sz.w) / 2), y + math.floor(ay - sz.h / 2))
                tw:free()
            end
            if p > 0.001 then arrow("▲", H * 0.16) end
            if p < 0.999 then arrow("▼", H * 0.83) end
            local ty0, ty1 = math.floor(H * 0.23), math.floor(H * 0.76)
            local cx = x + x0 + math.floor(rw / 2)
            bb:paintRect(cx, y + ty0, 2, ty1 - ty0, Blitbuffer.COLOR_BLACK)
            local th = math.max(20, math.floor((ty1 - ty0) * 0.12))
            local ty = ty0 + math.floor((ty1 - ty0 - th) * p)
            bb:paintRect(cx - 4, y + ty, 10, th, Blitbuffer.COLOR_BLACK)
        end
        ui.view:registerViewModule("shelfui_rail", rail)
        local _, _, _, _ = geometry()
        local ratio = RAIL_W / 600
        local function scroll(dir)
            return function()
                ui:handleEvent(Event:new("GotoViewRel", dir * 0.85))
                return true
            end
        end
        ui:registerTouchZones({
            { id = "shelfui_rail_up", ges = "tap", overrides = { "tap_forward", "tap_backward" },
              screen_zone = { ratio_x = 1 - ratio, ratio_y = 0.10, ratio_w = ratio, ratio_h = 0.14 }, handler = scroll(-1) },
            { id = "shelfui_rail_down", ges = "tap", overrides = { "tap_forward", "tap_backward" },
              screen_zone = { ratio_x = 1 - ratio, ratio_y = 0.76, ratio_w = ratio, ratio_h = 0.14 }, handler = scroll(1) },
            { id = "shelfui_rail_mid", ges = "tap", overrides = { "tap_forward", "tap_backward" },
              screen_zone = { ratio_x = 1 - ratio, ratio_y = 0.24, ratio_w = ratio, ratio_h = 0.52 }, handler = function() return true end },
        })
    end)
    return ok
end

function ShelfUI:onReaderReady()
    if not self:_isArticle() then
        -- réessaie les surlignages restés en attente (hors ligne la dernière fois)
        local H = require("shelfui/highlights")
        if H.enabled() then
            UIManager:scheduleIn(10, function()
                local Notification = require("ui/widget/notification")
                pcall(H.flush, self.ui, function(text) UIManager:show(Notification:new{ text = text }) end)
            end)
        end
        return
    end
    local Event = require("ui/event")
    local function set_scroll()
        self.ui:handleEvent(Event:new("SetViewMode", "scroll"))
        -- marges identiques partout (la colonne de défilement tient dans celle de droite)
        self.ui:handleEvent(Event:new("SetPageMargins", { RAIL_W, RAIL_W, RAIL_W, RAIL_W }))
    end
    -- Retour depuis un article : on pose l'étagère dans la foulée de l'explorateur, avant que l'écran
    -- ne soit redessiné, pour qu'on ne voie jamais l'explorateur de fichiers.
    local orig_show_fm = self.ui.showFileManager
    if type(orig_show_fm) == "function" then
        self.ui.showFileManager = function(ui, ...)
            orig_show_fm(ui, ...)
            if autostart_enabled() then self:open() end
        end
    end
    set_scroll()
    UIManager:scheduleIn(0.6, set_scroll)   -- on réaffirme le mode une fois le document prêt
    self:_installRail()
    self.ui:registerTouchZones({
        {
            id = "shelfui_article_swipe",
            ges = "swipe",
            screen_zone = { ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1 },
            overrides = { "rolling_swipe" },
            handler = function(ges)
                if ges.direction == "west" then
                    return self:_gotoArticle(1)
                elseif ges.direction == "east" then
                    return self:_gotoArticle(-1)
                end
                return false
            end,
        },
    })
end

function ShelfUI:addToMainMenu(menu_items)
    menu_items.shelfui = {
        text = _("Étagère (prototype)"),
        sorting_hint = "more_tools",
        sub_item_table = {
            {
                text = _("Ouvrir l'étagère"),
                callback = function()
                    self:open()
                end,
            },
            {
                text = _("Ouvrir au démarrage"),
                checked_func = autostart_enabled,
                callback = function()
                    if G_reader_settings then
                        G_reader_settings:saveSetting(SETTING, not autostart_enabled())
                    end
                end,
            },
        },
    }
end

-- Une seule étagère à la fois, même si plusieurs instances du plugin (lecteur, explorateur) la demandent.
local current_view

function ShelfUI:open()
    if current_view and UIManager:isWidgetShown(current_view) then
        return
    end
    local ShelfView = require("shelfui/view")
    current_view = ShelfView:new{
        ui = self.ui,
        on_close = function()
            current_view = nil
            self._view = nil
        end,
    }
    self._view = current_view
    UIManager:show(current_view, "full")
end

function ShelfUI:onShelfUIOpen()
    self:open()
    return true
end

return ShelfUI
