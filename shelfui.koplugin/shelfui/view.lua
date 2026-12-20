-- Écran plein format à quatre onglets. Tout est dessiné à la main dans paintTo,
-- sur une grille de conception de 600 x 800 mise à l'échelle de l'écran.

local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local Data = require("shelfui/data")
local I18N = require("shelfui/i18n")
local Settings = require("shelfui/settings")
local Sync = require("shelfui/sync")
local tr = I18N.tr
local ok_net, NetworkMgr = pcall(require, "ui/network/manager")
local ok_bd, ButtonDialog = pcall(require, "ui/widget/buttondialog")
local ok_dlg, InputDialog = pcall(require, "ui/widget/inputdialog")
local ok_icon, IconWidget = pcall(require, "ui/widget/iconwidget")
local ok_ri, RenderImage = pcall(require, "ui/renderimage")
local Screen = Device.screen

local BLACK = Blitbuffer.COLOR_BLACK
local WHITE = Blitbuffer.COLOR_WHITE

local TABS = {
    { id = "home", label = "Accueil" },
    { id = "articles", label = "Articles" },
    { id = "activity", label = "Activité" },
    { id = "library", label = "Librairie" },
}
local ART_FILTERS = {
    { id = "all", label = "Tout" },
    { id = "rss", label = "RSS" },
    { id = "pckt", label = "pckt" },
    { id = "leaflet", label = "leaflet" },
    { id = "offprint", label = "offprint" },
}
local ACT_FILTERS = {
    { id = "friends", label = "Abonnés" },
    { id = "everyone", label = "Everyone" },
}
local LIB_FILTERS = {
    { id = "all", label = "Tous" },
    { id = "reading", label = "En cours" },
    { id = "toread", label = "À lire" },
    { id = "read", label = "Lus" },
}
local LIB_PER_PAGE = 6
local ART_PER_PAGE = 4

local ShelfView = InputContainer:extend{
    name = "shelfui_view",
    covers_fullscreen = true,
    tab = "home",
    car_i = 1,
    art_filter = "all",
    art_page = 1,
    act_page = 1,
    lib_filter = "all",
    act_filter = "friends",
    lib_page = 1,
    lib_scroll = 0,
}

function ShelfView:init()
    self.W = Screen:getWidth()
    self.fullW = self.W
    self.H = Screen:getHeight()
    self.sc = self.W / 600
    self.p = function(n) return math.floor(n * self.sc + 0.5) end
    self.dimen = Geom:new{ x = 0, y = 0, w = self.W, h = self.H }
    self._ox, self._oy = 0, 0
    self._hits = {}
    self.scroll = {}
    self._scinfo = {}
    I18N.set(Settings.get("lang", "fr"))
    Settings.clean_history(Data.cache_dir .. "/articles/")
    self:_purgeRead()
    self:_applySleep()
    Settings.apply_footer()
    self.books = Data.get_books()
    self.activity = Data.get_activity()
    self.everyone = Data.get_everyone()
    self.articles = Data.get_articles()
    if Device:hasKeys() then
        self.key_events.Close = { { "Back" } }
    end
    local full = { ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1 }
    self:registerTouchZones({
        { id = "shelfui_tap", ges = "tap", screen_zone = full,
          handler = function(ges) return self:_onTap(ges) end },
        { id = "shelfui_swipe", ges = "swipe", screen_zone = full,
          handler = function(ges) return self:_onSwipe(ges) end },
        { id = "shelfui_hold", ges = "hold", screen_zone = full,
          handler = function(ges) return self:_onHold(ges) end },
    })
end

-- Outils de dessin ---------------------------------------------------------

local serif_ok = true

function ShelfView:_face(size, bold, serif)
    local px = math.max(8, self.p(size))
    if serif and serif_ok then
        local face = Font:getFace(bold and "NotoSerif-Bold.ttf" or "NotoSerif-Regular.ttf", px)
        if face then
            return face
        end
        serif_ok = false
    end
    return Font:getFace(bold and "tfont" or "cfont", px)
end

function ShelfView:_reloadData()
    self.books = Data.get_books()
    self.activity = Data.get_activity()
    self.everyone = Data.get_everyone()
    self.articles = Data.get_articles()
end

function ShelfView:_fill(bb, x, y, w, h, color)
    if w <= 0 or h <= 0 then return end
    bb:paintRect(self._ox + x, self._oy + y, w, h, color)
end

function ShelfView:_box(bb, x, y, w, h, bw, color)
    self:_fill(bb, x, y, w, bw, color)
    self:_fill(bb, x, y + h - bw, w, bw, color)
    self:_fill(bb, x, y + bw, bw, h - 2 * bw, color)
    self:_fill(bb, x + w - bw, y + bw, bw, h - 2 * bw, color)
end

function ShelfView:_hit(x, y, w, h, fn, tag)
    table.insert(self._hits, { x = self._ox + x, y = self._oy + y, w = w, h = h, fn = fn, tag = tag })
end

function ShelfView:_textw(str, size, bold)
    str = tr(str)
    local tw = TextWidget:new{ text = str, face = self:_face(size, bold) }
    local w = tw:getSize().w
    if tw.free then tw:free() end
    return w
end

-- Options : align = "right" (x = bord droit) ou "center" (centré dans width),
-- vc = ordonnée du centre vertical voulu (remplace y), bold, serif, color, max_width.
function ShelfView:_text(bb, str, x, y, size, o)
    o = o or {}
    str = tr(str)
    local tw = TextWidget:new{
        text = str,
        face = self:_face(size, o.bold, o.serif),
        fgcolor = o.color or BLACK,
        max_width = o.max_width,
    }
    local sz = tw:getSize()
    local px, py = x, y
    if o.align == "right" then
        px = x - sz.w
    elseif o.align == "center" then
        px = x + math.floor((o.width - sz.w) / 2)
    end
    if o.vc then
        py = o.vc - sz.h / 2
        if o.cap then
            -- centre optique : milieu de la hauteur des capitales, pas de la boîte du texte
            local ok, bl = pcall(function() return tw:getBaseline() end)
            if ok and bl then
                py = o.vc - bl + 0.36 * self.p(size)
            else
                py = py + self.p(3)
            end
        end
    end
    if py < self.H then
        tw:paintTo(bb, self._ox + math.floor(px), self._oy + math.floor(py))
    end
    if tw.free then tw:free() end
    return sz.w
end

function ShelfView:_textbox(bb, str, x, y, w, h, size, o)
    o = o or {}
    if y >= self.H then return end
    str = tr(str)
    local tb = TextBoxWidget:new{
        text = str,
        face = self:_face(size, o.bold, o.serif),
        width = w,
        height = h,
        height_overflow_show_ellipsis = true,
        alignment = o.align or "left",
        fgcolor = o.color or BLACK,
        bgcolor = o.bg or WHITE,
    }
    tb:paintTo(bb, self._ox + x, self._oy + y)
    if tb.free then tb:free() end
end

function ShelfView:_bar(bb, x, y, w, h, p)
    local b = self.p(2)
    self:_fill(bb, x, y, w, h, BLACK)
    self:_fill(bb, x + b, y + b, w - 2 * b, h - 2 * b, WHITE)
    self:_fill(bb, x + b, y + b, math.floor((w - 2 * b) * math.max(0, math.min(1, p))), h - 2 * b, BLACK)
end

-- Titre de section : centré verticalement sur y + 14, trait à y + 40.
function ShelfView:_section(bb, label, y, right_label, right_fn, gap)
    local p = self.p
    self:_text(bb, label, p(24), 0, 21, { bold = true, serif = true, vc = y + p(14) })
    if right_label then
        self:_text(bb, right_label, self.W - p(24), 0, 16, { align = "right", vc = y + p(14) })
        if right_fn then
            self:_hit(self.W - p(200), y - p(8), p(200), p(52), right_fn)
        end
    end
    self:_fill(bb, p(24), y + (gap or p(40)), self.W - p(48), p(2), BLACK)
end

