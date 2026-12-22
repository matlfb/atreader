-- Retour visuel des touches : la touche s'inverse (noire, lettre blanche) pendant l'appui.
-- KOReader ne dessine qu'un mince liseré, presque invisible sur l'encre électronique.
-- S'applique à tous les claviers : atreader, Wi-Fi, recherche, notes.

local Keyboard = {}

local SHOWN = 60000      -- µs laissées à l'écran pour afficher la touche noire avant de continuer

local function patch_key(VK)
    if type(VK) ~= "table" or type(VK.invert) ~= "function" or VK._atreader_feedback then return end
    VK._atreader_feedback = true
    local UIManager = require("ui/uimanager")
    local Screen = require("device").screen
    local orig = VK.invert
    VK.invert = function(key, invert, hold)
        local frame = key[1]
        local d = frame and frame.dimen
        if hold or not (d and d.w and d.w > 0) or not require("shelfui/settings").use("keyboard") then return orig(key, invert, hold) end
        if invert then
            Screen.bb:invertRect(d.x, d.y, d.w, d.h)
            UIManager:setDirty(nil, "fast", d)
            UIManager:forceRePaint()
            UIManager:yieldToEPDC(SHOWN)
        else
            UIManager:widgetRepaint(frame, d.x, d.y)
            UIManager:setDirty(nil, "ui", d)
        end
    end
end

function Keyboard.install()
    local ok, VirtualKeyboard = pcall(require, "ui/widget/virtualkeyboard")
    if not ok or type(VirtualKeyboard) ~= "table" or type(VirtualKeyboard.addKeys) ~= "function"
        or VirtualKeyboard._atreader_feedback then return end
    VirtualKeyboard._atreader_feedback = true
    -- la classe des touches n'est pas exportée : on la retrouve à partir de la première touche créée
    local orig = VirtualKeyboard.addKeys
    VirtualKeyboard.addKeys = function(kb, ...)
        local r = orig(kb, ...)
        pcall(function()
            local mt = getmetatable(kb.layout[1][1])
            patch_key(mt and mt.__index)
        end)
        return r
    end
end

return Keyboard
