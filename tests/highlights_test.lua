local K = arg[1]
package.path = K .. "/?.lua;" .. package.path
package.preload["json"] = function() return { encode = function() return "{}" end, decode = function() return {} end } end
local Settings = require("shelfui/settings")
package.loaded["shelfui/data"] = { get_books = function() return { { id = "bk_X", title = "Faites mieux !" } } end }
local Sync = require("shelfui/sync")
local calls = {}
Sync.publish_cards = function(handle, pw, items, on_done)
  calls[#calls + 1] = { handle = handle, pw = pw, n = #items, items = items }
  for _, it in ipairs(items) do on_done(it, "at://did:plc:x/network.cosmik.card/3abc", true) end
  return true
end
local H = require("shelfui/highlights")
local now = os.time()
local function dt(t) return os.date("%Y-%m-%d %H:%M:%S", t) end
local ui = { document = { file = "/x/Faites mieux.epub" },
  doc_settings = { readSetting = function() return { title = "Faites mieux !", authors = "J-L Mélenchon" } end },
  annotation = { annotations = {
    { text = "Ancien surlignage", datetime = dt(now - 86400), pageno = 3 },
    { text = "Un passage", note = "à relire", datetime = dt(now + 5), pageno = 112, chapter = "Ch. 1" },
    { datetime = dt(now + 6), pageno = 9 } } } }

local function check(c, m) if not c then error("ECHEC: " .. m, 2) end end
check(not H.enabled(), "désactivé par défaut")
H.flush(ui); check(#calls == 0, "rien n'est publié tant que le réglage est coupé")
Settings.set("connected", true); Settings.set("app_password", "pw"); Settings.set("handle", "alice.example.com")
H.enable(); check(H.enabled(), "activé")
H.flush(ui)
check(#calls == 1 and calls[1].n == 1, "seul le surlignage postérieur à l'activation est publié")
check(calls[1].items[1].url == "https://bookhive.buzz/books/bk_X", "lien vers la fiche BookHive")
check(calls[1].items[1].quote == "Un passage" and calls[1].items[1].page == 112, "citation et page")
H.flush(ui); check(#calls == 1, "pas de doublon")
-- note ajoutée après coup sur le même surlignage : la carte déjà publiée est mise à jour
ui.annotation.annotations[2].note = "à relire absolument"
H.flush(ui)
check(#calls == 2 and calls[2].items[1].update_uri == "at://did:plc:x/network.cosmik.card/3abc", "la note ajoutée met à jour la même carte")
check(calls[2].items[1].note == "à relire absolument", "nouveau texte de la note")
H.flush(ui); check(#calls == 2, "pas de nouvelle mise à jour sans changement")
-- surlignage sans note, puis note ajoutée
ui.annotation.annotations[#ui.annotation.annotations + 1] = { text = "Sans note", datetime = dt(now + 7), pageno = 20 }
H.flush(ui); check(#calls == 3 and not calls[3].items[1].update_uri, "nouveau surlignage : création")
ui.annotation.annotations[#ui.annotation.annotations].note = "ajoutée plus tard"
H.flush(ui); check(#calls == 4 and calls[4].items[1].update_uri, "note ajoutée plus tard : mise à jour")
H.disable(); ui.annotation.annotations[#ui.annotation.annotations + 1] = { text = "Autre", datetime = dt(now + 9) }
local before = #calls
H.flush(ui); check(#calls == before, "réglage coupé : plus rien n'est envoyé")
-- carte publiée avant le rattachement au livre : elle est mise à jour pour s'y rattacher
do
  H.enable()
  local sent = Settings.get("semble_sent", {})
  for _, v in pairs(sent) do v.attached = nil end
  Settings.set("semble_sent", sent)
  local before = #calls
  H.flush(ui)
  check(#calls == before + 1 and calls[#calls].items[1].update_uri, "carte ancienne rattachée au livre par mise à jour")
  H.flush(ui); check(#calls == before + 1, "une seule fois")
end
-- suppression d'un surlignage publié : sa carte est retirée, sans message
local deleted
package.loaded["shelfui/sync"].delete_cards = function(h, pw, uris) deleted = uris; return uris end
H.enable()
table.remove(ui.annotation.annotations, 2)   -- le surlignage « Un passage » est supprimé dans KOReader
H.prune(ui)
check(deleted and #deleted == 1 and deleted[1] == "at://did:plc:x/network.cosmik.card/3abc", "la carte du surlignage supprimé est retirée")
deleted = nil; H.prune(ui); check(deleted == nil, "rien à supprimer la 2e fois")
-- liste vide sans geste de suppression (chargement) : rien n'est supprimé
local keep = ui.annotation.annotations; ui.annotation.annotations = {}
package.loaded["shelfui/sync"].delete_cards = function() error("ne doit pas être appelé") end
H.prune(ui); ui.annotation.annotations = keep
ui.annotation.annotations = {}   -- liste vide (chargement) : ne supprime plus que ce qui était publié pour ce livre
-- plus aucun surlignage publié pour le livre : la collection créée par le plugin est supprimée
do
  Settings.set("semble_collections", { ["Faites mieux !"] = { uri = "at://did:plc:x/network.cosmik.collection/col1", cid = "c" } })
  Settings.set("semble_books", { [ "https://bookhive.buzz/books/bk_X" ] = { uri = "at://did:plc:x/network.cosmik.card/book", title = "Faites mieux !", link = "at://did:plc:x/network.cosmik.collectionLink/lnk1" } })
  Settings.set("semble_sent", { k = { uri = "at://did:plc:x/network.cosmik.card/3abc", book = "Faites mieux !" } })
  local dropped
  package.loaded["shelfui/sync"].delete_cards = function(h, pw, uris) dropped = uris; return uris end
  H.drop_empty_collection("Faites mieux !")
  check(dropped == nil, "il reste un surlignage publié : la collection reste")
  Settings.set("semble_sent", {})
  H.drop_empty_collection("Faites mieux !")
  check(dropped and #dropped == 3 and dropped[1]:find("lnk1") and dropped[2]:find("col1") and dropped[3]:find("card/book", 1, true), "lien, collection puis carte du livre supprimés")
  check(Settings.get("semble_collections")["Faites mieux !"] == nil and next(Settings.get("semble_books")) == nil, "caches vidés")
  Settings.set("semble_collections", { ["X"] = { uri = "at://did:plc:x/network.cosmik.collection/old", reused = true } })
  Settings.set("semble_books", { u = { uri = "at://did:plc:x/network.cosmik.card/oldcard", title = "X", reused = true } })
  dropped = nil; H.drop_empty_collection("X"); check(dropped == nil, "collection et carte préexistantes ne sont jamais supprimées")
  check(Settings.get("semble_books").u == nil and Settings.get("semble_collections").X == nil, "caches vidés sans rien supprimer")
end
-- format de la carte
package.loaded["shelfui/sync"] = nil; local S = require("shelfui/sync")
local rec = S.card_record(calls[1].items[1])
check(rec["$type"] == "network.cosmik.card" and rec.type == "NOTE" and rec.url:find("bk_X"), "type de la carte")
check(rec.content.text:find("« Un passage »", 1, true) and rec.content.text:find("p. 112", 1, true), "texte de la carte")
check(rec.createdAt:match("^%d+%-%d+%-%d+T%d+:%d+:%d+%.000Z$"), "date ISO")
print("HIGHLIGHTS OK")
