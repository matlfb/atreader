-- Publie sur Semble les surlignages faits dans KOReader (désactivé par défaut, réglage « Publier mes surlignages »).
-- Seuls les surlignages créés APRÈS l'activation du réglage sont envoyés, une seule fois chacun.
-- Hors ligne : rien n'est envoyé, on réessaie à l'événement suivant ou à l'ouverture du prochain livre.

local Settings = require("shelfui/settings")

local H = {}

-- Journal court (koreader/shelfui/highlights.log) : sert à comprendre pourquoi une publication n'a pas eu lieu.
function H.log(msg)
    local ok, Data = pcall(require, "shelfui/data")
    if not (ok and Data.cache_dir) then return end
    local fh = io.open(Data.cache_dir .. "/highlights.log", "a")
    if fh then
        fh:write(os.date("%Y-%m-%d %H:%M:%S"), "  ", tostring(msg), "\n")
        fh:close()
    end
end

local function norm(s)
    return (tostring(s or ""):lower():gsub("[^%w]+", " "):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function to_ts(dt)
    local y, mo, d, h, mi, se = tostring(dt or ""):match("^(%d+)-(%d+)-(%d+) (%d+):(%d+):(%d+)$")
    if not y then return nil end
    return os.time({ year = y, month = mo, day = d, hour = h, min = mi, sec = se })
end

function H.enabled()
    return Settings.get("semble_publish", false) and require("shelfui/session").ready()
end

function H.enable()
    Settings.set("semble_publish", true)
    Settings.set("semble_since", os.time())
end

function H.disable()
    Settings.set("semble_publish", false)
end

local function key(it)
    return table.concat({ it.title or "", it.datetime or "", it.quote or "" }, "|")
end

local function book_url(title)
    local ok, Data = pcall(require, "shelfui/data")
    if not (ok and Data.get_books) then return nil end
    local want = norm(title)
    for _, b in ipairs(Data.get_books()) do
        if b.id and tostring(b.id):match("^bk_") and norm(b.title) == want then
            return "https://bookhive.buzz/books/" .. b.id
        end
    end
end

-- Surlignages du livre ouvert qui restent à publier.
function H.pending(ui)
    local out = {}
    local doc = ui and ui.document
    local anns = ui and ui.annotation and ui.annotation.annotations
    if not (doc and anns) then return out end
    local props = (ui.doc_settings and ui.doc_settings:readSetting("doc_props")) or {}
    local title = props.title or (doc.file or ""):match("([^/]+)%.%w+$") or "?"
    local author = tostring(props.authors or ""):gsub("\n", ", ")
    local sent = Settings.get("semble_sent", {})
    local since = Settings.get("semble_since", os.time())
    local url
    for _, a in ipairs(anns) do
        local quote, note = tostring(a.text or ""):gsub("^%s+", ""):gsub("%s+$", ""), a.note
        local created = to_ts(a.datetime)
        if (quote ~= "" or (note and note ~= "")) and created and created >= since then
            local it = { title = title, author = author, quote = quote, note = note, chapter = a.chapter,
                         page = a.pageno or a.page, datetime = a.datetime }
            local prev = sent[key(it)]
            local has_note = note and note ~= ""
            if not prev then
                url = url or book_url(title) or false
                it.url = url or nil
                out[#out + 1] = it
            elseif type(prev) == "table" and prev.uri then
                url = url or book_url(title) or false
                local changed = has_note and note ~= (prev.note or "")
                local detached = url and not prev.attached   -- carte publiée avant le rattachement au livre
                if changed or detached then
                    -- note ajoutée/modifiée, ou rattachement à la carte du livre : on met à jour la même carte
                    it.url = url or nil
                    it.update_uri = prev.uri
                    out[#out + 1] = it
                end
            end
        end
    end
    return out
end

-- Envoie les surlignages en attente. `notify(texte)` affiche un message court à l'écran.
-- Plus aucun surlignage publié pour ce livre : on supprime ce que le plugin avait créé pour lui, c'est-à-dire
-- la collection, son lien avec la carte, et la carte du livre. Tout ce qui existait déjà sur le compte
-- avant le plugin (collection ou carte) n'est jamais touché.
function H.drop_empty_collection(title)
    local sent = Settings.get("semble_sent", {})
    for _, v in pairs(sent) do
        if type(v) == "table" and v.book == title then return end
    end
    local colls = Settings.get("semble_collections", {})
    local books = Settings.get("semble_books", {})
    local col = colls[title]
    local uris, book_url_key, book = {}, nil, nil
    for url, b in pairs(books) do
        if b.title == title then book_url_key, book = url, b end
    end
    if not book_url_key then   -- entrée créée par une ancienne version (sans titre) : on la retrouve par l'adresse du livre
        local u = book_url(title)
        if u and books[u] then book_url_key, book = u, books[u] end
    end
    if book and book.link then uris[#uris + 1] = book.link end
    if col and not col.reused then uris[#uris + 1] = col.uri end
    if book and not book.reused and book.uri then uris[#uris + 1] = book.uri end
    local done = {}
    if #uris > 0 then
        done = require("shelfui/sync").delete_cards(uris)
    end
    local ok = {}
    for _, u in ipairs(done) do ok[u] = true end
    -- caches vidés : au prochain surlignage, carte du livre et collection seront recréées
    if col and (col.reused or ok[col.uri]) then colls[title] = nil end
    if book_url_key and (book.reused or not book.uri or ok[book.uri]) then books[book_url_key] = nil end
    Settings.set("semble_collections", colls)
    Settings.set("semble_books", books)
    H.log("carte et collection supprimées : " .. title)
end

-- Surlignages retirés dans KOReader : on supprime en silence leurs cartes. Appelé seulement après un
-- événement de suppression (jamais au simple chargement d'un livre, où la liste peut être vide).
function H.prune(ui, removal)
    if not H.enabled() then return end
    local doc = ui and ui.document
    local anns = ui and ui.annotation and ui.annotation.annotations
    if not (doc and anns) then return end
    -- liste vide : on ne supprime que si c'est la suite d'un vrai geste de suppression (jamais au chargement)
    if #anns == 0 and not removal then return end
    local props = (ui.doc_settings and ui.doc_settings:readSetting("doc_props")) or {}
    local title = props.title or (doc.file or ""):match("([^/]+)%.%w+$") or "?"
    local present = {}
    for _, a in ipairs(anns) do
        present[key({ title = title, datetime = a.datetime, quote = tostring(a.text or ""):gsub("^%s+", ""):gsub("%s+$", "") })] = true
    end
    local sent = Settings.get("semble_sent", {})
    local gone, uris = {}, {}
    for k, v in pairs(sent) do
        if type(v) == "table" and v.uri and v.book == title and not present[k] then
            gone[#gone + 1] = k
            uris[#uris + 1] = v.uri
        end
    end
    if #uris == 0 then return end
    local done = require("shelfui/sync").delete_cards(uris)
    local ok_uri = {}
    for _, u in ipairs(done) do ok_uri[u] = true end
    for _, k in ipairs(gone) do
        if ok_uri[sent[k].uri] then sent[k] = nil end
    end
    Settings.set("semble_sent", sent)
    H.log("supprimé : " .. #done .. " carte(s) sur " .. #uris)
    H.drop_empty_collection(title)
end

function H.flush(ui, notify)
    if not H.enabled() then
        H.log("flush ignoré : réglage coupé ou compte non connecté (publish=" .. tostring(Settings.get("semble_publish", false))
            .. " session=" .. tostring(require("shelfui/session").ready())
            .. " handle=" .. tostring((Settings.get("handle") or "") ~= "") .. ")")
        return
    end
    -- pas de test « en ligne » préalable : sur Kindle il peut répondre non alors que le Wi-Fi marche ;
    -- on tente l'envoi et on affiche l'erreur s'il échoue.
    local items = H.pending(ui)
    local n_anns = ui and ui.annotation and ui.annotation.annotations and #ui.annotation.annotations or 0
    H.log("flush : " .. #items .. " à publier sur " .. n_anns .. " annotation(s), since=" .. tostring(Settings.get("semble_since")))
    if #items == 0 then return end
    local Sync = require("shelfui/sync")
    local sent = Settings.get("semble_sent", {})
    local n, updated = 0, 0
    local colls = Settings.get("semble_collections", {})
    local books = Settings.get("semble_books", {})
    local ok, err = Sync.publish_cards(items, function(it, uri, attached)
        sent[key(it)] = { uri = it.update_uri or uri, note = it.note or "", book = it.title, attached = attached }
        if it.update_uri then updated = updated + 1 else n = n + 1 end
    end, colls, books)
    Settings.set("semble_collections", colls)
    Settings.set("semble_books", books)
    Settings.set("semble_sent", sent)
    H.log(ok and ("publié : " .. n .. " créée(s), " .. updated .. " mise(s) à jour") or ("ÉCHEC : " .. tostring(err)))
    if notify then
        if ok then
            if n == 0 and updated > 0 then notify("Note ajoutée sur Semble")
            else notify(n == 1 and "Surlignage publié sur Semble" or (n .. " surlignages publiés sur Semble")) end
        else notify("Semble : " .. tostring(err)) end
    end
end

-- Livre fermé sans réseau : ses surlignages attendent dans outbox.lua (chacun garde sa date).
function H.stash(ui)
    if not H.enabled() then return end
    local items = H.pending(ui)
    if #items == 0 then return end
    for _, it in ipairs(items) do it.key = key(it) end
    require("shelfui/outbox").add{ kind = "semble", key = "semble:" .. tostring(ui.document.file), items = items }
    H.log("hors ligne : " .. #items .. " surlignage(s) en attente")
end

-- Envoi depuis la file (dans un processus à part : le résultat est rendu, pas enregistré ici).
function H.send_items(items)
    local sent, todo, done = Settings.get("semble_sent", {}), {}, { sent = {} }
    for _, it in ipairs(items) do if it.update_uri or not sent[it.key] then todo[#todo + 1] = it end end
    done.colls, done.books = Settings.get("semble_collections", {}), Settings.get("semble_books", {})
    if #todo == 0 then return done end
    local ok, err = require("shelfui/sync").publish_cards(todo, function(it, uri, attached)
        done.sent[it.key] = { uri = it.update_uri or uri, note = it.note or "", book = it.title, attached = attached }
    end, done.colls, done.books)
    return done, (not ok) and tostring(err) or nil
end

function H.merge(done)
    local sent = Settings.get("semble_sent", {})
    for k, v in pairs(done.sent) do sent[k] = v end
    Settings.set("semble_sent", sent)
    Settings.set("semble_collections", done.colls)
    Settings.set("semble_books", done.books)
end

return H
