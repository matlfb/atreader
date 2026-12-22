-- Données factices du prototype.
-- Plus tard, chaque fonction sera remplacée par une source réelle
-- (PDS atproto, BookHive, standard.site), avec un cache sur la liseuse.
-- `tone` est le gris de la couverture factice : une vraie image la remplacera.

local tr = require("shelfui/i18n").tr

local Data = { is_sample = true }

-- Cache écrit par shelfui_sync/sync.py (sur le Mac) : <koreader>/shelfui/cache.lua + covers/.
local cache_dir
do
    local ok, DataStorage = pcall(require, "datastorage")
    if ok and DataStorage and DataStorage.getDataDir then
        cache_dir = DataStorage:getDataDir() .. "/shelfui"
    else
        cache_dir = os.getenv("SHELFUI_DIR") or "shelfui_cache"
    end
end

local function exists(path)
    local fh = io.open(path, "rb")
    if fh then fh:close() return true end
    return false
end

Data.cache_dir = cache_dir

local cache
function Data.reload_cache()
    cache = nil
    local chunk = loadfile(cache_dir .. "/cache.lua")
    if chunk then
        local ok, t = pcall(chunk)
        if ok and type(t) == "table" then cache = t end
    end
    return cache
end
Data.reload_cache()

function Data.cache_info()
    return cache
end

local function cover_path(hive_id)
    if not hive_id then return nil end
    local path = cache_dir .. "/covers/" .. hive_id .. ".jpg"
    return exists(path) and path or nil
end

local function avatar_path(did)
    if not did then return nil end
    local path = cache_dir .. "/avatars/" .. did:gsub(":", "_") .. ".jpg"
    return exists(path) and path or nil
end

function Data.relative(ts)
    return Data._relative(ts)
end

local function relative(ts)
    local d = os.time() - (ts or 0)
    if d < 3600 then return string.format(tr("il y a %d min"), math.max(1, math.floor(d / 60))) end
    if d < 86400 then return string.format(tr("il y a %d h"), math.floor(d / 3600)) end
    local days = math.floor(d / 86400)
    if days == 1 then return tr("hier") end
    if days < 30 then return string.format(tr("il y a %d jours"), days) end
    local months = math.floor(days / 30)
    return months == 1 and tr("il y a 1 mois") or string.format(tr("il y a %d mois"), months)
end

Data._relative = relative

local sample_books, sample_activity, sample_articles
-- Les données d'exemple ne servent qu'aux tests : sur une liseuse, une liste vide reste vide.
local on_device = pcall(require, "datastorage")

function Data.get_books()
    if cache and cache.books and #cache.books > 0 then
        Data.is_sample = false
        local out = {}
        for i, b in ipairs(require("shelfui/outbox").overlay_books(cache.books)) do
            out[i] = {
                id = b.hiveId or i, title = b.title or "?", author = b.author or "",
                progress = b.progress or 0, status = b.status or "toread", updated = b.updated,
                tone = 0x77, cover = cover_path(b.hiveId),
            }
        end
        return out
    end
    return on_device and {} or sample_books()
end

-- Recommandations calculées à la dernière actualisation, sans les livres ajoutés depuis.
function Data.get_recommendations()
    local out, mine = {}, {}
    for _, b in ipairs(cache and cache.books or {}) do if b.hiveId then mine[b.hiveId] = true end end
    for _, r in ipairs(cache and cache.recommendations or {}) do
        if not mine[r.hiveId] then
            out[#out + 1] = { id = r.hiveId, title = r.title or "?", author = r.author or "", progress = 0, status = "reco",
                              tone = 0x77, cover = cover_path(r.hiveId) }
        end
    end
    return out
end

local function map_activity(list)
    local out = {}
    for i, a in ipairs(list) do
        out[i] = {
            handle = a.handle, initials = a.initials, verb = tr(a.verb), book = a.book,
            rating = a.rating, review = a.review, when = relative(a.ts),
            cover = cover_path(a.hiveId), avatar = avatar_path(a.did), hiveId = a.hiveId,
        }
    end
    return out
end

-- Activité des personnes que tu suis.
function Data.get_activity()
    if cache and cache.activity and #cache.activity > 0 then
        return map_activity(cache.activity)
    end
    return on_device and {} or sample_activity()
end

-- Activité publique de tout le monde sur BookHive.
function Data.get_everyone()
    if cache and cache.everyone and #cache.everyone > 0 then
        return map_activity(cache.everyone)
    end
    return on_device and {} or sample_activity()
end

