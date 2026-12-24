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
        title = _("Ouvrir atreader"),
        general = true,
    })
end

local SETTING = "shelfui_autostart"

local function autostart_enabled()
    return not G_reader_settings or G_reader_settings:nilOrTrue(SETTING)
end

function ShelfUI:init()
    local Settings = require("shelfui/settings")
    Settings.migrate()
    Settings.migrate_progress()
    Settings.apply_all()              -- rien avant ton choix au premier lancement
    require("shelfui/keyboard").install()
    require("shelfui/sleep").install()
    if require("shelfui/outbox").count() > 0 then require("shelfui/outbox").network_back() end
    self:onDispatcherRegisterActions()
    if self.ui and self.ui.menu then
        self.ui.menu:registerToMainMenu(self)
    end
    -- Écran principal : atreader s'ouvre à chaque fois que le gestionnaire de fichiers
    -- apparaît (lancement de KOReader, ou retour après la lecture d'un livre).
    -- (au moment du chargement des plugins, le FileManager n'a ni nom ni file_chooser :
    --  on le reconnaît à l'absence de document ouvert et à sa liste postInitCallback)
    local in_file_manager = self.ui and not self.ui.document and self.ui.postInitCallback ~= nil
    if in_file_manager and autostart_enabled() then
        -- Au prochain tour de boucle, avant le premier affichage de l'explorateur : atreader
        -- passe au-dessus tout de suite, pour qu'on ne voie jamais l'explorateur de fichiers.
        local function go() self:open() end
        if UIManager.nextTick then
            UIManager:nextTick(go)
        else
            UIManager:scheduleIn(0, go)
        end
    end
end

-- Lecture d'un article d'atreader : défilement vertical continu, et un balayage horizontal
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
    local list = {}
    local read = require("shelfui/settings").get("articles_read", {})
    local ok_net, NetworkMgr = pcall(require, "ui/network/manager")
    local online = ok_net and NetworkMgr:isOnline()
    -- l'article suivant reste dans la section d'où l'on vient (RSS, AT Proto…)
    local ShelfView = require("shelfui/view")
    local section = ShelfView.art_place and ShelfView.art_place.filter or "all"
    for _, a in ipairs(Data.get_articles()) do
        if a.file and (ShelfView.inSection(a, section) or a.file == self.ui.document.file) then
            local fh = io.open(a.file, "rb")
            if fh then
                fh:close()
                list[#list + 1] = a
            elseif online and not read[a.id] then
                list[#list + 1] = a          -- pas encore téléchargé : il le sera en y passant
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
    local function go()
        local Settings = require("shelfui/settings")
        local t = Settings.get("articles_read", {})
        t[nxt.id] = true
        Settings.set("articles_read", t)
        self.ui:switchDocument(nxt.file)
    end
    local fh = io.open(nxt.file, "rb")
    if fh then
        fh:close()
        go()
    else
        require("shelfui/view").fetchArticle(nxt, go)
    end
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

-- La progression part vers BookHive en fermant le livre, à la mise en veille, et dès que le réseau revient.
function ShelfUI:_pushProgress()
    if not (self.ui and self.ui.document) or self:_isArticle() then return end
    local Progress = require("shelfui/progress")
    Progress.push(self.ui)
    if not Progress.online() then pcall(require("shelfui/highlights").stash, self.ui) end
end

function ShelfUI:onSuspend() self:_pushProgress() end

-- Réveil ou retour du Wi-Fi avec atreader à l'écran : nouveaux articles (au plus une fois par heure).
function ShelfUI:_articlesBack()
    UIManager:scheduleIn(5, function() if self._view then self._view:_refreshArticles() end end)
end

function ShelfUI:onResume()
    require("shelfui/outbox").network_back()
    self:_articlesBack()
end

function ShelfUI:onNetworkConnected()
    require("shelfui/outbox").network_back()
    self:_articlesBack()
    if self.ui and self.ui.document then
        UIManager:scheduleIn(2, function() if self.ui.document then require("shelfui/progress").drain(self.ui) end end)
    end
end

function ShelfUI:onCloseDocument()
    self:_pushProgress()
    if self:_isArticle() then
        local dir = article_dir()
        UIManager:scheduleIn(0.5, function()
            require("shelfui/settings").clean_history(dir)
        end)
    end
end

local RAIL_W = 44   -- largeur de la colonne de défilement et des marges, en unités KOReader

-- Colonne de défilement à droite, comme sur les autres pages d'atreader : ▲ en haut, ▼ en bas,
-- une piste avec la position de lecture au milieu. Toucher ▲ / ▼ fait défiler d'un écran.
function ShelfUI:_installRail()
    local ok = pcall(function()
        local Device = require("device")
        local Screen = Device.screen
        local Blitbuffer = require("ffi/blitbuffer")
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
            local size = Screen:scaleBySize(26)
            local function arrow(name, ay)
                require("shelfui/icons").paint(bb, name, x + x0 + (rw - size) / 2, y + ay - size / 2, size)
            end
            if p > 0.001 then arrow("caret-up", H * 0.16) end
            if p < 0.999 then arrow("caret-down", H * 0.83) end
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
    -- menus simplifiés d'atreader à la place de ceux de KOReader
    local Settings = require("shelfui/settings")
    local ok, err = pcall(function() if Settings.use("reader_bar") then require("shelfui/reader").install(self.ui, function() return self:_isArticle() end) end end)
    if not ok then require("logger").warn("shelfui: menus d'origine conservés :", err) end
    -- Retour depuis un livre ou un article : atreader se pose sur l'explorateur de fichiers avant que l'écran
    -- ne soit redessiné, pour qu'on ne le voie jamais. C'est le plugin de l'explorateur qui l'ouvre (le lecteur,
    -- lui, est fermé).
    local back_to = self:_isArticle() and "articles" or nil
    local orig_show_fm = self.ui.showFileManager
    if type(orig_show_fm) == "function" then
        self.ui.showFileManager = function(ui, ...)
            orig_show_fm(ui, ...)
            if not autostart_enabled() then return end
            local fm = require("apps/filemanager/filemanager").instance
            local plugin = fm and fm.shelfui or self
            plugin:open(back_to)
        end
    end
    if not self:_isArticle() then
        if Settings.use("margins") then pcall(Settings.margins_for, self.ui) end
        UIManager:scheduleIn(5, function()
            if self.ui.document then require("shelfui/progress").drain(self.ui) end
        end)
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
        -- glisser lentement : le texte se déplace d'autant quand on lâche (suivre le doigt en direct est trop
        -- lent sur l'encre électronique)
        if self.ui.rolling then self.ui.rolling.scroll_method = "on_release" end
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
                local d, rolling = ges.direction, self.ui.rolling
                if d == "north" or d == "south" then
                    -- tout en haut de l'écran, vers le bas : c'est la barre de lecture
                    if d == "south" and ges.pos and ges.pos.y < require("device").screen:getHeight() * 0.1 then return false end
                    if rolling and rolling._pan_has_scrolled then return rolling:onSwipe(nil, ges) end
                    if rolling then rolling._pan_started = false end
                    UIManager.currently_scrolling = false
                    -- le texte se déplace d'autant que le doigt (jamais plus d'un écran)
                    local H = require("device").screen:getHeight()
                    local part = math.max(0.08, math.min(0.85, (ges.distance or H * 0.4) / H))
                    self.ui:handleEvent(Event:new("GotoViewRel", d == "north" and part or -part))
                    return true
                end
                if d == "west" then
                    return self:_gotoArticle(1)
                elseif d == "east" then
                    return self:_gotoArticle(-1)
                end
                return false
            end,
        },
    })
end

function ShelfUI:addToMainMenu(menu_items)
    menu_items.shelfui = {
        text = _("atreader"),
        sorting_hint = "more_tools",
        sub_item_table = {
            {
                text = _("Ouvrir atreader"),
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

-- Une seule fenêtre à la fois, même si plusieurs instances du plugin (lecteur, explorateur) la demandent.
local current_view

function ShelfUI:open(tab)
    if current_view and UIManager:isWidgetShown(current_view) then
        return
    end
    local ShelfView = require("shelfui/view")
    current_view = ShelfView:new{
        ui = self.ui,
        tab = tab or "home",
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
