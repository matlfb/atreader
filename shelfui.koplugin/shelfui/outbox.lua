-- File d'attente : ce que tu fais sans Wi-Fi part vers ton PDS dès que le réseau revient, avec la date à laquelle
-- tu l'as fait. Marque-pages Margin, progression de lecture, surlignages Semble.
-- Chaque marque-page reçoit son identifiant dès le départ : un envoi répété ne crée jamais de doublon.

local Settings = require("shelfui/settings")

local Outbox = {}

local EVERY = 60          -- secondes entre deux essais, seulement s'il reste quelque chose à envoyer
local MARGIN, BOOK = "at.margin.note", "buzz.bookhive.book"

function Outbox.iso(ts) return os.date("!%Y-%m-%dT%H:%M:%SZ", ts or os.time()) end

-- Identifiant de record atproto (TID) : date en microsecondes + un nombre au hasard, en base 32.
local seq = 0
function Outbox.tid(ts)
    local ffi = require("ffi")
    seq = (seq + 1) % 1000
    local n = (ffi.new("uint64_t", ts or os.time()) * 1000000ULL + seq * 1000 + math.random(0, 999)) * 1024ULL + math.random(0, 1023)
    local chars, out = "234567abcdefghijklmnopqrstuvwxyz", {}
    for i = 13, 1, -1 do
        local d = tonumber(n % 32ULL) + 1
        out[i] = chars:sub(d, d)
        n = n / 32ULL
    end
    return table.concat(out)
end

local function list() return Settings.get("outbox", {}) end
function Outbox.count() return #list() end

