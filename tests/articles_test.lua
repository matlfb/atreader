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
print("ARTICLES OK")
