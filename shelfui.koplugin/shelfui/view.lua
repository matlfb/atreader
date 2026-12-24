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
local Icons = require("shelfui/icons")
local Library = require("shelfui/library")
local ok_ri, RenderImage = pcall(require, "ui/renderimage")
local Screen = Device.screen

local on_reader = pcall(require, "datastorage")       -- faux dans les tests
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
    { id = "atproto", label = "AT Proto" },      -- pckt, leaflet, offprint et les autres blogs standard.site
}
local function art_group(a) return a.source == "rss" and "rss" or "atproto" end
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
local BOOK_EXT = { epub = 1, pdf = 1, mobi = 1, azw3 = 1, azw = 1, cbz = 1, fb2 = 1, djvu = 1, txt = 1, kepub = 1, kfx = 1, prc = 1, rtf = 1, html = 1 }
local ART_PER_PAGE = 4

local Keys = require("shelfui/keys")
local articles_job, articles_try = nil, 0      -- actualisation des articles en cours, et dernier essai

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
    I18N.set(Settings.lang())
    Settings.clean_history(Data.cache_dir .. "/articles/")
    self:_purgeRead()
    self:_applySleep()
    if Settings.use("footer") then Settings.apply_footer() end
    self:_loadBooks()
    self.recos = Data.get_recommendations()
    self.activity = Data.get_activity()
    self.everyone = Data.get_everyone()
    self.articles = Data.get_articles()
    local place = self.tab == "articles" and ShelfView.art_place      -- retour d'un article : même section, même endroit
    if place then
        self.art_filter, self.scroll.articles = place.filter, place.scroll
        if #self:_visibleArticles() == 0 then self.art_filter, self.scroll.articles = "all", 0 end
    end
    if Device:hasKeys() then
        self.key_events.KeyBack = { { "Back" } }
        self.key_events.KeyGear = { { "Menu" } }
        self.key_events.KeyHome = { { "Home" } }
    end
    Keys.install(self)
    require("shelfui/progress").ensure(self.ui)
    if UIManager.nextTick then
        UIManager:nextTick(function() pcall(require("shelfui/session").maintain) end)
        UIManager:scheduleIn(2, function() self:_completeLibrary(); self:_proposeProgress() end)
    end
    if (Data.cache_info() or {}).did then
        UIManager:scheduleIn(1, function() self:_refreshBooks() end)
        UIManager:scheduleIn(4, function() self:_refreshArticles() end)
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

-- Sans compte, atreader se sert seulement de ce qui est sur la liseuse.
function ShelfView:_hasAccount() return not on_reader or Settings.get("handle", "") ~= "" end

function ShelfView:_tabs()
    if self:_hasAccount() then return TABS end
    return { TABS[1], TABS[4] }
end

