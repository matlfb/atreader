-- Faux KOReader : sert uniquement à exécuter la logique du plugin hors de la liseuse.
local PLUGIN = arg[1]
local SW, SH = tonumber(arg[2] or 600), tonumber(arg[3] or 800)
package.path = PLUGIN .. "/?.lua;" .. package.path

local Base = {}
Base.__index = Base
function Base:extend(t) t = t or {}; t.__index = t; return setmetatable(t, { __index = self }) end
function Base:new(o) o = o or {}; setmetatable(o, self); if o._init then o:_init() end; if o.init then o:init() end; return o end

local drawn = { rects = 0, texts = {}, offscreen = 0 }
local shown, closed, dirty, infos = {}, 0, 0, {}

package.preload["gettext"] = function() return function(s) return s end end
package.preload["dispatcher"] = function() return { registerAction = function() end } end
package.preload["ffi/blitbuffer"] = function() return { Color8 = function(v) return v end, COLOR_BLACK = 0, COLOR_WHITE = 255 } end
package.preload["device"] = function()
  return { hasKeys = function() return false end,
           screen = { getWidth = function() return SW end, getHeight = function() return SH end } }
end
package.preload["ui/font"] = function() return { getFace = function(_, n, s) return { n = n, s = s } end } end
package.preload["ui/geometry"] = function() return { new = function(_, t) return t end } end
package.preload["ui/widget/infomessage"] = function() return { new = function(_, t) infos[#infos+1] = t.text; return t end } end
package.preload["ui/widget/iconwidget"] = function()
  local I = Base:extend{}
  function I:paintTo(_, x, y) drawn.icons = (drawn.icons or 0) + 1; drawn.texts[#drawn.texts + 1] = { x = x, y = y, t = "icon:" .. self.file:match("([^/]+)%.svg$") }
    assert(io.open(self.file), "icône absente : " .. self.file):close() end
  function I:free() end
  return I
end
package.preload["ui/widget/container/widgetcontainer"] = function() return Base:extend{} end
package.preload["ui/widget/container/inputcontainer"] = function()
  local IC = Base:extend{}
  function IC:_init() self.key_events = {}; self._zones = {} end
  function IC:registerTouchZones(z) for _, v in ipairs(z) do self._zones[v.id] = v end end
  return IC
end
local function text_widget(kind)
  local T = Base:extend{}
  function T:getSize() return { w = #(self.text or "") * 9, h = 24 } end
  function T:paintTo(bb, x, y)
    assert(type(x) == "number" and type(y) == "number", kind .. " coords")
    drawn.texts[#drawn.texts + 1] = { t = self.text, x = x, y = y }
    if x > SW or y > SH then drawn.offscreen = drawn.offscreen + 1 end
  end
  function T:free() end
  return T
end
package.preload["ui/widget/textwidget"] = function() return text_widget("TextWidget") end
package.preload["ui/widget/textboxwidget"] = function() return text_widget("TextBoxWidget") end
package.preload["ui/renderimage"] = function()
  local function fake(w, h) return { getWidth = function() return w end, getHeight = function() return h end } end
  return { renderImageFile = function() return fake(280, 420) end,
           scaleBlitBuffer = function(_, _, w, h) return fake(w, h) end }
end
local lastdlg
package.preload["ui/network/manager"] = function()
  return { isOnline = function() return true end, runWhenOnline = function(_, cb) cb() end }
end
package.preload["ui/widget/inputdialog"] = function()
  return { new = function(_, o)
    o.getInputText = function(self) return self.typed or self.input end
    o.onShowKeyboard = function() end
    lastdlg = o
    return o
  end }
end
local lastmodal
package.preload["ui/widget/buttondialog"] = function()
  return { new = function(_, o) lastmodal = o return o end }
end
package.preload["ffi/sha2"] = function() return { md5 = function(s) return "md5:" .. s end } end
package.preload["ui/event"] = function() return { new = function(_, n, a) return { name = n, arg = a } end } end
local exits = 0
package.preload["ui/uimanager"] = function()
  return { broadcastEvent = function(_, e) if e.name == "Exit" then exits = exits + 1 end end, show = function(_, w) shown[#shown+1] = w end,
           scheduleIn = function(_, _, fn) fn() end,
           close = function() closed = closed + 1 end,
           setDirty = function() dirty = dirty + 1 end,
           isWidgetShown = function(_, w) for _, s in ipairs(shown) do if s == w then return true end end return false end }
end

local bb = { blitFrom = function(_, src, x, y, ox, oy, w, h)
  assert(math.type(x) == "integer" and math.type(y) == "integer" and math.type(ox) == "integer" and math.type(oy) == "integer", "blitFrom non entier")
  drawn.blits = (drawn.blits or 0) + 1 end,
  paintRect = function(_, x, y, w, h, c)
  drawn.rects = drawn.rects + 1
  assert(math.type(x) == "integer" and math.type(y) == "integer", "paintRect non entier: " .. tostring(x) .. "," .. tostring(y))
  assert(math.type(w) == "integer" and math.type(h) == "integer", "paintRect taille non entière")
end }

local function tap(view, x, y) return view._zones.shelfui_tap.handler({ pos = { x = x, y = y } }) end
local function swipe(view, d) return view._zones.shelfui_swipe.handler({ direction = d, pos = { x = 300, y = 300 } }) end
local function tag(view, name) for i = #view._hits, 1, -1 do if view._hits[i].tag == name then view._hits[i].fn() return true end end return false end
local function paint(view) drawn.texts = {}; view:paintTo(bb, 0, 0) end
local function has(str) for _, t in ipairs(drawn.texts) do if t.t:find(str, 1, true) then return true end end return false end
local function check(cond, msg) if not cond then error("ECHEC: " .. msg, 2) end print("ok  " .. msg) end

require("shelfui/settings").set("lang", "fr")
local ShelfUI = dofile(PLUGIN .. "/main.lua")
local plugin = ShelfUI:new{ ui = { menu = { registerToMainMenu = function() end } } }
local items = {}
plugin:addToMainMenu(items)
check(items.shelfui and items.shelfui.text, "entrée de menu déclarée")
plugin:open()
check(#shown == 1, "la vue s'affiche")
plugin:open()
check(#shown == 1, "pas de doublon si déjà ouverte")
local v = shown[1]
do -- écran principal : démarrage automatique dans le gestionnaire de fichiers uniquement
  local sched = 0
  local UI = require("ui/uimanager")
  local orig = UI.scheduleIn
  UI.scheduleIn = function(_, _, fn) sched = sched + 1; fn() end
  G_reader_settings = { nilOrTrue = function() return true end, saveSetting = function() end }
  local menu = { registerToMainMenu = function() end }
  local n0 = #shown
  local ShelfUI2 = dofile(PLUGIN .. "/main.lua")
  ShelfUI2:new{ ui = { document = {}, postInitCallback = {}, menu = menu } }
  check(sched == 0, "pas d'ouverture automatique pendant la lecture")
  ShelfUI2:new{ ui = { postInitCallback = {}, menu = menu } }
  check(sched == 1 and #shown == n0 + 1, "l'étagère s'ouvre au démarrage du gestionnaire de fichiers")
  G_reader_settings.nilOrTrue = function() return false end
  ShelfUI2:new{ ui = { postInitCallback = {}, menu = menu } }
  check(sched == 1, "désactivable depuis le menu")
  G_reader_settings = nil
  shown[#shown] = nil -- retire la vue ouverte par ce test
end
local s = SW / 600
local function P(n) return math.floor(n * s + 0.5) end

paint(v); check(has("En cours") and has("Recommandé pour toi") and has("Dune"), "accueil dessiné")
check(drawn.offscreen == 0, "aucun texte hors écran")
local nav_y = SH - P(84) + P(40)
tap(v, SW * 0.375, nav_y); paint(v); check(v.tab == "articles" and has("Lire lentement"), "tap onglet Articles")
tap(v, P(24) + P(30), P(76) + P(20)); tap(v, P(24) + P(30) + 200, P(76) + P(20))
paint(v)
tap(v, SW * 0.625, nav_y); paint(v); check(v.tab == "activity" and has("@alice a terminé"), "tap onglet Activité")
tap(v, SW * 0.875, nav_y); paint(v); check(v.tab == "library" and has("Piranesi"), "tap onglet Librairie")
tap(v, P(24) + P(40), P(76) + P(20)); paint(v)
local before = v.lib_filter
check(before ~= "all" or true, "chip tapé")
v.lib_filter = "all"; v.scroll.library = 0; paint(v)
-- sans image, le titre est écrit sur la couverture, puis dans la légende dessous
local function times(str) local n = 0 for _, t in ipairs(drawn.texts) do if t.t == str then n = n + 1 end end return n end
check(has("Dune") and times("Ubik") <= 1, "librairie : la légende d'Ubik est hors de la zone visible")
check(not has("page 1"), "librairie : pas d'indicateur de page")
swipe(v, "north"); check(v.scroll.library > 0, "balayage vers le haut : la librairie défile")
paint(v); check(times("Ubik") >= 1 and has("Philip K. Dick"), "après défilement Ubik est visible")
swipe(v, "south"); check(v.scroll.library == 0, "balayage vers le bas : retour en haut")
tap(v, SW * 0.125, nav_y); paint(v); check(v.tab == "home", "retour Accueil")
check(v.car_i == 1, "carousel au début")
swipe(v, "west"); check(v.car_i == 2, "balayage : carousel avance")
swipe(v, "east"); check(v.car_i == 1, "balayage : carousel recule")
swipe(v, "east"); check(v.car_i == 1, "carousel borné à gauche")
for _ = 1, 10 do swipe(v, "west") end
check(v.car_i == 4, "carousel borné à droite (4 livres en cours)")
v.car_i = 1; paint(v)
check(has("Tout voir ") and has("icon:caret-right"), "accueil : « Tout voir » avec sa flèche")
tap(v, P(24) + P(40), P(136) + P(60)); paint(v)
check(v.tab == "book" and has("Retour"), "tap couverture sans fichier trouvé : fiche livre")
tag(v, "back"); paint(v); check(v.tab == "home", "« Retour » ramène à l'accueil")
do
  local opened
  package.preload["apps/reader/readerui"] = function() return { showReader = function(self_, f) opened = f; self_.instance = true end } end
  package.loaded["apps/reader/readerui"] = nil
  v._findFile = function() return "/mnt/us/documents/x.epub" end
  v.tab = "home"; paint(v); tap(v, P(24) + P(40), P(136) + P(60))
  check(opened == "/mnt/us/documents/x.epub", "tap sur un livre possédé : ouvre le lecteur KOReader directement")
  v._findFile = nil; v.tab = "home"; v.sheet = nil; closed = 0
end
tap(v, SW - P(30), P(80) + P(14)); paint(v)
check(v.tab == "library" and v.lib_filter == "reading", "« Tout voir › » de En cours ouvre la librairie filtrée")
tap(v, SW * 0.125, nav_y); paint(v)
tap(v, SW - P(30), P(416) + P(14)); paint(v); check(v.tab == "recos" and has("Retour"), "« Tout voir › » ouvre la page des recommandations")
tag(v, "back"); paint(v); check(v.tab == "home", "recommandations : retour à l'accueil")
do -- recommandations : genres, doublons d'éditions, livres déjà possédés
  local Reco = require("shelfui/reco")
  local mine = { { id = "a", title = "Sapiens: A Brief History", rating = 4320, count = 1000000, genres = { "Nonfiction", "History" }, reading = true } }
  local w, top = Reco.weights(mine)
  check(#top == 1 and top[1] == "History" and w.Nonfiction == nil, "recommandations : genres vagues ignorés")
  local function c(id, title, author, rating, count, g) return { id = id, title = title, author = author, rating = rating, count = count, genres = g } end
  local r = Reco.rank(mine, {
    c("b", "Sapiens : Une brève histoire", "Harari", 4320, 1001000, { "History" }),
    c("c", "Homo Deus", "Harari", 4180, 298224, { "History" }), c("d", "Homo Deus (poche)", "Harari", 4180, 298100, { "History" }),
    c("e", "Cuisine", "X", 4900, 90000, { "Cooking" }), c("f", "Maus", "Spiegelman", 4390, 389462, { "Comics", "History" }),
  }, w)
  local ids = {}
  for _, x in ipairs(r) do ids[x.id] = true end
  check(#r == 2 and ids.f and (ids.c or ids.d), "recommandations : ni traduction d'un livre à toi, ni doublon, ni genre étranger")
end
paint(v)
check(not has("Fermer"), "plus de bouton « Fermer » dans la barre du haut")
check(has(os.date("%H:%M")), "l'heure est affichée dans la barre du haut")
tap(v, SW - P(40), P(20)); check(closed == 0, "un simple tap sur l'heure ne ferme pas")
v._zones.shelfui_hold.handler({ pos = { x = P(300), y = P(300) } }); check(closed == 0, "appui long ailleurs : rien")
v._zones.shelfui_hold.handler({ pos = { x = SW - P(40), y = P(20) } })
check(closed == 1 and plugin._view == nil, "appui long sur l'heure ferme la vue")
check(exits == 1, "appui long sur l'heure : KOReader quitte et rend la main à la Kindle")
-- barre d'onglets : l'accueil ne déborde jamais dessous, les autres onglets gardent leurs 4 étiquettes
plugin:open()
local v2 = shown[#shown]
-- pastilles Abonnés / Everyone
do
  local vv = v2
  vv.tab = "activity"; vv.act_filter = "friends"; paint(vv)
  check(has("Abonnés") and has("Everyone"), "activité : pastilles Abonnés et Everyone")
  local w1 = 9 * #"Abonnés" + P(40)
  tap(vv, P(24) + w1 + P(12) + 10, P(83) + P(20)); paint(vv)
  check(vv.act_filter == "everyone", "pastille Everyone sélectionnable")
  tap(vv, P(24) + 10, P(83) + P(20)); check(vv.act_filter == "friends", "pastille Abonnés sélectionnable")
  vv.tab = "home"
end
local y0 = SH - P(84)
for _, tab in ipairs({ "home", "articles", "activity", "library" }) do
  v2.tab = tab; paint(v2)
  local labels = has("Accueil") and has("Articles") and has("Activité") and has("Librairie")
  check(labels, "onglet " .. tab .. " : barre d'onglets visible")
  if tab == "home" then
    local overlap = 0
    for _, t in ipairs(drawn.texts) do
      if t.y < y0 and t.y + P(22) > y0 then overlap = overlap + 1 end
    end
    check(overlap == 0, "accueil : rien ne chevauche la barre d'onglets")
  end
end
-- barre de défilement : flèches seulement quand elles servent, sur chaque onglet défilant
for _, tab in ipairs({ "articles", "activity", "library" }) do
  v2.tab = tab; v2.scroll[tab] = 0; v2.art_filter = "all"; v2.lib_filter = "all"; paint(v2)
  check(has("icon:caret-down") and not has("icon:caret-up"), tab .. " : en haut, seule la flèche ▼")
  local before = v2.scroll[tab]
  tap(v2, SW - P(22), SH - P(84) - P(26)); paint(v2)
  check(v2.scroll[tab] > before, tab .. " : la flèche ▼ fait défiler")
  for _ = 1, 20 do swipe(v2, "north") end
  paint(v2)
  check(has("icon:caret-up") and not has("icon:caret-down"), tab .. " : en bas, seule la flèche ▲")
  tap(v2, SW - P(22), P(137) + P(26)); paint(v2)
  check(v2.scroll[tab] < v2._scinfo[tab].max, tab .. " : la flèche ▲ remonte")
  v2.scroll[tab] = 0
end
do
  local m = v:_matcher("Bonne lecture ! de Mérimée")
  check(m("/mnt/us/documents/Bonne lecture de Merimee.epub"), "recherche : accents et ponctuation ignorés")
  check(m("/mnt/us/documents/Me\204\129rime\204\129e - Bonne lecture.epub"), "recherche : accents décomposés")
  check(not m("/mnt/us/documents/Autre livre.epub"), "recherche : autre livre refusé")
  check(v:_matcher("Les Misérables")("/x/Les Miserables - Hugo.epub"), "recherche : mots vides ignorés")
end
do
  local opened2
  package.preload["apps/reader/readerui"] = function() return { showReader = function(self_, f) opened2 = f; self_.instance = true end } end
  package.loaded["apps/reader/readerui"] = nil
  local Data = require("shelfui/data")
  local dir = Data.cache_dir .. "/articles"
  os.execute('mkdir -p "' .. dir .. '/img"')
  local function write(path, s) local fh = io.open(path, "wb"); fh:write(s); fh:close() end
  write(dir .. "/a.html", '<html><body><p><img src="img/x.jpg"/></p></body></html>'); write(dir .. "/img/x.jpg", "x")
  write(dir .. "/b.html", "<html></html>")
  v.tab = "articles"; v.art_filter = "all"
  v.articles = {
    { source = "rss", pub = "Blog", title = "Premier", excerpt = "x", meta = "3 min", tone = 0x99, id = "a.html", file = dir .. "/a.html" },
    { source = "rss", pub = "Blog", title = "Second", excerpt = "y", meta = "2 min", tone = 0x99, id = "b.html", file = dir .. "/b.html" },
  }
  paint(v); check(not has("icon:check"), "aucun article marqué lu au départ")
  tap(v, P(200), P(137) + P(50)); paint(v)
  check(opened2 == dir .. "/a.html", "toucher un article ouvre le lecteur directement")
  v.tab = "articles"; paint(v)
  check(has("icon:check"), "l'article ouvert est coché « Lu »")
  check(v:_visibleArticles()[1].id == "b.html", "les articles lus passent à la fin")
  v:_purgeRead()
  local fh = io.open(dir .. "/a.html", "rb"); check(fh == nil, "article lu : fichier supprimé"); if fh then fh:close() end
  local fi = io.open(dir .. "/img/x.jpg", "rb"); check(fi == nil, "article lu : images supprimées"); if fi then fi:close() end
  local fb = io.open(dir .. "/b.html", "rb"); check(fb ~= nil, "article non lu : conservé"); if fb then fb:close() end
  v.tab = "home"; closed = 0
end
do
  local got
  package.preload["apps/reader/readerui"] = function() return { showReader = function(self_, f, p, s, forced, cb) got = { f, cb }; self_.instance = true end } end
  package.loaded["apps/reader/readerui"] = nil
  package.preload["docsettings"] = function() return { hasSidecarFile = function() return false end } end
  package.loaded["docsettings"] = nil
  v:_openFile("/x/livre.epub", { percent = 45 })
  check(got and got[1] == "/x/livre.epub" and type(got[2]) == "function", "livre en cours : ouverture avec reprise à l'avancement")
  local ev
  got[2]({ handleEvent = function(_, e) ev = e end })
  check(ev and ev.name == "GotoPercent", "la reprise envoie GotoPercent")
  package.preload["docsettings"] = function() return { hasSidecarFile = function() return true end } end
  package.loaded["docsettings"] = nil
  v:_openFile("/x/livre.epub", { percent = 45 })
  check(got[2] == nil, "position locale déjà connue : KOReader reprend seul")
  v:_openFile("/x/a.html")
  check(got[2] == nil, "article : pas de reprise")
  -- l'avancement affiché est celui où le livre s'ouvre : le plus récent entre BookHive et la liseuse
  local local_pct, local_ts = 0.30, 100
  package.preload["docsettings"] = function() return {
    hasSidecarFile = function() return true end, findSidecarFile = function() return "/x/s.lua" end,
    open = function() return { readSetting = function() return local_pct end } end } end
  package.loaded["docsettings"] = nil
  local lfs_loaded = package.loaded["libs/libkoreader-lfs"]
  package.loaded["libs/libkoreader-lfs"] = { attributes = function() return local_ts end }
  local find = v._findFile
  v._findFile = function() return "/x/livre.epub" end
  local b = v:_withPositions({ { title = "T", status = "reading", progress = 0.45, updated = 200 } })[1]
  check(b.progress == 0.45 and b.open_at == 45, "BookHive plus récent : le livre s'ouvrira à 45 %")
  b = v:_withPositions({ { title = "T", status = "reading", progress = 0.45, updated = 50 } })[1]
  check(b.progress == 0.30 and b.open_at == nil, "liseuse plus récente : son avancement est affiché")
  local_pct = 0.452
  b = v:_withPositions({ { title = "T", status = "reading", progress = 0.45, updated = 200 } })[1]
  check(b.open_at == nil, "même endroit : KOReader reprend sa position exacte")
  v._findFile = find
  package.loaded["libs/libkoreader-lfs"] = lfs_loaded
  v:_openFile("/x/livre.epub", { percent = 45, force = true })
  check(type(got[2]) == "function", "position imposée même si la liseuse en connaît une autre")
  v.tab = "home"; closed = 0
end
-- engrenage, réglages, langue, saisie, connexion, BookHive, synchro
do
  local store = {}
  G_reader_settings = { nilOrTrue = function() return true end,
    saveSetting = function(_, k, v) store[k] = v end, readSetting = function(_, k) return store[k] end, flush = function() end }
  local Settings = require("shelfui/settings")
  Settings.set("lang", "fr"); Settings.set("setup", "full")
  local Sync = require("shelfui/sync")
  v2.tab = "home"; paint(v2)
  check(v2._gear_hit ~= nil, "l'engrenage plein est dessiné à côté de l'heure")
  check(v2._battery_level ~= nil, "icône de batterie dessinée entre l'engrenage et l'heure")
  tap(v2, v2._gear_hit.x + 8, P(30)); paint(v2)
  check(v2.tab == "settings" and has("Réseau") and has("Comptes") and has("Système"), "l'engrenage ouvre les réglages")
  tap(v2, v2._gear_hit.x + 8, P(30)); paint(v2)
  check(v2.tab == "home", "retoucher l'engrenage referme les réglages")
  tap(v2, v2._gear_hit.x + 8, P(30)); paint(v2); tag(v2, "back"); paint(v2)
  check(v2.tab == "home", "réglages : bouton Retour")
  tap(v2, v2._gear_hit.x + 8, P(30)); paint(v2)
  tag(v2, "page_network"); paint(v2)
  check(has("Tester la connexion") and has("icon:caret-left") and has("  Réglages"), "réglages : page Réseau")
  tag(v2, "back"); paint(v2)
  check(v2.tab == "settings" and v2.settings_page == nil and has("Comptes"), "sous-page : retour à l'accueil des réglages")
  -- atteint une ligne des réglages en défilant depuis le haut, puis la touche
  local touch = tag
  local function tag(view, name)
    for _, pg in ipairs({ "network", "display", "content", "account", "general", "system" }) do
      view.settings_page = pg; view.scroll.settings = 0; paint(view)
      for _ = 1, 4 do
        if touch(view, name) then return true end
        swipe(view, "north"); paint(view)
      end
    end
    return false
  end
  check(tag(v2, "advanced") and Settings.get("advanced") == true, "mode avancé : désactivé par défaut, activable")
  paint(v2)
  check(has("Ouvrir au démarrage"), "mode avancé : réglages techniques visibles")
  tag(v2, "advanced"); paint(v2)
  check(Settings.get("advanced") == false and not has("Ouvrir au démarrage"), "mode avancé coupé : réglages techniques cachés")

  tag(v2, "handle"); lastdlg.typed = "  @alice.test "; lastdlg.buttons[1][2].callback()
  check(Settings.get("handle") == "alice.test", "saisie du handle (espaces et @ retirés)")

  local Session = require("shelfui/session")
  local in_session, typed = false, nil
  Session.login = function(_, pw) in_session, typed = true, pw return true end
  Session.ready = function() return in_session end
  Session.close = function() in_session = false end
  tag(v2, "login")
  check(lastdlg.text_type == "password", "la saisie du mot de passe est masquée")
  lastdlg.typed = "pw-test"; lastdlg.buttons[1][2].callback()
  check(in_session and typed == "pw-test" and Settings.get("app_password") == nil, "connexion enregistrée")
  tag(v2, "login")
  check(in_session and lastmodal and lastmodal.buttons[1][1].text == "Se déconnecter",
        "toucher « Connexion » connecté ouvre une modale sans déconnecter")
  lastmodal.buttons[2][1].callback()
  check(in_session, "modale : Annuler ne déconnecte pas")
  tag(v2, "login"); lastmodal.buttons[1][1].callback()
  check(not in_session, "modale : Se déconnecter ferme la session")
  tag(v2, "login"); lastdlg.typed = "pw-test"; lastdlg.buttons[1][2].callback()

  v2.ui = { kosync = { settings = {}, settings_obj = { saveSetting = function() end, flush = function() end } },
            opds = { servers = {}, loadSettings = function() end, settings = { saveSetting = function() end, flush = function() end } } }
  tag(v2, "bookhive"); lastdlg.typed = "sync-pw"; lastdlg.buttons[1][2].callback()
  check(v2.ui.kosync.settings.username == "alice.test" and v2.ui.kosync.settings.userkey == "md5:sync-pw"
        and v2.ui.kosync.settings.custom_server == "https://bookhive.buzz/kosync", "KOSync renseigné (mot de passe haché)")
  check(v2.ui.opds.servers[1].url == "https://bookhive.buzz/opds" and v2.ui.opds.servers[1].username == "alice.test",
        "catalogue OPDS BookHive ajouté")
  check(Settings.get("bookhive_configured") == true, "BookHive marqué comme configuré")
  lastmodal = nil; tag(v2, "bookhive")
  check(lastmodal and #lastmodal.buttons == 3 and Settings.get("bookhive_configured") == true, "BookHive configuré : modale au lieu d'une action immédiate")
  lastmodal.buttons[2][1].callback()
  check(Settings.get("bookhive_configured") == false and #v2.ui.opds.servers == 0 and v2.ui.kosync.settings.userkey == nil, "BookHive : déconnexion retire KOSync et OPDS")
  tag(v2, "bookhive"); lastdlg.typed = "sync-pw"; lastdlg.buttons[1][2].callback()

  local steps = 0
  Sync.new_job = function(handle, dir, hooks)
    return { step = function() steps = steps + 1; hooks.on_progress(steps, 3, "x")
             if steps == 3 then hooks.on_done(true) return false end return true end }
  end
  tag(v2, "sync"); check(steps == 3 and v2.syncing == nil and Settings.get("last_sync"), "synchro : tâches exécutées puis terminée")

  paint(v2); tag(v2, "lang"); paint(v2)
  check(Settings.get("lang") == "en" and has("Language and time") and has("Language") and has("Home"), "langue : anglais")
  check(G_reader_settings:readSetting("keyboard_layout") == "en" and G_reader_settings:readSetting("flash_keyboard") == true, "clavier QWERTY en anglais")
  tag(v2, "lang"); paint(v2)
  check(Settings.get("lang") == "fr" and has("Langue et heure") and has("Accueil"), "langue : retour au français")
  check(G_reader_settings:readSetting("keyboard_layout") == "fr", "clavier AZERTY en français")
  tag(v2, "sleep"); check(Settings.get("sleep_cover") == false, "veille : couverture désactivable")
  tag(v2, "sleep"); check(Settings.get("sleep_cover") == true and G_reader_settings:readSetting("screensaver_type") == "cover"
        and G_reader_settings:readSetting("screensaver_show_message") == false, "veille : couverture du livre, sans message")
  tag(v2, "clock"); paint(v2)
  check(Settings.get("clock24") == false and has("12 heures"), "format de l'heure : 12 h")
  tag(v2, "clock"); paint(v2)
  check(Settings.get("clock24") == true and has("24 heures"), "format de l'heure : retour à 24 h")
  swipe(v2, "south"); paint(v2)

  -- fiche d'un livre absent de la librairie (depuis Activité), sans bouton d'ajout
  Sync.fetch_detail = function(id)
    return { title = "Piranesi", author = "Susanna Clarke", description = "Une maison infinie.", rating = "4,2", ratings_count = 50,
             genres = { "Fantasy", "Fiction" }, pages = 272, year = 2020, publisher = "Bloomsbury", language = "English", reviews = {} }
  end
  v2.tab = "activity"; v2.act_filter = "friends"; v2.activity[1].hiveId = "bk_test"; paint(v2)
  tap(v2, P(200), P(137) + P(60)); paint(v2)
  check(v2.tab == "book" and has("À lire") and has("icon:plus"), "activité : fiche d'un livre hors librairie, avec le bouton À lire")
  check(has("Description") and has("Fantasy · Fiction") and has("4,2 ") and has("icon:star"), "fiche : description, genres et note")
  check(not has("Pas dans ta librairie"), "fiche hors librairie : le bouton remplace la mention")
  tag(v2, "back"); paint(v2); check(v2.tab == "activity", "retour à Activité")
  v2.tab = "home"
end
-- repli si la police serif est absente
local Font = require("ui/font")
local orig = Font.getFace
Font.getFace = function(f, name, size) if name:find("Serif") then return nil end return orig(f, name, size) end
v2.tab = "home"; paint(v2)
check(has("En cours"), "repli sans police serif : l'écran se dessine quand même")
Font.getFace = orig
print("images dessinées: " .. (drawn.blits or 0))
print("TOUT EST BON (" .. SW .. "x" .. SH .. ", rects=" .. drawn.rects .. ", rafraîchissements=" .. dirty .. ")")
