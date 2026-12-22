-- Session : mot de passe jamais gardé, renouvellement, expiration locale, révocation.
-- Usage : lua session_test.lua <pluginDir>
package.path = arg[1] .. "/?.lua;" .. package.path
local function enc(t) local o = {} for k, v in pairs(t) do o[#o + 1] = k .. "=" .. tostring(v) end table.sort(o) return table.concat(o, "&") end
package.preload["json"] = function() return { encode = enc, decode = function(s) return s end } end
local online = true
package.loaded["shelfui/progress"] = { online = function() return online end }
local Sync, Settings, S = require("shelfui/sync"), require("shelfui/settings"), require("shelfui/session")
local function b64(s)
  local a, out = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_", {}
  for i = 1, #s, 3 do
    local x, y, z = s:byte(i, i + 2); local n = x * 65536 + (y or 0) * 256 + (z or 0)
    for k = 1, (z and 4 or y and 3 or 2) do local d = math.floor(n / 64 ^ (4 - k)) % 64 + 1; out[#out + 1] = a:sub(d, d) end
  end
  return table.concat(out)
end
local function jwt(exp) return "h." .. b64('{"scope":"x","exp":' .. exp .. '}') .. ".s" end
Sync.resolve = function() return "did:plc:x" end; Sync.pds_of = function() return "https://pds.example" end
local log, status, n = {}, 200, 0
Sync.http = function(url, o)
  local m = url:match("server%.(%w+)$"); log[#log + 1] = { m = m, auth = o.headers.Authorization, body = o.body }
  if status ~= 200 then return "{}", status end
  n = n + 1
  return { did = "did:plc:x", accessJwt = jwt(os.time() + (m == "createSession" and 10 or 7200)), refreshJwt = "r" .. n }, 200
end
local function check(c, m) if not c then error("ECHEC: " .. m, 2) end end
Settings.set("handle", "alice.example")
check(not S.ready(), "pas connecté au départ")
check(S.expiry(jwt(1234567890)) == 1234567890, "lecture de la date du jeton")
check(S.login("@alice.example", "secret") and S.ready() and Settings.get("app_password") == nil, "connexion, mot de passe non gardé")
local s = S.open()
check(log[#log].m == "refreshSession" and log[#log].auth == "Bearer r1" and log[#log].body == "", "jeton bientôt périmé : renouvelé avec le jeton de renouvellement")
local before = #log; S.open(); check(#log == before, "jeton valide : aucune requête")
Settings.set("session_days", 7); check(S.ready(), "dans la durée choisie")
local real = os.time; os.time = function(t) return t and real(t) or real() + 8 * 86400 end
check(not S.ready() and not pcall(S.open), "durée choisie dépassée : reconnexion demandée")
online = false; S.maintain(); check(#log == before and #Settings.get("session_revoke") == 1, "hors ligne : révocation en attente")
online = true; S.maintain(); check(log[#log].m == "deleteSession" and #Settings.get("session_revoke") == 0, "en ligne : session révoquée sur le serveur")
os.time = real; Settings.set("session_days", 0)
Settings.set("app_password", "ancien"); check(S.ready(), "ancienne version : toujours connecté")
S.maintain(); check(log[#log - 1].m == "createSession" and Settings.get("app_password") == nil and S.ready(), "ancien mot de passe échangé puis effacé")
status = 401; os.time = function(t) return t and real(t) or real() + 3 * 3600 end
local ok, err = pcall(S.open)
check(not ok and tostring(err):find("reconnecte", 1, true) and not S.ready(), "session révoquée ailleurs : reconnexion demandée")
Settings.set("app_password", "ancien"); status = 500; S.maintain()
check(Settings.get("app_password") == "ancien", "échec du serveur : rien n'est effacé")
print("SESSION OK")