-- Tes livres BookHive, puis ceux de la liseuse qui n'y sont pas.
function ShelfView:_loadBooks()
    self._files = Library.files()
    local books = self:_withPositions(self:_hasAccount() and Data.get_books() or {})
    if on_reader and self._files then
        local matchers = {}
        for _, b in ipairs(books) do matchers[#matchers + 1] = self:_matcher(b.title) or nil end
        local mine = Library.books(self._files, function(path)
            for _, m in ipairs(matchers) do if m(path) then return true end end
            return false
        end)
        for _, b in ipairs(mine) do books[#books + 1] = b end
        self.local_books = mine
    end
    self.books = books
end

function ShelfView:_reloadData()
    self:_loadBooks()
    self.recos = Data.get_recommendations()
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
    local parts = Icons.split(str)
    if parts then
        local total = 0
        for _, part in ipairs(parts) do
            total = total + (part.icon and Icons.even(self.p(size) * part.k) or self:_textw(part.text, size, bold))
        end
        return total
    end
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
    local parts = Icons.split(str)
    if parts then return self:_textWithIcons(bb, parts, x, y, size, o) end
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
                -- line : taille du texte voisin, pour poser celui-ci sur la même ligne d'écriture
                py = o.vc - bl + 0.36 * self.p(o.line or size)
            else
                py = py + self.p(3)
            end
        end
    end
    if py < self.H then
        tw:paintTo(bb, self._ox + math.floor(px), self._oy + math.floor(py + 0.5))
    end
    if tw.free then tw:free() end
    return sz.w
end

-- Texte contenant des symboles : chacun est dessiné comme une icône, à la taille du texte.
function ShelfView:_textWithIcons(bb, parts, x, y, size, o)
    local px = self.p(size)
    local icons, total, height = 0, 0, 0
    for _, part in ipairs(parts) do
        if part.icon then
            part.w = Icons.even(px * part.k)
            icons = icons + part.w
        end
    end
    local left = o.max_width and math.max(1, o.max_width - icons)
    for _, part in ipairs(parts) do
        if part.text then
            part.tw = TextWidget:new{ text = part.text, face = self:_face(size, o.bold, o.serif), fgcolor = o.color or BLACK,
                                      max_width = left and math.max(1, left) }
            local sz = part.tw:getSize()
            part.w, height = sz.w, math.max(height, sz.h)
            if left then left = left - sz.w end
        end
        total = total + part.w
    end
    if o.align == "right" then x = x - total
    elseif o.align == "center" then x = x + math.floor((o.width - total) / 2) end
    local mid = o.vc or (y + (height > 0 and height or px * 1.35) / 2)
    for _, part in ipairs(parts) do
        if part.tw then
            local py = mid - part.tw:getSize().h / 2
            if o.vc and o.cap then
                local ok, bl = pcall(function() return part.tw:getBaseline() end)
                py = ok and bl and (mid - bl + 0.36 * px) or (py + self.p(3))
            end
            if py < self.H then part.tw:paintTo(bb, self._ox + math.floor(x), self._oy + math.floor(py + 0.5)) end
            if part.tw.free then part.tw:free() end
        elseif mid - part.w / 2 < self.H then
            Icons.paint(bb, part.icon, self._ox + x, self._oy + mid - part.w / 2 + ((o.cap or height == 0) and 0 or self.p(1)), part.w, o.color and rawequal(o.color, WHITE) or false)
        end
        x = x + part.w
    end
    return total
end

function ShelfView:_textbox(bb, str, x, y, w, h, size, o)
    o = o or {}
    if y >= self.H then return end
    str = tr(str)
    if Icons.split(str) and self:_textw(str, size, o.bold) <= w then
        self:_text(bb, str, x, y, size, o)
        return
    end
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
    -- mode sombre : tout l'écran est inversé, on inverse donc les images d'avance pour qu'elles restent normales
    if Screen.night_mode then bb:invertRect(self._ox + x, self._oy + y, w, h) end
    return true
end

-- Couverture : vraie image si on l'a, sinon bloc uni. Le pourcentage est écrit en haut à droite.
function ShelfView:_cover(bb, book, x, y, w, h, selected)
    local p = self.p
    local has_img = self:_blitImage(bb, book.cover, x, y, w, h)
    if not has_img and x + w <= self.W then          -- pas de couverture : on en compose une, titre et auteur
        self:_fill(bb, x, y, w, h, WHITE)
        self:_fill(bb, x + p(12), y + p(42), w - p(24), p(3), BLACK)
        self:_textbox(bb, book.title, x + p(12), y + p(52), w - p(24), h - p(96), 17, { bold = true, serif = true })
        if book.author and book.author ~= "" then
            self:_text(bb, book.author, x + p(12), 0, 13, { vc = y + h - p(20), max_width = w - p(24) })
        end
    elseif not has_img then
        self:_fill(bb, x, y, w, h, Blitbuffer.Color8(book.tone))
    end
    self:_box(bb, x, y, w, h, p(2), BLACK)
    local tag = book.no_file and self.tab == "library" and tr("sans fichier") or nil
    if (book.progress > 0 or tag) and x + w <= self.W then
        local label = tag or self:_pct(book)
        if has_img then
            -- petit fond blanc pour rester lisible sur n'importe quelle image
            local lw = self:_textw(label, 15, true) + p(14)
            self:_fill(bb, x + w - lw - p(6), y + p(6), lw, p(26), WHITE)
            self:_box(bb, x + w - lw - p(6), y + p(6), lw, p(26), p(1), BLACK)
            self:_text(bb, label, x + w - lw - p(6), 0, 15, { bold = true, align = "center", width = lw, vc = y + p(19) })
        else
            self:_text(bb, label, x + w - p(12), y + p(12), 15, { bold = true, align = "right" })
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
                if (type(field) == "function" and field(x) or x[field]) == it.id then keep = true break end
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
    if book.file then return self:_openFile(book.file) end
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
            -- livre en cours : il s'ouvre à l'avancement affiché
            self:_openFile(sh.file, { percent = lib.open_at, force = true })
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

-- Dernière position lue sur cette liseuse : avancement (0 à 1) et date.
local function local_position(file)
    local ok, pct, ts = pcall(function()
        local DocSettings = require("docsettings")
        if not (DocSettings.findSidecarFile and DocSettings:hasSidecarFile(file)) then return end
        local sidecar = DocSettings:findSidecarFile(file)
        local lfs = require("libs/libkoreader-lfs")
        return DocSettings:open(file):readSetting("percent_finished"), sidecar and lfs.attributes(sidecar, "modification")
    end)
    if ok and type(pct) == "number" then return pct, ts or 0 end
end

-- L'avancement affiché est toujours celui où le livre s'ouvrira : le plus récent entre BookHive et la liseuse.
-- open_at n'est renseigné que s'il faut y aller soi-même (sinon KOReader reprend sa position, plus précise).
function ShelfView:_withPositions(books)
    local files                              -- noms des livres présents, relevés une seule fois
    for _, b in ipairs(books) do
        if b.status == "toread" then
            if files == nil then
                files = self._files and {} or false
                for _, f in ipairs(self._files or {}) do if BOOK_EXT[f.ext] then files[#files + 1] = f.path end end
            end
            local match = files and self:_matcher(b.title)
            if match then                    -- sinon on ne sait pas : on ne cache rien
                b.no_file = true
                for _, path in ipairs(files) do if match(path) then b.no_file = false break end end
            end
        end
        if b.status == "reading" then
            local file = self:_findFile(b.title)
            local pct, ts
            if file then pct, ts = local_position(file) end
            if pct and ts > (b.updated or 0) then
                b.progress = pct
            elseif file and (b.progress or 0) > 0.01 and (not pct or math.abs(pct - b.progress) > 0.015) then
                b.open_at = math.min(99, math.floor(b.progress * 100 + 0.5))
            end
        end
    end
    return books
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

-- Plusieurs fichiers pour un même livre : l'EPUB d'abord, le .kfx d'Amazon (illisible dans KOReader) en dernier.
local EXT_RANK = { epub = 1, kepub = 1, kfx = 3 }
local function ext_rank(path)
    local ext = (path:match("%.(%w+)$") or ""):lower()
    if on_reader and not Library.can_open(path, ext) then return 3 end
    return EXT_RANK[ext] or 2
end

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
    local ok_l, lfs = pcall(require, "libs/libkoreader-lfs")
    if not (ok_l and lfs) then lfs = nil end
    local ok_h, RH = pcall(require, "readhistory")
    if ok_h and RH and RH.hist then
        for _, it in ipairs(RH.hist) do
            if it.file and matches(it.file) and ext_rank(it.file) < 3
                and (not lfs or lfs.attributes(it.file, "mode") == "file") then return it.file end
        end
    end
    if not lfs then return nil end
    local best, best_rank
    local roots = Settings.book_roots()
    local seen = {}
    local function scan(dir, depth)
        if seen[dir] or depth > 3 or dir:match("/koreader$") then return nil end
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
                        if ext and BOOK_EXT[ext:lower()] and matches(name) then
                            local rank = ext_rank(name)
                            if not best_rank or rank < best_rank then best, best_rank = path, rank end
                            if best_rank == 1 then return path end
                        end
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
    return best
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
    if Settings.use("footer") then Settings.apply_footer() end
    -- On laisse atreader affichée pendant le chargement (sinon l'explorateur de fichiers apparaît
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
        if opts.force or not has_local then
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

-- L'engrenage ouvre les réglages, et les referme si on le retouche.
function ShelfView:_toggleSettings()
    if self.tab == "settings" then
        self.settings_page = nil
        return self:_back()
    end
    self.settings_prev = self.tab
    self:_setTab("settings")
end

function ShelfView:_back()
    if self.needs_restart and self.tab == "settings" and self.settings_page == "integration" then
        self.needs_restart = nil
        self:_modal("Relance KOReader pour appliquer les changements.", {
            { text = "Relancer maintenant", fn = function() UIManager:askForRestart() end }, { text = "Plus tard" } })
    end
    if self.tab == "settings" and self.settings_page == "integration" then
        self.settings_page = "system"
        self.scroll.settings = 0
    elseif self.tab == "settings" and self.settings_page then
        self.settings_page = nil          -- sous-page : retour à l'accueil des réglages
        self.scroll.settings = 0
    elseif self.tab == "settings" then
        self.tab = self.settings_prev or "home"
    elseif self.tab == "recos" then
        self.tab = "home"
    else
        self.tab = self.sheet_prev or "home"
    end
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

-- Batterie : l'icône suit le niveau (le pourcentage exact est dans Réglages > Système).
function ShelfView:_batteryState()
    local level, charging = 100, false
    pcall(function()
        local pd = Device:getPowerDevice()
        local c = pd:getCapacity()
        if type(c) == "number" then level = math.max(0, math.min(100, c)) end
        charging = pd:isCharging() and true or false
    end)
    return level, charging
end

function ShelfView:_battery(bb, x, y, w, h)
    local level, charging = self:_batteryState()
    local name = charging and "charging" or level >= 90 and "full" or level >= 60 and "high" or level >= 35 and "medium" or level >= 10 and "low" or "empty"
    Icons.paint(bb, "battery-" .. name, self._ox + x, self._oy + y + h / 2 - w / 2, w)
    self._battery_level = level
end

function ShelfView:_drawHeader(bb, title)
    local p = self.p
    local back = (self.tab == "book" or self.tab == "settings" or self.tab == "recos")
    if back then
        local label = (self.tab == "settings" and self.settings_page) and "Réglages" or "Retour"
        self:_text(bb, "‹  " .. tr(label), p(24), 0, 22, { bold = true, serif = true, vc = p(33), cap = true })
        self:_hit(0, 0, p(260), p(66), function() self:_back() end, "back")
    else
        self:_text(bb, title, p(24), 0, 27, { bold = true, serif = true, vc = p(33), cap = true })
    end
    -- l'heure, et l'engrenage des réglages à sa gauche ; un appui long sur l'heure ferme atreader
    local fmt = Settings.get("clock24", true) and "%H:%M" or "%I:%M %p"
    local cw = self:_text(bb, os.date(fmt), self.W - p(24), 0, 22, { bold = true, align = "right", vc = p(33), cap = true })
    local gs = p(34)
    local bw = p(38)
    local bx = self.W - p(24) - cw - p(16) - bw
    self:_battery(bb, bx, math.floor(p(33) - p(9)), bw, p(18))
    local gx = bx - p(14) - gs
    Icons.paint(bb, self.tab == "settings" and "gear-six-fill" or "gear-six", self._ox + gx, self._oy + p(33) - gs / 2, gs)
    self._gear_hit = { x = gx - p(12), w = gs + p(24) }
    self:_hit(gx - p(12), 0, gs + p(24), p(66), function() self:_toggleSettings() end, "gear")
    if self.tab == "settings" then self:_fill(bb, gx - p(6), p(56), gs + p(12), p(8), BLACK) end
    self:_fill(bb, 0, p(64), self.W, p(3), BLACK)
end

function ShelfView:_drawNav(bb)
    local p = self.p
    local tabs = self:_tabs()
    local nh = p(84)
    local y0 = self.H - nh
    local tw = math.floor(self.W / #tabs)
    self:_fill(bb, 0, y0, self.W, nh, WHITE)
    self:_fill(bb, 0, y0, self.W, p(3), BLACK)
    for i, t in ipairs(tabs) do
        local x = (i - 1) * tw
        local w = (i == #tabs) and (self.W - x) or tw
        local sel = (t.id == self.tab) or (t.id == "home" and self.tab == "recos")
        if sel then
            self:_fill(bb, x, y0 + p(3), w, nh - p(3), BLACK)
        elseif i > 1 then
            self:_fill(bb, x, y0 + p(3), p(1), nh - p(3), BLACK)
        end
        self:_text(bb, t.label, x, 0, 20,
            { bold = sel, align = "center", width = w, vc = y0 + p(3) + (nh - p(3)) / 2,
              color = sel and WHITE or BLACK })
        local id = t.id
        self:_hit(x, y0, w, nh, function() self:_setTab(id) end, "nav")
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

    if #self.books == 0 then
        local account = self:_hasAccount()
        self:_text(bb, account and "Aucun livre. Touche ici pour actualiser." or "Copie des livres sur la liseuse, ils apparaîtront ici.", 0, 0, 18,
            { align = "center", width = self.W, vc = p(240), max_width = self.W - p(40) })
        self:_hit(0, p(136), self.W, p(220), function()
            if account then self:_actSync() else self:_reloadData(); self:_refresh() end
        end, "empty_home")
    elseif n == 0 then
        self:_text(bb, "Aucun livre commencé.", 0, 0, 18, { align = "center", width = self.W, vc = p(240) })
    end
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
    if not self:_hasAccount() then return self:_drawRecent(bb, ay) end
    -- recommandations : quatre par jour, un balayage montre les suivantes
    self:_section(bb, "Recommandé pour toi", ay, "Tout voir ›", function()
        self.scroll.recos = 0
        self:_setTab("recos")
    end)
    local total = #self.recos
    if total == 0 then
        self:_text(bb, self.syncing and "Recherche de recommandations…" or "Touche ici pour actualiser.", 0, 0, 17,
            { align = "center", width = self.W, vc = ay + p(150) })
        if not self.syncing then self:_hit(0, ay + p(52), self.W, p(200), function() self:_actSync() end, "fetch_recos") end
        return
    end
    self.reco_i = self.reco_i or (math.floor(os.time() / 86400) * 4) % total
    local four = {}
    for k = 0, math.min(4, total) - 1 do four[k + 1] = self.recos[(self.reco_i + k) % total + 1] end
    self:_smallRow(bb, four, ay + p(56), "reco")
end

-- Quatre petites couvertures sur une ligne.
function ShelfView:_smallRow(bb, list, y, tag)
    local p = self.p
    local rw, rh = p(118), p(170)
    local rgap = math.floor((self.W - p(48) - 4 * rw) / 3)
    for k, book in ipairs(list) do
        local cx = p(24) + (k - 1) * (rw + rgap)
        self:_cover(bb, book, cx, y, rw, rh, false)
        self:_caption(bb, book, cx, y + rh + p(3), rw)
        self:_hit(cx, y, rw, rh + p(50), function() self:_openBook(book) end, tag .. k)
    end
end

-- Sans compte : les derniers livres copiés sur la liseuse, pas encore commencés.
function ShelfView:_drawRecent(bb, y)
    self:_section(bb, "Derniers ajouts", y, "Tout voir ›", function()
        self.lib_filter = "all"
        self.scroll.library = 0
        self:_setTab("library")
    end)
    local list = {}
    for _, b in ipairs(self.books) do if b.status == "toread" then list[#list + 1] = b end end
    table.sort(list, function(a, b) return (a.mtime or 0) > (b.mtime or 0) end)
    for i = #list, 5, -1 do list[i] = nil end
    if #list == 0 then
        self:_text(bb, "Rien de nouveau à lire.", 0, 0, 17, { align = "center", width = self.W, vc = y + self.p(150) })
    end
    self:_smallRow(bb, list, y + self.p(56), "recent")
end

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

-- Ouvre un article ; s'il n'est pas sur la liseuse, il est téléchargé d'abord.
function ShelfView:_openArticle(a)
    if not a.file then return self:_notify(tr("Article indisponible hors ligne") .. " : " .. a.title) end
    local function open()
        ShelfView.art_place = { filter = self.art_filter, scroll = self.scroll.articles or 0 }
        self:_markRead(a)
        self:_openFile(a.file)
    end
    if file_exists(a.file) then return open() end
    ShelfView.fetchArticle(a, open)
end

-- Télécharge un article, avec un message pendant l'attente, puis appelle fn. Sert aussi depuis le lecteur.
function ShelfView.fetchArticle(a, fn)
    local function go()
        local msg = InfoMessage:new{ text = tr("Téléchargement de l'article…") }
        UIManager:show(msg)
        if UIManager.forceRePaint then UIManager:forceRePaint() end
        UIManager:scheduleIn(0.1, function()
            local ok, ready = pcall(function() return require("shelfui/articles").download(a, Data.cache_dir) end)
            UIManager:close(msg)
            if ok and ready then fn()
            else UIManager:show(InfoMessage:new{ text = tr("Impossible de télécharger cet article."), timeout = 3 }) end
        end)
    end
    if ok_net then NetworkMgr:runWhenOnline(go) else go() end
end

function ShelfView.inSection(a, filter) return filter == "all" or art_group(a) == filter end

function ShelfView:_visibleArticles()
    local unread, read = {}, {}
    for _, a in ipairs(self.articles) do
        if ShelfView.inSection(a, self.art_filter) then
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
        self:_hit(rx, top, rw, bw + p(12), function() self:_scrollBy(-1) end, "scroll")
    end
    if scroll < info.max then
        local by = y_nav - p(6) - bw
        self:_text(bb, "▼", bx, 0, 22, { align = "center", width = bw, vc = by + bw / 2 })
        self:_hit(rx, by - p(6), rw, bw + p(12), function() self:_scrollBy(1) end, "scroll")
    end
    local ty0, ty1 = top + p(6) + bw + p(10), y_nav - p(6) - bw - p(10)
    local th = ty1 - ty0
    local cx = rx + math.floor(rw / 2)
    self:_fill(bb, cx, ty0, p(1), th, BLACK)
    local thumb_h = math.max(p(30), math.floor(th * info.view_h / (info.view_h + info.max)))
    local thumb_y = ty0 + math.floor((th - thumb_h) * scroll / info.max)
    self:_fill(bb, cx - p(3), thumb_y, p(7), thumb_h, BLACK)
end

-- distance : celle du doigt ; sans elle (flèches ▲ ▼), les trois quarts de l'écran.
function ShelfView:_scrollBy(dir, distance)
    local info = self._scinfo[self.tab]
    if not info then return end
    local step = math.floor(distance and math.max(self.p(60), math.min(distance, info.view_h * 0.85)) or info.view_h * 0.75)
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
    self:_hit(0, 0, self.W, top, function() end, "mask")
    draw_band()
end

-- Articles ------------------------------------------------------------------

function ShelfView:_drawArticles(bb)
    local p = self.p
    local list = self:_visibleArticles()
    local item_h, top = p(126), p(BAND_TOP)
    local scroll = self:_scrollState("articles", top, #list * item_h + p(16))
    local y_nav = self.H - p(84)
    if #list == 0 then
        local label = self.syncing and "Récupération des articles…" or "Aucun article. Touche ici pour actualiser."
        self:_text(bb, label, 0, 0, 18, { align = "center", width = self.W, vc = self.H / 2 })
        if not self.syncing then self:_hit(0, top, self.W, y_nav - top, function() self:_actSync() end, "fetch_articles") end
    end
    for i, a in ipairs(list) do
        local y = top - p(2) + (i - 1) * item_h - scroll
        if y + item_h > top and y < y_nav then
            local tx, tw_ = p(24), p(120)
            if a.thumb and self:_blitImage(bb, a.thumb, tx, y + p(10), tw_, p(84)) then
                self:_box(bb, tx, y + p(10), tw_, p(84), p(2), BLACK)
                tx = tx + tw_ + p(16)
            end
            local maxw = self.W - tx - p(24)
            local read = self:_isRead(a)
            self:_text(bb, (read and "✓ Lu · " or "") .. a.source .. " · " .. a.pub .. " · " .. a.meta, tx, y + p(6), 15,
                { max_width = maxw, bold = read })
            self:_text(bb, a.title, tx, y + p(28), 20, { bold = true, max_width = maxw })
            self:_textbox(bb, a.excerpt, tx, y + p(62), maxw, p(46), 16)
            self:_fill(bb, p(24), y + item_h - p(2), self.W - p(48), p(1), BLACK)
            local hy, hb = math.max(y, top), math.min(y + item_h, y_nav)
            self:_hit(0, hy, self.W, hb - hy, function()
                self:_openArticle(a)
            end)
        end
    end
    self:_finishScroll(bb, "articles", top, function()
        self:_drawHeader(bb, "Articles")
        local chips = self:_nonEmpty(ART_FILTERS, self.articles, art_group)
        self:_chips(bb, chips, self.art_filter, p(83), function(id)
            self.art_filter = id
            self.scroll.articles = 0
            self:_refresh()
        end)
        -- actualiser les articles : fond noir pendant que ça tourne
        local s, y = p(46), p(83)
        local x, busy = self.W - p(24) - s, self.syncing or articles_job
        self:_fill(bb, x - p(6), y, s + p(6), s, WHITE)
        if busy then self:_fill(bb, x, y, s, s, BLACK) end
        Icons.paint(bb, "arrows-clockwise", self._ox + x + p(8), self._oy + y + p(8), s - p(16), busy and true or false)
        self:_hit(x - p(6), y - p(6), s + p(30), s + p(12), function() self:_actArticles() end, "refresh_articles")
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

-- Grille de couvertures, trois par ligne. key : onglet (défilement) ; top : bas du bandeau fixe.
function ShelfView:_drawGrid(bb, list, key, top, draw_band)
    local p = self.p
    local cw, ch = p(150), p(216)
    local stride = ch + p(3) + p(44) + p(16)
    local rows = math.ceil(#list / 3)
    local scroll = self:_scrollState(key, top, rows * stride + p(16))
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
    self:_finishScroll(bb, key, top, draw_band)
end

-- Premier lancement : on ne touche à KOReader qu'après ce choix.
function ShelfView:_drawWelcome(bb)
    local p = self.p
    self._hits = {}
    self:_text(bb, "Bienvenue dans atreader", p(24), 0, 30, { bold = true, serif = true, vc = p(64) })
    local y = p(110)
    local function para(text, size, o)
        local w = self.W - p(48)
        local h = self:_measure(text, w, size, o)
        self:_textbox(bb, text, p(24), y, w, h + p(4), size, o)
        y = y + h + p(12)
    end
    para("Tes livres BookHive, tes articles et ta liseuse au même endroit.", 18)
    para("L'interface d'atreader change ceci dans KOReader :", 18, { bold = true })
    para("•  les menus pendant la lecture, remplacés par une barre simple\n•  les icônes, les marges et la ligne du bas\n•  l'écran de veille : la couverture du livre en cours", 17)
    para("Tu peux garder KOReader tel quel et n'utiliser que les pages d'atreader. Chaque changement se coupe séparément, et « Restaurer KOReader » remet tout comme avant : Réglages > Système.", 17)
    local h, by = p(62), self.H - p(170)
    self:_fill(bb, p(24), by, self.W - p(48), h, BLACK)
    self:_text(bb, "Utiliser l'interface d'atreader", p(24), 0, 20, { bold = true, align = "center", width = self.W - p(48), vc = by + h / 2, color = WHITE })
    self:_hit(p(24), by, self.W - p(48), h, function() self:_choose("full") end, "setup_full")
    by = by + h + p(14)
    self:_box(bb, p(24), by, self.W - p(48), h, p(2), BLACK)
    self:_text(bb, "Garder KOReader tel quel", p(24), 0, 20, { align = "center", width = self.W - p(48), vc = by + h / 2 })
    self:_hit(p(24), by, self.W - p(48), h, function() self:_choose("light") end, "setup_light")
end

function ShelfView:_choose(setup)
    Settings.set("setup", setup)
    Settings.apply_all()
    self:_applySleep()
    self.tab = "home"
    self:_reloadData()
    self:_completeLibrary()
    self:_refresh()
    self:_modal("Ajouter ton compte atproto ? C'est facultatif : il sert à BookHive, aux articles et aux recommandations.", {
        { text = "Continuer sans compte" },
        { text = "Ajouter mon compte", fn = function()
            self.settings_prev = "home"
            self.tab = "settings"
            self:_openSettings("account")
        end },
    })
end

-- Titres et couvertures des livres de la liseuse, en arrière-plan.
function ShelfView:_completeLibrary()
    if not on_reader or Settings.get("setup") == nil then return end
    Library.complete(self.local_books or {}, function()
        if UIManager:isWidgetShown(self) then
            self:_loadBooks()
            self:_refresh()
        end
    end)
end

function ShelfView:_actRestore()
    self:_modal("Remettre KOReader comme avant atreader ? Tes livres et ton compte ne sont pas touchés. atreader restera dans le menu Outils de KOReader.", {
        { text = "Restaurer et relancer", fn = function() Settings.restore_koreader(); UIManager:askForRestart() end },
        { text = "Annuler" },
    })
end

function ShelfView:_drawLibrary(bb)
    local p = self.p
    local list
    if self.lib_filter == "all" then
        list = {}
        for _, b in ipairs(self.books) do if not b.no_file then list[#list + 1] = b end end
    else
        list = self:_filter(self.books, self.lib_filter)
        if self.lib_filter == "toread" then      -- ceux qu'on peut ouvrir d'abord
            local with, without = {}, {}
            for _, b in ipairs(list) do table.insert(b.no_file and without or with, b) end
            for _, b in ipairs(without) do with[#with + 1] = b end
            list = with
        end
    end
    self:_drawGrid(bb, list, "library", p(BAND_TOP), function()
        self:_drawHeader(bb, "Librairie")
        local chips = self:_nonEmpty(LIB_FILTERS, self.books, "status")
        self:_chips(bb, chips, self.lib_filter, p(83), function(id)
            self.lib_filter = id
            self.scroll.library = 0
            self:_refresh()
        end)
    end)
end

function ShelfView:_drawRecos(bb)
    self:_drawGrid(bb, self.recos, "recos", self.p(74), function() self:_drawHeader(bb, "Recommandé pour toi") end)
end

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

-- « À lire » : plein tant que le livre n'est pas dans ta liste BookHive, coché ensuite.
function ShelfView:_toReadButton(bb, sh, x, y, w, h, top)
    local p = self.p
    local on = sh.in_library
    local icon = p(20)
    local bw = math.min(w, self:_textw("À lire", 18, true) + icon + p(52))
    if on then self:_box(bb, x, y, bw, h, p(2), BLACK) else self:_fill(bb, x, y, bw, h, BLACK) end
    Icons.paint(bb, on and "check" or "plus", self._ox + x + p(18), self._oy + y + (h - icon) / 2, icon, not on)
    self:_text(bb, "À lire", x + p(18) + icon + p(10), 0, 18, { bold = true, vc = y + h / 2, color = on and BLACK or WHITE })
    local y_nav = self.H - p(84)
    local hy, hb = math.max(y, top), math.min(y + h, y_nav)
    if hb > hy then self:_hit(x, hy, bw, hb - hy, function() self:_toggleToRead(sh) end, "to_read") end
end

function ShelfView:_toggleToRead(sh)
    if not require("shelfui/margin").ready() then
        self:_notify(tr("Connecte d'abord ton compte atproto : Réglages > Comptes."))
        return
    end
    if not sh.in_library then return self:_setToRead(sh, true) end
    self:_modal("Retirer ce livre de ta liste à lire ?", {
        { text = "Retirer", fn = function() self:_setToRead(sh, false) end },
        { text = "Annuler" },
    })
end

-- S'affiche tout de suite ; part vers BookHive en arrière-plan, ou au retour du Wi-Fi.
function ShelfView:_setToRead(sh, add)
    local Outbox = require("shelfui/outbox")
    local b, now = sh.book, os.time()
    local item = { kind = add and "book_add" or "book_remove", key = "book:" .. b.id, hiveId = b.id, at = now }
    if add then item.rkey, item.title, item.author = Outbox.tid(now), b.title, b.author or (sh.detail and sh.detail.author) or "" end
    Outbox.add(item)
    Sync.cache_book(Data.cache_dir, { hiveId = b.id, title = b.title, author = item.author, status = "toread", progress = 0, updated = now }, not add)
    Data.reload_cache()
    self:_reloadData()
    sh.in_library = add
    b.status = add and "toread" or nil
    self:_refresh()
    Outbox.flush()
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
    local to_read = b.id and (not sh.in_library or b.status == "toread")
    if not to_read then
        col_add(sh.in_library and status_label(b) or tr("Pas dans ta librairie"), 16, { bold = true })
    end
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

    -- « À lire », juste au-dessus de la description
    if to_read then
        add(p(46) + p(24), function(y) self:_toReadButton(bb, sh, x0, y, xr - x0, p(46), top) end)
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
-- Clavier français ou anglais, seulement si tu as choisi la langue d'atreader (sinon on garde celui de KOReader).
function ShelfView:_applyKeyboard()
    if not Settings.use("keyboard") then return end
    if Settings.get("lang") then
        local layout = Settings.lang()
        Settings.ko_set("keyboard", "keyboard_layout", layout)
        Settings.ko_set("keyboard", "keyboard_layout_default", layout)
    end
    Settings.ko_set("keyboard", "flash_keyboard", true)
    Settings.ko_set("keyboard", "keyboard_key_border", true)
    Settings.ko_set("keyboard", "keyboard_key_bold", true)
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
end

function ShelfView:_actHandle()
    self:_ask("Identifiant (handle)", Settings.get("handle", ""), false, nil, function(v)
        v = (v or ""):gsub("^%s+", ""):gsub("%s+$", ""):gsub("^@", "")
        if v ~= Settings.get("handle", "") then
            require("shelfui/session").close()
            Settings.set("handle", v)
            self:_reloadData()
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
    if require("shelfui/session").ready() then
        self:_modal("Compte connecté : @" .. Settings.get("handle", ""), {
            { text = "Se déconnecter", fn = function()
                require("shelfui/session").close()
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
                if require("shelfui/session").login(handle, pw) then
                    self:_notify(tr("Connexion réussie"))
                else
                    self:_notify(tr("Connexion refusée"))
                end
                self:_refresh()
            end
            if ok_net then NetworkMgr:runWhenOnline(go) else go() end
        end)
end

-- 30 jours, 7, 1, puis de nouveau sans limite. Une durée déjà dépassée déconnecte tout de suite.
function ShelfView:_actSessionDays()
    local Session = require("shelfui/session")
    local cur, list = Settings.get("session_days", 0), Session.DURATIONS
    local nxt = list[1]
    for i, d in ipairs(list) do if d == cur then nxt = list[i % #list + 1] end end
    Settings.set("session_days", nxt)
    Session.maintain()
    self:_refresh()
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

-- À l'ouverture d'atreader, en arrière-plan : relit tes livres et leur avancement (deux ou trois requêtes),
-- au plus toutes les deux minutes et seulement si le Wi-Fi est déjà actif.
local last_books_refresh = 0
function ShelfView:_refreshBooks()
    local info = Data.cache_info()
    if self.syncing or not (info and info.did and info.pds) or os.time() - last_books_refresh < 120 then return end
    if not require("shelfui/progress").online() then return end
    last_books_refresh = os.time()
    local poll = require("shelfui/articles").pool({ 1 }, 1, 25, Data.cache_dir .. "/.books_",
        function() return Sync.read_books(info.pds, info.did) end,
        function(_, books)
            if not books or #books == 0 or self.syncing then return end
            if Sync.save_books(Data.cache_dir, books) then
                Data.reload_cache()
                self:_reloadData()
                if UIManager.isWidgetShown and UIManager:isWidgetShown(self) then self:_refresh() end
            end
        end)
    local function tick()
        if poll() then UIManager:scheduleIn(0.5, tick) else self:_refreshRecos() end
    end
    tick()
end

-- Nouveaux articles en arrière-plan : au plus une fois par heure, à l'ouverture d'atreader ou de l'onglet Articles,
-- au réveil et au retour du Wi-Fi. Si trop de flux n'ont pas répondu, nouvel essai après cinq minutes.
local ARTICLES_EVERY, ARTICLES_RETRY = 3600, 300

-- L'icône de la page Articles : tout de suite, sans attendre l'heure.
function ShelfView:_actArticles()
    if self.syncing or articles_job then return end
    if Settings.get("handle", "") == "" then return self:_actSync() end
    local function go() self:_refreshArticles(true) end
    if ok_net then NetworkMgr:runWhenOnline(go) else go() end
end

function ShelfView:_refreshArticles(asked)
    local now = os.time()
    if self.syncing or articles_job or (not asked and now - articles_try < ARTICLES_RETRY) then return end
    local age = now - Settings.get("articles_synced", 0)
    if not asked and age >= 0 and age < ARTICLES_EVERY then return end
    if not require("shelfui/progress").online() then return end
    local job, saved
    job = Sync.new_articles_job(Data.cache_dir, { on_saved = function(complete)
        saved = complete and "Articles à jour" or "Certains sites n'ont pas répondu"
        if complete then Settings.set("articles_synced", os.time()) end
        self:_keepArticlePlace(function() Data.reload_cache(); self:_reloadData() end)
        if UIManager.isWidgetShown and UIManager:isWidgetShown(self) then self:_refresh() end
    end })
    if not job then
        if asked then self:_notify(tr("Synchronisation impossible")) end
        return
    end
    articles_job, articles_try = job, now
    if self.tab == "articles" then self:_refresh() end      -- l'icône passe en noir
    -- on va toujours au bout, même annulée, pour que les processus lancés se terminent proprement
    local function tick()
        local more = job:step()
        if more then UIManager:scheduleIn(more == "wait" and 0.2 or 0.05, tick) return end
        articles_job = nil
        if job.cancelled then return end
        if asked then self:_notify(tr(saved or "Synchronisation impossible")) end
        if self.tab == "articles" and UIManager.isWidgetShown and UIManager:isWidgetShown(self) then self:_refresh() end
    end
    tick()
end

-- Recharge la liste sans déplacer l'article affiché en haut de l'écran.
function ShelfView:_keepArticlePlace(reload)
    local item_h, scroll = self.p(126), self.scroll.articles or 0
    local index = math.floor(scroll / item_h) + 1
    local first = scroll > 0 and self:_visibleArticles()[index]
    reload()
    if not first then return end
    for i, a in ipairs(self:_visibleArticles()) do
        if a.file == first.file then self.scroll.articles = scroll + (i - index) * item_h return end
    end
end

local function reco_language() return Settings.lang() == "en" and "English" or "French" end

-- Ta bibliothèque a changé (ou une semaine est passée) : nouvelles recommandations en arrière-plan.
-- Les précédentes restent affichées en attendant.
function ShelfView:_refreshRecos()
    if self.syncing then return end
    local job = Sync.new_reco_job(Data.cache_dir, { language = reco_language(), on_saved = function() self:_onSaved() end })
    if not job then return end
    local function tick()
        if self.syncing then return end
        local more = job:step()
        if more then UIManager:scheduleIn(more == "wait" and 0.2 or 0.05, tick) end
    end
    tick()
end

-- Chaque partie s'affiche dès qu'elle est prête, sans attendre la fin.
function ShelfView:_onSaved()
    Data.reload_cache()
    self:_reloadData()
    if UIManager.isWidgetShown and UIManager:isWidgetShown(self) then self:_refresh() end
end

function ShelfView:_startSync(handle)
    self.syncing = { done = 0, total = 1 }
    if articles_job then articles_job.cancelled = true end      -- la synchro complète s'en charge
    local job = Sync.new_job(handle, Data.cache_dir, {
        on_saved = function() self:_onSaved() end,
        language = reco_language(),
        on_progress = function(done, total, label)
            if self.syncing then self.syncing.done, self.syncing.total, self.syncing.label = done, total, label end
        end,
        on_done = function(ok, err)
            self.syncing = nil
            if ok then
                Settings.set("last_sync", os.time())
                Settings.set("articles_synced", os.time())
                UIManager:scheduleIn(3, function() self:_proposeProgress() end)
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
        if more then UIManager:scheduleIn(more == "wait" and 0.2 or 0.05, tick) end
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
    if require("shelfui/progress").configure(ui, handle, password) then
        Settings.set("kosync_ready", true)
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
    require("shelfui/progress").unconfigure(ui)
    Settings.set("kosync_ready", false)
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
    Settings.set("lang", Settings.lang() == "fr" and "en" or "fr")
    I18N.set(Settings.lang())
    self:_applyKeyboard()
    self:_reloadData()
    self:_refresh()
end

-- Écran de veille : couverture du dernier livre ouvert (aussi depuis atreader), sans message.
function ShelfView:_sleepCover()
    return Settings.get("sleep_cover", Settings.get("setup") == "full")
end

function ShelfView:_applySleep()
    if self:_sleepCover() then
        Settings.ko_set("sleep", "screensaver_type", "cover")
        Settings.ko_set("sleep", "screensaver_show_message", false)
        Settings.ko_set("sleep", "screensaver_hide_cover_in_filemanager", false)
    else
        Settings.ko_restore("sleep")
    end
end

function ShelfView:_actSleep()
    Settings.set("sleep_cover", not self:_sleepCover())
    self:_applySleep()
    self:_refresh()
end

function ShelfView:_actProgress()
    local on = require("shelfui/progress").enabled()
    if not on and not require("shelfui/session").ready() then
        self:_modal("Connecte d'abord ton compte atproto (Connexion).", { { text = "OK" } })
        return
    end
    Settings.set("progress_sync", not on)
    self:_refresh()
end

-- Proposé une seule fois, quand un livre BookHive est en cours.
function ShelfView:_proposeProgress()
    if not (on_reader and self.tab == "home" and UIManager:isWidgetShown(self)) then return end
    if not require("shelfui/progress").should_ask(self.books) then return end
    self:_modal("Synchroniser ta progression de lecture avec BookHive ? Elle est envoyée quand tu fermes un livre, et visible publiquement sur ton compte.", {
        { text = "Synchroniser", fn = function() Settings.set("progress_sync", true) end },
        { text = "Non merci", fn = function() Settings.set("progress_sync", false) end },
    })
end

function ShelfView:_actSemble()
    local H = require("shelfui/highlights")
    if Settings.get("semble_publish", false) then
        H.disable()
        self:_refresh()
        return
    end
    if not require("shelfui/session").ready() then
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

-- Wi-Fi, lumière, catalogue, arrêt : ce qu'on ne trouvait que dans les menus de KOReader.
function ShelfView:_wifiOn()
    if not ok_net then return false end
    local ok, on = pcall(function() return NetworkMgr:isWifiOn() end)
    return ok and on or false
end

-- Relevé à l'ouverture de la page Réseau et après chaque action (pas à chaque affichage).
function ShelfView:_readNetwork()
    local n = { on = self:_wifiOn() }
    if n.on then
        pcall(function()
            local cur = NetworkMgr:getCurrentNetwork()
            n.ssid = cur and cur.ssid
        end)
        pcall(function()
            local iface = NetworkMgr:getNetworkInterfaceName() or "wlan0"
            local f = iface:match("^[%w%-_.]+$") and io.popen("ifconfig " .. iface .. " 2>/dev/null")
            if f then
                n.ip = f:read("*a"):match("inet%s+a?d?d?r?:?([%d%.]+)")
                f:close()
            end
        end)
    end
    self.net = n
end

function ShelfView:_networkChanged()
    self:_readNetwork()
    self:_refresh()
    -- la Kindle se connecte en arrière-plan : on relit un peu plus tard
    UIManager:scheduleIn(6, function()
        if self.tab == "settings" and self.settings_page == "network" then self:_readNetwork(); self:_refresh() end
    end)
end

function ShelfView:_actWifi()
    if not ok_net then return end
    local function done() self:_networkChanged() end
    if self:_wifiOn() then NetworkMgr:toggleWifiOff(done, true) else NetworkMgr:toggleWifiOn(done, false, true) end
    done()
end

function ShelfView:_actChooseNetwork()
    if not ok_net then return end
    if not self:_wifiOn() then return self:_actWifi() end
    NetworkMgr.wifi_toggle_long_press = true       -- montre la liste même si on est déjà connecté
    NetworkMgr:reconnectOrShowNetworkMenu(function() self:_networkChanged() end, true)
end

function ShelfView:_actTestNetwork()
    local msg = InfoMessage:new{ text = tr("Test de la connexion…") }
    UIManager:show(msg)
    if UIManager.forceRePaint then UIManager:forceRePaint() end
    UIManager:scheduleIn(0.1, function()
        local start = os.time()
        local ok = pcall(function() require("shelfui/articles").fetch("https://bookhive.buzz/xrpc/buzz.bookhive.searchBooks?q=a&limit=1", 8) end)
        UIManager:close(msg)
        self:_notify(tr(ok and (os.time() - start > 4 and "Internet fonctionne, mais la connexion est lente." or "Internet fonctionne.")
            or (self:_wifiOn() and "Wi-Fi actif, mais pas d'accès à Internet." or "Le Wi-Fi est coupé.")))
        self:_networkChanged()
    end)
end

-- Délai avant la veille : c'est celui de KOReader (extension AutoSuspend), en secondes ; rien si elle est absente.
local SLEEP_DELAYS = { 5 * 60, 15 * 60, 30 * 60 }

function ShelfView:_sleepDelay()
    local as = self.ui and self.ui.autosuspend
    return as and as._start and as._unschedule and tonumber(as.auto_suspend_timeout_seconds) or nil
end

function ShelfView:_actSleepDelay()
    local as, now = self.ui.autosuspend, self:_sleepDelay()
    local nxt = SLEEP_DELAYS[1]
    for _, d in ipairs(SLEEP_DELAYS) do if d > now then nxt = d; break end end
    G_reader_settings:saveSetting("auto_suspend_timeout_seconds", nxt)
    as.auto_suspend_timeout_seconds = nxt
    as:_unschedule()
    as:_start()
    if as._unschedule_kindle then as:_unschedule_kindle(); as:_start_kindle() end
    self:_refresh()
end

function ShelfView:_actRestoreWifi()
    G_reader_settings:saveSetting("auto_restore_wifi", not G_reader_settings:isTrue("auto_restore_wifi"))
    self:_refresh()
end

function ShelfView:_light()
    if Device.hasFrontlight and Device:hasFrontlight() then return Device:getPowerDevice() end
end

function ShelfView:_shiftLight(d)
    local pd = self:_light()
    if not pd then return end
    local v = pd:isFrontlightOn() and pd:frontlightIntensity() or pd.fl_min
    pd:setIntensity(math.max(pd.fl_min, math.min(pd.fl_max, v + d)))
    self:_refresh()
end

function ShelfView:_actCatalog()
    local op = self.ui and self.ui.opds
    if not (op and op.onShowOPDSCatalog) then return end
    if not Settings.get("bookhive_configured", false) then return self:_actBookHive() end
    op:onShowOPDSCatalog()
end

function ShelfView:_actPower()
    self:_modal("Redémarrer ou éteindre", {
        { text = "Relancer KOReader (rapide)", fn = function() UIManager:askForRestart() end },
        { text = "Redémarrer la liseuse", fn = function() UIManager:askForReboot() end },
        { text = "Éteindre", fn = function() UIManager:askForPowerOff() end },
        { text = "Annuler" },
    })
end

function ShelfView:_actAdvanced()
    Settings.set("advanced", not Settings.get("advanced", false))
    self:_refresh()
end

local SYNC_LABELS = { genres = "Recommandations", recommandations = "Recommandations", abonnements = "Articles", flux = "Articles", tri = "Articles", article = "Articles", articles = "Articles" }

local SETTINGS_PAGES = {
    { id = "network", label = "Réseau" },
    { id = "display", label = "Affichage" },
    { id = "content", label = "Lecture" },
    { id = "account", label = "Comptes" },
    { id = "general", label = "Langue et heure" },
    { id = "system", label = "Système" },
}
-- sous-page de Système
local INTEGRATION = { id = "integration", label = "Intégration à KOReader", icon = "system" }

function ShelfView:_openSettings(id)
    self.settings_page = id
    self.scroll.settings = 0
    if id == "network" then self:_readNetwork() end
    if id == "system" then
        self.free_space = nil
        pcall(function()
            local f = io.popen("df -k '" .. Data.cache_dir .. "' 2>/dev/null")
            local kb = f and f:read("*a"):match("%d+%s+%d+%s+(%d+)%s+%d+%%")
            if f then f:close() end
            if kb then self.free_space = string.format("%.1f", tonumber(kb) / 1048576):gsub("%.", I18N.lang == "fr" and "," or ".") end
        end)
    end
    self:_refresh()
end

function ShelfView:_syncValue()
    if self.syncing then
        local step = SYNC_LABELS[self.syncing.label] or "Livres"
        return string.format("%s… %d %%", tr(step), math.floor(100 * self.syncing.done / math.max(1, self.syncing.total)))
    end
    local last = Settings.get("last_sync")
    return last and Data.relative(last) or "Jamais"
end

-- L'état en un coup d'œil, sous chaque icône.
function ShelfView:_pageSummary(id)
    if id == "network" then return self:_wifiOn() and "Wi-Fi activé" or "Wi-Fi coupé"
    elseif id == "display" then return Settings.dark() and "Mode sombre" or "Mode clair"
    elseif id == "content" then
        if not self:_hasAccount() then return "Catalogues de livres" end
        local last = Settings.get("last_sync")
        if self.syncing or not last then return self.syncing and self:_syncValue() or "Jamais actualisé" end
        return string.format(tr("Actualisé %s"), Data.relative(last))
    elseif id == "account" then
        local h = Settings.get("handle", "")
        return h ~= "" and ("@" .. h) or "Facultatif"
    elseif id == "general" then return Settings.lang() == "fr" and "Français" or "English"
    else return Settings.get("advanced", false) and "Mode avancé" or "Redémarrer, infos" end
end

function ShelfView:_settingsRows()
    local page = self.settings_page
    local advanced = Settings.get("advanced", false)
    local rows = {}
    local function add(r) rows[#rows + 1] = r end
    for _, pg in ipairs(SETTINGS_PAGES) do
        if pg.id == page then add{ kind = "title", label = pg.label, icon = pg.id } end
    end
    if page == "integration" then
        add{ kind = "title", label = INTEGRATION.label, icon = INTEGRATION.icon }
        for _, part in ipairs(Settings.PARTS) do
            add{ kind = "toggle", tag = "use_" .. part.id, label = part.label, hint = part.hint, on = Settings.use(part.id), fn = function()
                Settings.set_part(part.id, not Settings.use(part.id))
                self.needs_restart = true
                self:_refresh()
            end }
        end
        add{ tag = "restore", label = "Restaurer KOReader", value = "›", hint = "Remet les menus, icônes et réglages d'avant atreader.",
             fn = function() self:_actRestore() end }
    end
    if page == "network" then
        local n = self.net or {}
        add{ kind = "toggle", tag = "wifi", label = "Wi-Fi", on = self:_wifiOn(), fn = function() self:_actWifi() end }
        add{ tag = "wifi_choose", label = "Réseau", value = (n.ssid or (n.on and "Non connecté" or "Choisir")) .. " ›", fn = function() self:_actChooseNetwork() end }
        local waiting = require("shelfui/outbox").count()
        if waiting > 0 then
            add{ tag = "outbox", label = "À envoyer", value = string.format("%d ›", waiting),
                 hint = "Fait sans Wi-Fi. Partira tout seul au retour du réseau, avec la date d'origine.",
                 fn = function() require("shelfui/outbox").flush(); self:_networkChanged() end }
        end
        if n.ip then add{ label = "Adresse IP", value = n.ip } end
        add{ tag = "wifi_test", label = "Tester la connexion", value = "›", fn = function() self:_actTestNetwork() end }
        if Device.hasWifiRestore and Device:hasWifiRestore() then
            add{ kind = "toggle", tag = "wifi_restore", label = "Reconnecter au réveil", on = G_reader_settings:isTrue("auto_restore_wifi"),
                 hint = "Réactive le Wi-Fi à la sortie de veille s'il était actif.", fn = function() self:_actRestoreWifi() end }
        end
        local ssh = self.ui and self.ui.SSH
        if advanced and ssh and ssh.onToggleSSHServer then
            add{ kind = "toggle", tag = "ssh", label = "Accès à distance (SSH)", on = ssh:isRunning() and true or false,
                 fn = function() ssh:onToggleSSHServer(); self:_refresh() end }
        end
    elseif page == "display" then
        local pd = self:_light()
        if pd then
            local v = pd:isFrontlightOn() and pd:frontlightIntensity() or pd.fl_min
            add{ kind = "stepper", tag = "light", label = "Lumière", value = tostring(v), shift = function(d) self:_shiftLight(d) end }
        end
        add{ kind = "toggle", tag = "dark", label = "Mode sombre", on = Settings.dark(), fn = function() Settings.toggle_dark(self.ui) end }
        local n = Settings.cleaning()
        add{ tag = "cleaning", label = "Nettoyer l'écran", value = n == 1 and "À chaque page" or string.format(tr("Toutes les %d pages"), n),
             hint = "Efface les traces des pages précédentes. Plus souvent : plus net, mais l'écran clignote.",
             fn = function() Settings.next_cleaning(); self:_refresh() end }
        local delay = self:_sleepDelay()
        if delay then
            add{ tag = "sleep_delay", label = "Mise en veille",
                 value = delay > 0 and string.format(tr("Après %d min"), math.floor(delay / 60 + 0.5)) or "Jamais",
                 hint = "Quand tu ne touches plus la liseuse.", fn = function() self:_actSleepDelay() end }
        end
        add{ kind = "toggle", tag = "sleep", label = "Couverture en veille", on = self:_sleepCover(),
             hint = "Affiche la couverture du livre en cours quand la liseuse est en veille.", fn = function() self:_actSleep() end }
    elseif page == "content" then
        if not self:_hasAccount() then
            if self.ui and self.ui.opds then
                add{ tag = "catalog", label = "Catalogues de livres", value = "›", hint = "Livres libres de droits et catalogues OPDS de KOReader (Wi-Fi requis).",
                     fn = function() self.ui.opds:onShowOPDSCatalog() end }
            end
            add{ kind = "note", label = "Avec un compte atproto : BookHive, articles et recommandations." }
            return rows
        end
        add{ tag = "sync", label = "Actualiser maintenant", value = self:_syncValue(),
             hint = "Livres, progression, activité et liste des articles.", fn = function() self:_actSync() end }
        if self.ui and self.ui.opds then
            add{ tag = "catalog", label = "Télécharger un livre", value = "BookHive ›", fn = function() self:_actCatalog() end }
        end
        add{ kind = "toggle", tag = "progress", label = "Synchroniser la progression", on = require("shelfui/progress").enabled(),
             hint = "Ton avancement est envoyé sur ton compte quand tu fermes un livre de ta bibliothèque BookHive. Il est public.",
             fn = function() self:_actProgress() end }
        add{ kind = "toggle", tag = "semble", label = "Surlignages sur atproto", on = Settings.get("semble_publish", false),
             hint = "Facultatif, désactivé par défaut. Publie chaque surlignage en public sur ton compte (Wi-Fi requis).",
             fn = function() self:_actSemble() end }
    elseif page == "account" then
        local handle = Settings.get("handle", "")
        add{ tag = "handle", label = "Identifiant (handle)", value = handle ~= "" and handle or "Non défini", fn = function() self:_actHandle() end }
        add{ tag = "login", label = "Compte atproto", value = require("shelfui/session").ready() and "Connecté" or "Non connecté",
             hint = "Ton mot de passe d'application sert à te connecter, il n'est pas gardé sur la liseuse.", fn = function() self:_actLogin() end }
        local days = Settings.get("session_days", 0)
        add{ tag = "session", label = "Rester connecté", value = days == 0 and "Jusqu'à la déconnexion" or days == 1 and "1 jour" or days == 7 and "1 semaine" or "1 mois",
             fn = function() self:_actSessionDays() end }
        add{ tag = "bookhive", label = "BookHive", value = Settings.get("bookhive_configured", false) and "Configuré" or "Non configuré",
             hint = "Synchronise ta progression et donne accès à tes livres. KOReader garde ce mot de passe en clair.", fn = function() self:_actBookHive() end }
    elseif page == "general" then
        add{ tag = "lang", label = "Langue", value = Settings.lang() == "fr" and "Français" or "English", fn = function() self:_actLang() end }
        add{ tag = "clock", label = "Format de l'heure", value = Settings.get("clock24", true) and "24 heures" or "12 heures", fn = function() self:_actClock() end }
    elseif page == "system" then
        add{ tag = "integration", label = INTEGRATION.label, value = "›", fn = function() self:_openSettings("integration") end }
        add{ tag = "power", label = "Redémarrer ou éteindre", value = "›", fn = function() self:_actPower() end }
        add{ tag = "quit", label = (Device.isKindle and Device:isKindle()) and "Retourner à la Kindle" or "Quitter KOReader", value = "›", fn = function() self:_exitToKindle() end }
        local level, charging = self:_batteryState()
        add{ label = "Batterie", value = string.format("%d %%", level) .. (charging and (" · " .. tr("en charge")) or "") }
        if self.free_space then add{ label = "Espace libre", value = self.free_space .. (I18N.lang == "fr" and " Go" or " GB") } end
        local ok, Version = pcall(require, "version")
        if ok and Version.getShortVersion then add{ label = "Version de KOReader", value = Version:getShortVersion() } end
        add{ kind = "toggle", tag = "advanced", label = "Mode avancé", on = advanced,
             hint = "Affiche les menus d'origine de KOReader et quelques réglages techniques.", fn = function() self:_actAdvanced() end }
        if advanced then
            if self.ui and self.ui.menu and self.ui.menu.onShowMenu then
                add{ tag = "komenu", label = "Menu de KOReader", value = "›", fn = function() self.ui.menu:onShowMenu() end }
            end
            add{ kind = "toggle", tag = "autostart", label = "Ouvrir au démarrage", on = Settings.autostart(), fn = function() self:_actAutostart() end }
        end
    end
    return rows
end

function ShelfView:_svgIcon(bb, id, x, y, size) Icons.paint(bb, id, self._ox + x, self._oy + y, size) end

-- Accueil des réglages : une ligne par catégorie, avec son icône et son état.
function ShelfView:_drawSettingsHome(bb)
    local p = self.p
    self:_drawHeader(bb, "Réglages")
    local top, y_nav = p(68), self.H - p(84)
    local h = math.floor((y_nav - top) / #SETTINGS_PAGES)
    local size, tx = p(34), p(76)
    for i, pg in ipairs(SETTINGS_PAGES) do
        local y = top + (i - 1) * h
        local vc = y + math.floor(h / 2)
        self:_svgIcon(bb, pg.id, p(26), vc - math.floor(size / 2), size)
        self:_text(bb, pg.label, tx, 0, 22, { bold = true, serif = true, vc = vc - p(14), max_width = self.W - tx - p(70) })
        self:_text(bb, self:_pageSummary(pg.id), tx, 0, 16, { vc = vc + p(17), max_width = self.W - tx - p(70) })
        self:_text(bb, "›", self.W - p(28), 0, 30, { bold = true, align = "right", vc = vc - p(3) })
        if i < #SETTINGS_PAGES then self:_fill(bb, p(24), y + h - p(1), self.W - p(48), p(1), BLACK) end
        self:_hit(0, y, self.W, h, function() self:_openSettings(pg.id) end, "page_" .. pg.id)
    end
end

-- Interrupteur : plein à droite quand c'est activé, vide à gauche sinon.
function ShelfView:_switch(bb, xr, vc, on)
    local p = self.p
    local w, h, k = p(60), p(32), p(22)
    local x, y = xr - w, math.floor(vc - h / 2)
    if on then self:_fill(bb, x, y, w, h, BLACK) else self:_box(bb, x, y, w, h, p(2), BLACK) end
    self:_fill(bb, on and (x + w - k - p(5)) or (x + p(5)), y + p(5), k, k, on and WHITE or BLACK)
end

function ShelfView:_drawSettings(bb)
    local p = self.p
    if not self.settings_page then return self:_drawSettingsHome(bb) end
    local rows = self:_settingsRows()
    local top = p(74)
    local function row_h(r)
        -- les sections après la première ont le même espace au-dessus que sous la topbar
        if r.kind == "section" then return r == rows[1] and p(60) or p(71) end
        if r.kind == "note" then return p(60) end
        if r.kind == "title" then return p(78) end
        if not r.hint then return p(72) end
        -- hauteur selon le nombre de lignes de l'explication, avec le même espace avant le trait
        if not r.hint_h then
            r.hint_h = self:_measure(r.hint, self.fullW - p(RAIL) - p(48) - (r.kind == "toggle" and p(76) or 0), 14)
        end
        return p(52) + r.hint_h + p(22)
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
            elseif r.kind == "title" then
                self:_svgIcon(bb, r.icon, p(24), y + p(22), p(34))
                self:_text(bb, r.label, p(72), 0, 26, { bold = true, serif = true, vc = y + p(39) })
                self:_fill(bb, p(24), y + h - p(2), self.W - p(48), p(2), BLACK)
            elseif r.kind == "note" then
                self:_text(bb, r.label, p(24), 0, 14, { vc = y + p(30), max_width = self.W - p(48) })
            elseif r.kind == "stepper" then
                local vc, bw = y + h / 2, p(56)
                self:_text(bb, r.label, p(24), 0, 19, { bold = true, vc = vc })
                local bx = self.W - p(24) - 3 * bw
                self:_text(bb, r.value, bx + bw, 0, 19, { bold = true, align = "center", width = bw, vc = vc })
                for i, sign in ipairs({ "−", "+" }) do
                    local x0 = bx + (i - 1) * 2 * bw
                    local d = i == 1 and -1 or 1
                    self:_box(bb, x0, y + p(12), bw, h - p(24), p(2), BLACK)
                    self:_text(bb, sign, x0, 0, 24, { bold = true, align = "center", width = bw, vc = vc })
                    local hy, hb = math.max(y, top), math.min(y + h, y_nav)
                    self:_hit(x0, hy, bw, hb - hy, function() r.shift(d) end, r.tag .. (d < 0 and "_down" or "_up"))
                end
                self:_fill(bb, p(24), y + h - p(2), self.W - p(48), p(1), BLACK)
            else
                local vc = r.hint and (y + p(30)) or (y + h / 2)
                local vw = r.kind == "toggle" and p(60) or math.min(self:_textw(r.value, 17), p(300))
                self:_text(bb, r.label, p(24), 0, 19, { bold = true, vc = vc, max_width = self.W - p(48) - vw - p(16) })
                if r.kind == "toggle" then
                    self:_switch(bb, self.W - p(24), vc, r.on)
                else
                    self:_text(bb, r.value, self.W - p(24), 0, 17, { align = "right", vc = vc, max_width = p(300) })
                end
                if r.hint then
                    self:_textbox(bb, r.hint, p(24), y + p(52), self.W - p(48) - (r.kind == "toggle" and p(76) or 0), r.hint_h + p(2), 14)
                end
                self:_fill(bb, p(24), y + h - p(2), self.W - p(48), p(1), BLACK)
                local hy, hb = math.max(y, top), math.min(y + h, y_nav)
                if r.fn then self:_hit(0, hy, self.W, hb - hy, r.fn, r.tag) end
            end
        end
        y = y + h
    end
    self:_finishScroll(bb, "settings", top, function() self:_drawHeader(bb, tr("Réglages")) end)
end

-- Une erreur de dessin ne doit jamais emporter KOReader : on ferme atreader et l'explorateur de fichiers reprend la main.
function ShelfView:paintTo(bb, x, y)
    if self.broken then return end
    local ok, err = pcall(self._paint, self, bb, x, y)
    if ok then return end
    self.broken = true
    print("atreader: erreur d'affichage :", err)
    if not on_reader then error(err, 0) end
    UIManager:nextTick(function()
        self:onClose()
        UIManager:show(InfoMessage:new{ text = tr("atreader a rencontré une erreur et s'est fermé. Détails dans crash.log.") })
    end)
end

function ShelfView:_paint(bb, x, y)
    self.W = self.fullW
    self._ox, self._oy = x, y
    self.dimen.x, self.dimen.y = x, y
    self._hits = {}
    bb:paintRect(x, y, self.W, self.H, WHITE)
    if on_reader and Settings.get("setup") == nil then
        self:_drawWelcome(bb)
        return Keys.paint(self, bb)
    end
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
    elseif self.tab == "recos" then
        self:_drawRecos(bb)
    elseif self.tab == "book" and self.sheet then
        self:_drawBook(bb)
    else
        self:_drawLibrary(bb)
    end
    self:_drawNav(bb)
    Keys.paint(self, bb)
end

-- Actions -----------------------------------------------------------------

function ShelfView:_refresh()
    UIManager:setDirty(self, "partial")
end

function ShelfView:_setTab(id)
    if id == self.tab then return end
    if id == "settings" then self.settings_page = nil end
    self.tab = id
    self:_refresh()
    if id == "articles" and (Data.cache_info() or {}).did then
        UIManager:scheduleIn(0.5, function() self:_refreshArticles() end)
    end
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

-- Appui long sur l'heure (en haut à droite) : quitter atreader.
-- Appui long sur l'heure : on ferme atreader et on quitte KOReader pour revenir directement à la Kindle.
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
    if self.tab == "home" and (d == "west" or d == "east") and ges.pos and ges.pos.y > self.p(416) and #self.recos > 4 then
        self.reco_i = ((self.reco_i or 0) + (d == "west" and 4 or -4)) % #self.recos
        self:_refresh()
    elseif self.tab == "home" and (d == "west" or d == "east") then
        self:_shiftCarousel((d == "west") and 1 or -1)
    elseif d == "north" or d == "south" then
        self:_scrollBy((d == "north") and 1 or -1, ges.distance)
    end
    return true
end

-- Boutons (voir keys.lua) -----------------------------------------------------

function ShelfView:_keyScreen()
    return self.tab .. "/" .. tostring(self.tab == "settings" and self.settings_page or "")
end

-- Zone encadrée en arrivant sur un écran : la première du contenu, pas le bandeau du haut.
function ShelfView:_keyFirst(list)
    for _, h in ipairs(list) do
        -- (à gauche : pas les liens « Tout voir » au bout des titres)
        if h.y >= self.p(66) and h.x < self.W / 2 and h.tag ~= "nav" then return h end
    end
end

-- Fait défiler ; renvoie de combien, ou rien si on est au bout.
function ShelfView:_keyScroll(d)
    local before = self.scroll[self.tab] or 0
    self:_scrollBy(d)
    local moved = math.abs((self.scroll[self.tab] or 0) - before)
    return moved > 0 and moved or nil
end

function ShelfView:_keyPage(d)
    if self.tab == "home" then
        self:_onSwipe({ direction = d > 0 and "west" or "east", pos = { x = 0, y = self.H - self.p(100) } })
    else
        self:_scrollBy(d)
    end
end

function ShelfView:onKeyBack()
    if self.tab == "book" or self.tab == "settings" or self.tab == "recos" then self:_back()
    elseif self.tab ~= "home" then self:_setTab("home")
    else self:onClose() end
    return true
end

function ShelfView:onKeyGear() self:_toggleSettings(); return true end
function ShelfView:onKeyHome() self:_setTab("home"); return true end

function ShelfView:onClose()
    UIManager:close(self, "full")
    if self.on_close then
        self.on_close()
    end
    return true
end

return ShelfView
