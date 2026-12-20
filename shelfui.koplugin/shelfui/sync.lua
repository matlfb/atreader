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

-- Connexion avec un mot de passe d'application : sert à vérifier le compte (aucun jeton conservé).
function Sync.login(handle, password)
    local ok, res = pcall(function()
        local did = Sync.resolve(handle)
        local pds = Sync.pds_of(did)
        local body, code = Sync.http(pds .. "/xrpc/com.atproto.server.createSession", {
            method = "POST",
            headers = { ["Content-Type"] = "application/json" },
            body = json().encode({ identifier = tostring(handle):gsub("^@", ""), password = password }),
        })
        if not body then error(tostring(code), 0) end
        return code
    end)
    if not ok then return false, tostring(res) end
    return res == 200, "HTTP " .. tostring(res)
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
function Sync.publish_cards(handle, password, items, on_done, colls, books)
    colls, books = colls or {}, books or {}
    local ok, err = pcall(function()
        handle = tostring(handle):gsub("^@", "")
        local did = Sync.resolve(handle)
        local pds = Sync.pds_of(did)
        local body, code = Sync.http(pds .. "/xrpc/com.atproto.server.createSession", {
            method = "POST", headers = { ["Content-Type"] = "application/json" },
            body = json().encode({ identifier = handle, password = password }),
        })
        if not body or code ~= 200 then error("connexion refusée (" .. tostring(code) .. ")", 0) end
        local sess = json().decode(body)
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

-- Supprime des cartes déjà publiées (surlignage retiré dans KOReader). uris = liste d'at:// de cartes.
-- Renvoie la liste des adresses effectivement supprimées (ou déjà absentes).
function Sync.delete_cards(handle, password, uris)
    local done = {}
    local ok, err = pcall(function()
        handle = tostring(handle):gsub("^@", "")
        local did = Sync.resolve(handle)
        local pds = Sync.pds_of(did)
        local body, code = Sync.http(pds .. "/xrpc/com.atproto.server.createSession", {
            method = "POST", headers = { ["Content-Type"] = "application/json" },
            body = json().encode({ identifier = handle, password = password }),
        })
        if not body or code ~= 200 then error("connexion refusée (" .. tostring(code) .. ")", 0) end
        local sess = json().decode(body)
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

-- Tâche complète --------------------------------------------------------------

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

    local function finish()
        local friends, everyone = {}, {}
        for _, a in ipairs(S.friends) do friends[#friends + 1] = a end
        for _, a in ipairs(S.everyone) do everyone[#everyone + 1] = a end
        local cache = {
            generated = Sync.now(), handle = job.handle, books = S.books,
            activity = friends, everyone = everyone,
        }
        write_file(dir .. "/cache.lua", "-- Généré par l'étagère (synchro sur la liseuse).\nreturn " .. ser(cache) .. "\n")
    end

    push("profil", function()
        S.did = Sync.resolve(job.handle)
        S.pds = Sync.pds_of(S.did)
        Sync.mkdir(dir)
        Sync.mkdir(dir .. "/covers")
        Sync.mkdir(dir .. "/avatars")
    end)

    push("livres", function()
        local recs, cursor = {}, nil
        repeat
            local url = S.pds .. "/xrpc/com.atproto.repo.listRecords?repo=" .. urlencode(S.did)
                .. "&collection=buzz.bookhive.book&limit=100" .. (cursor and ("&cursor=" .. urlencode(cursor)) or "")
            local d = get_json(url)
            for _, r in ipairs(d.records or {}) do recs[#recs + 1] = r.value end
            -- page incomplète = dernière page (le PDS renvoie parfois un curseur quand même)
            cursor = (d.records and #d.records >= 100) and d.cursor or nil
        until not cursor
        S.books = {}
        for _, v in ipairs(recs) do
            local st = short_status(v.status)
            local prog = v.bookProgress and v.bookProgress.percent
            if st == "finished" then prog = 100 end
            S.books[#S.books + 1] = {
                hiveId = v.hiveId, title = v.title, author = v.authors,
                status = STATUS[st] or "toread", progress = (prog or 0) / 100,
                updated = Sync.iso_to_ts((v.bookProgress and v.bookProgress.updatedAt) or v.createdAt),
                cover_url = type(v.cover) == "string" and v.cover or nil,
            }
        end
        table.sort(S.books, function(a, b)
            local ra, rb = a.status == "reading" and 0 or 1, b.status == "reading" and 0 or 1
            if ra ~= rb then return ra < rb end
            return a.updated > b.updated
        end)
    end)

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

        -- notes et critiques de tes abonnés : une requête par livre terminé
        local seen = {}
        for i, it in ipairs(S.friends) do
            if it._status == "finished" and not seen[it.hiveId .. it.did] then
                seen[it.hiveId .. it.did] = true
                push("avis", function()
                    local b = get_json(BOOKHIVE .. "/xrpc/buzz.bookhive.getBook?id=" .. urlencode(it.hiveId))
                    for _, rv in ipairs(b.reviews or {}) do
                        if rv.did == it.did then
                            it.rating = Sync.stars_text(rv.stars)
                            it.review = Sync.clean_review(rv.review)
                            break
                        end
                    end
                end)
            end
        end

        -- couvertures et photos de profil
        local covers = {}
        for _, b in ipairs(S.books) do covers[b.hiveId] = b.cover_url or false end
        for _, x in ipairs(S.fa) do covers[x.hiveId] = x.cover end
        for _, x in ipairs(S.feed) do covers[x.hiveId] = x.cover end
        for hid, url in pairs(covers) do
            push("couverture", function()
                if not url then
                    local b = get_json(BOOKHIVE .. "/xrpc/buzz.bookhive.getBook?id=" .. urlencode(hid)).book or {}
                    url = b.cover
                end
                if url then fetch_file(url, dir .. "/covers/" .. hid .. ".jpg") end
            end)
        end
        local dids, seen_did = {}, {}
        for _, it in ipairs(S.friends) do
            if not seen_did[it.did] then seen_did[it.did] = true; dids[#dids + 1] = it.did end
        end
        for i = 1, #dids, 25 do
            push("photos", function()
                local q = {}
                for j = i, math.min(i + 24, #dids) do q[#q + 1] = "actors=" .. urlencode(dids[j]) end
                local d = get_json(APPVIEW .. "/xrpc/app.bsky.actor.getProfiles?" .. table.concat(q, "&"))
                for _, pr in ipairs(d.profiles or {}) do
                    if pr.avatar then
                        pcall(fetch_file, pr.avatar, dir .. "/avatars/" .. pr.did:gsub(":", "_") .. ".jpg")
                    end
                end
            end)
        end
        push("écriture", function()
            for _, it in ipairs(S.friends) do it._status = nil end
            for _, b in ipairs(S.books) do b.cover_url = nil end
            finish()
        end)
    end)

    -- Exécute une tâche. Renvoie true tant qu'il en reste.
    function job:step()
        local t = table.remove(self.queue, 1)
        if not t then return false end
        self.done = self.done + 1
        local ok, err = pcall(t.fn)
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

    return job
end

return Sync
