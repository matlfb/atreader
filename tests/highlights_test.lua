local K = arg[1]
package.path = K .. "/?.lua;" .. package.path
package.preload["json"] = function() return { encode = function() return "{}" end, decode = function() return {} end } end
local Settings = require("shelfui/settings")
package.loaded["shelfui/data"] = { get_books = function() return { { id = "bk_X", title = "Faites mieux !" } } end }
local Sync = require("shelfui/sync")
local calls = {}
Sync.publish_cards = function(handle, pw, items, on_done)
  calls[#calls + 1] = { handle = handle, pw = pw, n = #items, items = items }
  for _, it in ipairs(items) do on_done(it, "at://did:plc:x/network.cosmik.card/3abc") end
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
-- format de la carte
package.loaded["shelfui/sync"] = nil; local S = require("shelfui/sync")
local rec = S.card_record(calls[1].items[1])
check(rec["$type"] == "network.cosmik.card" and rec.type == "NOTE" and rec.url:find("bk_X"), "type de la carte")
check(rec.content.text:find("« Un passage »", 1, true) and rec.content.text:find("p. 112", 1, true), "texte de la carte")
check(rec.createdAt:match("^%d+%-%d+%-%d+T%d+:%d+:%d+%.000Z$"), "date ISO")
print("HIGHLIGHTS OK")
