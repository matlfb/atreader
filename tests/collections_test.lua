-- Test de la publication avec rangement dans une collection (faux serveur, JSON simulé).
local K = arg[1]
package.path = K .. "/?.lua;" .. package.path
package.preload["json"] = function() return { encode = function(t) return t end, decode = function(s) return s end } end
local Sync = require("shelfui/sync")
local log, n = {}, 0
require("shelfui/session").open = function() return { did = "did:plc:x", pds = "https://pds.example.com", accessJwt = "t" } end
Sync.resolve = function() return "did:plc:x" end
Sync.pds_of = function() return "https://pds.example.com" end
Sync.http = function(url, o)
  local m = url:match("xrpc/([%w%.]+)")
  if m == "com.atproto.server.createSession" then return { did = "did:plc:x", accessJwt = "t" }, 200 end
  if m == "com.atproto.repo.listRecords" then return { records = {} }, 200 end
  if m == "com.atproto.repo.createRecord" then
    n = n + 1; log[#log + 1] = o.body
    return { uri = "at://did:plc:x/" .. o.body.collection .. "/r" .. n, cid = "cid" .. n }, 200
  end
  return {}, 200
end
local function check(c, m) if not c then error("ECHEC: " .. m, 2) end end
local colls, books, got = {}, {}, {}
local BU = "https://bookhive.buzz/books/bk_X"
local items = { { title = "Bonne lecture !", author = "PM", url = BU, quote = "a", datetime = "2026-12-20 10:00:00" },
                { title = "Bonne lecture !", author = "PM", url = BU, quote = "b", datetime = "2026-12-20 10:01:00" } }
local ok = Sync.publish_cards(items, function(it, uri, att) got[#got + 1] = { uri = uri, att = att } end, colls, books)
check(ok, "publication réussie")
local kinds = {}
for _, b in ipairs(log) do kinds[#kinds + 1] = b.collection:gsub("network.cosmik.", "") end
check(table.concat(kinds, ",") == "card,collection,collectionLink,card,card",
  "carte du livre, collection et lien créés une seule fois : " .. table.concat(kinds, ","))
local page = log[1].record
check(page.type == "URL" and page.content.url == BU and page.content.metadata.title == "Bonne lecture !", "carte « page » du livre")
check(log[2].record.name == "Bonne lecture !" and log[2].record.accessType == "CLOSED", "collection au nom du livre")
local link = log[3].record
check(link.card.uri == "at://did:plc:x/network.cosmik.card/r1" and link.collection.uri:find("collection/r2", 1, true), "la carte du livre est rangée dans la collection")
for i = 4, 5 do
  local note = log[i].record
  check(note.type == "NOTE" and note.url == BU and note.parentCard.uri == "at://did:plc:x/network.cosmik.card/r1", "note n°" .. (i - 3) .. " attachée à la carte du livre")
end
check(got[1].att and got[2].att, "rattachement signalé")
-- mise à jour : la note reste rattachée, aucune carte supplémentaire
log = {}; n = 10
Sync.publish_cards({ { title = "Bonne lecture !", url = BU, quote = "a", note = "n", update_uri = "at://did:plc:x/network.cosmik.card/r4" } }, function() end, colls, books)
check(#log == 0, "mise à jour sans création")
-- collection préexistante : réutilisée et marquée « reused » (jamais supprimée)
local c2, b2 = {}, {}
Sync.http = (function(orig) return function(url, o)
  if url:find("listRecords", 1, true) and url:find("network.cosmik.collection&", 1, true) then
    return { records = { { uri = "at://did:plc:x/network.cosmik.collection/old", cid = "c", value = { name = "Autre livre" } } } }, 200
  end
  return orig(url, o) end end)(Sync.http)
Sync.publish_cards({ { title = "Autre livre", url = "https://bookhive.buzz/books/bk_Y", quote = "z", datetime = "2026-12-20 10:00:00" } }, function() end, c2, b2)
check(c2["Autre livre"] and c2["Autre livre"].reused, "collection existante marquée comme réutilisée")
check(colls["Bonne lecture !"] and not colls["Bonne lecture !"].reused, "collection créée par le plugin non marquée")
check(books[BU].link, "lien conservé pour pouvoir le supprimer")
print("COLLECTIONS OK")
