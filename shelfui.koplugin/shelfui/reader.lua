-- Barre de lecture d'atreader : remplace les menus de KOReader pendant la lecture.
-- Toucher le haut (ou le bas) de l'écran affiche en haut le retour et le titre, en bas quelques icônes :
-- texte (taille, police, interligne), sommaire, notes, recherche, lumière.
-- Le menu complet de KOReader n'est proposé qu'en « mode avancé » (réglages d'atreader).

local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Event = require("ui/event")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local InputContainer = require("ui/widget/container/inputcontainer")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local I18N = require("shelfui/i18n")
local Settings = require("shelfui/settings")
local ShelfView = require("shelfui/view")
local logger = require("logger")
local tr = I18N.tr
local Icons = require("shelfui/icons")
local Screen = Device.screen

local BLACK, WHITE = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE

local FONTS = {
    { label = "Bookerly", file = "Bookerly-Regular.ttf" },
    { label = "Literata", file = "Literata-Variable.ttf" },
    { label = "Palatino", file = "Palatino-Regular.ttf" },
    { label = "Noto Serif", file = "NotoSerif-Regular.ttf" },
    { label = "Ember", file = "Amazon-Ember-Regular.ttf" },
    { label = "OpenDyslexic", file = "OpenDyslexic-Regular.otf" },
}
local SPACINGS = { 85, 100, 115, 130 }
local MARGINS = { 20, 40, 64 }
local SIZE_MIN, SIZE_MAX = 12, 60
local TOC_PER_PAGE = 9

local Keys = require("shelfui/keys")

local ReaderBar = InputContainer:extend{
    name = "shelfui_reader",
    ui = nil,
    panel = "progress",
}

-- mêmes outils de dessin que atreader
for _, k in ipairs({ "_face", "_fill", "_box", "_hit", "_textw", "_text", "_textWithIcons", "_battery", "_batteryState" }) do
    ReaderBar[k] = ShelfView[k]
end

function ReaderBar:init()
    self.W, self.H = Screen:getWidth(), Screen:getHeight()
    self.fullW = self.W
    self.sc = self.W / 600
    self.p = function(n) return math.floor(n * self.sc + 0.5) end
    self.dimen = Geom:new{ x = 0, y = 0, w = self.W, h = self.H }
    self._ox, self._oy, self._hits = 0, 0, {}
    I18N.set(Settings.lang())
    if Device:hasKeys() then
        self.key_events.KeyBack = { { "Back" } }
        self.key_events.Close = { { "Menu" } }
    end
    Keys.install(self)
    local full = { ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1 }
    self:registerTouchZones({
        { id = "shelfui_reader_tap", ges = "tap", screen_zone = full, handler = function(g) return self:_onTap(g) end },
        { id = "shelfui_reader_swipe", ges = "swipe", screen_zone = full, handler = function(g) return self:_onSwipe(g) end },
        { id = "shelfui_reader_hold", ges = "hold", screen_zone = full, handler = function() return true end },
    })
end

-- La page dessous est redessinée aussi : les hauteurs des panneaux changent, et le texte avec eux.
-- En mode sombre, on nettoie l'écran à chaque fois : le noir garde la trace de ce qu'il y avait avant.
local function clean_mode() return Settings.dark() and "flashui" or "ui" end

-- soft : petit réglage répété (lumière), sans clignotement.
function ReaderBar:_refresh(soft)
    UIManager:setDirty(self.ui.dialog, soft and "ui" or clean_mode())
end

function ReaderBar:onClose()
    UIManager:close(self, clean_mode())
    if self.on_close then self.on_close() end
    return true
end

-- Ferme la barre, puis lance l'action une fois la page affichée.
function ReaderBar:_leave(fn)
    self:onClose()
    UIManager:nextTick(fn)
end

-- Retour aux livres : sans redessiner la page entre-temps.
function ReaderBar:_goHome()
    UIManager:close(self)
    if self.on_close then self.on_close() end
    self.ui:onHome()
end

-- État du livre -------------------------------------------------------------

function ReaderBar:_page()
    local n = self.ui.document:getPageCount() or 1
    local cur = self.ui:getCurrentPage() or 1
    return math.max(1, math.min(cur, n)), math.max(1, n)
end

function ReaderBar:_remember()
    if self.ui.link and self.ui.link.addCurrentLocationToStack then
        self.ui.link:addCurrentLocationToStack()
        self.can_go_back = true
    end
end

function ReaderBar:_gotoPage(page)
    local cur, n = self:_page()
    page = math.max(1, math.min(page, n))
    if page == cur then return end
    self:_remember()
    self.ui:handleEvent(Event:new("GotoPage", page))
    self:_refresh()
end

function ReaderBar:_chapter(dir)
    local before = self:_page()
    self.ui:handleEvent(Event:new(dir > 0 and "GotoNextChapter" or "GotoPrevChapter"))
    if self:_page() ~= before then self.can_go_back = true end
    self:_refresh()
end

function ReaderBar:_goBack()
    self.can_go_back = false
    self.ui.link:onGoBackLink()
    self:_refresh()
end

-- Réglages du texte : appliqués à ce livre, et retenus pour les prochains.
function ReaderBar:_setSize(delta)
    local size = math.max(SIZE_MIN, math.min(SIZE_MAX, self.ui.document.configurable.font_size + delta))
    Settings.ko_set("text", "copt_font_size", size)
    self.ui:handleEvent(Event:new("SetFontSize", size))
    self:_refresh()
end

function ReaderBar:_setSpacing(v)
    Settings.ko_set("text", "copt_line_spacing", v)
    self.ui:handleEvent(Event:new("SetLineSpace", v))
    self:_refresh()
end

function ReaderBar:_setMargins(v)
    Settings.apply_margins(self.ui, v, true)
    self:_refresh()
end

function ReaderBar:_setFont(f)
    -- une police choisie ici doit l'emporter sur celles fournies avec le livre
    if self.ui.document.configurable.embedded_fonts == 1 then
        self.ui:handleEvent(Event:new("ToggleEmbeddedFonts", false))
    end
    Settings.ko_set("text", "copt_embedded_fonts", 0)
    Settings.ko_set("text", "cre_font", f.name)
    self.ui:handleEvent(Event:new("SetFont", f.name))
    self:_refresh()
end

-- Les polices de la liste réellement présentes, avec le nom que leur donne le moteur de rendu.
local font_cache
local function fonts()
    if font_cache then return font_cache end
    local FontList = require("fontlist")
    FontList:getFontList()
    local by_file = {}
    for path, info in pairs(FontList.fontinfo) do
        by_file[path:match("([^/]+)$")] = { path = path, name = info[1] and info[1].name }
    end
    font_cache = {}
    for _, f in ipairs(FONTS) do
        local e = by_file[f.file]
        if e and e.name then font_cache[#font_cache + 1] = { label = f.label, name = e.name, path = e.path } end
    end
    return font_cache
end

local function light()
    if not (Device.hasFrontlight and Device:hasFrontlight()) then return nil end
    return Device:getPowerDevice()
end

function ReaderBar:_setLight(v)
    local pd = light()
    if not pd then return end
    pd:setIntensity(math.max(pd.fl_min, math.min(pd.fl_max, v)))
    self:_refresh(true)
end

-- Dessin ----------------------------------------------------------------------

function ReaderBar:_icon(bb, name, cx, cy, size, white)
    Icons.paint(bb, name, self._ox + cx - size / 2, self._oy + cy - size / 2, size, white)
end

function ReaderBar:_button(bb, label, x, y, w, h, fn, tag, o)
    o = o or {}
    if o.selected then self:_fill(bb, x, y, w, h, BLACK) else self:_box(bb, x, y, w, h, self.p(2), BLACK) end
    if o.draw then
        o.draw(x, y, w, h, o.selected and WHITE or BLACK)
    else
        self:_text(bb, label, x, 0, o.size or 19, { bold = o.bold, serif = o.serif, align = "center", width = w,
            vc = y + h / 2, color = o.selected and WHITE or BLACK, max_width = w - self.p(10) })
    end
    self:_hit(x, y, w, h, fn, tag)
end

function ReaderBar:_header(bb, back_label, back_fn, title)
    local p = self.p
    self:_fill(bb, 0, 0, self.W, p(66), WHITE)
    self:_fill(bb, 0, p(64), self.W, p(3), BLACK)
    local bw = self:_text(bb, "‹  " .. tr(back_label), p(24), 0, 22, { bold = true, serif = true, vc = p(33), cap = true })
    self:_hit(0, 0, bw + p(48), p(66), back_fn, "back")
    local fmt = Settings.get("clock24", true) and "%H:%M" or "%I:%M %p"
    local cw = self:_text(bb, os.date(fmt), self.W - p(24), 0, 22, { bold = true, align = "right", vc = p(33), cap = true })
    local bx = self.W - p(24) - cw - p(16) - p(38)
    self:_battery(bb, bx, math.floor(p(33) - p(9)), p(38), p(18))
    if title and title ~= "" then
        local x0 = p(24) + bw + p(24)
        local w = bx - p(18) - x0
        if w > p(60) then
            self:_text(bb, title, x0, 0, 17, { align = "center", width = w, vc = p(33), cap = true, line = 22, max_width = w })
        end
    end
end

-- Position dans le livre : chapitre, curseur à toucher, chapitre précédent / suivant.
function ReaderBar:_drawProgress(bb, y)
    local p = self.p
    local cur, n = self:_page()
    local chapter = self.ui.toc and self.ui.toc:getTocTitleByPage(cur) or ""
    local pct = string.format("%d %%", math.floor(cur / n * 100 + 0.5))
    local rw
    if self.can_go_back then
        rw = self:_text(bb, "↩ " .. tr("Revenir"), self.W - p(24), 0, 17, { bold = true, align = "right", vc = y + p(27) })
        self:_hit(self.W - rw - p(48), y, rw + p(48), p(48), function() self:_goBack() end, "goback")
    else
        rw = self:_text(bb, pct, self.W - p(24), 0, 17, { bold = true, align = "right", vc = y + p(27) })
    end
    self:_text(bb, chapter, p(24), 0, 17, { vc = y + p(27), max_width = self.W - p(72) - rw })
    local cy = y + p(74)
    self:_text(bb, "‹", 0, 0, 34, { bold = true, align = "center", width = p(64), vc = cy - p(3) })
    self:_hit(0, y + p(48), p(64), p(52), function() self:_chapter(-1) end, "prev_chapter")
    self:_text(bb, "›", self.W - p(64), 0, 34, { bold = true, align = "center", width = p(64), vc = cy - p(3) })
    self:_hit(self.W - p(64), y + p(48), p(64), p(52), function() self:_chapter(1) end, "next_chapter")
    self:_slider(bb, p(76), cy, self.W - p(152), (n > 1) and (cur - 1) / (n - 1) or 0, function(f)
        self:_gotoPage(math.floor(1 + f * (n - 1) + 0.5))
    end, "seek")
end

function ReaderBar:_slider(bb, x, cy, w, f, fn, tag)
    local p = self.p
    local kw, kh = p(14), p(34)
    f = math.max(0, math.min(1, f))
    self:_box(bb, x, cy - p(4), w, p(8), p(1), BLACK)
    self:_fill(bb, x, cy - p(4), math.floor(w * f), p(8), BLACK)
    self:_fill(bb, x + math.floor((w - kw) * f), cy - math.floor(kh / 2), kw, kh, BLACK)
    self:_hit(x, cy - p(26), w, p(52), function(pos) fn(math.max(0, math.min(1, (pos.x - self._ox - x) / w))) end, tag)
    -- aux boutons : gauche et droite avancent de 2 %
    self._hits[#self._hits].slide = function(d) fn(math.max(0, math.min(1, f + d * 0.02))) end
end

function ReaderBar:_label(bb, text, y)
    self:_text(bb, text, self.p(24), 0, 17, { bold = true, serif = true, vc = y })
end

function ReaderBar:_drawText(bb, y)
    local p = self.p
    local conf = self.ui.document.configurable
    local x0, w = p(24), self.W - p(48)
    -- taille
    local bw, bh = p(150), p(56)
    self:_label(bb, "Taille", y + p(24))
    local ry = y + p(42)
    self:_button(bb, "A −", x0, ry, bw, bh, function() self:_setSize(-1) end, "size_down", { size = 19, bold = true, serif = true })
    self:_text(bb, tostring(math.floor(conf.font_size + 0.5)), x0 + bw, 0, 24, { bold = true, align = "center", width = w - 2 * bw, vc = ry + bh / 2 })
    self:_button(bb, "A +", x0 + w - bw, ry, bw, bh, function() self:_setSize(1) end, "size_up", { size = 26, bold = true, serif = true })
    -- police
    self:_label(bb, "Police", y + p(124))
    local list, gap = fonts(), p(10)
    local cw = math.floor((w - 2 * gap) / 3)
    for i, f in ipairs(list) do
        local cx = x0 + ((i - 1) % 3) * (cw + gap)
        local cy = y + p(142) + math.floor((i - 1) / 3) * (p(52) + gap)
        self:_button(bb, f.label, cx, cy, cw, p(52), function() self:_setFont(f) end, "font" .. i, {
            selected = (self.ui.font.font_face == f.name),
            draw = function(bx, by, bwid, bhei, color)
                local tw = TextWidget:new{ text = f.label, face = Font:getFace(f.path, p(20)), fgcolor = color, max_width = bwid - p(12) }
                local sz = tw:getSize()
                tw:paintTo(bb, self._ox + bx + math.floor((bwid - sz.w) / 2), self._oy + by + math.floor((bhei - sz.h) / 2))
                tw:free()
            end,
        })
    end
    -- interligne et marges, côte à côte : petits dessins de lignes plus ou moins serrées, plus ou moins longues
    local function nearest(list, value)
        local best = 1
        for i, v in ipairs(list) do
            if math.abs(v - value) < math.abs(list[best] - value) then best = i end
        end
        return best
    end
    local small, split = p(7), p(24)
    local sw = math.floor((w - split - 5 * small) / 7)
    local by, bh2 = y + p(302), p(56)
    self:_label(bb, "Interligne", y + p(284))
    local cur = nearest(SPACINGS, conf.line_spacing)
    for i, v in ipairs(SPACINGS) do
        self:_button(bb, "", x0 + (i - 1) * (sw + small), by, sw, bh2, function() self:_setSpacing(v) end, "spacing" .. i, {
            selected = (i == cur),
            draw = function(bx, by_, bwid, bhei, color)
                local lh, step, lw = p(3), p(4 + 3 * i), p(34)
                local top = by_ + math.floor((bhei - 2 * step - lh) / 2)
                for k = 0, 2 do self:_fill(bb, bx + math.floor((bwid - lw) / 2), top + k * step, lw, lh, color) end
            end,
        })
    end
    -- un article a ses propres marges (colonne de défilement) : pas de choix
    if self.is_article then return end
    local mx = x0 + 4 * (sw + small) - small + split
    self:_text(bb, "Marges", mx, 0, 17, { bold = true, serif = true, vc = y + p(284) })
    cur = nearest(MARGINS, conf.h_page_margins and conf.h_page_margins[1] or 40)
    for i, v in ipairs(MARGINS) do
        self:_button(bb, "", mx + (i - 1) * (sw + small), by, sw, bh2, function() self:_setMargins(v) end, "margin" .. i, {
            selected = (i == cur),
            draw = function(bx, by_, bwid, bhei, color)
                local fw, fh, lh, pad = p(36), p(40), p(2), p(2 + 4 * i)
                local fx, fy = bx + math.floor((bwid - fw) / 2), by_ + math.floor((bhei - fh) / 2)
                self:_box(bb, fx, fy, fw, fh, p(2), color)
                for k = 0, 3 do self:_fill(bb, fx + pad, fy + p(9) + k * p(7), fw - 2 * pad, lh, color) end
            end,
        })
    end
end

function ReaderBar:_drawLight(bb, y)
    local p = self.p
    local pd = light()
    local v = pd:isFrontlightOn() and pd:frontlightIntensity() or pd.fl_min
    self:_label(bb, "Lumière", y + p(27))
    self:_text(bb, tostring(v), self.W - p(24), 0, 17, { bold = true, align = "right", vc = y + p(27) })
    local cy = y + p(74)
    self:_text(bb, "−", 0, 0, 32, { bold = true, align = "center", width = p(64), vc = cy })
    self:_hit(0, y + p(48), p(64), p(52), function() self:_setLight(v - 1) end, "light_down")
    self:_text(bb, "+", self.W - p(64), 0, 32, { bold = true, align = "center", width = p(64), vc = cy })
    self:_hit(self.W - p(64), y + p(48), p(64), p(52), function() self:_setLight(v + 1) end, "light_up")
    local span = math.max(1, pd.fl_max - pd.fl_min)
    self:_slider(bb, p(76), cy, self.W - p(152), (v - pd.fl_min) / span, function(f)
        self:_setLight(math.floor(pd.fl_min + f * span + 0.5))
    end, "light")
    self:_drawDark(bb, y + p(112))
end

-- Clair / sombre : texte blanc sur fond noir, dans les livres comme dans atreader.
function ReaderBar:_drawDark(bb, y)
    local p = self.p
    local gap = p(10)
    local w = math.floor((self.W - p(48) - gap) / 2)
    local dark = Settings.dark()
    self:_button(bb, "Clair", p(24), y, w, p(52), function() if dark then Settings.toggle_dark(self.ui) end end, "mode_light", { selected = not dark })
    self:_button(bb, "Sombre", p(24) + w + gap, y, w, p(52), function() if not dark then Settings.toggle_dark(self.ui) end end, "mode_dark", { selected = dark })
end

-- Liseuse sans éclairage : seulement clair / sombre.
function ReaderBar:_drawModeOnly(bb, y)
    self:_label(bb, "Affichage", y + self.p(27))
    self:_drawDark(bb, y + self.p(48))
end

-- Ce qu'on peut enregistrer sur Margin : l'article ouvert (son adresse), ou le livre (sa fiche BookHive, s'il est
-- dans ta bibliothèque). Renvoie { url, title } ou nil.
function ReaderBar:_target()
    if self._tgt == nil then
        self._tgt = false
        local file = self.ui.document.file
        if self.is_article then
            for _, a in ipairs(require("shelfui/data").get_articles()) do
                if a.file == file and a.url then self._tgt = { url = a.url, title = a.title } break end
            end
        else
            local id, b = require("shelfui/progress").hive_book(file)
            if id then
                local author = b.author ~= "" and (" — " .. b.author:gsub("\t+", ", ")) or ""
                self._tgt = { url = "https://bookhive.buzz/books/" .. id, title = b.title .. author }
            end
        end
    end
    return self._tgt or nil
end

-- Marque-page Margin : enregistrer, commenter, retirer.
function ReaderBar:_drawMargin(bb, y)
    local p = self.p
    local Margin = require("shelfui/margin")
    local a = self:_target()
    local saved = Margin.saved(a.url)
    self:_label(bb, saved and "✓ Enregistré sur Margin" or "Enregistrer sur Margin", y + p(27))
    if not self.is_article then
        local anns = self.ui.annotation and self.ui.annotation.annotations
        local rw = self:_text(bb, string.format(tr("Surlignages (%d) ›"), anns and #anns or 0), self.W - p(24), 0, 17,
            { bold = true, align = "right", vc = y + p(27) })
        self:_hit(self.W - rw - p(48), y, rw + p(48), p(66), function() self:_openNotes() end, "notes")
    end
    local text = saved and saved.comment ~= "" and ("« " .. saved.comment:gsub("%s+", " ") .. " »") or "Visible publiquement sur ton compte."
    self:_text(bb, text, p(24), 0, 15, { vc = y + p(55), max_width = self.W - p(48) })
    local gap = p(10)
    local w = math.floor((self.W - p(48) - gap) / 2)
    local by, h = y + p(78), p(54)
    if saved then
        self:_button(bb, saved.comment ~= "" and "Modifier le commentaire" or "Ajouter un commentaire", p(24), by, w, h,
            function() self:_marginComment(saved.comment) end, "margin_comment", { size = 17 })
        self:_button(bb, "Retirer", p(24) + w + gap, by, w, h, function() self:_marginRun("remove") end, "margin_remove", { size = 17 })
    else
        self:_button(bb, "Enregistrer", p(24), by, w, h, function() self:_marginRun("save", "") end, "margin_save", { size = 17, selected = true })
        self:_button(bb, "Avec un commentaire", p(24) + w + gap, by, w, h, function() self:_marginComment("") end, "margin_comment", { size = 17 })
    end
end

function ReaderBar:_openNotes()
    self:_leave(function() self.ui.bookmark:onShowBookmark() end)
end

function ReaderBar:_marginComment(value)
    local InputDialog = require("ui/widget/inputdialog")
    local dlg
    dlg = InputDialog:new{
        title = tr("Commentaire (public)"), input = value or "", allow_newline = true,
        text_height = self.p(120),
        buttons = {{
            { text = tr("Annuler"), id = "close", callback = function() UIManager:close(dlg) end },
            { text = tr("Enregistrer"), callback = function()
                local text = dlg:getInputText()
                UIManager:close(dlg)
                self:_marginRun("save", text)
            end },
        }},
    }
    UIManager:show(dlg)
    dlg:onShowKeyboard()
end

function ReaderBar:_marginRun(action, comment)
    local InfoMessage = require("ui/widget/infomessage")
    local Margin = require("shelfui/margin")
    if not Margin.ready() then
        UIManager:show(InfoMessage:new{ text = tr("Connecte d'abord ton compte atproto : Réglages > Comptes.") })
        return
    end
    local a = self:_target()
    local msg = InfoMessage:new{ text = tr(action == "remove" and "Suppression…" or "Enregistrement…") }
    UIManager:show(msg)
    UIManager:forceRePaint()
    UIManager:scheduleIn(0.1, function()
        local ok, state = pcall(function()
            if action == "remove" then return Margin.remove(a.url) end
            return Margin.save(a, comment)
        end)
        UIManager:close(msg)
        local text
        if not ok then text = "Margin : " .. tostring(state)
        elseif state == "waiting" then text = tr("C'est noté. Ça partira au retour du Wi-Fi.")
        else text = tr(action == "remove" and "Retiré de Margin." or "Enregistré sur Margin.") end
        UIManager:show(InfoMessage:new{ text = text, timeout = ok and 2 or 5 })
        self:_refresh()
    end)
end

local PANELS = {
    progress = { h = 106, draw = "_drawProgress" },
    text = { h = 374, draw = "_drawText" },
    light = { h = 178, draw = "_drawLight" },
    display = { h = 114, draw = "_drawModeOnly" },
    margin = { h = 150, draw = "_drawMargin" },
}

function ReaderBar:_items()
    local items = {}
    local function panel(id) return function() self.panel = (self.panel == id) and "progress" or id; self:_refresh() end end
    if self.ui.rolling then
        items[#items + 1] = { tag = "text", icon = "text-aa", label = "Texte", fn = panel("text") }
    end
    if not self.is_article then
        items[#items + 1] = { tag = "toc", icon = "list-bullets", label = "Sommaire", fn = function() self:_openToc() end }
    end
    local target = self:_target()
    -- les surlignages sont dans le panneau Margin ; livre absent de BookHive : pas de Margin, donc un bouton à eux
    if not self.is_article and not target then
        items[#items + 1] = { tag = "notes", icon = "note", label = "Notes", fn = function() self:_openNotes() end }
    end
    if target then
        items[#items + 1] = { tag = "margin", icon = require("shelfui/margin").saved(target.url) and "bookmark-simple-fill" or "bookmark-simple",
                              label = "Margin", fn = panel("margin") }
    end
    items[#items + 1] = { tag = "search", icon = "magnifying-glass", label = "Chercher", fn = function()
        self:_leave(function() self.ui.search:onShowFulltextSearchInput() end)
    end }
    if light() then
        items[#items + 1] = { tag = "light", icon = "sun-dim", label = "Lumière", fn = panel("light") }
    else
        items[#items + 1] = { tag = "display", icon = "circle-half", label = "Affichage", fn = panel("display") }
    end
    if Settings.get("advanced", false) then
        items[#items + 1] = { tag = "koreader", icon = "list", label = "KOReader", fn = function()
            self:_leave(function() self.native_menu() end)
        end }
    end
    return items
end

function ReaderBar:_drawIcons(bb)
    local p = self.p
    local h = p(88)
    local y0 = self.H - h
    self:_fill(bb, 0, y0, self.W, h, WHITE)
    self:_fill(bb, 0, y0, self.W, p(3), BLACK)
    local items = self:_items()
    local iw = math.floor(self.W / #items)
    for i, it in ipairs(items) do
        local x = (i - 1) * iw
        local w = (i == #items) and (self.W - x) or iw
        local sel = (it.tag == self.panel)
        if sel then self:_fill(bb, x, y0 + p(3), w, h - p(3), BLACK) end
        self:_icon(bb, it.icon, x + w / 2, y0 + p(34), p(38), sel)
        self:_text(bb, it.label, x, 0, 14, { align = "center", width = w, vc = y0 + p(68), color = sel and WHITE or BLACK, max_width = w - p(4) })
        self:_hit(x, y0, w, h, it.fn, it.tag)
    end
    return y0
end

-- Sommaire ----------------------------------------------------------------------

function ReaderBar:_openToc()
    self.ui.toc:fillToc()
    self.toc = self.ui.toc.toc or {}
    self.toc_current = self.ui.toc:getTocIndexByPage((self:_page())) or 1
    self.toc_page = math.floor((self.toc_current - 1) / TOC_PER_PAGE) + 1
    self.screen = "toc"
    self:_refresh()
end

function ReaderBar:_closeToc()
    self.screen = nil
    self:_refresh()
end

function ReaderBar:_tocPages() return math.max(1, math.ceil(#self.toc / TOC_PER_PAGE)) end

function ReaderBar:_shiftToc(d)
    local t = math.max(1, math.min(self:_tocPages(), self.toc_page + d))
    if t ~= self.toc_page then self.toc_page = t; self:_refresh() end
end

function ReaderBar:_gotoToc(item)
    self:_leave(function()
        if self.ui.link then self.ui.link:addCurrentLocationToStack() end
        if item.xpointer and self.ui.rolling then
            self.ui:handleEvent(Event:new("GotoXPointer", item.xpointer, item.xpointer))
        else
            self.ui:handleEvent(Event:new("GotoPage", item.page))
        end
    end)
end

function ReaderBar:_drawToc(bb)
    local p = self.p
    self:_fill(bb, 0, 0, self.W, self.H, WHITE)
    self:_header(bb, "Sommaire", function() self:_closeToc() end)
    if #self.toc == 0 then
        self:_text(bb, "Ce livre n'a pas de sommaire.", 0, 0, 18, { align = "center", width = self.W, vc = self.H / 2 })
        return
    end
    local foot = p(76)
    local top = p(72)
    local rh = math.floor((self.H - top - foot) / TOC_PER_PAGE)
    for i = 1, TOC_PER_PAGE do
        local idx = (self.toc_page - 1) * TOC_PER_PAGE + i
        local it = self.toc[idx]
        if it then
            local y = top + (i - 1) * rh
            local cur = (idx == self.toc_current)
            local x = p(24) + math.min(3, (it.depth or 1) - 1) * p(24)
            if cur then self:_fill(bb, 0, y + p(8), p(8), rh - p(16), BLACK) end
            local nw = self:_text(bb, tostring(it.page or ""), self.W - p(24), 0, 16, { align = "right", vc = y + rh / 2 })
            self:_text(bb, self.ui.toc:cleanUpTocTitle(it.title or "", true), x, 0, 19,
                { bold = cur or (it.depth or 1) == 1, vc = y + rh / 2, max_width = self.W - p(48) - nw - x })
            self:_fill(bb, p(24), y + rh - p(1), self.W - p(48), p(1), BLACK)
            self:_hit(0, y, self.W, rh, function() self:_gotoToc(it) end, "toc" .. i)
        end
    end
    local pages = self:_tocPages()
    if pages > 1 then
        local y, bw = self.H - foot, p(150)
        if self.toc_page > 1 then
            self:_button(bb, "▲", p(24), y + p(12), bw, p(52), function() self:_shiftToc(-1) end, "toc_prev")
        end
        self:_text(bb, string.format("%d / %d", self.toc_page, pages), 0, 0, 17, { align = "center", width = self.W, vc = y + p(38) })
        if self.toc_page < pages then
            self:_button(bb, "▼", self.W - p(24) - bw, y + p(12), bw, p(52), function() self:_shiftToc(1) end, "toc_next")
        end
    end
end

-- Même filet que la page d'accueil : en cas d'erreur, le menu de KOReader s'ouvre à la place.
function ReaderBar:paintTo(bb, x, y)
    if self.broken then return end
    local ok, err = pcall(self._paint, self, bb, x, y)
    if ok then return end
    self.broken = true
    logger.warn("atreader: barre de lecture :", err)
    self:_leave(function() self.native_menu() end)
end

function ReaderBar:_paint(bb, x, y)
    self._ox, self._oy = x, y
    self.dimen.x, self.dimen.y = x, y
    self._hits = {}
    if self.screen == "toc" then
        self:_drawToc(bb)
        return Keys.paint(self, bb)
    end
    local props = self.ui.doc_props or {}
    self:_header(bb, self.is_article and "Articles" or "Livres", function() self:_goHome() end, props.display_title or props.title)
    local y0 = self:_drawIcons(bb)
    local pan = PANELS[self.panel]
    local ph = self.p(pan.h)
    self.top_h, self.bottom_y = self.p(66), y0 - ph
    self:_fill(bb, 0, y0 - ph, self.W, ph, WHITE)
    self:_fill(bb, 0, y0 - ph, self.W, self.p(3), BLACK)
    self[pan.draw](self, bb, y0 - ph)
    Keys.paint(self, bb)
end

-- Boutons (voir keys.lua) ---------------------------------------------------------

function ReaderBar:_keyScreen() return self.screen or "bar" end

function ReaderBar:_keyFirst(list)
    if self.screen then
        for _, h in ipairs(list) do if h.y >= self.p(66) then return h end end
        return
    end
    -- la rangée d'icônes, tout en bas
    local best
    for _, h in ipairs(list) do if not best or h.y > best.y then best = h end end
    return best
end

function ReaderBar:_keyScroll(d)
    if self.screen ~= "toc" then return end
    local before = self.toc_page
    self:_shiftToc(d)
    -- autre page du sommaire : on repart du haut (ou du bas)
    return self.toc_page ~= before and self.H or nil
end

function ReaderBar:_keyPage(d)
    if self.screen == "toc" then self:_shiftToc(d) else self:_chapter(d) end
end

function ReaderBar:onKeyBack()
    if self.screen then
        for _, h in ipairs(self._hits) do if h.tag == "back" then h.fn(); return true end end
    end
    return self:onClose()
end

-- Gestes ------------------------------------------------------------------------

function ReaderBar:_onTap(ges)
    local pos = ges.pos
    for i = #self._hits, 1, -1 do
        local h = self._hits[i]
        if pos.x >= h.x and pos.x < h.x + h.w and pos.y >= h.y and pos.y < h.y + h.h then
            h.fn(pos)
            return true
        end
    end
    -- toucher le texte referme la barre
    if not self.screen and pos.y > self.top_h and pos.y < self.bottom_y then self:onClose() end
    return true
end

function ReaderBar:_onSwipe(ges)
    local d = ges.direction
    if self.screen == "toc" then
        if d == "north" or d == "west" then self:_shiftToc(1)
        elseif d == "south" or d == "east" then self:_shiftToc(-1) end
    elseif ges.pos.y > self.top_h and ges.pos.y < self.bottom_y then
        self:onClose()
    end
    return true
end

-- Branchement : les gestes qui ouvraient les menus de KOReader ouvrent la barre. Si elle ne peut pas
-- s'afficher, le menu d'origine reprend la main (on ne doit jamais rester sans menu).
function ReaderBar.install(ui, is_article)
    local menu, config = ui.menu, ui.config
    if not (menu and menu.onTapShowMenu) then return end
    local shown
    local orig_press, orig_key = menu.onPressMenu, menu.onKeyPressShowMenu
    local function open()
        if shown and UIManager:isWidgetShown(shown) then return end
        if ui.keyselection then ui.keyselection:stopHighlightIndicator(true) end
        shown = ReaderBar:new{
            ui = ui,
            is_article = is_article and is_article() or false,
            native_menu = function() if Keys.touchless() then orig_key(menu) else orig_press(menu) end end,
            on_close = function() shown = nil end,
        }
        UIManager:show(shown, clean_mode())
    end
    local function replace(obj, method, direction)
        local orig = obj and obj[method]
        if not orig then return end
        obj[method] = function(o, ges, ...)
            if direction and not (ges and ges.direction == direction) then return end
            -- dans un article, glisser le doigt fait défiler : la barre ne vient qu'en partant tout en haut
            if direction and is_article and is_article()
                and (direction == "north" or (ges.pos and ges.pos.y >= Screen:getHeight() * 0.1)) then return end
            local ok, err = pcall(open)
            if not ok then
                logger.warn("shelfui: barre de lecture :", err)
                shown = nil
                return orig(o, ges, ...)
            end
            if direction then ui:handleEvent(Event:new("HandledAsSwipe")) end
            return true
        end
    end
    replace(menu, "onTapShowMenu")
    replace(menu, "onSwipeShowMenu", "south")
    replace(menu, "onPressMenu")
    -- sans écran tactile : boutons Menu, Aa et celui du milieu
    if Keys.touchless() then
        replace(menu, "onKeyPressShowMenu")
        replace(config, "onShowConfigMenu")
    end
    replace(config, "onTapShowConfigMenu")
    -- toucher la ligne du bas (% et heure) la masquait : elle ouvre la barre aussi
    replace(ui.view and ui.view.footer, "TapFooter")
    replace(config, "onSwipeShowConfigMenu", "north")
end

return ReaderBar