-- Image de couverture, recadrée pour remplir le cadre (w x h), gardée en mémoire.
local img_cache = {}

function ShelfView:_blitImage(bb, path, x, y, w, h)
    if not ok_ri or not path then return false end
    local key = path .. "|" .. w .. "x" .. h
    local ent = img_cache[key]
    if ent == nil then
        ent = false
        local ok, src = pcall(function() return RenderImage:renderImageFile(path, false) end)
        if ok and src then
            local iw, ih = src:getWidth(), src:getHeight()
            local sc = math.max(w / iw, h / ih)
            local sw, sh = math.max(w, math.ceil(iw * sc)), math.max(h, math.ceil(ih * sc))
            local ok2, scaled = pcall(function() return RenderImage:scaleBlitBuffer(src, sw, sh, true) end)
            if ok2 and scaled then
                ent = { bb = scaled, ox = math.floor((sw - w) / 2), oy = math.floor((sh - h) / 2) }
            end
        end
        img_cache[key] = ent
    end
    if not ent then return false end
    bb:blitFrom(ent.bb, self._ox + x, self._oy + y, ent.ox, ent.oy, w, h)
    return true
end

-- Couverture : vraie image si on l'a, sinon bloc uni. Le pourcentage est écrit en haut à droite.
function ShelfView:_cover(bb, book, x, y, w, h, selected)
    local p = self.p
    local has_img = self:_blitImage(bb, book.cover, x, y, w, h)
    if not has_img then
        self:_fill(bb, x, y, w, h, Blitbuffer.Color8(book.tone))
    end
    self:_box(bb, x, y, w, h, p(2), BLACK)
    if book.progress > 0 and x + w <= self.W then
        local label = self:_pct(book)
        if has_img then
            -- petit fond blanc pour rester lisible sur n'importe quelle image
            local lw = self:_textw(label, 15, true) + p(14)
            self:_fill(bb, x + w - lw - p(6), y + p(6), lw, p(26), WHITE)
            self:_box(bb, x + w - lw - p(6), y + p(6), lw, p(26), p(1), BLACK)
            self:_text(bb, label, x + w - lw - p(6), 0, 15, { bold = true, align = "center", width = lw, vc = y + p(19) })
        else
            local fg = (book.tone <= 0x88) and WHITE or BLACK
            self:_text(bb, label, x + w - p(12), y + p(10), 15, { bold = true, color = fg, align = "right" })
        end
    end
end

-- Sous une couverture : titre et auteur, serrés. Renvoie la hauteur utilisée.
function ShelfView:_caption(bb, book, x, y, w)
    local p = self.p
    local avail = self.W - x - p(8)          -- la couverture qui dépasse est tronquée
    local tw = math.min(w, avail)
    if tw >= p(24) then
        self:_text(bb, book.title, x, y, 16, { bold = true, max_width = tw })
        self:_text(bb, book.author, x, y + p(22), 14, { max_width = tw })
    end
    return p(44)
end