-- Ajoute une action ; elle remplace celle du même objet qui n'est pas encore partie.
function Outbox.add(item)
    local l = list()
    for i = #l, 1, -1 do if l[i].key == item.key then table.remove(l, i) end end
    item.id = Outbox.tid()
    l[#l + 1] = item
    Settings.set("outbox", l)
    Outbox.watch()
    return item.id
end

function Outbox.drop(key)
    local l = list()
    for i = #l, 1, -1 do if l[i].key == key then table.remove(l, i) end end
    Settings.set("outbox", l)
end

-- Fiche d'un livre sur ton compte, ou nil.
local function find_book(did, get, hive_id)
    local cursor
    repeat
        local r = get("listRecords", { repo = did, collection = BOOK, limit = 100, cursor = cursor })
        for _, rec in ipairs(r.records or {}) do if rec.value.hiveId == hive_id then return rec end end
        cursor = r.records and #r.records >= 100 and r.cursor or nil
    until not cursor
end

-- Progression : on relit la fiche du livre sur le PDS et on n'y change que l'avancement, si rien de plus récent
-- n'y est déjà. swapRecord : refusé si la fiche a changé entre-temps (on réessaiera).
local function send_progress(call, did, get, it)
    local found = find_book(did, get, it.hiveId)
    if not found then return end
    local v, Sync = found.value, require("shelfui/sync")
    local old = type(v.bookProgress) == "table" and v.bookProgress or {}
    if Sync.iso_to_ts(old.updatedAt) >= it.at then return end
    if old.percent == it.percent then return end          -- rien de nouveau : pas d'écriture inutile
    local when = Outbox.iso(it.at):gsub("Z$", ".000Z")
    local p = { percent = it.percent, updatedAt = when }
    if type(old.totalPages) == "number" and old.totalPages > 0 then
        p.totalPages = old.totalPages
        p.currentPage = math.max(1, math.floor(old.totalPages * it.percent / 100 + 0.5))
    end
    v.bookProgress = p
    local st = tostring(v.status or ""):match("([^#]*)$")
    if it.percent >= 100 and st ~= "finished" and st ~= "abandoned" then
        v.status, v.finishedAt = "buzz.bookhive.defs#finished", when
    elseif st == "wantToRead" or st == "" then
        v.status = "buzz.bookhive.defs#reading"
        if v.startedAt == nil then v.startedAt = when end
    end
    call("putRecord", { repo = did, collection = BOOK, rkey = found.uri:match("([^/]+)$"), record = v, swapRecord = found.cid })
end

-- « À lire » : même fiche que celle créée par BookHive (titre, auteurs et identifiants viennent de son catalogue).
local function send_book_add(call, did, get, it)
    if find_book(did, get, it.hiveId) then return end
    local Sync = require("shelfui/sync")
    local b = Sync.hive_book(it.hiveId)
    local ids = { hiveId = it.hiveId }
    for _, k in ipairs({ "isbn10", "isbn13", "goodreadsId" }) do
        local v = type(b.identifiers) == "table" and b.identifiers[k]
        if type(v) == "string" and v ~= "" then ids[k] = v end
    end
    call("putRecord", { repo = did, collection = BOOK, rkey = it.rkey, record = {
        ["$type"] = BOOK, title = b.title, authors = b.authors, hiveId = it.hiveId, identifiers = ids,
        status = "buzz.bookhive.defs#wantToRead", createdAt = (Outbox.iso(it.at):gsub("Z$", ".000Z")),
        hiveBookUri = Sync.catalog_uri(it.hiveId),
    } })
end

-- Retire un livre « à lire ». Jamais un livre commencé, noté ou commenté entre-temps.
local function send_book_remove(call, did, get, it)
    local rec = find_book(did, get, it.hiveId)
    if not rec then return end
    local v = rec.value
    if not tostring(v.status or ""):match("#wantToRead$") or type(v.stars) == "number"
        or (type(v.review) == "string" and v.review ~= "") or type(v.bookProgress) == "table" then return end
    call("deleteRecord", { repo = did, collection = BOOK, rkey = rec.uri:match("([^/]+)$"), swapRecord = rec.cid })
end

-- Envoie une liste d'actions. Renvoie { sent = { id = true }, dropped = { id = erreur }, semble = résultats }.
-- S'arrête à la première erreur de réseau : le reste attendra.
function Outbox.send(items)
    local Sync = require("shelfui/sync")
    local out = { sent = {}, dropped = {} }
    local ok, err = pcall(function()
        local call, did, get = Sync.session()
        for _, it in ipairs(items) do
            local good, e = pcall(function()
                if it.kind == "margin_save" then
                    call("putRecord", { repo = did, collection = MARGIN, rkey = it.rkey, record = it.record })
                elseif it.kind == "margin_remove" then
                    call("deleteRecord", { repo = did, collection = MARGIN, rkey = it.rkey })
                elseif it.kind == "progress" then
                    send_progress(call, did, get, it)
                elseif it.kind == "book_add" then
                    send_book_add(call, did, get, it)
                elseif it.kind == "book_remove" then
                    send_book_remove(call, did, get, it)
                elseif it.kind == "semble" then
                    local H = require("shelfui/highlights")
                    out.semble = out.semble or {}
                    local done, failed = H.send_items(it.items)
                    out.semble[#out.semble + 1] = done
                    if failed then error(failed, 0) end
                end
            end)
            if good then out.sent[it.id] = true
            elseif tostring(e):find("refusé (400)", 1, true) and not tostring(e):find("InvalidSwap", 1, true) then
                out.dropped[it.id] = tostring(e)          -- le PDS n'en voudra jamais : inutile d'insister
            else out.error = tostring(e) end
        end
    end)
    if not ok then out.error = tostring(err) end
    return out
end

local function apply(r)
    local l, left = list(), {}
    for _, it in ipairs(l) do
        if r.dropped[it.id] then require("shelfui/highlights").log("abandonné : " .. it.kind .. " " .. r.dropped[it.id])
        elseif not r.sent[it.id] then left[#left + 1] = it end
    end
    Settings.set("outbox", left)
    for _, s in ipairs(r.semble or {}) do require("shelfui/highlights").merge(s) end
end

local function ready() return require("shelfui/session").ready() end

-- Livres ajoutés ou retirés de ta liste, pas encore envoyés : appliqués à la liste lue sur le PDS.
function Outbox.overlay_books(books)
    local out, gone, have = {}, {}, {}
    for _, it in ipairs(list()) do if it.kind == "book_remove" then gone[it.hiveId] = true end end
    for _, b in ipairs(books) do
        have[b.hiveId or ""] = true
        if not (gone[b.hiveId or ""] and b.status == "toread") then out[#out + 1] = b end
    end
    for _, it in ipairs(list()) do
        if it.kind == "book_add" and not have[it.hiveId] then
            out[#out + 1] = { hiveId = it.hiveId, title = it.title, author = it.author, status = "toread", progress = 0, updated = it.at }
        end
    end
    return out
end

-- Tout de suite, en attendant la réponse (action demandée à l'écran). Renvoie l'erreur s'il y en a une.
function Outbox.flush_now()
    if not ready() or Outbox.busy then return "occupé" end
    local r = Outbox.send(list())
    apply(r)
    return r.error
end

-- En arrière-plan, sans figer l'écran.
function Outbox.flush()
    if not ready() or Outbox.busy or #list() == 0 or not require("shelfui/progress").online() then return end
    Outbox.busy = true
    local UIManager = require("ui/uimanager")
    local poll = require("shelfui/articles").pool({ list() }, 1, 60, require("shelfui/data").cache_dir .. "/.outbox_",
        function(items) return Outbox.send(items) end,
        function(_, r)
            Outbox.busy = false
            if r then apply(r) end
        end)
    local function tick() if poll() then UIManager:scheduleIn(0.5, tick) end end
    tick()
end

-- La Kindle retrouve le Wi-Fi sans toujours prévenir KOReader : on vérifie chaque minute, tant qu'il reste à envoyer.
local watching = false
function Outbox.watch()
    if watching or #list() == 0 then return end
    watching = true
    local UIManager = require("ui/uimanager")
    local function check()
        watching = false
        pcall(Outbox.flush)
        Outbox.watch()
    end
    UIManager:scheduleIn(EVERY, check)
end

-- Le réseau vient de revenir, ou la liseuse de se réveiller.
function Outbox.network_back()
    require("ui/uimanager"):scheduleIn(5, function() pcall(require("shelfui/session").maintain) end)
    if #list() == 0 then return end
    require("ui/uimanager"):scheduleIn(3, function() pcall(Outbox.flush); Outbox.watch() end)
end

return Outbox
