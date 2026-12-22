-- Marque-pages Margin (margin.at) : enregistre l'article ouvert, avec un commentaire facultatif.
-- Un record public at.margin.note (motivation « bookmarking ») sur ton compte, écrit seulement quand tu le demandes.

local Settings = require("shelfui/settings")

local Margin = {}

local COLLECTION = "at.margin.note"
local MAX_COMMENT = 9000

function Margin.ready()
    return require("shelfui/session").ready()
end

-- Ce qu'on a enregistré pour cette adresse : { uri, comment, created } ou nil.
function Margin.saved(url) return url and Settings.get("margin_saved", {})[url] or nil end

local function remember(url, entry)
    local t = Settings.get("margin_saved", {})
    t[url] = entry
    Settings.set("margin_saved", t)
end

local function clean(comment)
    comment = tostring(comment or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if #comment > MAX_COMMENT then
        comment = comment:sub(1, MAX_COMMENT)
        while #comment > 0 and comment:byte(#comment) >= 0x80 and comment:byte(#comment) < 0xC0 do comment = comment:sub(1, -2) end
        if #comment > 0 and comment:byte(#comment) >= 0xC0 then comment = comment:sub(1, -2) end
    end
    return comment
end

function Margin.record(article, comment, created)
    local now = os.date("!%Y-%m-%dT%H:%M:%SZ")
    local rec = {
        ["$type"] = COLLECTION,
        motivation = "bookmarking",
        target = {
            source = article.url,
            sourceHash = require("ffi/sha2").sha256((article.url:gsub("^%a[%w+.-]*://", ""))),
            title = article.title and article.title ~= "" and article.title:sub(1, 480) or nil,
        },
        createdAt = created or now,
    }
    if created then rec.modifiedAt = now end
    comment = clean(comment)
    if comment ~= "" then rec.body = { value = comment, format = "text/plain" } end
    return rec
end

-- Enregistre l'article, ou change le commentaire. L'action est notée tout de suite avec sa date ; elle part
-- maintenant si on est en ligne, sinon au retour du réseau. Renvoie "sent" ou "waiting".
local function run()
    local Outbox = require("shelfui/outbox")
    if not require("shelfui/progress").online() then return "waiting" end
    return Outbox.flush_now() and "waiting" or "sent"
end

function Margin.save(article, comment)
    local Outbox = require("shelfui/outbox")
    local prev = Margin.saved(article.url)
    local rec = Margin.record(article, comment, prev and prev.created)
    local rkey = prev and (prev.rkey or prev.uri:match("([^/]+)$")) or Outbox.tid()
    Outbox.add{ kind = "margin_save", key = "margin:" .. article.url, rkey = rkey, record = rec }
    remember(article.url, { rkey = rkey, comment = rec.body and rec.body.value or "", created = rec.createdAt })
    return run()
end

function Margin.remove(url)
    local prev = Margin.saved(url)
    if not prev then return "sent" end
    local rkey = prev.rkey or prev.uri:match("([^/]+)$")
    -- même s'il n'est peut-être jamais parti : supprimer un record absent ne fait rien
    require("shelfui/outbox").add{ kind = "margin_remove", key = "margin:" .. url, rkey = rkey }
    remember(url, nil)
    return run()
end

return Margin
