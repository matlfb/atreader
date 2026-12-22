-- Bibliothèque locale : les livres présents sur la liseuse, sans compte ni connexion.
-- Avancement : celui que KOReader enregistre. Titres et couvertures : lus dans les fichiers, en arrière-plan,
-- quelques-uns à chaque ouverture, puis gardés (shelfui/local.lua et shelfui/covers).

local Settings = require("shelfui/settings")

local Library = {}

local PER_SESSION = 40          -- livres examinés à chaque ouverture, au plus
local COVER_W = 300
-- du plus au moins agréable à lire dans KOReader ; les autres fichiers (txt, html, kfx…) ne sont pas listés
local RANK = { epub = 1, kepub = 1, azw3 = 2, mobi = 3, azw = 3, fb2 = 3, pdf = 4, cbz = 4, djvu = 5, prc = 5 }

local function lfs()
    local ok, l = pcall(require, "libs/libkoreader-lfs")
    return ok and l and l.dir and l or nil
end

-- Tous les fichiers de livres : { path, name, mtime }. Renvoie nil si on ne peut pas lire les dossiers.
function Library.files()
    local fs = lfs()
    if not fs then return nil end
    local out, seen = {}, {}
    local function scan(dir, depth)
        if seen[dir] or depth > 4 or #out >= 3000 or dir:match("/koreader$") or dir:match("/dictionaries$") then return end
        seen[dir] = true
        pcall(function()
            for name in fs.dir(dir) do
                if name:sub(1, 1) ~= "." and not name:find("%.sdr$") then
                    local path = dir .. "/" .. name
                    local attr = fs.attributes(path)
                    if attr and attr.mode == "directory" then scan(path, depth + 1)
                    elseif attr and attr.mode == "file" then
                        local ext = (name:match("%.(%w+)$") or ""):lower()
                        if ext ~= "" then out[#out + 1] = { path = path, name = name, ext = ext, mtime = attr.modification or 0 } end
                    end
                end
            end
        end)
    end
    for _, root in ipairs(Settings.book_roots()) do scan((root:gsub("/+$", "")), 0) end
    return out
end

-- KOReader sait-il l'ouvrir ? (certains .azw3 récents, par exemple, non)
local provider = {}
function Library.can_open(path, ext)
    if provider[ext] == nil then
        local ok, Registry = pcall(require, "document/documentregistry")
        provider[ext] = not (ok and Registry.hasProvider) or Registry:hasProvider(path) and true or false
    end
    return provider[ext]
end

local function stem(name) return (name:gsub("%.%w+$", ""):gsub("%.kepub$", "")) end

-- Titre lisible à partir du nom de fichier, en attendant celui du livre : « Titre - Auteur », sans identifiants.
function Library.guess(name)
    local s = stem(name):gsub("_[A-Z0-9]+$", ""):gsub("%s*%([^()]*[Ll]ibrary[^()]*%)", ""):gsub("_", " "):gsub("%s+", " ")
    local title, author = s:match("^(.-)%s+%-%s+([^%-]+)$")
    if title and #title > 2 then return title, author end
    return s, ""
end

local function cache_file() return require("shelfui/data").cache_dir .. "/local.lua" end
local meta
local function load_meta()
    if meta then return meta end
    local chunk = loadfile(cache_file())
    local ok, t = false, nil
    if chunk then ok, t = pcall(chunk) end
    meta = ok and type(t) == "table" and t or {}
    return meta
end

local function save_meta()
    local f = io.open(cache_file() .. ".new", "wb")
    if not f then return end
    f:write("return ", require("shelfui/sync").serialize(meta), "\n")
    f:close()
    os.rename(cache_file() .. ".new", cache_file())
end

local function cover_file(path) return "local_" .. require("ffi/sha2").sha1(path):sub(1, 16) .. ".jpg" end

-- Avancement et état des livres déjà ouverts : { [fichier] = { progress, status, opened } }.
local function reading_state()
    local out = {}
    pcall(function()
        local DocSettings = require("docsettings")
        for _, h in ipairs(require("readhistory").hist or {}) do
            if h.file and DocSettings:hasSidecarFile(h.file) then
                local ds = DocSettings:open(h.file)
                local pct = tonumber(ds:readSetting("percent_finished")) or 0
                local summary = ds:readSetting("summary")
                local st = type(summary) == "table" and summary.status or nil
                out[h.file] = { progress = pct, opened = h.time or 0,
                                status = (st == "complete" or st == "abandoned" or pct >= 0.995) and "read" or pct > 0.001 and "reading" or "toread" }
            end
        end
    end)
    return out
end

-- Livres de la liseuse. skip(fichier) : déjà dans ta bibliothèque BookHive.
function Library.books(files, skip)
    local known, state, best = load_meta(), reading_state(), {}
    for _, f in ipairs(files or {}) do
        local rank = RANK[f.ext]
        if rank and Library.can_open(f.path, f.ext) and not skip(f.path) then
            local key = stem(f.name):lower()        -- même livre en plusieurs formats : le plus lisible
            local prev = best[key]
            if not prev or rank < prev.rank then best[key] = { f = f, rank = rank } end
        end
    end
    local out, cover_dir = {}, require("shelfui/data").cache_dir .. "/covers/"
    for _, e in pairs(best) do
        local f, m = e.f, known[e.f.path]
        if m and m.mtime ~= f.mtime then m = nil end
        local st = state[f.path] or { progress = 0, status = "toread", opened = 0 }
        local title, author = Library.guess(f.name)
        if m and m.title and m.title ~= "" then title, author = m.title, m.author or "" end
        out[#out + 1] = { file = f.path, title = title, author = author, progress = st.progress, status = st.status, opened = st.opened,
                          mtime = f.mtime, tone = 0x77, cover = m and m.cover and (cover_dir .. cover_file(f.path)) or nil, unknown = not m }
    end
    table.sort(out, function(a, b)
        if (a.status == "reading") ~= (b.status == "reading") then return a.status == "reading" end
        if a.opened ~= b.opened then return a.opened > b.opened end
        if a.mtime ~= b.mtime then return a.mtime > b.mtime end
        return a.title < b.title
    end)
    return out
end

-- Dans un processus à part : titre, auteur et couverture d'un fichier (un livre abîmé ne gêne personne).
local function examine(file, dest)
    local Registry = require("document/documentregistry")
    if not Registry:hasProvider(file) then return {} end
    local doc = Registry:openDocument(file)
    if not doc then return {} end
    if doc.loadDocument then doc:loadDocument(false) end
    local props = doc:getProps() or {}
    local r = { title = type(props.title) == "string" and props.title or nil,
                author = type(props.authors) == "string" and props.authors:gsub("\n", ", ") or nil }
    pcall(function()
        local bb = doc:getCoverPageImage()
        if not bb then return end
        local w, h = bb:getWidth(), bb:getHeight()
        if w > COVER_W then
            bb = require("ui/renderimage"):scaleBlitBuffer(bb, COVER_W, math.floor(h * COVER_W / w), true)
        end
        bb:writeJPG(dest, 70)
        bb:free()
        r.cover = true
    end)
    doc:close()
    return r
end

-- Complète les fiches manquantes ; on_change() de temps en temps, pour rafraîchir l'affichage.
local running = false
function Library.complete(books, on_change)
    if running then return end
    local jobs = {}
    for _, b in ipairs(books) do if b.unknown and #jobs < PER_SESSION then jobs[#jobs + 1] = b end end
    if #jobs == 0 then return end
    running = true
    local Data, Sync, UIManager = require("shelfui/data"), require("shelfui/sync"), require("ui/uimanager")
    Sync.mkdir(Data.cache_dir); Sync.mkdir(Data.cache_dir .. "/covers")
    local known, n = load_meta(), 0
    local poll = require("shelfui/articles").pool(jobs, 1, 40, Data.cache_dir .. "/.local_",
        function(b) return examine(b.file, Data.cache_dir .. "/covers/" .. cover_file(b.file)) end,
        function(b, r)
            r = r or {}                           -- illisible : noté quand même, pour ne pas réessayer sans fin
            known[b.file] = { mtime = b.mtime, title = r.title, author = r.author, cover = r.cover }
            n = n + 1
            if n % 6 == 0 then save_meta(); on_change() end
        end)
    local function tick()
        if poll() then UIManager:scheduleIn(0.3, tick) else running = false; save_meta(); on_change() end
    end
    UIManager:scheduleIn(1, tick)
end

return Library
