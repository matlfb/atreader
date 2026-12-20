-- Publie sur Semble les surlignages faits dans KOReader (désactivé par défaut, réglage « Publier mes surlignages »).
-- Seuls les surlignages créés APRÈS l'activation du réglage sont envoyés, une seule fois chacun.
-- Hors ligne : rien n'est envoyé, on réessaie à l'événement suivant ou à l'ouverture du prochain livre.

local Settings = require("shelfui/settings")

local H = {}

local function norm(s)
    return (tostring(s or ""):lower():gsub("[^%w]+", " "):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function to_ts(dt)
    local y, mo, d, h, mi, se = tostring(dt or ""):match("^(%d+)-(%d+)-(%d+) (%d+):(%d+):(%d+)$")
    if not y then return nil end
    return os.time({ year = y, month = mo, day = d, hour = h, min = mi, sec = se })
end

function H.enabled()
    return Settings.get("semble_publish", false) and Settings.get("connected", false)
        and (Settings.get("app_password") or "") ~= "" and (Settings.get("handle") or "") ~= ""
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
            elseif type(prev) == "table" and prev.uri and has_note and note ~= (prev.note or "") then
                -- note ajoutée ou modifiée après la publication : on met à jour la même carte
                url = url or book_url(title) or false
                it.url = url or nil
                it.update_uri = prev.uri
                out[#out + 1] = it
            end
        end
    end
    return out
end

-- Envoie les surlignages en attente. `notify(texte)` affiche un message court à l'écran.
function H.flush(ui, notify)
    if not H.enabled() then return end
    local ok_n, NetworkMgr = pcall(require, "ui/network/manager")
    if ok_n and NetworkMgr and NetworkMgr.isOnline and not NetworkMgr:isOnline() then return end
    local items = H.pending(ui)
    if #items == 0 then return end
    local Sync = require("shelfui/sync")
    local sent = Settings.get("semble_sent", {})
    local n, updated = 0, 0
    local ok, err = Sync.publish_cards(Settings.get("handle"), Settings.get("app_password"), items, function(it, uri)
        sent[key(it)] = { uri = it.update_uri or uri, note = it.note or "" }
        if it.update_uri then updated = updated + 1 else n = n + 1 end
    end)
    Settings.set("semble_sent", sent)
    if notify then
        if ok then
            if n == 0 and updated > 0 then notify("Note ajoutée sur Semble")
            else notify(n == 1 and "Surlignage publié sur Semble" or (n .. " surlignages publiés sur Semble")) end
        else notify("Semble : " .. tostring(err)) end
    end
end

return H
