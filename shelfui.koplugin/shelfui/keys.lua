-- atreader aux boutons, pour les liseuses sans écran tactile (Kindle 2, DX, 3 et 4) ou avec une croix.
-- Les écrans d'atreader sont faits de zones à toucher (self._hits) : la croix déplace un cadre de l'une à
-- l'autre, le bouton du milieu « touche » celle qui est encadrée. Le cadre est dessiné en inversant les pixels :
-- le redessiner au même endroit l'efface, donc le déplacer ne redessine pas la page (ces liseuses sont lentes).

local Device = require("device")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
local Screen = Device.screen

local Keys = {}

function Keys.available() return Device.hasDPad and Device:hasDPad() or false end
function Keys.touchless() return Keys.available() and not Device:isTouchDevice() end

local function mid(r) return r.x + r.w / 2, r.y + r.h / 2 end

-- Zones utilisables : pas les caches, ni ce qui est recouvert, ni les flèches ▲ ▼ (la croix fait défiler seule).
local function targets(w)
    local out, band = {}, false
    for i, h in ipairs(w._hits) do
        -- tout ce qui est dessiné après le cache est dans le bandeau fixe du haut
        if h.tag == "mask" then band = true elseif band and h.tag ~= "nav" then h.fixed = true end
        if h.tag ~= "mask" and h.tag ~= "scroll" and h.w > 0 and h.h > 0 then
            local cx, cy = mid(h)
            local free = true
            for j = i + 1, #w._hits do
                local o = w._hits[j]
                if cx >= o.x and cx < o.x + o.w and cy >= o.y and cy < o.y + o.h then free = false; break end
            end
            if free and cx >= 0 and cx < w.fullW and cy >= 0 and cy < w.H then out[#out + 1] = h end
        end
    end
    return out
end

-- Écart entre deux intervalles (0 s'ils se chevauchent).
local function gap(a0, a1, b0, b1) return math.max(0, b0 - a1, a0 - b1) end

-- La zone la plus proche dans une direction, ou rien.
local function neighbour(list, from, dir)
    local fx, fy = mid(from)
    local best, score
    for _, h in ipairs(list) do
        if h ~= from then
            local x, y = mid(h)
            local main, side
            if dir == "Up" or dir == "Down" then
                main = dir == "Down" and h.y - (from.y + from.h) or from.y - (h.y + h.h)
                side = gap(from.x, from.x + from.w, h.x, h.x + h.w) * 2 + math.abs(x - fx) * 0.05
                if (y - fy) * (dir == "Down" and 1 or -1) <= 0 then main = nil end
            else
                main = dir == "Right" and h.x - (from.x + from.w) or from.x - (h.x + h.w)
                -- à gauche et à droite : seulement sur la même ligne
                if gap(from.y, from.y + from.h, h.y, h.y + h.h) > 0 then main = nil end
                side = math.abs(y - fy) * 0.5
                if (x - fx) * (dir == "Right" and 1 or -1) <= 0 then main = nil end
            end
            -- les zones se chevauchent un peu (bords), mais pas plus que de moitié
            if main and main >= -math.min(from.h, h.h, from.w, h.w) / 2 then
                local s = math.max(0, main) + side
                if not score or s < score then best, score = h, s end
            end
        end
    end
    return best
end

local function closest(list, x, y)
    local best, score
    for _, h in ipairs(list) do
        local dx, dy = gap(x, x, h.x, h.x + h.w), gap(y, y, h.y, h.y + h.h)
        local cx, cy = mid(h)
        local s = dx + dy + (math.abs(cx - x) + math.abs(cy - y)) * 0.05
        if not score or s < score then best, score = h, s end
    end
    return best
end

local function frame(w, bb, r)
    local t = w.p(4)
    local x, y = math.max(0, r.x), math.max(0, r.y)
    local rw, rh = math.min(r.x + r.w, w.fullW) - x, math.min(r.y + r.h, w.H) - y
    if rw <= 2 * t or rh <= 2 * t then return end
    bb:invertRect(x, y, rw, t)
    bb:invertRect(x, y + rh - t, rw, t)
    bb:invertRect(x, y + t, t, rh - 2 * t)
    bb:invertRect(x + rw - t, y + t, t, rh - 2 * t)
end

-- Après chaque dessin : la zone encadrée est retrouvée (par son nom, sinon par sa place).
function Keys.paint(w, bb)
    w._framed = nil
    if not w._keys_on then return end
    local list = targets(w)
    if #list == 0 then return end
    local screen = w:_keyScreen()
    local a = w._anchor
    local pick
    if a and a.screen == screen then
        if a.tag then for _, h in ipairs(list) do if h.tag == a.tag then pick = h; break end end end
        if not pick then
            local rest = {}
            for _, h in ipairs(list) do if h.tag ~= "nav" then rest[#rest + 1] = h end end
            pick = closest(a.nav and list or (#rest > 0 and rest or list), a.x, a.y)
        end
    else
        pick = w:_keyFirst(list) or list[1]
    end
    Keys.keep(w, pick)
    w._framed = pick
    frame(w, bb, pick)
end

function Keys.keep(w, h)
    local x, y = mid(h)
    w._anchor = { screen = w:_keyScreen(), tag = h.tag, x = x, y = y, nav = h.tag == "nav" }
    if h.tag == "nav" then w._anchor.tag = nil end
end

local function move_to(w, h)
    local old = w._framed
    local bb = Screen.bb
    if old then frame(w, bb, old) end
    frame(w, bb, h)
    w._framed = h
    Keys.keep(w, h)
    for _, r in ipairs({ old or h, h }) do
        UIManager:setDirty(nil, "ui", Geom:new{ x = math.max(0, r.x), y = math.max(0, r.y), w = math.min(r.w, w.fullW), h = math.min(r.h, w.H) })
    end
end

function Keys.move(w, dir)
    if not w._keys_on then            -- liseuse tactile avec une croix : le cadre n'arrive qu'au premier appui
        w._keys_on = true
        UIManager:setDirty(w, "ui")
        return true
    end
    local from = w._framed
    if not from then return true end
    if from.slide and (dir == "Left" or dir == "Right") then
        from.slide(dir == "Right" and 1 or -1)
        return true
    end
    local list = targets(w)
    local to = neighbour(list, from, dir)
    -- le reste de la liste passe avant la barre du bas (ou le bandeau du haut)
    if dir == "Up" or dir == "Down" then
        local d = dir == "Down" and 1 or -1
        local leaving = not to or (from.tag ~= "nav" and (to.tag == "nav" or to.fixed)) and not from.fixed
        if leaving and from.tag ~= "nav" then
            local moved = w:_keyScroll(d)
            if moved then
                local x = mid(from)
                w._anchor = { screen = w:_keyScreen(), x = x, y = d > 0 and from.y + from.h - moved + w.p(12) or from.y + moved - w.p(12) }
                return true
            end
        end
    end
    if to then move_to(w, to)
    elseif dir == "Left" or dir == "Right" then
        -- rien à côté : comme un glissement du doigt (livre en cours suivant, autres recommandations…)
        local x, y = mid(from)
        w:_onSwipe({ direction = dir == "Right" and "west" or "east", pos = Geom:new{ x = x, y = y, w = 0, h = 0 } })
    end
    return true
end

function Keys.press(w)
    if not w._keys_on then w._keys_on = true; UIManager:setDirty(w, "ui"); return true end
    local h = w._framed
    if h and not h.slide then
        local x, y = mid(h)
        h.fn(Geom:new{ x = x, y = y, w = 0, h = 0 })
    end
    return true
end

-- Branche les boutons sur une fenêtre d'atreader.
function Keys.install(w)
    if not Keys.available() then return end
    w._keys_on = Keys.touchless()
    local group = Device.input.group
    for _, d in ipairs({ "Up", "Down", "Left", "Right" }) do
        w.key_events["Key" .. d] = { { d }, event = "KeyMove", args = d }
    end
    w.key_events.KeyPress_ = { { "Press" }, event = "KeyChoose" }
    w.key_events.KeyPgFwd = { { group.PgFwd }, event = "KeyPage", args = 1 }
    w.key_events.KeyPgBack = { { group.PgBack }, event = "KeyPage", args = -1 }
    w.onKeyMove = Keys.move
    w.onKeyChoose = Keys.press
    w.onKeyPage = function(self, d) self:_keyPage(d); return true end
end

return Keys
