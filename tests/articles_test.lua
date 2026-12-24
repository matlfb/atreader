-- Limite de la liste d'articles : lua tests/articles_test.lua shelfui.koplugin
package.path = arg[1] .. "/?.lua;" .. package.path
local Articles = require("shelfui/articles")

local function list(n, first, source)
    local out = {}
    for i = 1, n do out[i] = { file = (first or 0) + i, source = source or "rss" } end
    return out
end
local function has(l, file) for _, a in ipairs(l) do if a.file == file then return true end end return false end

-- 5 nouveaux devant 40 anciens tous téléchargés : les nouveaux restent (ils disparaissaient en 0.2.1)
local r = Articles.trim(list(45), function(a) return a.file > 5 end)
for i = 1, 5 do assert(has(r, i), "nouvel article perdu : " .. i) end
assert(#r == 45, "les articles téléchargés restent aussi")

-- rien de téléchargé : les 40 plus récents
r = Articles.trim(list(60), function() return false end)
assert(#r == 40 and has(r, 1) and not has(r, 41))

-- jamais plus de 80, même si tout est téléchargé
r = Articles.trim(list(200), function() return true end)
assert(#r == 80 and has(r, 1) and not has(r, 81))

-- les lectures standard.site anciennes restent
local l = list(50); l[50].source = "leaflet"
assert(has(Articles.trim(l, function() return false end), 50))

-- rythme des flux : actifs à chaque fois, endormis une ou deux fois par jour, en panne après deux échecs
local now, H = 1000 * 86400, 3600
assert(Articles.next_check(now, now - 2 * 24 * H) == 0)
assert(Articles.next_check(now, now - 5 * 24 * H) == now + 12 * H)
assert(Articles.next_check(now, 0) == now + 24 * H)
assert(Articles.next_check(now, 0, 1) == 0 and Articles.next_check(now, 0, 2) == now + 12 * H)

-- arrêt du téléchargement après n articles, quelle que soit la découpe des morceaux
for _, close in ipairs({ "</item>", "</entry>" }) do
    local feed = ("<x>texte" .. close):rep(10)
    for size = 1, 40 do
        local enough, pos, got = Articles.enough_items(6), 1, ""
        while pos <= #feed do
            local chunk = feed:sub(pos, pos + size - 1)
            got, pos = got .. chunk, pos + size
            if enough(chunk) then break end
        end
        local _, n = got:gsub(close, "")
        assert(n >= 6 and n <= 6 + math.ceil(size / #close), close .. " taille " .. size .. " : " .. n)
    end
end

-- plateforme : le format du contenu passe avant l'adresse
assert(Articles.platform({ content = { ["$type"] = "blog.pckt.content" } }, "brookie.blog") == "pckt")
assert(Articles.platform({ content = { ["$type"] = "pub.leaflet.content" } }, "blog.exemple.fr") == "leaflet")
assert(Articles.platform({}, "notes.pckt.blog") == "pckt" and Articles.platform({}, "exemple.fr") == "web")

-- publication suivie : seulement ses articles, les plus récents, même s'il faut aller à la page suivante
local PUB, day = "at://did:x/site.standard.publication/p1", 86400
local pages, asked = {}, 0
pages[1] = { cursor = "c1", records = {} }
for i = 1, 25 do pages[1].records[i] = { value = { site = "at://did:x/site.standard.publication/autre", title = "non", path = "/n" .. i, publishedAt = 999 } } end
pages[2] = { records = {} }
for i = 1, 5 do pages[2].records[i] = { value = { site = PUB, title = "t" .. i, path = "/a" .. i, publishedAt = 1000 - i,
    content = { ["$type"] = "blog.pckt.content" } } } end
pages[2].records[6] = { value = { site = PUB, title = "vieux", path = "/v", publishedAt = 100 } }
package.preload["ffi/sha2"] = package.preload["ffi/sha2"] or function()      -- absent hors de KOReader
    local function h(s) return (s:gsub(".", function(c) return ("%02x"):format(c:byte()) end)) end
    return { md5 = h, sha1 = h, sha256 = h }
end
local real_fetch, real_ts = Articles.fetch, Articles.to_ts
Articles.fetch = function(url)
    if url:find("getRecord", 1, true) then return { value = { name = "Mon blog 📝", url = "https://mon.blog/" } } end
    asked = asked + 1; return pages[asked]
end
Articles.to_ts = function(v) return v * day end
local res = Articles.publication({ now = 1000 * day, pds_of = function() return "https://pds" end,
    json = function() return { decode = function(v) return v end } end }, { did = "did:x", col = "c", rkey = "p1", pub = PUB })
Articles.fetch, Articles.to_ts = real_fetch, real_ts
assert(asked == 2 and #res.items == 3 and res.latest == 999 * day)
assert(res.items[1].title == "t1" and res.items[1].source == "pckt" and res.items[1].url == "https://mon.blog/a1" and res.items[1].sub == PUB and res.items[1].pub == "Mon blog")

-- beaucoup de flux téléchargés ne chassent pas les articles des publications suivies
l = list(150); for i = 1, 20 do l[#l + 1] = { file = 1000 + i, source = "pckt" } end
r = Articles.trim(l, function() return true end)
assert(#r == 100 and has(r, 1020))
print("ARTICLES OK")
