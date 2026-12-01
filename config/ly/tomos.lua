-- tomos :: ly login background
--
-- ly paints this through its Lua animation hook: draw() runs once per frame
-- and every cell it writes is drawn behind the login box. The mark is plain
-- ASCII so it renders on the KMS console font, and the colours are the same
-- navy/cyan pair the GRUB, plymouth and Hyprland themes use.
--
-- Palette (0xSSRRGGBB, styling byte first):
--   navy   #05080e      accent #25ddff      dim #0b7bd6
local BG = 0x0005080E
local SHADOW = 0x00070D17
local TAGLINE = 0x000B7BD6
local GRADIENT = {
    0x00EAFEFF,
    0x0085F2FF,
    0x0045E7FF,
    0x0025DDFF,
    0x0010B6EF,
    0x000B7BD6,
}

-- Six-row block letters, one space between glyphs.
local GLYPH = {
    T = { "#####", "  #  ", "  #  ", "  #  ", "  #  ", "  #  " },
    O = { " ### ", "#   #", "#   #", "#   #", "#   #", " ### " },
    M = { "#   #", "## ##", "# # #", "#   #", "#   #", "#   #" },
    S = { "#### ", "#    ", " ### ", "    #", "    #", "#### " },
}

local function wordmark(scale)
    local rows = {}
    for line = 1, 6 do
        local row = {}
        for ch in ("TOMOS"):gmatch(".") do
            local glyph = GLYPH[ch][line]
            for i = 1, #glyph do
                row[#row + 1] = string.rep(glyph:sub(i, i), scale)
            end
            row[#row + 1] = string.rep(" ", scale)
        end
        local text = table.concat(row)
        for _ = 1, scale do
            rows[#rows + 1] = text
        end
    end
    return rows
end

local function row_colour(row, rows)
    local step = math.floor((row - 1) * #GRADIENT / rows) + 1
    return GRADIENT[math.min(step, #GRADIENT)]
end

function draw()
    local width, height = ly.width, ly.height
    if not width or not height or width < 40 or height < 16 then
        return
    end

    local scale = (width >= 100 and height >= 34) and 2 or 1
    local rows = wordmark(scale)
    local art_width = #rows[1]
    if art_width + 4 > width then
        return
    end

    -- The box is centred at 62% of the free rows and is about nine rows
    -- tall; the mark sits above it with two rows of air in between.
    local box_top = math.floor((height - 9) * 0.62)
    local x = math.floor((width - art_width) / 2)
    local y = math.max(1, box_top - #rows - 3)

    for i, line in ipairs(rows) do
        ly.putLabel(line, SHADOW, BG, x + 1, y + i)
        ly.putLabel(line, row_colour(i, #rows), BG, x, y + i - 1)
    end

    local tag = "hyprland  -  neon  -  tomos 1.0"
    if #tag <= width then
        ly.putLabel(tag, TAGLINE, BG, math.floor((width - #tag) / 2), y + #rows + 1)
    end
end