sample_books = function()
    return {
        { id = 1, title = "Dune", author = "Frank Herbert", progress = 0.62, status = "reading", tone = 0x55 },
        { id = 2, title = "La Horde du Contrevent", author = "Alain Damasio", progress = 0.18, status = "reading", tone = 0x77 },
        { id = 3, title = "Les Vagues", author = "Virginia Woolf", progress = 0.40, status = "reading", tone = 0x44 },
        { id = 4, title = "Solaris", author = "Stanislaw Lem", progress = 0.05, status = "reading", tone = 0x88 },
        { id = 5, title = "Piranesi", author = "Susanna Clarke", progress = 1, status = "read", tone = 0x66 },
        { id = 6, title = "Les Furtifs", author = "Alain Damasio", progress = 0, status = "toread", tone = 0x99 },
        { id = 7, title = "Autoportrait", author = "Édouard Levé", progress = 0, status = "toread", tone = 0x77 },
        { id = 8, title = "Les Années", author = "Annie Ernaux", progress = 1, status = "read", tone = 0x55 },
        { id = 9, title = "Ubik", author = "Philip K. Dick", progress = 0, status = "toread", tone = 0x88 },
    }
end

sample_activity = function()
    return {
        { handle = "@alice", initials = "AL", verb = "a terminé", book = "Piranesi", rating = "5/5",
          review = "Un livre qui se déplie lentement, et dont on ne sort pas tout à fait le même.", when = "il y a 2 h" },
        { handle = "@marc", initials = "MA", verb = "a commencé", book = "Les Furtifs", when = "hier" },
        { handle = "@jo", initials = "JO", verb = "a noté", book = "Solaris", rating = "4/5",
          review = "L'océan comme personnage, et l'impossibilité de se comprendre en toile de fond.", when = "hier" },
        { handle = "@sophie", initials = "SO", verb = "en est à 40 %", book = "Les Vagues", when = "il y a 2 jours" },
        { handle = "@theo", initials = "TH", verb = "a ajouté à lire", book = "Autoportrait", when = "il y a 3 jours" },
        { handle = "@lea", initials = "LE", verb = "a terminé", book = "Les Années", rating = "5/5",
          review = "Ernaux écrit « nous » sans jamais effacer « je ». Magistral.", when = "il y a 4 jours" },
    }
end

Data.get_articles = function()
    if cache and cache.articles and #cache.articles > 0 then
        local out = {}
        for _, a in ipairs(cache.articles) do
            local thumb
            if a.thumb then
                local path = Data.cache_dir .. "/articles/" .. a.thumb
                local f = io.open(path, "rb")
                if f then f:close() thumb = path end
            end
            out[#out + 1] = {
                source = a.source, pub = a.pub or "", title = a.title or "", excerpt = a.excerpt or "",
                meta = a.minutes and (a.minutes .. " min") or Data.relative(a.ts or 0),
                id = a.file,
                file = a.file and (Data.cache_dir .. "/articles/" .. a.file) or nil,
                tone = 0x99, thumb = thumb, thumb_url = a.thumb_url, url = a.url, ts = a.ts,
            }
        end
        return out
    end
    if cache or on_device then return {} end          -- compte synchronisé, mais pas encore d'article
    return {
        { source = "pckt", pub = "Carnets de Léa", title = "Lire lentement sur une liseuse", tone = 0x66,
          excerpt = "Ce que change une liseuse quand on arrête de chercher à lire plus vite, et pourquoi ça fait du bien.",
          meta = "6 min" },
        { source = "leaflet", pub = "Marginalia", title = "Annoter sans abîmer : petit guide", tone = 0x99,
          excerpt = "Surligner, noter en marge, relire ses notes : une méthode simple pour que les livres restent vivants.",
          meta = "5 min" },
        { source = "offprint", pub = "Lisières", title = "Notes sur la typographie e-ink", tone = 0x88,
          excerpt = "Hinting, gris et rafraîchissement : quelques observations sur ce qui rend un texte confortable.",
          meta = "11 min" },
        { source = "pckt", pub = "Zéro virgule", title = "Pourquoi je relis mes classiques", tone = 0x55,
          excerpt = "Relire n'est pas revenir en arrière : un livre qu'on a déjà lu ne dit jamais la même chose.",
          meta = "4 min" },
        { source = "leaflet", pub = "Marginalia", title = "Le carnet de lecture, version atproto", tone = 0x77,
          excerpt = "Et si nos lectures vivaient chez nous, sur notre propre serveur, lisibles par les outils qu'on choisit ?",
          meta = "7 min" },
        { source = "offprint", pub = "Lisières", title = "Un PDS à la maison, un an après", tone = 0x66,
          excerpt = "Retour d'expérience sur l'auto-hébergement de ses données, avec ce qui a marché et ce qui a lâché.",
          meta = "9 min" },
    }
end

return Data
