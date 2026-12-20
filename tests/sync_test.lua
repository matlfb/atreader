-- Teste shelfui/sync.lua avec de fausses réponses réseau (données réelles enregistrées).
-- Usage : lua sync_test.lua <pluginDir> <dossier des JSON enregistrés> <dossier de sortie> <cache.lua du script Mac>
local PLUGIN, FIX, OUT, MAC = arg[1], arg[2], arg[3], arg[4]
package.path = PLUGIN .. "/?.lua;" .. package.path

local function read(path) local f = assert(io.open(path, "rb")); local s = f:read("a"); f:close(); return s end

-- petit décodeur JSON pour le test
local function decode(str)
  local pos = 1
  local function ws() pos = str:find("%S", pos) or #str + 1 end
  local value
  local function string_()
    local out, i = {}, pos + 1
    while true do
      local c = str:sub(i, i)
      if c == '"' then pos = i + 1 return table.concat(out) end
      if c == "\\" then
        local n = str:sub(i + 1, i + 1)
        local map = { n = "\n", t = "\t", r = "\r", b = "\b", f = "\f", ["/"] = "/", ["\\"] = "\\", ['"'] = '"' }
        if n == "u" then
          local hex = tonumber(str:sub(i + 2, i + 5), 16)
          i = i + 6
          if hex >= 0xD800 and hex < 0xDC00 and str:sub(i, i + 1) == "\\u" then
            local lo = tonumber(str:sub(i + 2, i + 5), 16); i = i + 6
            hex = 0x10000 + (hex - 0xD800) * 0x400 + (lo - 0xDC00)
          end
          out[#out + 1] = utf8.char(hex)
        else
          out[#out + 1] = map[n]; i = i + 2
        end
      else out[#out + 1] = c; i = i + 1 end
    end
  end
  function value()
    ws()
    local c = str:sub(pos, pos)
    if c == "{" then
      local t = {}; pos = pos + 1; ws()
      if str:sub(pos, pos) == "}" then pos = pos + 1 return t end
      repeat
        ws(); local k = string_(); ws(); pos = pos + 1
        t[k] = value(); ws()
        local d = str:sub(pos, pos); pos = pos + 1
      until d == "}"
      return t
    elseif c == "[" then
      local t = {}; pos = pos + 1; ws()
      if str:sub(pos, pos) == "]" then pos = pos + 1 return t end
      repeat
        t[#t + 1] = value(); ws()
        local d = str:sub(pos, pos); pos = pos + 1
      until d == "]"
      return t
    elseif c == '"' then return string_()
    elseif str:sub(pos, pos + 3) == "true" then pos = pos + 4 return true
    elseif str:sub(pos, pos + 4) == "false" then pos = pos + 5 return false
    elseif str:sub(pos, pos + 3) == "null" then pos = pos + 4 return nil
    else
      local num = str:match("^-?%d+%.?%d*[eE]?[+-]?%d*", pos)
      pos = pos + #num
      return tonumber(num)
    end
  end
  return value()
end
local function encode(t) -- suffisant pour createSession
  return string.format('{"identifier":"%s","password":"%s"}', t.identifier, t.password)
end


local Sync = dofile(PLUGIN .. "/shelfui/sync.lua")
Sync.json = { decode = decode, encode = encode }
Sync.mkdir = function(p) os.execute('mkdir -p "' .. p .. '"') end
Sync.now = function() return 1800000000 end

local DID = "did:plc:exampleexampleexample"
-- un avis (9/10) pour chaque abonné du profil enregistré, pour retrouver les notes
local REVIEWS
do
  local parts, seen = {}, {}
  for _, x in ipairs(decode(read(FIX .. "/profile.json")).friendActivity or {}) do
    if not seen[x.userDid] then
      seen[x.userDid] = true
      parts[#parts + 1] = '{"did":"' .. x.userDid .. '","handle":"bob.test","stars":9,"review":"Très bien."}'
    end
  end
  REVIEWS = table.concat(parts, ",")
end
local requests, posted = {}, nil
Sync.http = function(url, opts)
  requests[#requests + 1] = url
  if url:find("resolveHandle", 1, true) then return '{"did":"' .. DID .. '"}', 200 end
  if url:find("plc.directory", 1, true) then
    return '{"service":[{"id":"#atproto_pds","type":"AtprotoPersonalDataServer","serviceEndpoint":"https://pds.example.com"}]}', 200
  end
  if url:find("listRecords", 1, true) then return read(FIX .. "/buzz.bookhive.book.json"), 200 end
  if url:find("getProfile?did", 1, true) then return read(FIX .. "/profile.json"), 200 end
  if url:find("getFeed", 1, true) then return read(FIX .. "/feed_all.json"), 200 end
  if url:find("app.bsky.actor.getProfiles", 1, true) then
    local dids = {}
    for d in url:gmatch("actors=([^&]+)") do dids[#dids + 1] = d:gsub("%%3A", ":") end
    local parts = {}
    for _, d in ipairs(dids) do parts[#parts + 1] = '{"did":"' .. d .. '","avatar":"https://cdn.example/' .. d .. '.jpg"}' end
    return '{"profiles":[' .. table.concat(parts, ",") .. ']}', 200
  end
  if url:find("getBook", 1, true) then
    return '{"book":{"title":"T","authors":"A","cover":"https://img.example/c.jpg","rating":4390,"ratingsCount":679,'
      .. '"genres":["Economics","Nonfiction"],"numPages":300,"publisher":"Seuil","publicationYear":2022,"language":"French",'
      .. '"description":"<b>Bonjour</b><br />monde"},"reviews":[' .. REVIEWS .. ']}', 200
  end
  if url:find("createSession", 1, true) then posted = opts and opts.body; return "{}", 200 end
  if url:find("https://img.example", 1, true) or url:find("cdn.example", 1, true) or url:find("gr-assets", 1, true) then
    return string.rep("x", 1200), 200
  end
  return nil, "inconnu : " .. url
end

local failures = 0
local function check(cond, label)
  if cond then print("ok  " .. label) else print("ECHEC " .. label); failures = failures + 1 end
end

os.execute('rm -rf "' .. OUT .. '"')
local progress_calls, done_ok = 0, nil
local job = Sync.new_job("@alice.example.com", OUT, {
  on_progress = function() progress_calls = progress_calls + 1 end,
  on_done = function(ok) done_ok = ok end,
})
local guard = 0
while job:step() do guard = guard + 1; assert(guard < 500, "boucle infinie") end
check(done_ok == true, "synchro terminée sans erreur fatale (erreurs : " .. #job.errors .. ")")
for _, e in ipairs(job.errors) do print("   erreur non fatale :", e) end

local cache = assert(loadfile(OUT .. "/cache.lua"))()
local mac = assert(loadfile(MAC))()
check(#cache.books == #mac.books, "même nombre de livres que le script Mac (" .. #cache.books .. ")")
check(#cache.activity == #mac.activity - 4 or #cache.activity <= 20, "activité des abonnés limitée (" .. #cache.activity .. ")")
check(#cache.everyone == 20, "flux public : 20 activités")
check(cache.books[1].status == "reading" and math.abs(cache.books[1].progress - 0.45) < 1e-6, "livre en cours en premier, 45 %")
check(cache.books[1].title == mac.books[1].title, "titres identiques au script Mac")
local same_ts = true
for i = 1, math.min(#cache.activity, #mac.activity) do
  if cache.activity[i].ts ~= mac.activity[i].ts or cache.activity[i].book ~= mac.activity[i].book then same_ts = false end
end
check(same_ts, "dates et livres de l'activité identiques au script Mac (conversion ISO -> epoch)")
check(cache.handle == "alice.example.com", "handle sans « @ »")

local function exists(p) local f = io.open(p, "rb"); if f then f:close() return true end end
check(exists(OUT .. "/covers/" .. cache.books[1].hiveId .. ".jpg"), "couverture de ton livre téléchargée")
local n_av = 0
for _, a in ipairs(cache.activity) do if exists(OUT .. "/avatars/" .. a.did:gsub(":", "_") .. ".jpg") then n_av = n_av + 1 end end
check(n_av > 0, "photos de profil téléchargées (" .. n_av .. ")")
local rated = 0
for _, a in ipairs(cache.activity) do if a.rating then rated = rated + 1 end end
check(rated > 0 and cache.activity[1]._status == nil, "notes des abonnés récupérées, champs internes retirés")

-- fiche d'un livre
local d = Sync.fetch_detail("bk_test", OUT)
check(d.rating == "4,39" and d.pages == 300 and d.genres[2] == "Nonfiction", "fiche : note 4,39, pages, genres")
check(d.description == "Bonjour monde", "fiche : description nettoyée du HTML")
check(#d.reviews >= 1 and d.reviews[1].rating == "4,5", "fiche : avis avec note 4,5")
check(Sync.load_detail(OUT, "bk_test").year == 2022, "fiche : relue depuis le disque")

-- connexion
check(Sync.login("@alice.test", "pw") == true and posted and posted:find('"alice.test"', 1, true), "connexion : requête createSession")

-- aide
check(Sync.iso_to_ts("2026-12-20T14:53:55.663Z") == 1797778435, "iso_to_ts")
check(Sync.stars_text(9) == "4,5" and Sync.stars_text(10) == "5" and Sync.stars_text(nil) == nil, "stars_text")
local long = Sync.clean_review(string.rep("é mot ", 100), 50)
check(#long <= 54 and long:sub(-3) == "…" and utf8.len(long) ~= nil, "clean_review : coupe sur un mot, UTF-8 valide")

print(failures == 0 and "SYNC : TOUT EST BON" or ("SYNC : " .. failures .. " ÉCHEC(S)"))
os.exit(failures == 0 and 0 or 1)
