-- Écran de veille : l'arobase de l'Atmosphere remplace le logo de KOReader, celui qui
-- s'affiche quand il n'y a pas de couverture à montrer. Couvertures et images perso : inchangées.

local Sleep = {}

local KO_LOGO = "resources/koreader.png"

-- Image plein écran (portrait) : arobase noire sur blanc, ou blanche sur noir en mode sombre.
function Sleep.logo()
    local Blitbuffer = require("ffi/blitbuffer")
    local RenderImage = require("ui/renderimage")
    local Screen = require("device").screen
    local w = math.min(Screen:getWidth(), Screen:getHeight())
    local h = math.max(Screen:getWidth(), Screen:getHeight())
    local size = math.floor(w * 0.4)
    local svg = RenderImage:renderSVGImageFile(require("shelfui/icons").dir .. "atmosphere.svg", size, size)
    if not svg then return nil end
    local bb = Blitbuffer.new(w, h, Screen.bb:getType())
    bb:fill(Blitbuffer.COLOR_WHITE)
    bb:alphablitFrom(svg, math.floor((w - svg:getWidth()) / 2), math.floor((h - svg:getHeight()) / 2),
        0, 0, svg:getWidth(), svg:getHeight())
    svg:free()
    if Screen.night_mode then bb:invertRect(0, 0, w, h) end
    return bb
end

function Sleep.install()
    local ok, Screensaver = pcall(require, "ui/screensaver")
    if not ok or type(Screensaver) ~= "table" or not Screensaver.setup or Screensaver._atreader then return end
    Screensaver._atreader = true
    local setup = Screensaver.setup
    Screensaver.setup = function(self, ...)
        setup(self, ...)
        if self.image_file ~= KO_LOGO then return end
        if require("shelfui/settings").get("setup") ~= "full" then return end
        local done, bb = pcall(Sleep.logo)
        if done and bb then             -- sinon le logo de KOReader reste
            self.image, self.image_file = bb, nil
        end
    end
end

return Sleep
