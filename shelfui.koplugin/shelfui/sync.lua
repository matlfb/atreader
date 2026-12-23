-- Synchronisation faite par la liseuse elle-même (même logique que shelfui_sync/sync.py).
-- Lecture publique uniquement : PDS du compte, API publique de BookHive, profils Bluesky.
-- Le travail est découpé en petites tâches (job:step()) pour que l'écran reste réactif.
--
-- Pour les tests, Sync.http, Sync.json, Sync.mkdir et Sync.now peuvent être remplacés.

local Sync = {}

Sync.UA = "shelfui/0.2"
local BOOKHIVE = "https://bookhive.buzz"
local APPVIEW = "https://public.api.bsky.app"
local MAX_FRIENDS, MAX_EVERYONE = 20, 20

-- Outils -----------------------------------------------------------------

local function json()
    if not Sync.json then Sync.json = require("json") end
    return Sync.json
end

function Sync.http(url, opts)
    opts = opts or {}
    local https = require("ssl.https")
    local http = require("socket.http")
    local ltn12 = require("ltn12")
    http.TIMEOUT = 25
    local chunks = {}
    local headers = { ["User-Agent"] = Sync.UA }
    for k, v in pairs(opts.headers or {}) do headers[k] = v end
    local req = { url = url, method = opts.method or "GET", sink = ltn12.sink.table(chunks), headers = headers }
    if opts.body then
        req.source = ltn12.source.string(opts.body)
        headers["Content-Length"] = tostring(#opts.body)
    end
    local ok, code = https.request(req)
    if not ok then return nil, code end
    return table.concat(chunks), code
end

function Sync.mkdir(path)
    local ok, lfs = pcall(require, "libs/libkoreader-lfs")
    if ok and lfs then
        lfs.mkdir(path)
    else
        os.execute('mkdir -p "' .. path .. '"')
    end
end

function Sync.now() return os.time() end

local function urlencode(s)
    return (tostring(s):gsub("[^%w%-_%.~]", function(c) return string.format("%%%02X", c:byte()) end))
end

local function get(url)
    local body, code = Sync.http(url)
    if not body or code ~= 200 then
        error(string.format("HTTP %s pour %s", tostring(code), url), 0)
    end
    return body
end

local function get_json(url)
    return json().decode(get(url))
end

local function write_file(path, data)
    local f, err = io.open(path, "wb")
    if not f then error("écriture impossible : " .. tostring(err), 0) end
    f:write(data)
    f:close()
end

local function exists(path)
    local f = io.open(path, "rb")
    if f then
        local size = f:seek("end")
        f:close()
        return size and size > 500
    end
    return false
end

local function days_from_civil(y, m, d)
    if m <= 2 then y = y - 1 end
    local era = math.floor(y / 400)
    local yoe = y - era * 400
    local mp = (m + 9) % 12
    local doy = math.floor((153 * mp + 2) / 5) + d - 1
    local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
    return era * 146097 + doe - 719468
end

function Sync.iso_to_ts(s)
    local y, mo, d, h, mi, se = tostring(s or ""):match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
    if not y then return 0 end
    return days_from_civil(tonumber(y), tonumber(mo), tonumber(d)) * 86400
        + tonumber(h) * 3600 + tonumber(mi) * 60 + tonumber(se)
end

function Sync.clean_review(text, limit)
    limit = limit or 240
    local t = tostring(text or "")
    t = t:gsub("<[^>]+>", " "):gsub("[%*_`>#]+", ""):gsub("%s+", " ")
    t = t:gsub("^%s+", ""):gsub("%s+$", "")
    if #t <= limit then return t ~= "" and t or nil end
    local cut = t:sub(1, limit - 1)
    local sp = cut:match("^(.*)%s%S*$")
    cut = sp or cut
    while #cut > 0 and cut:byte(#cut) >= 0x80 and cut:byte(#cut) < 0xC0 do cut = cut:sub(1, -2) end
    return cut .. "…"
end

function Sync.stars_text(stars10)
    if not stars10 then return nil end
    local v = stars10 / 2
    if v == math.floor(v) then return tostring(math.floor(v)) end
    return (string.format("%.1f", v):gsub("%.", ","))
end

local STATUS = { reading = "reading", finished = "read", wantToRead = "toread", abandoned = "read", owned = "toread" }
local VERB = { reading = "a commencé", finished = "a terminé", wantToRead = "a ajouté à lire", abandoned = "a abandonné" }

local function short_status(s) return tostring(s or ""):match("([^#]*)$") end

-- Sérialisation Lua ---------------------------------------------------------

local function ser(v, ind)
    ind = ind or 0
    local pad = string.rep("  ", ind)
    local t = type(v)
    if t == "string" then
        return string.format("%q", v)
    elseif t == "number" then
        if v == math.floor(v) then return string.format("%d", v) end
        return string.format("%.4f", v)
    elseif t == "boolean" then
        return tostring(v)
    elseif t == "table" then
        local out = { "{\n" }
        if #v > 0 then
            for _, x in ipairs(v) do out[#out + 1] = pad .. "  " .. ser(x, ind + 1) .. ",\n" end
        else
            local keys = {}
            for k in pairs(v) do keys[#keys + 1] = k end
            table.sort(keys)
            for _, k in ipairs(keys) do
                out[#out + 1] = string.format("%s  [%q] = %s,\n", pad, k, ser(v[k], ind + 1))
            end
        end
        out[#out + 1] = pad .. "}"
        return table.concat(out)
    end
    return "nil"
end

Sync.serialize = ser

-- Identité ------------------------------------------------------------------

function Sync.resolve(handle)
    handle = tostring(handle):gsub("^@", "")
    local d = get_json(APPVIEW .. "/xrpc/com.atproto.identity.resolveHandle?handle=" .. urlencode(handle))
    if not d.did then error("identifiant introuvable : " .. handle, 0) end
    return d.did
end

function Sync.pds_of(did)
    local doc
    if did:sub(1, 8) == "did:web:" then
        doc = get_json("https://" .. did:sub(9) .. "/.well-known/did.json")
    else
        doc = get_json("https://plc.directory/" .. did)
    end
    for _, s in ipairs(doc.service or {}) do
        if s.id == "#atproto_pds" or s.type == "AtprotoPersonalDataServer" then
            return (s.serviceEndpoint:gsub("/$", ""))
        end
    end
    error("PDS introuvable pour " .. did, 0)
end

-- Publication d'un surlignage : carte Semble (network.cosmik.card, type NOTE) ---------------
-- it = { title, author, quote, note, chapter, page, datetime ("AAAA-MM-JJ hh:mm:ss"), url }
local MAX_CARD = 9500

function Sync.card_text(it)
    local parts = {}
    if it.quote and it.quote ~= "" then parts[#parts + 1] = "« " .. it.quote .. " »" end
    if it.note and it.note ~= "" then parts[#parts + 1] = it.note end
    local where = { (it.title or "?") .. ((it.author and it.author ~= "") and (" — " .. it.author) or "") }
    if it.chapter and it.chapter ~= "" then where[#where + 1] = tostring(it.chapter) end
    if it.page then where[#where + 1] = "p. " .. tostring(it.page) end
    parts[#parts + 1] = "— " .. table.concat(where, " · ")
    local t = table.concat(parts, "\n\n")
    if #t > MAX_CARD then t = t:sub(1, MAX_CARD - 3) .. "…" end
    return t
end

function Sync.card_record(it)
    local ts = os.time()
    local y, mo, d, h, mi, se = tostring(it.datetime or ""):match("^(%d+)-(%d+)-(%d+) (%d+):(%d+):(%d+)$")
    if y then ts = os.time({ year = y, month = mo, day = d, hour = h, min = mi, sec = se }) end
    local rec = {
        ["$type"] = "network.cosmik.card",
        type = "NOTE",
        content = { ["$type"] = "network.cosmik.card#noteContent", text = Sync.card_text(it) },
        createdAt = os.date("!%Y-%m-%dT%H:%M:%S.000Z", ts),
    }
    if it.url then rec.url = it.url end
    return rec
end

-- Ouvre une session avec le mot de passe d'application, puis publie les cartes données.
-- Renvoie le nombre de cartes publiées et, en cas d'échec, un message d'erreur.
-- Retrouve un enregistrement du PDS parmi une collection, via un test sur sa valeur.
local function find_record(pds, sess, collection, match)
    local H = { Authorization = "Bearer " .. sess.accessJwt }
    local cursor
    repeat
        local url = pds .. "/xrpc/com.atproto.repo.listRecords?repo=" .. urlencode(sess.did)
            .. "&collection=" .. collection .. "&limit=100" .. (cursor and ("&cursor=" .. urlencode(cursor)) or "")
        local res, c = Sync.http(url, { headers = H })
        if not res or c ~= 200 then return nil end
        local d = json().decode(res)
        for _, r in ipairs(d.records or {}) do
            if r.value and match(r.value) then return { uri = r.uri, cid = r.cid } end
        end
        cursor = d.cursor
    until not cursor
end

local function create_record(pds, sess, collection, record)
    local res, c = Sync.http(pds .. "/xrpc/com.atproto.repo.createRecord", {
        method = "POST",
        headers = { ["Content-Type"] = "application/json", Authorization = "Bearer " .. sess.accessJwt },
        body = json().encode({ repo = sess.did, collection = collection, record = record }),
    })
    if not res or c ~= 200 then return nil, c end
    local ok, d = pcall(json().decode, res)
    if ok and type(d) == "table" and d.uri then return { uri = d.uri, cid = d.cid } end
end

-- Collection Semble au nom du livre (créée une fois). colls = cache { [titre] = {uri, cid} }.
local function ensure_collection(pds, sess, title, colls)
    if colls[title] then return colls[title] end
    local found = find_record(pds, sess, "network.cosmik.collection", function(v) return v.name == title end)
    local existing = found ~= nil
    if not found then
        local now = os.date("!%Y-%m-%dT%H:%M:%S.000Z")
        found = create_record(pds, sess, "network.cosmik.collection", {
            ["$type"] = "network.cosmik.collection", name = title:sub(1, 100), accessType = "CLOSED",
            collaborators = {}, createdAt = now, updatedAt = now })
    end
    if found then
        -- une collection déjà présente sur le compte n'est pas la nôtre : on ne la supprimera jamais
        if existing then found.reused = true end
        colls[title] = found
    end
    return found
end

-- Carte « page » du livre (fiche BookHive), rangée dans la collection du livre. Les surlignages y sont
-- attachés comme notes (parentCard), comme Semble le fait pour une note sur une page web.
-- books = cache { [url] = {uri, cid} }.
local function ensure_book(pds, sess, it, books, colls)
    if books[it.url] then return books[it.url] end
    local card = find_record(pds, sess, "network.cosmik.card", function(v)
        return v.type == "URL" and v.content and v.content.url == it.url
    end)
    local fresh = not card
    if fresh then
        local now = os.date("!%Y-%m-%dT%H:%M:%S.000Z")
        local meta = { ["$type"] = "network.cosmik.card#urlMetadata", type = "book", title = it.title,
                       siteName = "BookHive", retrievedAt = now }
        if it.author and it.author ~= "" then meta.author = it.author end
        card = create_record(pds, sess, "network.cosmik.card", {
            ["$type"] = "network.cosmik.card", type = "URL", createdAt = now,
            content = { ["$type"] = "network.cosmik.card#urlContent", url = it.url, metadata = meta } })
    end
    if not card then return nil end
    -- la carte du livre est rangée dans la collection du livre (créée si besoin, lien créé si absent)
    -- reused : la carte existait déjà sur le compte avant le plugin (on ne la supprimera jamais)
    local entry = { uri = card.uri, cid = card.cid, title = it.title, reused = (not fresh) or nil }
    local col = ensure_collection(pds, sess, it.title, colls)
    if col then
        local link = find_record(pds, sess, "network.cosmik.collectionLink", function(v)
            return v.collection and v.collection.uri == col.uri and v.card and v.card.uri == card.uri
        end)
        if not link then
            local now = os.date("!%Y-%m-%dT%H:%M:%S.000Z")
            link = create_record(pds, sess, "network.cosmik.collectionLink", {
                ["$type"] = "network.cosmik.collectionLink", collection = { uri = col.uri, cid = col.cid }, card = card,
                addedBy = sess.did, addedAt = now, createdAt = now })
        end
        entry.link = link and link.uri or nil
    end
    books[it.url] = entry
    return entry
end

-- colls / books : caches modifiés ici, à enregistrer par l'appelant.
-- on_done(it, uri, rattaché) est appelé après chaque carte publiée ou mise à jour.
function Sync.publish_cards(items, on_done, colls, books)
    colls, books = colls or {}, books or {}
    local ok, err = pcall(function()
        local sess = require("shelfui/session").open()
        local pds = sess.pds
        for _, it in ipairs(items) do
            local rec = Sync.card_record(it)
            local parent
            if it.url then
                local okb, p = pcall(ensure_book, pds, sess, it, books, colls)
                if okb then parent = p end
            end
            if parent then rec.parentCard = parent end
            local endpoint, payload = "createRecord", { repo = sess.did, collection = "network.cosmik.card", record = rec }
            if it.update_uri then
                -- note ajoutée après coup, ou rattachement à la carte du livre : on met à jour la carte publiée
                endpoint = "putRecord"
                payload.rkey = it.update_uri:match("([^/]+)$")
            end
            local res, c = Sync.http(pds .. "/xrpc/com.atproto.repo." .. endpoint, {
                method = "POST",
                headers = { ["Content-Type"] = "application/json", Authorization = "Bearer " .. sess.accessJwt },
                body = json().encode(payload),
            })
            if not res or c ~= 200 then error("publication refusée (" .. tostring(c) .. ")", 0) end
            local okd, d = pcall(json().decode, res)
            if not okd or type(d) ~= "table" then d = {} end
            if on_done then on_done(it, d.uri, parent ~= nil) end
        end
    end)
    return ok, (not ok) and tostring(err) or nil
end

-- Renvoie call(méthode, données) pour écrire sur ton compte, le DID, et get(méthode, paramètres).
function Sync.session()
    local sess = require("shelfui/session").open()
    local pds = sess.pds
    return function(method, payload)
        local res, c = Sync.http(pds .. "/xrpc/com.atproto.repo." .. method, {
            method = "POST",
            headers = { ["Content-Type"] = "application/json", Authorization = "Bearer " .. sess.accessJwt },
            body = json().encode(payload),
        })
        if not res or c ~= 200 then
            error((c == 400 and tostring(res):find("InvalidSwap", 1, true)) and "InvalidSwap" or ("refusé (" .. tostring(c) .. ")"), 0)
        end
        local ok, d = pcall(json().decode, res)
        return ok and type(d) == "table" and d or {}
    end, sess.did, function(method, params)
        local q = {}
        for k, v in pairs(params) do q[#q + 1] = k .. "=" .. urlencode(v) end
        return get_json(pds .. "/xrpc/com.atproto.repo." .. method .. "?" .. table.concat(q, "&"))
    end
end

-- Supprime des cartes déjà publiées (surlignage retiré dans KOReader). uris = liste d'at:// de cartes.
-- Renvoie la liste des adresses effectivement supprimées (ou déjà absentes).
function Sync.delete_cards(uris)
    local done = {}
    local ok, err = pcall(function()
        local sess = require("shelfui/session").open()
        local pds = sess.pds
        for _, uri in ipairs(uris) do
            local repo, coll, rkey = uri:match("^at://([^/]+)/([^/]+)/([^/]+)$")
            -- garde-fou : uniquement nos propres cartes Semble
            if repo == sess.did and rkey and (coll == "network.cosmik.card" or coll == "network.cosmik.collectionLink"
                    or coll == "network.cosmik.collection") then
                local res, c = Sync.http(pds .. "/xrpc/com.atproto.repo.deleteRecord", {
                    method = "POST",
                    headers = { ["Content-Type"] = "application/json", Authorization = "Bearer " .. sess.accessJwt },
                    body = json().encode({ repo = sess.did, collection = coll, rkey = rkey }),
                })
                if res and (c == 200 or c == 400) then done[#done + 1] = uri end  -- 400 : déjà supprimée
            end
        end
    end)
    return done, (not ok) and tostring(err) or nil
end

-- Fiche d'un livre ------------------------------------------------------------

function Sync.load_detail(dir, id)
    local chunk = loadfile(dir .. "/books/" .. tostring(id) .. ".lua")
    if chunk then
        local ok, t = pcall(chunk)
        if ok and type(t) == "table" then return t end
    end
end

-- Télécharge la fiche d'un livre (BookHive), la garde sur la liseuse et récupère sa couverture.
function Sync.fetch_detail(id, dir)
    local d = get_json(BOOKHIVE .. "/xrpc/buzz.bookhive.getBook?id=" .. urlencode(id))
    local b = d.book or {}
    local genres = {}
    for i, g in ipairs(b.genres or {}) do
        if i <= 10 then genres[#genres + 1] = type(g) == "table" and (g.name or g.genre) or tostring(g) end
    end
    local reviews = {}
    for _, rv in ipairs(d.reviews or {}) do
        if #reviews < 5 and rv.review and rv.review ~= "" then
            reviews[#reviews + 1] = {
                handle = "@" .. tostring(rv.handle or "?"), rating = Sync.stars_text(rv.stars),
                text = Sync.clean_review(rv.review, 400),
            }
        end
    end
    local rating
    if b.rating then rating = (string.format("%.2f", b.rating / 1000):gsub("%.", ",")) end
    local detail = {
        title = b.title, author = b.authors, description = Sync.clean_review(b.description, 1500),
        rating = rating, ratings_count = b.ratingsCount, genres = genres, pages = b.numPages,
        publisher = b.publisher, year = b.publicationYear, language = b.language, reviews = reviews,
    }
    Sync.mkdir(dir)
    Sync.mkdir(dir .. "/books")
    Sync.mkdir(dir .. "/covers")
    if b.cover then
        local path = dir .. "/covers/" .. tostring(id) .. ".jpg"
        if not exists(path) then pcall(write_file, path, get(b.cover)) end
        if exists(path) then detail.cover_path = path end
    end
    write_file(dir .. "/books/" .. tostring(id) .. ".lua", "return " .. ser(detail) .. "\n")
    return detail
end

local function read_cache(dir)
    local chunk = loadfile(dir .. "/cache.lua")
    local ok, cache = false, nil
    if chunk then ok, cache = pcall(chunk) end
    return ok and type(cache) == "table" and cache or nil
end

-- Change quelques champs du cache, sans toucher au reste.
local function patch_cache(dir, fields)
    local cache = read_cache(dir)
    if not cache then return false end
    for key, v in pairs(fields) do cache[key] = v end
    write_file(dir .. "/cache.lua.new", "-- Généré par atreader (synchro sur la liseuse).\nreturn " .. ser(cache) .. "\n")
    return os.rename(dir .. "/cache.lua.new", dir .. "/cache.lua") and true or false
end

-- Livre du catalogue BookHive, et adresse de sa fiche publique si elle existe.
function Sync.hive_book(id)
    local b = get_json(BOOKHIVE .. "/xrpc/buzz.bookhive.getBook?id=" .. urlencode(id)).book
    if type(b) ~= "table" or type(b.title) ~= "string" or type(b.authors) ~= "string" then error("livre inconnu de BookHive", 0) end
    return b
end

local HIVE_DID = "did:plc:enu2j5xjlqsjaylv3du4myh4"
function Sync.catalog_uri(id)
    local ok, uri = pcall(function()
        return get_json(Sync.pds_of(HIVE_DID) .. "/xrpc/com.atproto.repo.getRecord?repo=" .. HIVE_DID
            .. "&collection=buzz.bookhive.catalogBook&rkey=" .. urlencode(id)).uri
    end)
    return ok and type(uri) == "string" and uri or nil
end

-- Ajoute ou retire un livre du cache, en attendant la prochaine lecture du PDS.
function Sync.cache_book(dir, book, remove)
    local cache = read_cache(dir)
    if not cache then return end
    local books = {}
    for _, b in ipairs(cache.books or {}) do if b.hiveId ~= book.hiveId then books[#books + 1] = b end end
    if not remove then books[#books + 1] = book end
    patch_cache(dir, { books = books })
end

-- Livres du compte et leur avancement, lus sur le PDS.
function Sync.read_books(pds, did)
    local recs, cursor = {}, nil
    repeat
        local url = pds .. "/xrpc/com.atproto.repo.listRecords?repo=" .. urlencode(did)
            .. "&collection=buzz.bookhive.book&limit=100" .. (cursor and ("&cursor=" .. urlencode(cursor)) or "")
        local d = get_json(url)
        for _, r in ipairs(d.records or {}) do recs[#recs + 1] = r.value end
        -- page incomplète = dernière page (le PDS renvoie parfois un curseur quand même)
        cursor = (d.records and #d.records >= 100) and d.cursor or nil
    until not cursor
    local books = {}
    for _, v in ipairs(recs) do
        local st = short_status(v.status)
        local prog = v.bookProgress and v.bookProgress.percent
        if st == "finished" then prog = 100 end
        books[#books + 1] = {
            hiveId = v.hiveId, title = v.title, author = v.authors,
            status = STATUS[st] or "toread", progress = (prog or 0) / 100,
            updated = Sync.iso_to_ts((v.bookProgress and v.bookProgress.updatedAt) or v.createdAt),
            cover_url = type(v.cover) == "string" and v.cover or nil,
        }
    end
    table.sort(books, function(a, b)
        local ra, rb = a.status == "reading" and 0 or 1, b.status == "reading" and 0 or 1
        if ra ~= rb then return ra < rb end
        return a.updated > b.updated
    end)
    return books
end

-- Remplace seulement les livres. Renvoie false si rien n'a changé.
function Sync.save_books(dir, books)
    for _, b in ipairs(books) do b.cover_url = nil end
    local cache = read_cache(dir)
    if not cache or ser(cache.books or {}) == ser(books) then return false end
    return patch_cache(dir, { books = books })
end

-- Tâche complète --------------------------------------------------------------

local function add_step(job, hooks)
    -- Exécute une tâche. Renvoie true tant qu'il en reste, "wait" si elle attend des travaux en arrière-plan.
    function job:step()
        local t = table.remove(self.queue, 1)
        if not t then return false end
        local ok, err = pcall(t.fn)
        if ok and err == "wait" then
            table.insert(self.queue, 1, t)
            if hooks.on_progress then hooks.on_progress(self.done, self.total, t.label) end
            return "wait"
        end
        self.done = self.done + 1
        if not ok then
            self.errors[#self.errors + 1] = t.label .. " : " .. tostring(err)
            if t.label == "profil" or t.label == "livres" or t.label == "activité" or t.label == "écriture" then
                self.queue = {}          -- étape indispensable : on s'arrête
                self.failed = tostring(err)
            end
        end
        if hooks.on_progress then hooks.on_progress(self.done, self.total, t.label) end
        if #self.queue == 0 and hooks.on_done then
            hooks.on_done(not self.failed, self.failed)
        end
        return #self.queue > 0
    end
end

-- hooks.on_progress(done, total, label), hooks.on_done(ok, err)
function Sync.new_job(handle, dir, hooks)
    hooks = hooks or {}
    local job = { queue = {}, done = 0, total = 0, errors = {}, handle = tostring(handle):gsub("^@", "") }
    local S = {}      -- données collectées

    local function push(label, fn)
        job.queue[#job.queue + 1] = { label = label, fn = fn }
        job.total = job.total + 1
    end

    local function fetch_file(url, dest)
        if exists(dest) then return end
        write_file(dest, get(url))
    end

    -- articles déjà enregistrés : gardés tels quels tant que les nouveaux ne sont pas prêts
    local previous = {}
    do
        local chunk = loadfile(dir .. "/cache.lua")
        local ok, t = false, nil
        if chunk then ok, t = pcall(chunk) end
        if ok and type(t) == "table" then previous = t end
    end
    S.articles, S.skip_feeds = previous.articles, previous.skip_feeds or {}
    S.recos, S.book_genres = previous.recommendations, previous.book_genres
    S.reco_key, S.reco_date = previous.reco_key, previous.reco_date

    local function finish()
        local friends, everyone = {}, {}
        for _, a in ipairs(S.friends) do
            local c = {}
            for k, v in pairs(a) do if k ~= "_status" then c[k] = v end end
            friends[#friends + 1] = c
        end
        for _, a in ipairs(S.everyone) do everyone[#everyone + 1] = a end
        local cache = {
            generated = Sync.now(), handle = job.handle, did = S.did, pds = S.pds, books = S.books,
            activity = friends, everyone = everyone,
            articles = S.articles, skip_feeds = S.skip_feeds,
            recommendations = S.recos, book_genres = S.book_genres, reco_key = S.reco_key, reco_date = S.reco_date,
        }
        write_file(dir .. "/cache.lua", "-- Généré par atreader (synchro sur la liseuse).\nreturn " .. ser(cache) .. "\n")
        if hooks.on_saved then hooks.on_saved() end
    end

    push("profil", function()
        S.did = Sync.resolve(job.handle)
        S.pds = Sync.pds_of(S.did)
        Sync.mkdir(dir)
        Sync.mkdir(dir .. "/covers")
        Sync.mkdir(dir .. "/avatars")
    end)

    push("livres", function() S.books = Sync.read_books(S.pds, S.did) end)

    push("activité", function()
        local prof = get_json(BOOKHIVE .. "/xrpc/buzz.bookhive.getProfile?did=" .. urlencode(S.did))
        local fa = prof.friendActivity or {}
        table.sort(fa, function(a, b) return (a.createdAt or "") > (b.createdAt or "") end)
        S.fa, S.friends = {}, {}
        for i = 1, math.min(#fa, MAX_FRIENDS) do
            local x = fa[i]
            S.fa[i] = x
            S.friends[i] = {
                handle = "@" .. x.userHandle, initials = x.userHandle:sub(1, 2):upper(),
                verb = VERB[short_status(x.status)] or "a ajouté", book = x.title, hiveId = x.hiveId,
                ts = Sync.iso_to_ts(x.createdAt), did = x.userDid,
                _status = short_status(x.status),
            }
        end
        local feed = get_json(BOOKHIVE .. "/xrpc/buzz.bookhive.getFeed?tab=all&limit=" .. MAX_EVERYONE).activities or {}
        S.feed, S.everyone = {}, {}
        for _, x in ipairs(feed) do
            if x.hiveId and #S.everyone < MAX_EVERYONE then
                local st = short_status(x.status)
                local item = {
                    handle = "@" .. x.userHandle, initials = x.userHandle:sub(1, 2):upper(),
                    verb = VERB[st] or "a ajouté", book = x.title, hiveId = x.hiveId,
                    ts = Sync.iso_to_ts(x.createdAt),
                }
                if st == "finished" and x.stars then item.rating = Sync.stars_text(x.stars) end
                if st == "finished" and x.review then item.review = Sync.clean_review(x.review) end
                S.everyone[#S.everyone + 1] = item
                S.feed[#S.feed + 1] = x
            end
        end

        for _, b in ipairs(S.books) do b.cover_url = nil end
        finish()          -- livres et activité s'affichent tout de suite

        local Articles = require("shelfui/articles")
        local function advance(n) job.done = job.done + n end
        local function expect(n) job.total = job.total + n end
        -- travaux en parallèle, puis enregistrement
        local function parallel(label, list, run, collect)
            if #list == 0 then return end
            expect(#list)
            local poll = Articles.pool(list, 5, 25, dir .. "/.sync_", run, function(x, r) advance(1); if collect then collect(x, r) end end)
            push(label, function() if poll() then return "wait" end finish() end)
        end

        require("shelfui/reco").schedule{
            push = push, advance = advance, expect = expect, json = json, dir = dir, books = S.books, known = S.book_genres,
            language = hooks.language or "French", fetch_file = fetch_file, now = Sync.now(),
            key = S.reco_key, date = S.reco_date, count = #(S.recos or {}), covers_ready = finish,
            save = function(list, genres, key) S.recos, S.book_genres, S.reco_key, S.reco_date = list, genres, key, Sync.now(); finish() end,
        }

        -- couvertures et photos de profil : seulement celles qui manquent
        push("couverture", function()
            local list, seen = {}, {}
            local function cover(id, url)
                if id and not seen[id] and not exists(dir .. "/covers/" .. id .. ".jpg") then
                    seen[id] = true
                    list[#list + 1] = { url = type(url) == "string" and url or nil, id = id, dest = dir .. "/covers/" .. id .. ".jpg" }
                end
            end
            for _, b in ipairs(S.books) do cover(b.hiveId) end
            for _, x in ipairs(S.fa) do cover(x.hiveId, x.cover) end
            for _, x in ipairs(S.feed) do cover(x.hiveId, x.cover) end
            pcall(function()
                local q, known = {}, {}
                for _, it in ipairs(S.friends) do
                    if not known[it.did] and #q < 25 and not exists(dir .. "/avatars/" .. it.did:gsub(":", "_") .. ".jpg") then
                        known[it.did] = true
                        q[#q + 1] = "actors=" .. urlencode(it.did)
                    end
                end
                if #q == 0 then return end
                for _, pr in ipairs(get_json(APPVIEW .. "/xrpc/app.bsky.actor.getProfiles?" .. table.concat(q, "&")).profiles or {}) do
                    if type(pr.avatar) == "string" then
                        list[#list + 1] = { url = pr.avatar, dest = dir .. "/avatars/" .. pr.did:gsub(":", "_") .. ".jpg" }
                    end
                end
            end)
            parallel("couverture", list, function(c)
                local url = c.url
                if not url then url = (get_json(BOOKHIVE .. "/xrpc/buzz.bookhive.getBook?id=" .. urlencode(c.id)).book or {}).cover end
                if type(url) == "string" then fetch_file(url, c.dest) end
                return { ok = true }
            end)
            -- notes et critiques de tes abonnés : une requête par livre terminé
            local reviews, done = {}, {}
            for i, it in ipairs(S.friends) do
                if it._status == "finished" and not done[it.hiveId .. it.did] then
                    done[it.hiveId .. it.did] = true
                    reviews[#reviews + 1] = i
                end
            end
            parallel("avis", reviews, function(i)
                local it = S.friends[i]
                for _, rv in ipairs(get_json(BOOKHIVE .. "/xrpc/buzz.bookhive.getBook?id=" .. urlencode(it.hiveId)).reviews or {}) do
                    if rv.did == it.did then
                        return { rating = Sync.stars_text(rv.stars), review = Sync.clean_review(rv.review) }
                    end
                end
            end, function(i, r)
                if r then S.friends[i].rating, S.friends[i].review = r.rating, r.review end
            end)
            Articles.schedule{
                push = push, json = json, mkdir = Sync.mkdir, dir = dir, did = S.did, pds = S.pds, pds_of = Sync.pds_of,
                iso_to_ts = Sync.iso_to_ts, now = Sync.now(), previous = S.articles, skip_feeds = S.skip_feeds,
                advance = advance, expect = expect,
                save = function(list, skip) S.articles, S.skip_feeds = list, skip; finish() end,
            }
        end)
    end)

    add_step(job, hooks)
    return job
end

-- Liste des articles seule, en arrière-plan. hooks.on_saved(complet) : complet si au moins la moitié des flux a répondu.
function Sync.new_articles_job(dir, hooks)
    local cache = read_cache(dir)
    if not (cache and cache.did and cache.pds) then return nil end
    local job = { queue = {}, done = 0, total = 0, errors = {} }
    require("shelfui/articles").schedule{
        push = function(label, fn) job.queue[#job.queue + 1] = { label = label, fn = fn } end,
        advance = function() end, expect = function() end, json = json, mkdir = Sync.mkdir, dir = dir, tmp = "/.auto_",
        did = cache.did, pds = cache.pds, pds_of = Sync.pds_of, iso_to_ts = Sync.iso_to_ts, now = Sync.now(),
        previous = cache.articles, skip_feeds = cache.skip_feeds or {},
        cancelled = function() return job.cancelled end,
        save = function(list, skip, complete)
            if patch_cache(dir, { articles = list, skip_feeds = skip }) then hooks.on_saved(complete) end
        end,
        save_early = function(list)
            if patch_cache(dir, { articles = list }) then hooks.on_saved(nil) end
        end,
    }
    add_step(job, hooks)
    return job
end

-- Recommandations seules, à l'ouverture d'atreader. Renvoie nil s'il n'y a rien à recalculer.
function Sync.new_reco_job(dir, hooks)
    local cache = read_cache(dir)
    if not cache or #(cache.books or {}) == 0 then return nil end
    local job = { queue = {}, done = 0, total = 0, errors = {} }
    require("shelfui/reco").schedule{
        push = function(label, fn) job.queue[#job.queue + 1] = { label = label, fn = fn } end,
        advance = function() end, expect = function() end, json = json, dir = dir, books = cache.books, known = cache.book_genres,
        language = hooks.language or "French", now = Sync.now(), key = cache.reco_key, date = cache.reco_date,
        count = #(cache.recommendations or {}), covers_ready = hooks.on_saved,
        fetch_file = function(url, dest) if not exists(dest) then write_file(dest, get(url)) end end,
        save = function(list, genres, key)
            patch_cache(dir, { recommendations = list, book_genres = genres, reco_key = key, reco_date = Sync.now() })
            hooks.on_saved()
        end,
    }
    if #job.queue == 0 then return nil end
    add_step(job, hooks)
    return job
end

return Sync
