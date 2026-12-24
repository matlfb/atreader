-- Articles récupérés par la liseuse elle-même (même logique que mac/articles.py), lecture publique :
--  - abonnements RSS du compte (app.skyreader.feed.subscription), sans podcasts ni vidéos ;
--  - derniers articles des publications standard.site suivies (leaflet, pckt, offprint…) ;
--  - documents standard.site recommandés ou lus.
-- L'actualisation ne récupère que la liste (titres, résumés, dates). Le texte et les images d'un article sont
-- téléchargés quand on l'ouvre, puis gardés pour lire hors ligne.
-- Le travail réseau se fait dans des processus à part, plusieurs à la fois : l'écran ne se fige pas.

local Articles = {}

local MAX_PER_FEED, MAX_AGE, MAX_ARTICLES = 3, 45 * 86400, 40
local PUB_PAGE, MAX_AGE_PUB = 25, 365 * 86400      -- publications suivies : elles publient moins souvent que les flux
local MAX_IMAGES, IMG_W, THUMB_W = 6, 560, 240
local MAX_BYTES = 4 * 1024 * 1024
local FEED_WORKERS = 6        -- davantage sature les petites liseuses
local EARLY = 5               -- secondes avant d'afficher les nouveautés déjà reçues
local FEED_ITEMS = 6          -- articles lus en tête d'un flux : le reste n'est pas téléchargé
local HOUR, DAY = 3600, 86400
local IMAGES_TIME = 20      -- secondes consacrées aux images d'un article, au plus
Articles.UA = "Mozilla/5.0 (compatible; shelfui-sync/0.1)"

