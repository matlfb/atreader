-- Icônes d'atreader : famille Phosphor (licence MIT, voir icons/LICENSE-Phosphor.txt).

local Icons = {}

local ok_icon, IconWidget = pcall(require, "ui/widget/iconwidget")
Icons.dir = (debug.getinfo(1, "S").source:match("^@(.*)shelfui/icons%.lua$") or "") .. "icons/"

-- Taille paire : le centre de l'icône tombe pile sur la ligne du texte, sans demi-pixel d'écart.
function Icons.even(size) return 2 * math.floor(size / 2 + 0.5) end

-- Dessine une icône carrée. white : en blanc, sur fond noir.
function Icons.paint(bb, name, x, y, size, white)
    if not ok_icon then return end
    x, y = math.floor(x + 0.5), math.floor(y + 0.5)
    size = math.max(6, math.floor(size + 0.5))
    local ok, err = pcall(function()
        local ic = IconWidget:new{ file = Icons.dir .. name .. ".svg", width = size, height = size }
        ic:paintTo(bb, x, y)
        ic:free()
        if white then bb:invertRect(x, y, size, size) end
    end)
    if not ok and not Icons.warned then
        Icons.warned = true
        print("atreader: icône " .. name .. " :", err)
    end
end

-- Symboles des textes remplacés par une icône : nom, taille par rapport au texte.
local GLYPHS = {
    ["‹"] = { "caret-left", 0.95 }, ["›"] = { "caret-right", 0.95 }, ["▲"] = { "caret-up", 1.25 }, ["▼"] = { "caret-down", 1.25 },
    ["↩"] = { "arrow-u-up-left", 1.15 }, ["↓"] = { "download-simple", 1.2 }, ["✓"] = { "check", 1 }, ["★"] = { "star", 1 },
}
local SIGNS = { ["−"] = { "minus", 0.8 }, ["+"] = { "plus", 0.8 } }

-- Découpe un texte en morceaux { text } ou { icon, k }. Renvoie nil s'il n'y a aucun symbole.
function Icons.split(str)
    if type(str) ~= "string" then return nil end
    -- + et − seulement sur les boutons (« + », « A + »), pas dans un titre
    local head, sign = str:match("^(A? ?)([−+\226\136\146]+)$")
    if sign and SIGNS[sign] then
        local out = {}
        if head ~= "" then out[1] = { text = head } end
        out[#out + 1] = { icon = SIGNS[sign][1], k = SIGNS[sign][2] }
        return out
    end
    if not str:find("[\226]") then return nil end
    local out, buf, found = {}, {}, false
    for ch in str:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        local g = GLYPHS[ch]
        if g then
            found = true
            if #buf > 0 then out[#out + 1] = { text = table.concat(buf) }; buf = {} end
            out[#out + 1] = { icon = g[1], k = g[2] }
        else
            buf[#buf + 1] = ch
        end
    end
    if not found then return nil end
    if #buf > 0 then out[#out + 1] = { text = table.concat(buf) } end
    return out
end

-- Icônes des fenêtres de KOReader (listes, messages, réseau…) : KOReader prend d'abord celles du dossier
-- « icons » de ses données. Copiées une fois par version, sans toucher à des icônes que tu aurais mises toi-même.
local THEME = 1
function Icons.install_theme(Settings)
    if Settings.get("icon_theme", 0) == THEME then return end
    local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
    if not ok_lfs then return end
    local ok, err = pcall(function()
        local dest = require("datastorage"):getDataDir() .. "/icons"
        local first = Settings.get("icon_theme", 0) == 0
        lfs.mkdir(dest)
        for name in lfs.dir(Icons.dir .. "koreader") do
            if name:match("%.svg$") and not (first and lfs.attributes(dest .. "/" .. name, "mode")) then
                local i = assert(io.open(Icons.dir .. "koreader/" .. name, "rb"))
                local data = i:read("*a"); i:close()
                local o = assert(io.open(dest .. "/" .. name, "wb"))
                o:write(data); o:close()
            end
        end
        Settings.set("icon_theme", THEME)
    end)
    if not ok then print("atreader: icônes :", err) end
end

-- Retire nos icônes du dossier de KOReader (seulement les nôtres : une icône modifiée depuis est laissée).
function Icons.remove_theme(Settings)
    local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
    if not ok_lfs then return end
    pcall(function()
        local dest = require("datastorage"):getDataDir() .. "/icons"
        local function read(path)
            local f = io.open(path, "rb")
            if not f then return nil end
            local d = f:read("*a"); f:close()
            return d
        end
        for name in lfs.dir(Icons.dir .. "koreader") do
            if name:match("%.svg$") then
                local theirs = read(dest .. "/" .. name)
                if theirs and theirs == read(Icons.dir .. "koreader/" .. name) then os.remove(dest .. "/" .. name) end
            end
        end
        lfs.rmdir(dest)                       -- ne fait rien s'il reste des fichiers
    end)
    Settings.set("icon_theme", nil)
end

return Icons