-- Ne garde que les pastilles qui contiennent quelque chose (« Tout » / « Tous » reste toujours).
function ShelfView:_nonEmpty(items, list, field)
    local out = {}
    for _, it in ipairs(items) do
        local keep = (it.id == "all")
        if not keep then
            for _, x in ipairs(list) do
                if x[field] == it.id then keep = true break end
            end
        end
        if keep then out[#out + 1] = it end
    end
    return out
end

function ShelfView:_chips(bb, items, current, y, on_select)
    local x = self.p(24)
    local h = self.p(46)
    for _, it in ipairs(items) do
        local w = self:_textw(it.label, 17) + self.p(40)
        local sel = (it.id == current)
        if sel then
            self:_fill(bb, x, y, w, h, BLACK)
        else
            self:_box(bb, x, y, w, h, self.p(2), BLACK)
        end
        self:_text(bb, it.label, x, 0, 17,
            { align = "center", width = w, vc = y + h / 2, color = sel and WHITE or BLACK })
        local id = it.id
        self:_hit(x, y, w, h, function() on_select(id) end)
        x = x + w + self.p(12)
    end
end

function ShelfView:_filter(list, status)
    local out = {}
    for _, b in ipairs(list) do
        if status == "all" or b.status == status then
            table.insert(out, b)
        end
    end
    return out
end

function ShelfView:_pct(book)
    return string.format("%d %%", math.floor(book.progress * 100 + 0.5))
end

function ShelfView:_notify(text)
    UIManager:show(InfoMessage:new{ text = text, timeout = 2 })
end

function ShelfView:_bookFromActivity(a)
    return { id = a.hiveId, title = a.book, author = a.author, cover = a.cover,
             progress = 0, tone = 0x77 }
end

function ShelfView:_openBook(book)
    local lib
    for _, b in ipairs(self.books) do
        if book.id and b.id == book.id then lib = b break end
    end
    local sh = { book = lib or book, in_library = lib ~= nil }
    sh.detail = book.id and Sync.load_detail(Data.cache_dir, book.id) or nil
    if sh.detail and not sh.book.cover and sh.detail.cover_path then sh.book.cover = sh.detail.cover_path end
    -- livre présent sur la liseuse : on l'ouvre directement dans le lecteur de KOReader
    if lib then
        sh.file = self:_findFile(lib.title)
        if sh.file then
            self.sheet = sh
            -- livre en cours : à la première ouverture sur la liseuse, on reprend à l'avancement noté sur BookHive
            local pct
            if lib.status == "reading" and (lib.progress or 0) > 0.01 then
                pct = math.min(99, math.floor(lib.progress * 100 + 0.5))
            end
            self:_openFile(sh.file, { percent = pct })
            return
        end
    end
    self.sheet = sh
    if self.tab ~= "book" then self.sheet_prev = self.tab end
    self.scroll.book = 0
    self.tab = "book"
    self:_refresh()
    if not sh.detail and ok_net and NetworkMgr:isOnline() then
        self:_loadDetail()
    end
end

-- Cherche le fichier du livre sur la liseuse (historique de lecture, puis dossier d'accueil).
local ACCENTS = {
    ["à"]="a",["â"]="a",["ä"]="a",["á"]="a",["ã"]="a",["å"]="a",["ç"]="c",["é"]="e",["è"]="e",["ê"]="e",["ë"]="e",
    ["í"]="i",["î"]="i",["ï"]="i",["ì"]="i",["ñ"]="n",["ó"]="o",["ô"]="o",["ö"]="o",["ò"]="o",["õ"]="o",["œ"]="oe",["æ"]="ae",
    ["ù"]="u",["û"]="u",["ü"]="u",["ú"]="u",["ý"]="y",["ÿ"]="y",
}
local STOP = { le=1, la=1, les=1, de=1, du=1, des=1, un=1, une=1, et=1, en=1, au=1, aux=1, a=1, l=1, d=1,
               the=1, of=1, ["and"]=1, an=1, to=1, ["in"]=1 }

-- minuscules, sans accents (composés ou décomposés), mots séparés par des espaces
local function words(str)
    str = tostring(str or ""):lower()
    str = str:gsub("\xCC[\x80-\xBF]", ""):gsub("\xCD[\x80-\xAF]", "")   -- accents décomposés
    str = str:gsub("[\xC3\xC5\xC2][\x80-\xBF]", function(c) return ACCENTS[c] or " " end)
    local out = {}
    for w in str:gmatch("%a[%a%d]*") do out[#out + 1] = w end
    return out
end

local BOOK_EXT = { epub = 1, pdf = 1, mobi = 1, azw3 = 1, azw = 1, cbz = 1, fb2 = 1, djvu = 1, txt = 1, kepub = 1, kfx = 1, prc = 1, rtf = 1, html = 1 }

function ShelfView:_matcher(title)
    local need = {}
    for _, w in ipairs(words(title)) do
        if not STOP[w] and #w > 1 then need[#need + 1] = w end
    end
    if #need == 0 then return nil end
    return function(path)
        local name = (path:match("([^/]+)$") or path):gsub("%.[%w]+$", "")
        local set = {}
        for _, w in ipairs(words(name)) do set[w] = true end
        local hit = 0
        for _, w in ipairs(need) do if set[w] then hit = hit + 1 end end
        return hit >= math.max(1, math.ceil(#need * 0.8))
    end
end

function ShelfView:_findFile(title)
    local matches = self:_matcher(title)
    if not matches then return nil end
    local ok_h, RH = pcall(require, "readhistory")
    if ok_h and RH and RH.hist then
        for _, it in ipairs(RH.hist) do
            if it.file and matches(it.file) then return it.file end
        end
    end
    local ok_l, lfs = pcall(require, "libs/libkoreader-lfs")
    if not (ok_l and lfs) then return nil end
    local roots = {}
    local home = G_reader_settings and G_reader_settings.readSetting and G_reader_settings:readSetting("home_dir")
    if home then roots[#roots + 1] = home end
    roots[#roots + 1] = "/mnt/us/documents"
    local seen = {}
    local function scan(dir, depth)
        if seen[dir] or depth > 3 then return nil end
        seen[dir] = true
        local ok, found = pcall(function()
            local subs = {}
            for name in lfs.dir(dir) do
                if name:sub(1, 1) ~= "." and not name:find("%.sdr$") then
                    local path = dir .. "/" .. name
                    local mode = lfs.attributes(path, "mode")
                    if mode == "directory" then
                        subs[#subs + 1] = path
                    else
                        local ext = name:match("%.(%w+)$")
                        if ext and BOOK_EXT[ext:lower()] and matches(name) then return path end
                    end
                end
            end
            for _, sub in ipairs(subs) do
                local r = scan(sub, depth + 1)
                if r then return r end
            end
        end)
        return ok and found or nil
    end
    for _, root in ipairs(roots) do
        local r = scan(root, 0)
        if r then return r end
    end
    return nil
end

function ShelfView:_readBook()
    local sh = self.sheet
    self:_openFile(sh and sh.file)
end

-- Ouvre un fichier (livre ou article) dans le lecteur de KOReader.
function ShelfView:_openFile(file, opts)
    if not file then
        self:_notify(tr("Fichier du livre introuvable sur la liseuse"))
        return
    end
    -- KOReader ne sait pas lire tous les formats (le .kfx d'Amazon, par exemple) : on le dit au lieu de planter
    local ok_dr, DocumentRegistry = pcall(require, "document/documentregistry")
    if ok_dr and DocumentRegistry and DocumentRegistry.hasProvider and not DocumentRegistry:hasProvider(file) then
        local ext = file:match("%.(%w+)$") or "?"
        self:_notify(tr("KOReader ne sait pas lire ce format") .. " (." .. ext .. ")")
        return
    end
    local ok_r, ReaderUI = pcall(require, "apps/reader/readerui")
    if not (ok_r and ReaderUI) then return end
    Settings.apply_footer()
    -- On laisse l'étagère affichée pendant le chargement (sinon l'explorateur de fichiers apparaît
    -- un instant derrière), puis on la retire sans rafraîchir dès que le lecteur est ouvert.
    local after_open
    local pct = opts and opts.percent
    if pct then
        -- si KOReader a déjà une position pour ce livre (lu ici), il la reprend lui-même : on n'y touche pas
        local has_local = false
        local ok_ds, DocSettings = pcall(require, "docsettings")
        if ok_ds and DocSettings and DocSettings.hasSidecarFile then
            has_local = DocSettings:hasSidecarFile(file) and true or false
        end
        if not has_local then
            after_open = function(reader)
                local ok_ev, Event = pcall(require, "ui/event")
                if ok_ev and reader and reader.handleEvent then
                    reader:handleEvent(Event:new("GotoPercent", pct))
                end
            end
        end
    end
    ReaderUI:showReader(file, nil, nil, nil, after_open)
    local tries = 0
    local function wait_reader()
        tries = tries + 1
        if ReaderUI.instance then
            UIManager:close(self)
            if self.on_close then self.on_close() end
        elseif tries < 60 then
            UIManager:scheduleIn(0.25, wait_reader)
        end
    end
    UIManager:scheduleIn(0.25, wait_reader)
end

function ShelfView:_back()
    self.tab = self.sheet_prev or "home"
    self:_refresh()
end

-- Télécharge la fiche du livre affiché (une requête), puis la garde sur la liseuse.
function ShelfView:_loadDetail()
    local sh = self.sheet
    if not sh or not sh.book.id or sh.loading then return end
    sh.loading = true
    self:_refresh()
    local function go()
        local ok, d = pcall(Sync.fetch_detail, sh.book.id, Data.cache_dir)
        sh.loading = false
        if ok and d then
            sh.detail = d
            if not sh.book.cover and d.cover_path then sh.book.cover = d.cover_path end
        end
        self:_refresh()
    end
    if ok_net then
        NetworkMgr:runWhenOnline(function() UIManager:scheduleIn(0.1, go) end)
    else
        go()
    end
end

function ShelfView:_pageLabel(bb, page, pages, y)
    if pages > 1 then
        self:_text(bb, string.format("page %d / %d", page, pages), self.W - self.p(24), 0, 15,
            { align = "right", vc = y })
    end
end

-- Écrans ------------------------------------------------------------------

-- Icône de batterie : contour, petit plot à droite, remplissage proportionnel au niveau.
function ShelfView:_battery(bb, x, y, w, h)
    local level, charging = 100, false
    local ok, Device = pcall(require, "device")
    if ok and Device and Device.getPowerDevice then
        local ok2, pd = pcall(function() return Device:getPowerDevice() end)
        if ok2 and pd then
            local ok3, c = pcall(function() return pd:getCapacity() end)
            if ok3 and type(c) == "number" then level = math.max(0, math.min(100, c)) end
            local ok4, ch = pcall(function() return pd:isCharging() end)
            charging = ok4 and ch and true or false
        end
    end
    local p = self.p
    local nub = p(4)
    local bw = w - nub
    self:_box(bb, x, y, bw, h, p(2), BLACK)
    self:_fill(bb, x + bw, y + math.floor(h / 4), nub, math.floor(h / 2), BLACK)
    local inner = bw - p(6)
    local fillw = math.floor(inner * level / 100 + 0.5)
    if fillw > 0 then self:_fill(bb, x + p(3), y + p(3), fillw, h - p(6), BLACK) end
    if charging then
        self:_text(bb, "⚡", x, 0, 13, { bold = true, align = "center", width = bw, vc = y + h / 2, color = level > 50 and WHITE or BLACK })
    end
    self._battery_level = level
end

-- Engrenage plein, dessiné à la main : disque, 8 dents, trou central.
function ShelfView:_gear(bb, x, y, size)
    local c = size / 2
    local R = size * 0.34           -- rayon du corps
    local T = size * 0.50           -- rayon extérieur des dents
    local hole = size * 0.15
    local hw = size * 0.11          -- demi-largeur d'une dent
    local function in_tooth(dx, dy)
        -- 4 dents droites (axes) et 4 dents diagonales
        local d1 = math.abs(dx) <= hw and math.abs(dy) <= T
        local d2 = math.abs(dy) <= hw and math.abs(dx) <= T
        local u, v = (dx + dy) * 0.7071, (dx - dy) * 0.7071
        local d3 = math.abs(u) <= hw and math.abs(v) <= T
        local d4 = math.abs(v) <= hw and math.abs(u) <= T
        return d1 or d2 or d3 or d4
    end
    for row = 0, size - 1 do
        local dy = row + 0.5 - c
        local run_start
        for col = 0, size do
            local on = false
            if col < size then
                local dx = col + 0.5 - c
                local r2 = dx * dx + dy * dy
                on = (r2 <= R * R or in_tooth(dx, dy)) and r2 > hole * hole
            end
            if on and not run_start then run_start = col end
            if not on and run_start then
                self:_fill(bb, x + run_start, y + row, col - run_start, 1, BLACK)
                run_start = nil
            end
        end
    end
end

function ShelfView:_drawHeader(bb, title)
    local p = self.p
    local back = (self.tab == "book")
    if back then
        self:_text(bb, "‹  " .. tr("Retour"), p(24), 0, 22, { bold = true, serif = true, vc = p(33), cap = true })
        self:_hit(0, 0, p(260), p(66), function() self:_back() end, "back")
    else
        self:_text(bb, title, p(24), 0, 27, { bold = true, serif = true, vc = p(33), cap = true })
    end
    -- l'heure, et l'engrenage des réglages à sa gauche ; un appui long sur l'heure ferme l'étagère
    local fmt = Settings.get("clock24", true) and "%H:%M" or "%I:%M %p"
    local cw = self:_text(bb, os.date(fmt), self.W - p(24), 0, 22, { bold = true, align = "right", vc = p(33), cap = true })
    local gs = p(30)
    local bw = p(36)
    local bx = self.W - p(24) - cw - p(16) - bw
    self:_battery(bb, bx, math.floor(p(33) - p(9)), bw, p(18))
    local gx = bx - p(18) - gs
    self:_gear(bb, gx, math.floor(p(33) - gs / 2), gs)
    self._gear_hit = { x = gx - p(12), w = gs + p(24) }
    self:_hit(gx - p(12), 0, gs + p(24), p(66), function() self:_setTab("settings") end, "gear")
    self:_fill(bb, 0, p(64), self.W, p(3), BLACK)
end

function ShelfView:_drawNav(bb)
    local p = self.p
    local nh = p(84)
    local y0 = self.H - nh
    local tw = math.floor(self.W / #TABS)
    self:_fill(bb, 0, y0, self.W, nh, WHITE)
    self:_fill(bb, 0, y0, self.W, p(3), BLACK)
    for i, t in ipairs(TABS) do
        local x = (i - 1) * tw
        local w = (i == #TABS) and (self.W - x) or tw
        local sel = (t.id == self.tab)
        if sel then
            self:_fill(bb, x, y0 + p(3), w, nh - p(3), BLACK)
        elseif i > 1 then
            self:_fill(bb, x, y0 + p(3), p(1), nh - p(3), BLACK)
        end
        self:_text(bb, t.label, x, 0, 20,
            { bold = sel, align = "center", width = w, vc = y0 + p(3) + (nh - p(3)) / 2,
              color = sel and WHITE or BLACK })
        local id = t.id
        self:_hit(x, y0, w, nh, function() self:_setTab(id) end)
    end
end

function ShelfView:_drawHome(bb)
    local p = self.p
    local reading = self:_filter(self.books, "reading")
    local n = #reading
    self.car_i = math.max(1, math.min(self.car_i, math.max(n, 1)))

    self:_section(bb, "En cours", p(80), "Tout voir ›", function()
        self.lib_filter = "reading"
        self.scroll.library = 0
        self:_setTab("library")
    end)

    local cw, ch, gap = p(144), p(208), p(16)
    local cy = p(136)
    for k = 0, 3 do
        local book = reading[self.car_i + k]
        if book then
            local cx = p(24) + k * (cw + gap)
            self:_cover(bb, book, cx, cy, cw, ch, k == 0)
            self:_caption(bb, book, cx, cy + ch + p(3), cw)
            self:_hit(cx, cy, cw, ch + p(52), function() self:_openBook(book) end)
        end
    end

    local ay = p(416)
    self:_section(bb, "Chez tes abonnés", ay, "Tout voir ›", function() self:_setTab("activity") end)
    local row_h = p(68)
    for i = 1, 3 do
        local a = self.activity[i]
        if a then
            local ry = ay + p(52) + (i - 1) * row_h
            local av = p(42)
            local has_pp = self:_blitImage(bb, a.avatar, p(24), ry + p(10), av, av)
            self:_box(bb, p(24), ry + p(10), av, av, p(2), BLACK)
            if not has_pp then
                self:_text(bb, a.initials, p(24), 0, 15, { bold = true, align = "center", width = av, vc = ry + p(10) + av / 2 })
            end
            local line = a.handle .. " " .. a.verb .. " " .. a.book
            self:_text(bb, line, p(24) + av + p(16), 0, 18,
                { max_width = self.W - p(24) - av - p(16) - p(24) - p(130), vc = ry + p(10) + av / 2 })
            self:_text(bb, a.when, self.W - p(24), 0, 14, { align = "right", vc = ry + p(10) + av / 2 })
            self:_fill(bb, p(24), ry + row_h - p(2), self.W - p(48), p(1), BLACK)
            self:_hit(0, ry, self.W, row_h, function() self:_setTab("activity") end)
        end
    end
end

-- Articles lus : cochés « Lu », puis leur fichier (et ses images) est supprimé à la prochaine ouverture.
function ShelfView:_isRead(a)
    return a.id and Settings.get("articles_read", {})[a.id] == true
end

function ShelfView:_markRead(a)
    if not a.id then return end
    local t = Settings.get("articles_read", {})
    if t[a.id] ~= true then
        t[a.id] = true
        Settings.set("articles_read", t)
    end
end

local function file_exists(path)
    local f = io.open(path, "rb")
    if f then f:close() return true end
    return false
end

function ShelfView:_purgeRead()
    local t = Settings.get("articles_read", {})
    local dir = Data.cache_dir .. "/articles/"
    for id in pairs(t) do
        local path = dir .. id
        local f = io.open(path, "rb")
        if f then
            local html = f:read("*a") or ""
            f:close()
            for img in html:gmatch('src="(img/[%w%.]+)"') do os.remove(dir .. img) end
            os.remove(path)
            -- dossier .sdr de KOReader (position de lecture)
            local sdr = dir .. id:gsub("%.html$", ".sdr")
            for _, n in ipairs({ "metadata.html.lua", "metadata.html.lua.old" }) do os.remove(sdr .. "/" .. n) end
            os.remove(sdr)
        end
    end
end

function ShelfView:_visibleArticles()
    local unread, read = {}, {}
    for _, a in ipairs(self.articles) do
        if self.art_filter == "all" or a.source == self.art_filter then
            table.insert(self:_isRead(a) and read or unread, a)
        end
    end
    for _, a in ipairs(read) do table.insert(unread, a) end   -- les lus passent à la fin
    return unread
end

-- Défilement vertical commun --------------------------------------------------

local BAND_TOP = 137   -- bas du bandeau fixe (en-tête + filtres), en unités de conception

local RAIL = 56    -- largeur de la colonne de défilement, en unités de conception

-- Prépare le défilement d'un onglet. S'il y a de quoi défiler, une colonne fixe est
-- réservée sur le bord droit : le contenu est alors dessiné dans la largeur restante.
function ShelfView:_scrollState(tab, top, content_h)
    local view_h = self.H - self.p(84) - top
    local max = math.max(0, content_h - view_h)
    local v = math.max(0, math.min(self.scroll[tab] or 0, max))
    self.scroll[tab] = v
    self._scinfo[tab] = { view_h = view_h, max = max }
    self.W = self.fullW - ((max > 0) and self.p(RAIL) or 0)
    return v
end

-- Colonne fixe à droite : flèche ▲ en haut, ▼ en bas (chacune seulement si on peut aller
-- dans ce sens), et au milieu la piste avec la position dans la liste.
function ShelfView:_drawScrollbar(bb, tab, top, y_nav)
    local info = self._scinfo[tab]
    if not info or info.max <= 0 then return end
    local p = self.p
    local scroll = self.scroll[tab]
    local rw = p(RAIL)
    local rx = self.fullW - rw
    self:_fill(bb, rx, top, self.fullW - rx, y_nav - top, WHITE)
    local bw = rw - p(12)
    local bx = rx + p(6)
    if scroll > 0 then
        local by = top + p(6)
        self:_text(bb, "▲", bx, 0, 22, { align = "center", width = bw, vc = by + bw / 2 })
        self:_hit(rx, top, rw, bw + p(12), function() self:_scrollBy(-1) end)
    end
    if scroll < info.max then
        local by = y_nav - p(6) - bw
        self:_text(bb, "▼", bx, 0, 22, { align = "center", width = bw, vc = by + bw / 2 })
        self:_hit(rx, by - p(6), rw, bw + p(12), function() self:_scrollBy(1) end)
    end
    local ty0, ty1 = top + p(6) + bw + p(10), y_nav - p(6) - bw - p(10)
    local th = ty1 - ty0
    local cx = rx + math.floor(rw / 2)
    self:_fill(bb, cx, ty0, p(1), th, BLACK)
    local thumb_h = math.max(p(30), math.floor(th * info.view_h / (info.view_h + info.max)))
    local thumb_y = ty0 + math.floor((th - thumb_h) * scroll / info.max)
    self:_fill(bb, cx - p(3), thumb_y, p(7), thumb_h, BLACK)
end

function ShelfView:_scrollBy(dir)
    local info = self._scinfo[self.tab]
    if not info then return end
    local step = math.floor(info.view_h * 0.75)
    local cur = self.scroll[self.tab] or 0
    local target = math.max(0, math.min(cur + dir * step, info.max))
    if target ~= cur then
        self.scroll[self.tab] = target
        self:_refresh()
    end
end

-- Dessine la barre puis repeint le bandeau fixe par-dessus le contenu qui défile.
function ShelfView:_finishScroll(bb, tab, top, draw_band)
    local y_nav = self.H - self.p(84)
    local content_w = self.W
    self.W = self.fullW
    self:_drawScrollbar(bb, tab, top, y_nav)
    self:_fill(bb, 0, 0, self.W, top, WHITE)
    self:_hit(0, 0, self.W, top, function() end)
    draw_band()
end

-- Articles ------------------------------------------------------------------

function ShelfView:_drawArticles(bb)
    local p = self.p
    local list = self:_visibleArticles()
    local item_h, top = p(126), p(BAND_TOP)
    local scroll = self:_scrollState("articles", top, #list * item_h + p(16))
    local y_nav = self.H - p(84)
    for i, a in ipairs(list) do
        local y = top - p(2) + (i - 1) * item_h - scroll
        if y + item_h > top and y < y_nav then
            local tw_ = p(120)
            if not (a.thumb and self:_blitImage(bb, a.thumb, p(24), y + p(10), tw_, p(84))) then
                self:_fill(bb, p(24), y + p(10), tw_, p(84), Blitbuffer.Color8(a.tone))
            end
            self:_box(bb, p(24), y + p(10), tw_, p(84), p(2), BLACK)
            local tx = p(24) + tw_ + p(16)
            local maxw = self.W - tx - p(24)
            local read = self:_isRead(a)
            self:_text(bb, (read and "✓ Lu · " or "") .. a.source .. " · " .. a.pub .. " · " .. a.meta, tx, y + p(6), 15,
                { max_width = maxw, bold = read })
            self:_text(bb, a.title, tx, y + p(28), 20, { bold = true, max_width = maxw })
            self:_textbox(bb, a.excerpt, tx, y + p(62), maxw, p(46), 16)
            self:_fill(bb, p(24), y + item_h - p(2), self.W - p(48), p(1), BLACK)
            local title = a.title
            local hy, hb = math.max(y, top), math.min(y + item_h, y_nav)
            self:_hit(0, hy, self.W, hb - hy, function()
                if a.file and file_exists(a.file) then
                    self:_markRead(a)
                    self:_openFile(a.file)
                elseif self:_isRead(a) then
                    self:_notify(tr("Article déjà lu : supprimé de la liseuse"))
                else
                    self:_notify(tr("Article indisponible hors ligne") .. " : " .. title)
                end
            end)
        end
    end
    self:_finishScroll(bb, "articles", top, function()
        self:_drawHeader(bb, "Articles")
        local chips = self:_nonEmpty(ART_FILTERS, self.articles, "source")
        self:_chips(bb, chips, self.art_filter, p(83), function(id)
            self.art_filter = id
            self.scroll.articles = 0
            self:_refresh()
        end)
    end)
end

-- Activité ------------------------------------------------------------------

local function stars_of(rating)
    local v = tostring(rating or ""):match("^([%d%.,]+)") or ""
    v = v:gsub("%.", ",")
    return v .. " ★"
end

function ShelfView:_toneOf(title)
    for _, b in ipairs(self.books) do
        if b.title == title then return b.tone end
    end
    return 0x77
end

function ShelfView:_drawActivity(bb)
    local p = self.p
    local top = p(BAND_TOP)
    local list = (self.act_filter == "everyone") and self.everyone or self.activity
    local total = p(8)
    for _, a in ipairs(list) do
        total = total + (a.review and p(166) or p(146))
    end
    local scroll = self:_scrollState("activity", top, total)
    local y_nav = self.H - p(84)
    local y = top - p(2) - scroll
    for _, a in ipairs(list) do
        local h = a.review and p(166) or p(146)
        if y + h > top and y < y_nav then
            local cw, chh = p(86), p(124)
            if not self:_blitImage(bb, a.cover, p(24), y + p(10), cw, chh) then
                self:_fill(bb, p(24), y + p(10), cw, chh, Blitbuffer.Color8(self:_toneOf(a.book)))
            end
            self:_box(bb, p(24), y + p(10), cw, chh, p(2), BLACK)
            local tx = p(24) + cw + p(16)
            local maxw = self.W - tx - p(24)
            self:_text(bb, a.handle .. " " .. a.verb, tx, y + p(10), 16, { max_width = maxw })
            local title_vc = y + p(46)
            local stars_w = 0
            if a.rating then
                stars_w = self:_textw(stars_of(a.rating), 18) + p(14)
            end
            local tw_ = self:_text(bb, a.book, tx, 0, 22, { bold = true, vc = title_vc, max_width = maxw - stars_w })
            if a.rating then
                self:_text(bb, stars_of(a.rating), tx + tw_ + p(14), 0, 18, { vc = title_vc })
            end
            local ny = y + p(64)
            if a.review then
                self:_textbox(bb, "« " .. a.review .. " »", tx, ny, maxw, p(46), 16)
                ny = ny + p(50)
            end
            self:_text(bb, a.when, tx, ny, 14)
            self:_fill(bb, p(24), y + h - p(2), self.W - p(48), p(1), BLACK)
            local hy, hb = math.max(y, top), math.min(y + h, y_nav)
            self:_hit(0, hy, self.W, hb - hy, function() self:_openBook(self:_bookFromActivity(a)) end)
        end
        y = y + h
    end
    self:_finishScroll(bb, "activity", top, function()
        self:_drawHeader(bb, "Activité")
        local chips = {}
        if #self.activity > 0 then chips[#chips + 1] = ACT_FILTERS[1] end
        if #self.everyone > 0 then chips[#chips + 1] = ACT_FILTERS[2] end
        if #chips == 0 then chips = ACT_FILTERS end
        self:_chips(bb, chips, self.act_filter, p(83), function(id)
            self.act_filter = id
            self.scroll.activity = 0
            self:_refresh()
        end)
    end)
end

-- Librairie -----------------------------------------------------------------

function ShelfView:_drawLibrary(bb)
    local p = self.p
    local list = self:_filter(self.books, self.lib_filter)
    local top = p(BAND_TOP)
    local cw, ch = p(150), p(216)
    local stride = ch + p(3) + p(44) + p(16)
    local rows = math.ceil(#list / 3)
    local scroll = self:_scrollState("library", top, rows * stride + p(16))
    local gap = math.floor((self.W - 2 * p(24) - 3 * cw) / 2)
    local y_nav = self.H - p(84)
    for i, book in ipairs(list) do
        local col = (i - 1) % 3
        local row = math.floor((i - 1) / 3)
        local cx = p(24) + col * (cw + gap)
        local cy = top + p(8) + row * stride - scroll
        if cy + ch + p(52) > top and cy < y_nav then
            self:_cover(bb, book, cx, cy, cw, ch, false)
            if cy + ch + p(3) + p(40) < y_nav then
                self:_caption(bb, book, cx, cy + ch + p(3), cw)
            end
            local hy, hb = math.max(cy, top), math.min(cy + ch + p(52), y_nav)
            self:_hit(cx, hy, cw, hb - hy, function() self:_openBook(book) end)
        end
    end
    if #list == 0 then
        self:_text(bb, "Aucun livre ici.", p(24), top + p(30), 20)
    end
    self:_finishScroll(bb, "library", top, function()
        self:_drawHeader(bb, "Librairie")
        local chips = self:_nonEmpty(LIB_FILTERS, self.books, "status")
        self:_chips(bb, chips, self.lib_filter, p(83), function(id)
            self.lib_filter = id
            self.scroll.library = 0
            self:_refresh()
        end)
    end)
end

-- Fiche livre -----------------------------------------------------------------

function ShelfView:_measure(str, w, size, o)
    o = o or {}
    local tb = TextBoxWidget:new{ text = tr(str), face = self:_face(size, o.bold, o.serif), width = w }
    local h = tb:getSize().h
    if tb.free then tb:free() end
    return h
end

local function status_label(book)
    if book.status == "reading" then
        return string.format("%s · %d %%", tr("En cours"), math.floor(book.progress * 100 + 0.5))
    elseif book.status == "read" then
        return tr("Lu")
    elseif book.status == "toread" then
        return tr("À lire")
    end
    return tr("Pas dans ta librairie")
end

function ShelfView:_drawBook(bb)
    local p = self.p
    local sh = self.sheet
    local b, d = sh.book, sh.detail
    local top = p(74)
    local lw = self.fullW - p(RAIL)           -- largeur de mise en page (colonne de défilement réservée)
    local x0, xr = p(24), lw - p(24)
    local items = {}
    local function add(h, draw) items[#items + 1] = { h = h, draw = draw } end

    -- couverture + colonne d'informations
    local cw_, ch_ = p(150), p(216)
    local tx = x0 + cw_ + p(18)
    local tw_ = xr - tx
    local col = {}
    local function col_add(text, size, o, gap)
        local h = self:_measure(text, tw_, size, o)
        col[#col + 1] = { text = text, size = size, o = o, h = h, gap = gap or p(8) }
    end
    col_add(b.title or "?", 24, { bold = true, serif = true })
    local author = b.author or (d and d.author)
    if author and author ~= "" then col_add(author, 17, nil) end
    if d and d.rating then
        col_add(string.format("%s ★  (%s)", d.rating, tostring(d.ratings_count or 0)), 17, { bold = true })
    end
    if d then
        local parts = {}
        if d.year then parts[#parts + 1] = tostring(d.year) end
        if d.publisher and d.publisher ~= "" then parts[#parts + 1] = d.publisher end
        if d.language and d.language ~= "" then parts[#parts + 1] = d.language end
        if d.pages then parts[#parts + 1] = tostring(d.pages) .. " p." end
        if #parts > 0 then col_add(table.concat(parts, " · "), 15, nil) end
    end
    col_add(sh.in_library and status_label(b) or tr("Pas dans ta librairie"), 16, { bold = true })
    local col_h = 0
    for _, c in ipairs(col) do col_h = col_h + c.h + c.gap end
    add(math.max(ch_, col_h) + p(22), function(y)
        self:_cover(bb, b, x0, y + p(6), cw_, ch_, false)
        local cy = y + p(6)
        for _, c in ipairs(col) do
            self:_textbox(bb, c.text, tx, cy, tw_, c.h + p(2), c.size, c.o)
            cy = cy + c.h + c.gap
        end
    end)

    if d and #d.genres > 0 then
        local text = table.concat(d.genres, " · ")
        local h = self:_measure(text, xr - x0, 15)
        add(h + p(20), function(y) self:_textbox(bb, text, x0, y, xr - x0, h + p(2), 15) end)
    end

    if d and d.description and d.description ~= "" then
        add(p(56), function(y) self:_section(bb, "Description", y) end)
        local h = self:_measure(d.description, xr - x0, 16)
        add(h + p(24), function(y) self:_textbox(bb, d.description, x0, y, xr - x0, h + p(2), 16) end)
    end

    if d then
        add(p(56), function(y) self:_section(bb, "Avis", y) end)
        if #d.reviews == 0 then
            add(p(44), function(y) self:_text(bb, "Aucun avis pour l'instant.", x0, y, 16) end)
        end
        for _, rv in ipairs(d.reviews) do
            local h = self:_measure(rv.text or "", xr - x0, 16)
            add(p(34) + h + p(22), function(y)
                local line = rv.handle .. (rv.rating and ("   " .. rv.rating .. " ★") or "")
                self:_text(bb, line, x0, y, 16, { bold = true, max_width = xr - x0 })
                self:_textbox(bb, rv.text or "", x0, y + p(30), xr - x0, h + p(2), 16)
                self:_fill(bb, x0, y + p(34) + h + p(14), xr - x0, p(1), BLACK)
            end)
        end
    else
        local msg = sh.loading and "Chargement…" or "Détails indisponibles : touche ici pour les charger (Wi-Fi requis)."
        local h = self:_measure(msg, xr - x0, 16)
        add(h + p(30), function(y)
            self:_textbox(bb, msg, x0, y, xr - x0, h + p(2), 16)
            if not sh.loading then
                self:_hit(0, y - p(10), lw, h + p(30), function() self:_loadDetail() end, "load")
            end
        end)
    end

    local total = p(12)
    for _, it in ipairs(items) do total = total + it.h end
    local scroll = self:_scrollState("book", top, total)
    self.W = lw
    local y_nav = self.H - p(84)
    local y = top + p(6) - scroll
    for _, it in ipairs(items) do
        if y + it.h > top and y < y_nav then it.draw(y) end
        y = y + it.h
    end
    self:_finishScroll(bb, "book", top, function() self:_drawHeader(bb, "") end)
end

-- Réglages --------------------------------------------------------------------

-- Français = clavier AZERTY, English = QWERTY ; les touches s'inversent brièvement à l'appui.
function ShelfView:_applyKeyboard()
    local gs = G_reader_settings
    if not (gs and gs.saveSetting) then return end
    local layout = (Settings.get("lang", "fr") == "en") and "en" or "fr"
    gs:saveSetting("keyboard_layout", layout)
    gs:saveSetting("keyboard_layout_default", layout)
    gs:saveSetting("flash_keyboard", true)
    gs:saveSetting("keyboard_key_border", true)
    gs:saveSetting("keyboard_key_bold", true)
end

-- La Kindle Basic (MediaTek) rafraîchit trop vite pour qu'on voie la touche s'inverser :
-- on laisse l'écran afficher l'inversion un instant avant de la relâcher.
function ShelfView:_patchKeys(dlg)
    pcall(function()
        local kb = dlg._input_widget and dlg._input_widget.keyboard
        local key = kb and kb.layout and kb.layout[1] and kb.layout[1][1]
        local mt = key and getmetatable(key)
        local VK = mt and mt.__index
        if type(VK) == "table" and VK.update_keyboard and not VK._shelfui_patched then
            local orig = VK.update_keyboard
            VK.update_keyboard = function(self_, want_flash, want_a2)
                orig(self_, want_flash, want_a2)
                if not want_flash then
                    UIManager:forceRePaint()
                    UIManager:yieldToEPDC(70000)
                end
            end
            VK._shelfui_patched = true
        end
    end)
end

function ShelfView:_ask(title, value, password, hint, on_ok)
    if not ok_dlg then return end
    self:_applyKeyboard()
    local dlg
    dlg = InputDialog:new{
        title = tr(title), input = value or "", description = hint and tr(hint) or nil,
        text_type = password and "password" or nil,
        buttons = {{
            { text = tr("Annuler"), id = "close", callback = function() UIManager:close(dlg) end },
            { text = tr("OK"), is_enter_default = true, callback = function()
                local v = dlg:getInputText()
                UIManager:close(dlg)
                on_ok(v)
            end },
        }},
    }
    UIManager:show(dlg)
    if dlg.onShowKeyboard then dlg:onShowKeyboard() end
    self:_patchKeys(dlg)
end

function ShelfView:_actHandle()
    self:_ask("Identifiant (handle)", Settings.get("handle", ""), false, nil, function(v)
        v = (v or ""):gsub("^%s+", ""):gsub("%s+$", ""):gsub("^@", "")
        if v ~= Settings.get("handle", "") then
            Settings.set("handle", v)
            Settings.set("connected", false)
            Settings.set("app_password", nil)
        end
        self:_refresh()
    end)
end

function ShelfView:_modal(title, buttons)
    if not ok_bd then return end
    local dlg
    local rows = {}
    for _, b in ipairs(buttons) do
        rows[#rows + 1] = {{ text = tr(b.text), callback = function()
            UIManager:close(dlg)
            if b.fn then b.fn() end
        end }}
    end
    dlg = ButtonDialog:new{ title = tr(title), title_align = "center", buttons = rows }
    UIManager:show(dlg)
end

function ShelfView:_actLogin()
    if Settings.get("connected", false) then
        self:_modal("Compte connecté : @" .. Settings.get("handle", ""), {
            { text = "Se déconnecter", fn = function()
                Settings.set("connected", false)
                Settings.set("app_password", nil)
                self:_refresh()
            end },
            { text = "Annuler" },
        })
        return
    end
    local handle = Settings.get("handle", "")
    if handle == "" then
        self:_notify(tr("Indique d'abord ton identifiant"))
        return
    end
    self:_ask("Mot de passe d'application", "", true,
        "Crée un mot de passe d'application dans les réglages de ton compte, pas ton vrai mot de passe.",
        function(pw)
            if not pw or pw == "" then return end
            local function go()
                local ok = Sync.login(handle, pw)
                if ok then
                    Settings.set("connected", true)
                    Settings.set("app_password", pw)
                    self:_notify(tr("Connexion réussie"))
                else
                    self:_notify(tr("Connexion refusée"))
                end
                self:_refresh()
            end
            if ok_net then NetworkMgr:runWhenOnline(go) else go() end
        end)
end

function ShelfView:_actSync()
    if self.syncing then return end
    local handle = Settings.get("handle", "")
    if handle == "" then
        self:_notify(tr("Indique d'abord ton identifiant"))
        return
    end
    local function go() self:_startSync(handle) end
    if ok_net then NetworkMgr:runWhenOnline(go) else go() end
end

function ShelfView:_startSync(handle)
    self.syncing = { done = 0, total = 1 }
    local job = Sync.new_job(handle, Data.cache_dir, {
        on_progress = function(done, total)
            if self.syncing then self.syncing.done, self.syncing.total = done, total end
        end,
        on_done = function(ok, err)
            self.syncing = nil
            if ok then
                Settings.set("last_sync", os.time())
                Data.reload_cache()
                self:_reloadData()
                self:_notify(tr("Synchronisation terminée"))
            else
                self:_notify(tr("Synchronisation impossible") .. (err and (" : " .. tostring(err)) or ""))
            end
            self:_refresh()
        end,
    })
    local n = 0
    local function tick()
        if not self.syncing then return end
        local more = job:step()
        n = n + 1
        if n % 4 == 0 and more then self:_refresh() end
        if more then UIManager:scheduleIn(0.05, tick) end
    end
    self:_refresh()
    UIManager:scheduleIn(0.1, tick)
end

-- Renseigne KOSync (progression) et le catalogue OPDS de KOReader pour BookHive.
-- Le mot de passe est saisi par toi, sur la liseuse ; il n'est stocké que dans les réglages de KOReader.
function ShelfView:_configureBookHive(password)
    local handle = Settings.get("handle", "")
    local ui = self.ui
    local done = false
    local ok_sha, sha2 = pcall(require, "ffi/sha2")
    local ks = ui and ui.kosync
    if ks and ks.settings and ok_sha then
        ks.settings.custom_server = "https://bookhive.buzz/kosync"
        ks.settings.username = handle
        ks.settings.userkey = sha2.md5(password)
        if ks.settings_obj then
            ks.settings_obj:saveSetting("settings", ks.settings)
            ks.settings_obj:flush()
        end
        done = true
    end
    local op = ui and ui.opds
    if op and op.loadSettings then
        op:loadSettings()
        local found
        for _, srv in ipairs(op.servers) do
            if srv.url == "https://bookhive.buzz/opds" then found = srv break end
        end
        if not found then
            found = { title = "BookHive", url = "https://bookhive.buzz/opds" }
            table.insert(op.servers, found)
        end
        found.username, found.password = handle, password
        op.settings:saveSetting("servers", op.servers)
        op.settings:flush()
        op.updated = true
        done = true
    end
    if done then
        Settings.set("bookhive_configured", true)
        self:_notify(tr("BookHive est configuré. Redémarre KOReader si la synchro de progression ne démarre pas."))
    end
    self:_refresh()
end

function ShelfView:_unconfigureBookHive()
    local ui = self.ui
    local ks = ui and ui.kosync
    if ks and ks.settings then
        ks.settings.username, ks.settings.userkey, ks.settings.custom_server = nil, nil, nil
        if ks.settings_obj then
            ks.settings_obj:saveSetting("settings", ks.settings)
            ks.settings_obj:flush()
        end
    end
    local op = ui and ui.opds
    if op and op.loadSettings then
        op:loadSettings()
        for i = #op.servers, 1, -1 do
            if op.servers[i].url == "https://bookhive.buzz/opds" then table.remove(op.servers, i) end
        end
        op.settings:saveSetting("servers", op.servers)
        op.settings:flush()
        op.updated = true
    end
    Settings.set("bookhive_configured", false)
    self:_refresh()
end

function ShelfView:_actBookHive()
    if Settings.get("bookhive_configured", false) then
        self:_modal("Lecteur BookHive connecté", {
            { text = "Changer le mot de passe", fn = function() self:_askBookHive() end },
            { text = "Se déconnecter", fn = function() self:_unconfigureBookHive() end },
            { text = "Annuler" },
        })
        return
    end
    self:_askBookHive()
end

function ShelfView:_askBookHive()
    if Settings.get("handle", "") == "" then
        self:_notify(tr("Indique d'abord ton identifiant"))
        return
    end
    self:_ask("Mot de passe de synchro BookHive", "", true,
        "Tu le trouves sur bookhive.buzz, dans les réglages de synchro.",
        function(pw)
            if pw and pw ~= "" then self:_configureBookHive(pw) end
        end)
end

function ShelfView:_actLang()
    Settings.set("lang", Settings.get("lang", "fr") == "fr" and "en" or "fr")
    I18N.set(Settings.get("lang", "fr"))
    self:_applyKeyboard()
    self:_reloadData()
    self:_refresh()
end

-- Écran de veille : couverture du dernier livre ouvert (aussi depuis l'étagère), sans message.
function ShelfView:_applySleep()
    local gs = G_reader_settings
    if not (gs and gs.saveSetting) then return end
    if Settings.get("sleep_cover", true) then
        gs:saveSetting("screensaver_type", "cover")
        gs:saveSetting("screensaver_show_message", false)
        gs:saveSetting("screensaver_hide_cover_in_filemanager", false)
    elseif gs:readSetting("screensaver_type") == "cover" then
        gs:saveSetting("screensaver_type", "disable")
    end
end

function ShelfView:_actSleep()
    Settings.set("sleep_cover", not Settings.get("sleep_cover", true))
    self:_applySleep()
    self:_refresh()
end

function ShelfView:_actSemble()
    local H = require("shelfui/highlights")
    if Settings.get("semble_publish", false) then
        H.disable()
        self:_refresh()
        return
    end
    if not Settings.get("connected", false) then
        self:_modal("Connecte d'abord ton compte atproto (Connexion).", { { text = "OK" } })
        return
    end
    self:_modal("Enregistrer tes surlignages sur atproto (cartes Semble) ? Ceux faits à partir de maintenant seront publiés en PUBLIC sur ton compte, avec la citation du livre.", {
        { text = "Activer", fn = function() H.enable(); self:_refresh() end },
        { text = "Annuler" },
    })
end

function ShelfView:_actAutostart()
    Settings.set_autostart(not Settings.autostart())
    self:_refresh()
end

function ShelfView:_actClock()
    Settings.set("clock24", not Settings.get("clock24", true))
    self:_refresh()
end

function ShelfView:_settingsRows()
    local handle = Settings.get("handle", "")
    local last = Settings.get("last_sync")
    local sync_val
    if self.syncing then
        sync_val = string.format("%d / %d", self.syncing.done, self.syncing.total)
    elseif last then
        sync_val = Data.relative(last)
    else
        sync_val = "Jamais"
    end
    local function onoff(v) return v and "Oui" or "Non" end
    return {
        { kind = "section", label = "Compte atproto" },
        { tag = "handle", label = "Identifiant (handle)", value = handle ~= "" and handle or "Non défini",
          fn = function() self:_actHandle() end },
        { tag = "login", label = "Connexion", value = Settings.get("connected", false) and "Connecté" or "Non connecté",
          hint = "Crée un mot de passe d'application dans les réglages de ton compte, pas ton vrai mot de passe.",
          fn = function() self:_actLogin() end },
        { kind = "section", label = "Synchronisation" },
        { tag = "sync", label = "Actualiser maintenant", value = sync_val, fn = function() self:_actSync() end },
        { tag = "bookhive", label = "Lecteur BookHive (KOSync + OPDS)",
          value = Settings.get("bookhive_configured", false) and "Configuré" or "Non configuré",
          hint = "Tu le trouves sur bookhive.buzz, dans les réglages de synchro.",
          fn = function() self:_actBookHive() end },
        { kind = "section", label = "Application" },
        { tag = "lang", label = "Langue", value = Settings.get("lang", "fr") == "fr" and "Français" or "English",
          fn = function() self:_actLang() end },
        { tag = "autostart", label = "Ouvrir au démarrage", value = onoff(Settings.autostart()),
          fn = function() self:_actAutostart() end },
        { tag = "sleep", label = "Couverture en veille", value = onoff(Settings.get("sleep_cover", true)),
          fn = function() self:_actSleep() end },
        { tag = "semble", label = "Surlignages sur atproto",
          value = Settings.get("semble_publish", false) and "Semble" or "Désactivé",
          hint = "Facultatif, désactivé par défaut. Publie chaque surlignage en public sur ton compte (Wi-Fi requis).",
          fn = function() self:_actSemble() end },
        { tag = "clock", label = "Format de l'heure", value = Settings.get("clock24", true) and "24 heures" or "12 heures",
          fn = function() self:_actClock() end },
        { kind = "note", label = "Un appui long sur l'heure ferme l'étagère." },
    }
end

function ShelfView:_drawSettings(bb)
    local p = self.p
    local rows = self:_settingsRows()
    local top = p(74)
    local function row_h(r)
        -- les sections après la première ont le même espace au-dessus que sous la topbar
        if r.kind == "section" then return r == rows[1] and p(60) or p(71) end
        if r.kind == "note" then return p(60) end
        return r.hint and p(96) or p(72)
    end
    local total = p(12)
    for _, r in ipairs(rows) do total = total + row_h(r) end
    local scroll = self:_scrollState("settings", top, total)
    local y_nav = self.H - p(84)
    local y = top + p(6) - scroll
    for _, r in ipairs(rows) do
        local h = row_h(r)
        if y + h > top and y < y_nav then
            if r.kind == "section" then
                local off = (r == rows[1]) and 0 or p(11)
                self:_text(bb, r.label, p(24), 0, 21, { bold = true, serif = true, vc = y + p(28) + off })
                self:_fill(bb, p(24), y + p(48) + off, self.W - p(48), p(2), BLACK)
            elseif r.kind == "note" then
                self:_text(bb, r.label, p(24), 0, 14, { vc = y + p(30), max_width = self.W - p(48) })
            else
                local vc = r.hint and (y + p(30)) or (y + h / 2)
                local vw = self:_textw(r.value, 17)
                self:_text(bb, r.label, p(24), 0, 19, { bold = true, vc = vc, max_width = self.W - p(48) - vw - p(16) })
                self:_text(bb, r.value, self.W - p(24), 0, 17, { align = "right", vc = vc })
                if r.hint then
                    self:_textbox(bb, r.hint, p(24), y + p(52), self.W - p(48), p(40), 14)
                end
                self:_fill(bb, p(24), y + h - p(2), self.W - p(48), p(1), BLACK)
                local hy, hb = math.max(y, top), math.min(y + h, y_nav)
                self:_hit(0, hy, self.W, hb - hy, r.fn, r.tag)
            end
        end
        y = y + h
    end
    self:_finishScroll(bb, "settings", top, function() self:_drawHeader(bb, tr("Réglages")) end)
end

function ShelfView:paintTo(bb, x, y)
    self.W = self.fullW
    self._ox, self._oy = x, y
    self.dimen.x, self.dimen.y = x, y
    self._hits = {}
    bb:paintRect(x, y, self.W, self.H, WHITE)
    local title
    for _, t in ipairs(TABS) do
        if t.id == self.tab then title = t.label end
    end
    if self.tab == "home" then
        self:_drawHeader(bb, title or "")
    end
    if self.tab == "home" then
        self:_drawHome(bb)
    elseif self.tab == "articles" then
        self:_drawArticles(bb)
    elseif self.tab == "activity" then
        self:_drawActivity(bb)
    elseif self.tab == "settings" then
        self:_drawSettings(bb)
    elseif self.tab == "book" and self.sheet then
        self:_drawBook(bb)
    else
        self:_drawLibrary(bb)
    end
    self:_drawNav(bb)
end

-- Actions -----------------------------------------------------------------

function ShelfView:_refresh()
    UIManager:setDirty(self, "partial")
end

function ShelfView:_setTab(id)
    if id == self.tab then return end
    self.tab = id
    self:_refresh()
end

function ShelfView:_shiftCarousel(delta)
    local n = #self:_filter(self.books, "reading")
    local target = math.max(1, math.min(self.car_i + delta, math.max(n, 1)))
    if target ~= self.car_i then
        self.car_i = target
        self:_refresh()
    end
end

function ShelfView:_shiftPage(field, count, delta)
    local target = math.max(1, math.min(self[field] + delta, math.max(count, 1)))
    if target ~= self[field] then
        self[field] = target
        self:_refresh()
    end
end

function ShelfView:_onTap(ges)
    local pos = ges.pos
    for i = #self._hits, 1, -1 do
        local h = self._hits[i]
        if pos.x >= h.x and pos.x < h.x + h.w and pos.y >= h.y and pos.y < h.y + h.h then
            h.fn()
            return true
        end
    end
    return true
end

-- Appui long sur l'heure (en haut à droite) : quitter l'étagère.
-- Appui long sur l'heure : on ferme l'étagère et on quitte KOReader pour revenir directement à la Kindle.
function ShelfView:_exitToKindle()
    UIManager:close(self)
    if self.on_close then self.on_close() end
    local ok, Event = pcall(require, "ui/event")
    if ok and Event and UIManager.broadcastEvent then
        UIManager:broadcastEvent(Event:new("Exit"))
    end
end

function ShelfView:_onHold(ges)
    local pos = ges.pos
    if pos.x >= self.W - self.p(190) and pos.y < self.p(66) then
        self:_exitToKindle()
    end
    return true
end

function ShelfView:_onSwipe(ges)
    local d = ges.direction
    if self.tab == "home" and (d == "west" or d == "east") then
        self:_shiftCarousel((d == "west") and 1 or -1)
    elseif d == "north" or d == "south" then
        self:_scrollBy((d == "north") and 1 or -1)
    end
    return true
end

function ShelfView:onClose()
    UIManager:close(self, "full")
    if self.on_close then
        self.on_close()
    end
    return true
end

return ShelfView