-- Réseau : suit les redirections, limite la durée et la taille. Remplaçable dans les tests.
-- enough(morceau) : facultatif, renvoie true quand on en a reçu assez ; le téléchargement s'arrête là.
function Articles.fetch(url, timeout, enough)
    local http, https = require("socket.http"), require("ssl.https")
    local socket_url = require("socket.url")
    local ok_su, socketutil = pcall(require, "socketutil")
    for _ = 1, 6 do
        local chunks, size, start, stopped = {}, 0, os.time(), false
        local function sink(chunk)
            if chunk then
                size = size + #chunk
                if enough and enough(chunk) then
                    chunks[#chunks + 1], stopped = chunk, true
                    return nil, "assez"
                end
                if size > MAX_BYTES then return nil, "trop gros" end
                if os.time() - start > 30 then return nil, "trop lent" end
                chunks[#chunks + 1] = chunk
            end
            return 1
        end
        if ok_su then socketutil:set_timeout(timeout or 10, 30) end
        local lib = url:match("^https:") and https or http
        local ok, code, headers = lib.request{ url = url, method = "GET", sink = sink, redirect = false,
                                               headers = { ["User-Agent"] = Articles.UA } }
        if ok_su then socketutil:reset_timeout() end
        if stopped then return table.concat(chunks), true end
        if not ok then error(tostring(code), 0) end
        if code == 200 then return table.concat(chunks) end
        local loc = headers and headers.location
        if not (loc and code >= 300 and code < 400) then error("HTTP " .. tostring(code), 0) end
        url = socket_url.absolute(url, loc)
        if not url:match("^https?://") then error("adresse refusée", 0) end
    end
    error("trop de redirections", 0)
end

-- Texte -----------------------------------------------------------------------

local NAMED = { amp = "&", lt = "<", gt = ">", quot = '"', apos = "'", nbsp = " ", rsquo = "’", lsquo = "‘", ldquo = "“",
                rdquo = "”", laquo = "«", raquo = "»", hellip = "…", ndash = "–", mdash = "—", eacute = "é", egrave = "è",
                ecirc = "ê", agrave = "à", acirc = "â", ccedil = "ç", ocirc = "ô", ucirc = "û", ugrave = "ù", icirc = "î",
                iuml = "ï", euml = "ë", oelig = "œ", Eacute = "É", Agrave = "À", copy = "©", euro = "€", middot = "·", bull = "•" }

local function utf8_char(n)
    n = tonumber(n)
    if not n or n <= 0 or n > 0x10FFFF then return "" end
    if n < 0x80 then return string.char(n) end
    if n < 0x800 then return string.char(0xC0 + math.floor(n / 64), 0x80 + n % 64) end
    if n < 0x10000 then return string.char(0xE0 + math.floor(n / 4096), 0x80 + math.floor(n / 64) % 64, 0x80 + n % 64) end
    return string.char(0xF0 + math.floor(n / 262144), 0x80 + math.floor(n / 4096) % 64, 0x80 + math.floor(n / 64) % 64, 0x80 + n % 64)
end

local function unescape(s)
    return (s:gsub("&(#?)([xX]?)(%w+);", function(hash, x, body)
        if hash == "#" then
            if x ~= "" then return utf8_char(tonumber(body, 16)) end
            return tonumber(body) and utf8_char(body) or nil
        end
        return NAMED[x .. body]
    end))
end

local function escape(s)
    return (s:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"):gsub('"', "&quot;"))
end

local function trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end

local function strip(s, limit)
    s = tostring(s or "")
    s = s:gsub("<[sS][cC][rR][iI][pP][tT].-</[sS][cC][rR][iI][pP][tT]>", " "):gsub("<[sS][tT][yY][lL][eE].-</[sS][tT][yY][lL][eE]>", " ")
    s = trim(unescape((s:gsub("<[^>]+>", " "))):gsub("%s+", " "))
    if limit and #s > limit then
        local cut = s:sub(1, limit)
        cut = cut:match("^(.*)%s%S*$") or cut
        s = cut:gsub("[%s,;:%.]+$", "") .. "…"
    end
    return s
end
Articles.strip = strip

local function latin1_to_utf8(s)
    return (s:gsub("[\128-\255]", function(c) return utf8_char(c:byte()) end))
end

local function hash_name(url)
    return require("ffi/sha2").sha1(url):sub(1, 16)
end

-- Dates : ISO 8601 (Atom) et RFC 822 (RSS)
local MONTHS = { jan = 1, feb = 2, mar = 3, apr = 4, may = 5, jun = 6, jul = 7, aug = 8, sep = 9, oct = 10, nov = 11, dec = 12 }

function Articles.to_ts(s, iso_to_ts)
    s = trim(tostring(s or ""))
    local function offset(z)
        local sign, h, m = tostring(z or ""):match("([%+%-])(%d%d):?(%d%d)")
        if not sign then return 0 end
        return (tonumber(h) * 3600 + tonumber(m) * 60) * (sign == "+" and 1 or -1)
    end
    if s:match("^%d%d%d%d%-%d%d%-%d%dT") then
        return iso_to_ts(s) - offset(s:match("T[%d:%.]+(.*)$"))
    end
    local d, mon, y, h, mi, rest = s:match("(%d+)%s+(%a+)%s+(%d+)%s+(%d+):(%d+)(.*)$")
    if not d then return 0 end
    local m = MONTHS[mon:sub(1, 3):lower()]
    if not m then return 0 end
    y = tonumber(y)
    if y < 100 then y = y + 2000 end
    local sec = rest:match("^:(%d+)") or 0
    return iso_to_ts(string.format("%04d-%02d-%02dT%02d:%02d:%02d", y, m, tonumber(d), tonumber(h), tonumber(mi), tonumber(sec)))
        - offset(rest:match("([%+%-]%d%d:?%d%d)"))
end

-- Flux RSS / Atom --------------------------------------------------------------

local function plain(s) return (s:gsub("%p", "%%%0")) end

-- contenu d'une balise (CDATA ou texte échappé)
local function field(block, tag)
    local t = plain(tag)
    local v = block:match("<" .. t .. ">(.-)</" .. t .. ">") or block:match("<" .. t .. "%s[^>]*[^/]>(.-)</" .. t .. ">")
    if not v then return "" end
    if v:find("<![CDATA[", 1, true) then
        return trim((v:gsub("<!%[CDATA%[(.-)%]%]>", "%1")))
    end
    return trim(unescape(v))
end

local function attr(tag, name)
    local v = tag:match("%s" .. plain(name) .. '%s*=%s*"([^"]*)"') or tag:match("%s" .. plain(name) .. "%s*=%s*'([^']*)'")
    return v and unescape(v) or nil
end

local function first_image(body)
    local tag = body:match("<img[^>]+>")
    return tag and attr(tag, "src") or nil
end

-- Renvoie titre du flux, est_podcast, liste d'articles.
function Articles.parse_feed(data, iso_to_ts)
    local enc = data:sub(1, 200):match("encoding=[\"']([^\"']+)")
    if enc and (enc:lower():find("8859", 1, true) or enc:lower():find("1252", 1, true)) then data = latin1_to_utf8(data) end
    local items, podcast = {}, false
    local atom = not data:find("<item[%s>]") and data:find("<entry[%s>]") ~= nil
    local open, close = atom and "<entry[%s>]" or "<item[%s>]", atom and "</entry>" or "</item>"
    if not atom and not data:find("<rss", 1, true) and not data:find("<rdf:RDF", 1, true) then error("pas un flux", 0) end
    local first = data:find(open)
    local title = strip(field(data:sub(1, (first or 4000) - 1), "title"))
    local pos = first
    while pos and #items < 25 do
        local e = data:find(close, pos, true)
        if not e then break end
        local b = data:sub(pos, e - 1)
        local it = { title = field(b, "title") }
        for enclosure in b:gmatch("<enclosure[^>]*>") do
            local ty = attr(enclosure, "type") or ""
            if ty:match("^audio") or ty:match("^video") then podcast = true end
            if ty:match("^image") then it.thumb = attr(enclosure, "url") end
        end
        for m in b:gmatch("<media:thumbnail[^>]*>") do it.thumb = attr(m, "url") or it.thumb; break end
        if not it.thumb then
            for m in b:gmatch("<media:content[^>]*>") do
                local medium = attr(m, "medium")
                if medium == nil or medium == "image" then it.thumb = attr(m, "url"); break end
            end
        end
        if atom then
            for l in b:gmatch("<link[^>]*>") do
                local rel = attr(l, "rel")
                if rel == nil or rel == "alternate" then it.url = attr(l, "href") or it.url end
            end
            it.body = field(b, "content")
            if it.body == "" then it.body = field(b, "summary") end
            local when = field(b, "published")
            it.ts = Articles.to_ts(when ~= "" and when or field(b, "updated"), iso_to_ts)
        else
            it.url = field(b, "link")
            it.body = field(b, "content:encoded")
            if it.body == "" then it.body = field(b, "description") end
            local when = field(b, "pubDate")
            it.ts = Articles.to_ts(when ~= "" and when or field(b, "dc:date"), iso_to_ts)
        end
        it.thumb = it.thumb or first_image(it.body)
        items[#items + 1] = it
        pos = data:find(open, e)
    end
    return title, podcast, items
end

-- HTML -------------------------------------------------------------------------

local KEEP = { p = "p", h1 = "h2", h2 = "h2", h3 = "h3", h4 = "h4", h5 = "h4", h6 = "h4", blockquote = "blockquote",
               ul = "ul", ol = "ol", li = "li", em = "em", i = "em", strong = "strong", b = "strong",
               pre = "pre", code = "code", br = "br", figure = "div", figcaption = "p" }
local INLINE = { em = true, strong = true, code = true, br = true }
local SKIP = { nav = true, footer = true, aside = true, form = true, button = true }
local RAW = { script = true, style = true, svg = true, iframe = true, noscript = true }

local function absolute(base, url)
    if url:match("^https?://") then return url end
    if not base or base == "" then return nil end
    local ok, r = pcall(function() return require("socket.url").absolute(base, url) end)
    return ok and r and r:match("^https?://") and r or nil
end

-- Garde le texte, la structure et les images ; ni scripts, ni menus.
function Articles.clean(html, base)
    html = tostring(html or "")
    local lower = html:lower()
    local out, stack, skip, implicit = {}, {}, 0, false
    local function add(s) out[#out + 1] = s end
    local function open_implicit() add("<p>"); stack[#stack + 1] = "p"; implicit = true end
    local function close_implicit()
        if implicit and #stack == 1 and stack[1] == "p" then stack[1] = nil; add("</p>") end
        implicit = false
    end
    local function data(s)
        if skip > 0 or s == "" then return end
        if s:find("%S") then
            if #stack == 0 then open_implicit() end
            add(escape(unescape(s)))
        elseif #out > 0 then add(" ") end
    end
    local pos, len = 1, #html
    while pos <= len do
        local s = html:find("<", pos, true)
        if not s then data(html:sub(pos)); break end
        if s > pos then data(html:sub(pos, s - 1)) end
        if html:sub(s, s + 3) == "<!--" then
            local _, e = html:find("-->", s + 4, true)
            pos = (e or len) + 1
        else
            local closing, name = lower:match("^<(/?)([%a][%w]*)", s)
            local e = html:find(">", s, true)
            if not name then
                if html:sub(s, s + 1) == "<!" or html:sub(s, s + 1) == "<?" then pos = (e or len) + 1
                else data("&lt;"); pos = s + 1 end
            elseif not e then
                break
            else
                pos = e + 1
                if closing == "" and RAW[name] then
                    if html:sub(e - 1, e - 1) ~= "/" then
                        local _, ce = lower:find("</" .. name .. "%s*>", e)
                        pos = (ce or len) + 1
                    end
                elseif SKIP[name] then
                    skip = math.max(0, skip + (closing == "" and 1 or -1))
                elseif skip > 0 then -- rien
                elseif name == "img" and closing == "" then
                    local tag = html:sub(s, e)
                    local src = attr(tag, "data-src") or attr(tag, "data-lazy-src") or attr(tag, "src")
                    if not src or src == "" then src = (attr(tag, "srcset") or ""):match("^%s*(%S+)") end
                    local w = tonumber((attr(tag, "width") or ""):match("%d+"))
                    src = src and not src:match("^data:") and absolute(base, src)
                    if src and not (w and w < 60) then add('<img src="' .. escape(src) .. '"/>') end
                elseif KEEP[name] then
                    local t = KEEP[name]
                    if closing == "" then
                        if INLINE[t] then
                            if #stack == 0 then open_implicit() end
                        else close_implicit() end
                        add("<" .. t .. ">")
                        if t ~= "br" then stack[#stack + 1] = t end
                    elseif t ~= "br" then
                        local has = false
                        for _, x in ipairs(stack) do if x == t then has = true end end
                        while has do
                            local x = table.remove(stack)
                            add("</" .. x .. ">")
                            if x == t then break end
                        end
                    end
                end
            end
        end
    end
    close_implicit()
    while #stack > 0 do add("</" .. table.remove(stack) .. ">") end
    local r = table.concat(out)
    for _, t in ipairs({ "em", "strong", "code" }) do r = r:gsub("<" .. t .. ">%s*</" .. t .. ">", "") end
    -- menus et listes de partage : toutes les entrées sont très courtes
    for _, t in ipairs({ "ul", "ol" }) do
        r = r:gsub("<" .. t .. ">(.-)</" .. t .. ">", function(inner)
            local n, short = 0, true
            for li in inner:gmatch("<li>(.-)</li>") do
                n = n + 1
                if #strip(li) >= 30 then short = false end
            end
            if n > 0 and short then return "" end
        end)
    end
    r = r:gsub("<p>%s*</p>", "")
    if r:find("%S") and not r:find("<p>", 1, true) and not r:find("<li>", 1, true) then r = "<p>" .. r .. "</p>" end
    return r
end

-- Corps de l'article dans une page web : <article>, sinon <main>, sinon la page.
function Articles.extract(page, base)
    local lower = page:lower()
    for _, t in ipairs({ "article", "main" }) do
        local s = lower:find("<" .. t .. "[%s>]")
        local _, e = lower:find("</" .. t .. ">", s or 1, true)
        if s and e and #strip(page:sub(s, e)) > 400 then return Articles.clean(page:sub(s, e), base) end
    end
    local s = lower:find("<body[%s>]")
    return Articles.clean(s and page:sub(s) or page, base)
end

-- Image réduite et enregistrée en JPEG. Renvoie true si le fichier est prêt.
function Articles.save_image(url, dest, width)
    local f = io.open(dest, "rb")
    if f then
        local size = f:seek("end"); f:close()
        if size > 500 then return true end
    end
    local ok, done = pcall(function()
        local data = Articles.fetch(url, 8)
        if #data < 1500 then return false end        -- pixel de suivi, icône
        local RenderImage = require("ui/renderimage")
        local bb = RenderImage:renderImageData(data, #data, false)
        if not bb then return false end
        local w, h = bb:getWidth(), bb:getHeight()
        if w < 60 or h < 20 then bb:free() return false end
        if w > width then bb = RenderImage:scaleBlitBuffer(bb, width, math.max(1, math.floor(h * width / w)), true) end
        bb:writeJPG(dest, 60)
        bb:free()
        return true
    end)
    return ok and done
end

local CSS = [[<style>
body { margin: 0; padding: 46px 0 0 0; text-align: left; }
h1 { font-size: 1.5em; margin: 0 0 0.3em 0; text-align: left; text-indent: 0; }
h2 { font-size: 1.25em; margin: 1.1em 0 0.4em 0; text-align: left; text-indent: 0; }
h3, h4 { font-size: 1.1em; margin: 1em 0 0.35em 0; text-align: left; text-indent: 0; }
p { margin: 0 0 0.75em 0; text-indent: 0; text-align: left; }
ul, ol { margin: 0 0 0.75em 0; padding: 0 0 0 1.2em; }
li { margin: 0 0 0.3em 0; text-indent: 0; }
blockquote { margin: 0.6em 0 0.9em 0.8em; padding: 0; text-indent: 0; }
pre, code { text-indent: 0; }
img { display: block; margin: 0.6em auto; max-width: 100%; }
div { margin: 0; padding: 0; }
</style>]]

function Articles.file_name(a) return hash_name((a.url and a.url ~= "") and a.url or a.title) .. ".html" end

-- Écrit l'article. Renvoie false si seul un résumé est accessible (page payante ou protégée).
function Articles.write(a, dir, keep_short)
    local h = Articles.clean(a.body or a.excerpt or "", a.url)
    if #strip(h) < 1500 and (a.url or ""):match("^https?://") then
        local ok, full = pcall(function() return Articles.extract(Articles.fetch(a.url, 12), a.url) end)
        if ok and #strip(full) > #strip(h) then h = full end
    end
    local short = #strip(h) < 700
    if short and not keep_short then return false end
    local n, start = 0, os.time()
    h = h:gsub('<img src="([^"]+)"/>', function(src)
        if n >= MAX_IMAGES or os.time() - start > IMAGES_TIME then return "" end
        local url = unescape(src)
        local name = hash_name(url) .. ".jpg"
        if not Articles.save_image(url, dir .. "/img/" .. name, IMG_W) then return "" end
        n = n + 1
        return '<p><img src="img/' .. name .. '"/></p>'
    end)
    -- le titre revient souvent dans le corps : on retire la répétition
    local done
    h = h:gsub("<(h[1-4])>(.-)</h[1-4]>", function(_, inner)
        if not done and strip(inner) == strip(a.title) then done = true return "" end
    end)
    if not h:find("%S") then h = "<p>" .. escape(a.excerpt or "") .. "</p>" end
    if short then
        h = h .. "<p><em>Texte complet indisponible hors ligne : la page de l'article est payante ou protégée.</em></p>"
    end
    local date = (a.ts or 0) > 0 and (" · " .. os.date("%d/%m/%Y", a.ts)) or ""
    local path = dir .. "/" .. a.file
    local f = assert(io.open(path .. ".tmp", "wb"))
    f:write('<!DOCTYPE html><html><head><meta charset="utf-8"><title>', escape(a.title), "</title>", CSS, "</head><body><h1>",
            escape(a.title), "</h1><p><em>", escape(a.pub or ""), date, "</em></p>", h,
            a.url and ("<p><em>" .. escape(a.url) .. "</em></p>") or "", "</body></html>")
    f:close()
    assert(os.rename(path .. ".tmp", path))
    return true
end

local function exists(path)
    local f = io.open(path, "rb")
    if f then f:close() return true end
    return false
end

-- Travaux en parallèle ----------------------------------------------------------------
-- Lance run(job) pour chaque job, `n` à la fois, chacun dans son processus. collect(job, résultat ou nil) est appelé
-- ici quand il se termine. Renvoie poll(), à rappeler tant qu'elle renvoie true, et stop().
function Articles.pool(jobs, n, timeout, tmp, run, collect)
    local ok, ffiutil = pcall(require, "ffi/util")
    local can_fork = ok and type(ffiutil) == "table" and ffiutil.runInSubProcess and true or false
    local serialize = require("shelfui/sync").serialize
    local running, killed, nxt = {}, {}, 1
    local function finish(r)
        local chunk = loadfile(r.out)
        local good, result = false, nil
        if chunk then good, result = pcall(chunk) end
        os.remove(r.out); os.remove(r.out .. ".tmp")
        collect(r.job, good and result or nil)
    end
    local function poll()
        for i = #killed, 1, -1 do
            if ffiutil.isSubProcessDone(killed[i]) then table.remove(killed, i) end
        end
        for i = #running, 1, -1 do
            local r = running[i]
            if ffiutil.isSubProcessDone(r.pid) then
                table.remove(running, i)
                finish(r)
            elseif os.time() - r.start > timeout then
                ffiutil.terminateSubProcess(r.pid)
                killed[#killed + 1] = r.pid
                table.remove(running, i)
                finish(r)
            end
        end
        while nxt <= #jobs and #running < n do
            local job, out = jobs[nxt], tmp .. nxt .. ".lua"
            nxt = nxt + 1
            os.remove(out)
            local pid = can_fork and ffiutil.runInSubProcess(function()
                local done, result = pcall(run, job)
                if done and result ~= nil then
                    local f = io.open(out .. ".tmp", "wb")
                    if f then
                        f:write("return ", serialize(result), "\n"); f:close()
                        os.rename(out .. ".tmp", out)
                    end
                end
            end)
            if pid then
                running[#running + 1] = { pid = pid, job = job, out = out, start = os.time() }
            else
                local done, result = pcall(run, job)
                collect(job, done and result or nil)
                break
            end
        end
        return nxt <= #jobs or #running > 0
    end
    local function stop()
        nxt = #jobs + 1
        for _, r in ipairs(running) do ffiutil.terminateSubProcess(r.pid); killed[#killed + 1] = r.pid; os.remove(r.out) end
        running = {}
    end
    return poll, stop
end

-- Télécharge un article de la liste (texte, images, vignette). Renvoie true s'il est prêt à être lu.
function Articles.download(a, dir)
    dir = dir .. "/articles"
    local file = a.file:match("([^/]+)$")
    local path = dir .. "/" .. file
    if not exists(path) then
        local art = { title = a.title, pub = a.pub, excerpt = a.excerpt, ts = a.ts, url = a.url, file = file }
        local f = io.open(path .. ".body", "rb")            -- texte déjà fourni en entier par le flux
        if f then art.body = f:read("*a"); f:close() end
        if not Articles.write(art, dir, true) then return false end
        os.remove(path .. ".body")
    end
    if a.thumb_url then Articles.save_image(a.thumb_url, dir .. "/" .. hash_name(a.thumb_url) .. ".jpg", THUMB_W) end
    return exists(path)
end

-- Quand revoir un flux : à chaque fois s'il a publié depuis moins de 3 jours, sinon une ou deux fois par jour.
-- Un flux en panne est retenté la fois suivante, puis deux fois par jour. Renvoie 0 pour « à chaque fois ».
function Articles.next_check(now, latest, fails)
    if fails then return fails < 2 and 0 or now + 12 * HOUR end
    local idle = now - latest
    if idle < 3 * DAY then return 0 end
    return now + (idle < 30 * DAY and 12 or 24) * HOUR
end

-- Limite la liste (du plus récent au plus ancien). Les plus récents restent toujours ; au-delà, seuls restent les
-- articles déjà téléchargés et ceux de standard.site, chacun jusqu'à deux fois la limite.
function Articles.trim(list, downloaded)
    local out, rss, docs = {}, 0, 0
    for i, a in ipairs(list) do
        local is_rss = a.source == "rss"
        local n = is_rss and rss or docs
        if i <= MAX_ARTICLES or (n < 2 * MAX_ARTICLES and (not is_rss or downloaded(a))) then
            out[#out + 1] = a
            if is_rss then rss = rss + 1 else docs = docs + 1 end
        end
    end
    return out
end

-- Liste des articles ----------------------------------------------------------------
-- ctx : { push, advance, expect, json, mkdir, dir (dossier d'atreader), did, pds, pds_of, iso_to_ts, now,
--         previous (articles déjà connus), skip_feeds (podcasts déjà repérés), save(liste, skip_feeds) }

-- Compte les articles reçus, même quand une balise de fin est coupée entre deux morceaux.
function Articles.enough_items(n)
    local tail, count = "", 0
    return function(chunk)
        local data = tail .. chunk
        for _ in data:gmatch("</item>") do count = count + 1 end
        for _ in data:gmatch("</entry>") do count = count + 1 end
        tail = data:sub(-7)
        -- une balise entière gardée en fin de morceau serait comptée deux fois
        if tail:sub(-7) == "</item>" then tail = "" end
        return count >= n
    end
end

local function read_feed(ctx, job)
    local dir = ctx.dir .. "/articles"
    local data, cut = Articles.fetch(job.url, 8, Articles.enough_items(FEED_ITEMS))
    local title, podcast, items = Articles.parse_feed(data, ctx.iso_to_ts)
    if podcast then return { podcast = true } end
    if cut and #items > 1 and items[1].ts < items[#items].ts then      -- rangé du plus ancien au plus récent : il faut tout lire
        title, podcast, items = Articles.parse_feed(Articles.fetch(job.url, 8), ctx.iso_to_ts)
    end
    table.sort(items, function(x, y) return x.ts > y.ts end)
    local out, latest = {}, items[1] and items[1].ts or 0
    for _, it in ipairs(items) do
        if #out >= MAX_PER_FEED or (it.ts > 0 and ctx.now - it.ts > MAX_AGE) then break end
        if it.title ~= "" and it.url and it.url ~= "" then
            local old = ctx.known and ctx.known[Articles.file_name(it)]
            if old then out[#out + 1] = old goto continue end        -- déjà dans la liste : rien à refaire
            local text = strip(it.body)
            local _, count = text:gsub("%S+", "")
            local a = { source = "rss", pub = job.title or title, title = strip(it.title, 140), excerpt = strip(it.body, 150),
                        ts = it.ts, url = it.url, minutes = count > 80 and math.max(1, math.floor(count / 220 + 0.5)) or nil }
            a.thumb_url = it.thumb and absolute(it.url, it.thumb) or nil
            a.file = Articles.file_name(a)
            if #text >= 1500 and not exists(dir .. "/" .. a.file) then
                local f = io.open(dir .. "/" .. a.file .. ".body", "wb")
                if f then f:write(it.body); f:close() end
            end
            out[#out + 1] = a
        end
        ::continue::
    end
    return { items = out, latest = latest }
end

-- Retire les fichiers des articles sortis de la liste, avec leurs images.
local function clean_files(dir, list)
    local ok, lfs = pcall(require, "libs/libkoreader-lfs")
    if not (ok and lfs and lfs.dir) then return end
    local keep = {}
    for _, a in ipairs(list) do
        keep[a.file] = true; keep[a.file .. ".body"] = true
        if a.thumb then keep[a.thumb] = true end
    end
    local old = {}
    for name in lfs.dir(dir) do
        if name:match("^%x+%.html$") or name:match("^%x+%.html%.body$") or name:match("^%x+%.jpg$") then
            if not keep[name] then old[#old + 1] = name end
        end
    end
    local used = {}
    for _, a in ipairs(list) do
        local f = io.open(dir .. "/" .. a.file, "rb")
        if f then for img in f:read("*a"):gmatch('src="(img/[%w%.]+)"') do used[img] = true end f:close() end
    end
    for _, name in ipairs(old) do
        if name:match("%.html$") then
            local f = io.open(dir .. "/" .. name, "rb")
            if f then
                for img in f:read("*a"):gmatch('src="(img/[%w%.]+)"') do if not used[img] then os.remove(dir .. "/" .. img) end end
                f:close()
            end
        end
        os.remove(dir .. "/" .. name)
    end
end

function Articles.schedule(ctx)
    local dir = ctx.dir .. "/articles"
    local found, answered = {}, 0
    -- ce qu'on sait de chaque flux ou document : { next = prochaine visite, fails = échecs de suite }
    local state_file = ctx.dir .. "/feeds.lua"
    local chunk = loadfile(state_file)
    local ok_state, state = pcall(chunk or function() return {} end)
    if not ok_state or type(state) ~= "table" then state = {} end
    local known = {}
    for _, a in ipairs(ctx.previous or {}) do if a.file then known[a.file] = a end end
    ctx.known = known
    -- due : à visiter maintenant ? (une horloge reculée ne bloque rien)
    local function due(key)
        local s = state[key]
        return not (s and s.next and ctx.now < s.next and s.next - ctx.now < 8 * DAY and (not s.file or known[s.file]))
    end
    local function records(collection)
        local ok, r = pcall(function()
            return ctx.json().decode(Articles.fetch(ctx.pds .. "/xrpc/com.atproto.repo.listRecords?repo=" .. ctx.did
                .. "&collection=" .. collection .. "&limit=100"))
        end)
        return ok and type(r) == "table" and type(r.records) == "table" and { records = r.records } or nil
    end
    -- les nouveaux d'abord, puis ceux déjà connus (un flux en panne ne fait rien disparaître)
    local function merged()
        local out, have = {}, {}
        local function add(a)
            if a.file and not have[a.file] and not ctx.skip_feeds[a.file] then
                have[a.file] = true
                if a.thumb_url then a.thumb = hash_name(a.thumb_url) .. ".jpg" end
                out[#out + 1] = a
            end
        end
        for _, a in ipairs(found) do add(a) end
        for _, a in ipairs(ctx.previous or {}) do
            local left = a.sub and ctx.subs and not ctx.subs[a.sub]       -- publication qu'on ne suit plus
            if not left and (a.source ~= "rss" or ctx.now - (a.ts or 0) < MAX_AGE) then add(a) end
        end
        table.sort(out, function(x, y) return (x.ts or 0) > (y.ts or 0) end)
        return Articles.trim(out, function(a) return exists(dir .. "/" .. a.file) end)
    end

    ctx.push("abonnements", function()
        ctx.mkdir(dir); ctx.mkdir(dir .. "/img")
        -- chargés une fois ici plutôt que dans chaque processus lancé
        for _, m in ipairs({ "socket.http", "ssl.https", "socket.url", "socketutil" }) do pcall(require, m) end
        local tmp = dir .. (ctx.tmp or "/.feed_")
        local DOCS, FEEDS = { "pub.leaflet.interactions.recommend", "app.standard-reader.read" }, "app.skyreader.feed.subscription"
        local SUBS = "site.standard.graph.subscription"
        local lists = {}
        local poll_lists = Articles.pool({ DOCS[1], DOCS[2], FEEDS, SUBS }, 4, 25, tmp .. "list_", records,
            function(name, r)
                lists[name] = r and r.records or {}
                if name == SUBS and r then ctx.subs = {} end
            end)
        local jobs, total, poll = {}, 0, nil
        local fresh, began, shown = 0, os.time(), false

        local function start()
            local seen = {}
            local function add(job)
                if seen[job.key] then return end
                seen[job.key] = true
                total = total + 1
                if due(job.key) then jobs[#jobs + 1] = job end
            end
            for _, c in ipairs(DOCS) do
                for _, r in ipairs(lists[c]) do
                    local uri = tostring(r.value and r.value.subject or "")
                    local did, col, rkey = uri:match("^at://([^/]+)/([^/]+)/([^/]+)$")
                    if did then add{ key = uri, did = did, col = col, rkey = rkey } end
                end
            end
            for _, r in ipairs(lists[SUBS]) do
                local uri = tostring(r.value and r.value.publication or "")
                local did, col, rkey = uri:match("^at://([^/]+)/([^/]+)/([^/]+)$")
                if did then
                    if ctx.subs then ctx.subs[uri] = true end
                    add{ key = uri, pub = uri, did = did, col = col, rkey = rkey }
                end
            end
            for _, r in ipairs(lists[FEEDS]) do
                local v = r.value or {}
                local url = v.feedUrl
                if type(url) == "string" and url:match("^https?://") and not url:find("youtube.com", 1, true)
                    and not url:find("youtu.be", 1, true) and not ctx.skip_feeds[url] then
                    add{ key = url, url = url, title = type(v.title) == "string" and v.title or nil }
                end
            end
            for key in pairs(state) do if not seen[key] then state[key] = nil end end
            -- les flux les plus actifs d'abord : leurs nouveautés s'affichent sans attendre les autres
            local rank = {}
            for i, job in ipairs(jobs) do rank[job] = (state[job.key] and state[job.key].latest or 0) - i end
            table.sort(jobs, function(x, y) return rank[x] > rank[y] end)
            ctx.expect(#jobs)
            poll = Articles.pool(jobs, FEED_WORKERS, 25, tmp, function(job)
                if job.url then return read_feed(ctx, job) end
                if job.pub then return Articles.publication(ctx, job) end
                local a = Articles.document(ctx, job.did, job.col, job.rkey)
                a.file = Articles.file_name(a)
                return { items = { a }, doc = a.file }
            end, function(job, r)
                ctx.advance(1)
                if not r then
                    job.failed = true
                    return
                end
                answered = answered + 1
                if r.podcast then ctx.skip_feeds[job.url] = true end
                state[job.key] = r.doc and { next = ctx.now + 7 * DAY, file = r.doc }
                    or not r.podcast and { next = Articles.next_check(ctx.now, r.latest or 0), latest = r.latest } or nil
                for _, a in ipairs(r.items or {}) do
                    found[#found + 1] = a
                    if not known[a.file] then fresh = fresh + 1 end
                end
            end)
        end

        ctx.push("flux", function()
            if not poll then
                if poll_lists() then return "wait" end
                start()
            end
            local more = poll()
            if more and not shown and ctx.save_early and fresh > 0 and os.time() - began >= EARLY
                and not (ctx.cancelled and ctx.cancelled()) then
                shown = true
                ctx.save_early(merged(), ctx.skip_feeds)
            end
            if more then return "wait" end
        end)
        ctx.push("articles", function()
            if ctx.cancelled and ctx.cancelled() then return end
            local complete = total > 0 and answered >= #jobs / 2
            if complete then           -- sinon c'est notre réseau qui est en cause, pas les sites
                for _, job in ipairs(jobs) do
                    if job.failed then
                        local fails = (state[job.key] and state[job.key].fails or 0) + 1
                        state[job.key] = { fails = fails, next = Articles.next_check(ctx.now, 0, fails) }
                    end
                end
            end
            local list = merged()
            ctx.save(list, ctx.skip_feeds, complete)
            if total > 0 then
                local f = io.open(state_file .. ".new", "wb")
                if f then
                    f:write("return ", require("shelfui/sync").serialize(state), "\n"); f:close()
                    os.rename(state_file .. ".new", state_file)
                end
            end
            pcall(clean_files, dir, list)
        end)
    end)
end

-- Documents standard.site : le texte vient de leur page web, les informations de leur record.
local function get_record(ctx, pds, d, c, k)
    return ctx.json().decode(Articles.fetch(pds .. "/xrpc/com.atproto.repo.getRecord?repo=" .. d .. "&collection=" .. c .. "&rkey=" .. k)).value
end

-- D'où vient l'article : le format de son contenu d'abord (un blog pckt peut avoir son propre domaine), puis l'adresse.
function Articles.platform(doc, host)
    local kind = type(doc.content) == "table" and tostring(doc.content["$type"] or "") or ""
    for _, where in ipairs({ kind, host }) do
        for _, s in ipairs({ "pckt", "leaflet", "offprint" }) do if where:find(s, 1, true) then return s end end
    end
    return "web"
end

-- Les polices de la liseuse n'ont pas les emojis : ils s'afficheraient en carrés.
local function no_emoji(v)
    return (v:gsub("[\240-\244][\128-\191]+", ""):gsub("\239\184\143", ""):gsub("%s+", " "):gsub("%s+$", ""))
end

local function doc_article(ctx, doc, pds, did, name, root)
    root = type(root) == "string" and root or ""
    name = type(name) == "string" and no_emoji(name) or nil
    if not root:match("^https?://") and root ~= "" then root = "https://" .. root end
    local host = root:match("^https?://([^/]+)") or ""
    local link = type(doc.coverImage) == "table" and type(doc.coverImage.ref) == "table" and doc.coverImage.ref["$link"]
    local path = type(doc.path) == "string" and doc.path or ""
    if path ~= "" and path:sub(1, 1) ~= "/" then path = "/" .. path end
    return { source = Articles.platform(doc, host), title = no_emoji(tostring(doc.title or "?")),
             pub = name and name ~= "" and name or (host ~= "" and host) or "standard.site",
             excerpt = strip(type(doc.description) == "string" and doc.description or "", 150),
             ts = Articles.to_ts(doc.publishedAt, ctx.iso_to_ts),
             url = root ~= "" and (root:gsub("/$", "") .. path) or nil,
             thumb_url = link and (pds .. "/xrpc/com.atproto.sync.getBlob?did=" .. did .. "&cid=" .. link) or nil }
end

function Articles.document(ctx, did, col, rkey)
    local pds = ctx.pds_of(did)
    local doc = get_record(ctx, pds, did, col, rkey)
    local site, name, root = tostring(doc.site or ""), nil, nil
    local sd, sc, sk = site:match("^at://([^/]+)/([^/]+)/([^/]+)$")
    if sd then
        local pub = get_record(ctx, sd == did and pds or ctx.pds_of(sd), sd, sc, sk)
        name, root = pub.name, pub.url
    else root = site end
    return doc_article(ctx, doc, pds, did, name, root)
end

-- Derniers articles d'une publication suivie. Un compte peut en avoir plusieurs : on ne garde que ceux de celle-ci.
function Articles.publication(ctx, job)
    local pds = ctx.pds_of(job.did)
    local pub = get_record(ctx, pds, job.did, job.col, job.rkey)
    local out, cursor = {}, nil
    for _ = 1, 3 do
        local r = ctx.json().decode(Articles.fetch(pds .. "/xrpc/com.atproto.repo.listRecords?repo=" .. job.did
            .. "&collection=site.standard.document&limit=" .. PUB_PAGE .. (cursor and "&cursor=" .. cursor or "")))
        for _, rec in ipairs(r.records or {}) do
            local doc = rec.value
            if type(doc) == "table" and doc.site == job.pub then
                local a = doc_article(ctx, doc, pds, job.did, pub.name, pub.url)
                if a.url and ctx.now - (a.ts or 0) < MAX_AGE_PUB then
                    a.sub, a.file = job.pub, Articles.file_name(a)
                    out[#out + 1] = a
                end
            end
        end
        cursor = type(r.cursor) == "string" and r.cursor:gsub("[^%w%-_%.~]", function(c) return ("%%%02X"):format(c:byte()) end) or nil
        if #out > 0 or not cursor or #(r.records or {}) < PUB_PAGE then break end
    end
    table.sort(out, function(x, y) return (x.ts or 0) > (y.ts or 0) end)
    for i = #out, MAX_PER_FEED + 1, -1 do out[i] = nil end
    return { items = out, latest = out[1] and out[1].ts or 0 }
end

return Articles
