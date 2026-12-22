-- Recommandations : BookHive n'en propose pas de personnelles, on les construit à partir de tes livres.
--  1. genres de tes livres (les livres en cours comptent un peu plus) ;
--  2. livres les plus lus de tes genres principaux, dans la langue de l'interface ;
--  3. classement selon les genres en commun, la note et la popularité, sans tes livres ni les doublons d'éditions.

local Articles = require("shelfui/articles")

local Reco = {}

local BOOKHIVE = "https://bookhive.buzz/xrpc/buzz.bookhive."
local MAX_GENRES, PER_GENRE, MAX_BOOKS, MAX_PER_AUTHOR = 6, 40, 24, 2
-- genres trop vagues pour dire quelque chose de tes goûts
local VAGUE = { Nonfiction = true, Fiction = true, Audiobook = true, ["Book Club"] = true, Unfinished = true, Adult = true,
                Novels = true, School = true, Literature = true }

local function urlencode(s)
    return (tostring(s):gsub("[^%w%-_%.~]", function(c) return string.format("%%%02X", c:byte()) end))
end

local function strings(list)
    local out = {}
    if type(list) == "table" then
        for i = 1, math.min(#list, 10) do
            if type(list[i]) == "string" then out[#out + 1] = list[i] end
        end
    end
    return out
end

local function slim(b)
    return { id = b.id, title = b.title, author = type(b.authors) == "string" and b.authors or "", genres = strings(b.genres),
             rating = tonumber(b.rating) or 0, count = tonumber(b.ratingsCount) or 0,
             cover = type(b.cover) == "string" and b.cover or nil }
end

local function plain(s) return (tostring(s or ""):lower():gsub("[%p%s]+", " "):gsub("^ ", ""):gsub(" $", "")) end

-- Deux éditions ou traductions d'un même livre : même titre, ou même auteur avec quasiment les mêmes chiffres.
local function same_book(a, b)
    if plain(a.title) == plain(b.title) then return true end
    if a.rating ~= b.rating or a.count == 0 or b.count == 0 then return false end
    return math.abs(a.count - b.count) / math.max(a.count, b.count) < 0.02
end

-- Poids de chaque genre dans ta bibliothèque. library : { { genres, reading } }
function Reco.weights(library)
    local w = {}
    for _, b in ipairs(library) do
        for i, g in ipairs(b.genres) do
            if not VAGUE[g] then w[g] = (w[g] or 0) + (b.reading and 1.5 or 1) / (1 + 0.15 * (i - 1)) end
        end
    end
    local top = {}
    for g in pairs(w) do top[#top + 1] = g end
    table.sort(top, function(a, b) if w[a] ~= w[b] then return w[a] > w[b] end return a < b end)
    for i = #top, MAX_GENRES + 1, -1 do top[i] = nil end
    return w, top
end

function Reco.rank(library, candidates, weights)
    local list, seen = {}, {}
    for _, c in ipairs(candidates) do
        if not seen[c.id] then
            seen[c.id] = true
            local common = 0
            for i, g in ipairs(c.genres) do common = common + (weights[g] or 0) / (1 + 0.1 * (i - 1)) end
            if common > 0 and c.rating >= 3500 and c.count >= 200 then
                c.score = common * (c.rating / 4000) ^ 2 * (1 + 0.08 * math.log(c.count) / math.log(10))
                list[#list + 1] = c
            end
        end
    end
    table.sort(list, function(a, b) if a.score ~= b.score then return a.score > b.score end return a.id < b.id end)
    local out, by_author = {}, {}
    for _, c in ipairs(list) do
        if #out >= MAX_BOOKS then break end
        local author = plain((c.author:match("^[^\t]+")) or c.author)
        local keep = (by_author[author] or 0) < MAX_PER_AUTHOR
        for _, b in ipairs(library) do if keep and (b.id == c.id or same_book(b, c)) then keep = false end end
        for _, o in ipairs(out) do if keep and same_book(o, c) then keep = false end end
        if keep then
            by_author[author] = (by_author[author] or 0) + 1
            out[#out + 1] = c
        end
    end
    return out
end

-- ctx : { push, advance, expect, json, dir, books, known (genres déjà connus par livre), language, fetch_file,
--         key, date, count (dernier calcul), now, save(recommandations, genres, key), covers_ready() }
local MAX_AGE = 7 * 86400

function Reco.schedule(ctx)
    -- rien n'a changé dans ta bibliothèque depuis moins d'une semaine : on garde les mêmes
    local ids = {}
    for _, b in ipairs(ctx.books) do ids[#ids + 1] = tostring(b.hiveId) .. (b.status == "reading" and "*" or "") end
    table.sort(ids)
    local key = ctx.language .. ":" .. table.concat(ids, ",")
    if ctx.key == key and (ctx.count or 0) > 0 and ctx.now - (ctx.date or 0) < MAX_AGE then return end
    local tmp = ctx.dir .. "/.reco_"
    local known, missing, candidates = {}, {}, {}
    for _, b in ipairs(ctx.books) do
        if b.hiveId then
            known[b.hiveId] = ctx.known and ctx.known[b.hiveId]
            if not known[b.hiveId] then missing[#missing + 1] = b.hiveId end
        end
    end
    local function get(path) return ctx.json().decode(Articles.fetch(BOOKHIVE .. path, 10)) end
    ctx.expect(#missing)
    local poll = Articles.pool(missing, 6, 20, tmp, function(id)
        local b = get("getBook?id=" .. urlencode(id)).book
        return slim(b)
    end, function(id, r)
        ctx.advance(1)
        if r then known[id] = r end
    end)
    ctx.push("genres", function() if poll() then return "wait" end end)
    ctx.push("recommandations", function()
        local library = {}
        for _, b in ipairs(ctx.books) do
            local k = b.hiveId and known[b.hiveId]
            if k then library[#library + 1] = { id = b.hiveId, title = k.title, rating = k.rating, count = k.count, genres = k.genres or {}, reading = b.status == "reading" } end
        end
        local weights, top = Reco.weights(library)
        if #top == 0 then return end
        ctx.expect(#top)
        local search = Articles.pool(top, 6, 30, tmp, function(genre)
            local r = get("searchBooks?genre=" .. urlencode(genre) .. "&language=" .. ctx.language .. "&limit=" .. PER_GENRE)
            local out = {}
            for _, b in ipairs(r.books or {}) do
                if type(b.id) == "string" and type(b.title) == "string" then out[#out + 1] = slim(b) end
            end
            return out
        end, function(_, r)
            ctx.advance(1)
            for _, c in ipairs(r or {}) do candidates[#candidates + 1] = c end
        end)
        ctx.push("recommandations", function() if search() then return "wait" end end)
        ctx.push("recommandations", function()
            local list = Reco.rank(library, candidates, weights)
            if #list == 0 then return end          -- réseau en panne : on garde les précédentes
            local out = {}
            for i, c in ipairs(list) do out[i] = { hiveId = c.id, title = c.title, author = (c.author:gsub("\t+", ", ")) } end
            ctx.save(out, known, key)
            ctx.expect(#list)
            local covers = Articles.pool(list, 6, 25, tmp, function(c)
                if c.cover then ctx.fetch_file(c.cover, ctx.dir .. "/covers/" .. c.id .. ".jpg") end
                return { ok = true }
            end, function() ctx.advance(1) end)
            ctx.push("recommandations", function() if covers() then return "wait" end ctx.covers_ready() end)
        end)
    end)
end

return Reco
