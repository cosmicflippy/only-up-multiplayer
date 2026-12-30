-- ============================================================================
--  Things drawn on screen: shared building blocks, the "milestone reached"
--  banner, and the names above other players' heads.
-- ============================================================================
local Ui = {}

local GAME_FONT  = "/Game/Maps/MENU_MAP/NotoSansSC-Black_Font.NotoSansSC-Black_Font"
local SPARE_FONT = "/Game/ProMainMenuV3/Fonts/Jost.Jost"
-- The banner wants an elegant serif. The game has none, so it uses one of Windows' own.
local SERIF_FILES = { "C:/Windows/Fonts/pala.ttf", "C:/Windows/Fonts/georgia.ttf", "C:/Windows/Fonts/times.ttf" }
Ui.NOT_CLICKABLE, Ui.COLLAPSED = 3, 1

local net
local function valid(o) return net.valid(o) end
local function addr(o) return o:GetAddress() end

-- ----------------------------------------------------------- building blocks
local serial = 0
local function nextName(class)
    serial = serial + 1
    return FName("OUMP_HUD_" .. class .. serial)
end
function Ui.construct(class, outer)
    return StaticConstructObject(StaticFindObject("/Script/UMG." .. class), outer, nextName(class))
end

local function asset(path)
    local o = StaticFindObject(path)
    if not valid(o) then o = LoadAsset(path) end
    return o
end

-- options: size, color {r,g,b}, alpha, font, typeface, spacing, shadow
function Ui.label(tree, o)
    local t = Ui.construct("TextBlock", tree)
    local font = o.font or asset(GAME_FONT)
    local f = t.Font
    if valid(font) then
        f.FontObject = font
        f.TypefaceFontName = FName(o.typeface or "Default")
    end
    f.Size = o.size
    if o.spacing then f.LetterSpacing = o.spacing end
    t:SetFont(f)
    local c = o.color or { 1, 1, 1 }
    t:SetColorAndOpacity({ SpecifiedColor = { R = c[1], G = c[2], B = c[3], A = o.alpha or 1 }, ColorUseRule = 0 })
    t:SetShadowOffset({ X = 1, Y = 1 })
    t:SetShadowColorAndOpacity({ R = 0, G = 0, B = 0, A = o.shadow or 0.7 })
    return t
end

-- An empty screen layer. Returns the widget and its tree.
function Ui.newWidget(pc)
    local lib = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
    local widget = lib:Create(pc, StaticFindObject("/Script/UMG.UserWidget"), pc)
    if not valid(widget) then error("the game did not create the widget") end
    if not valid(widget.WidgetTree) then widget.WidgetTree = Ui.construct("WidgetTree", widget) end
    return widget, widget.WidgetTree
end

-- -------------------------------------------------------------------- banner
local serif = nil       -- { font, typeface }, worked out once
local function bannerFont(owner)
    if serif and valid(serif.font) then return serif end
    serif = { font = asset(SPARE_FONT), typeface = "Medium" }
    net.try("banner font", function()
        for _, file in ipairs(SERIF_FILES) do
            local f = io.open(file, "rb")
            if f then
                f:close()
                local face = StaticConstructObject(StaticFindObject("/Script/Engine.FontFace"), owner, nextName("Face"))
                face.SourceFilename = file
                face.LoadingPolicy = 1              -- read from the file when needed
                local base = serif.font
                local font = StaticConstructObject(StaticFindObject("/Script/Engine.Font"), owner, nextName("Font"), 0, 0, false, false, base)
                local list = font.CompositeFont.DefaultTypeface.Fonts
                if #list == 0 then error("the copied font has no typefaces") end
                for i = 1, #list do list[i].Font.FontFaceAsset = face end
                serif = { font = font, typeface = list[1].Name:ToString() }
                net.log("banner font: " .. file:match("[^/]+$"))
                return
            end
        end
    end)
    return serif
end

local GOLD = { 0.74, 0.54, 0.19 }
local FADE_IN, HOLD, FADE_OUT = 0.7, 2.6, 1.1
local LAYERS, BAND_HEIGHT = 22, 180
local banner, queue, playing = nil, {}, nil
local SCREEN_SPACE = 1         -- a widget in the world that always faces the player

local function buildBanner(pc)
    local widget, tree = Ui.newWidget(pc)
    local canvas = Ui.construct("CanvasPanel", tree)
    tree.RootWidget = canvas
    -- Above the middle, so it never hides the character or the next jump.
    local function place(child, height)
        local slot = canvas:AddChildToCanvas(child)
        slot:SetAnchors({ Minimum = { X = 0, Y = 0.27 }, Maximum = { X = 1, Y = 0.27 } })
        slot:SetOffsets({ Left = 0, Top = -height / 2, Right = 0, Bottom = height })
    end
    -- The dark band is many faint layers of growing height, so it is darkest in the
    -- middle and fades out up and down.
    for i = 1, LAYERS do
        local layer = Ui.construct("Border", tree)
        layer:SetBrushColor({ R = 0, G = 0, B = 0, A = 0.07 })
        place(layer, BAND_HEIGHT * i / LAYERS)
    end
    local font = bannerFont(pc)
    local function centred(options, pad)
        local box = Ui.construct("VerticalBox", tree)
        local text = Ui.label(tree, options)
        local slot = box:AddChildToVerticalBox(text)
        slot:SetHorizontalAlignment(2)
        slot:SetPadding({ Left = 0, Top = pad, Right = 0, Bottom = 0 })
        place(box, BAND_HEIGHT)
        return text, box
    end
    local b = { widget = widget, world = addr(pc:GetWorld()) }
    b.glow = centred({ size = 46, color = GOLD, alpha = 0.14, font = font.font, typeface = font.typeface, spacing = 160, shadow = 0 }, 44)
    b.title = centred({ size = 46, color = GOLD, font = font.font, typeface = font.typeface, spacing = 160 }, 44)
    b.name = centred({ size = 17, color = { 0.85, 0.8, 0.7 }, alpha = 0.9, spacing = 60 }, 120)
    widget:SetVisibility(Ui.COLLAPSED)
    widget:AddToViewport(5)
    return b
end

-- Shows a milestone. Several at once are shown one after another.
function Ui.announce(title, name)
    if #queue < 6 then queue[#queue + 1] = { title = title:upper(), name = name } end
end

local function drawBanner(pc)
    if banner and (banner.world ~= addr(pc:GetWorld()) or not valid(banner.widget)) then banner, playing = nil, nil end
    if not playing then
        if #queue == 0 then return end
        if not banner then banner = buildBanner(pc) end
        local item = table.remove(queue, 1)
        banner.title:SetText(FText(item.title))
        banner.glow:SetText(FText(item.title))
        banner.name:SetText(FText(item.name))
        banner.widget:SetRenderOpacity(0)
        banner.widget:SetVisibility(Ui.NOT_CLICKABLE)
        playing = os.clock()
    end
    local t = os.clock() - playing
    local total = FADE_IN + HOLD + FADE_OUT
    if t >= total then
        playing = nil
        banner.widget:SetVisibility(Ui.COLLAPSED)
        return
    end
    local alpha = 1
    if t < FADE_IN then alpha = t / FADE_IN elseif t > FADE_IN + HOLD then alpha = (total - t) / FADE_OUT end
    alpha = alpha * alpha * (3 - 2 * alpha)
    banner.widget:SetRenderOpacity(alpha)
    -- The words drift slowly towards the viewer, with a faint glow spreading behind them.
    local s, g = 0.97 + 0.05 * t / total, 1 + 0.07 * t / total
    banner.title:SetRenderScale({ X = s, Y = s })
    banner.glow:SetRenderScale({ X = g, Y = 1 + (g - 1) * 2 })
end

-- ------------------------------------------------------------- pause notice
-- Top right while the player is running, so it stays clear of the path and the
-- character. Top centre when they are standing still anyway.
local note = nil
local function buildNote(pc)
    local widget, tree = Ui.newWidget(pc)
    local canvas = Ui.construct("CanvasPanel", tree)
    tree.RootWidget = canvas
    local back = Ui.construct("Border", tree)
    back:SetBrushColor({ R = 0, G = 0, B = 0, A = 0.5 })
    back:SetPadding({ Left = 20, Top = 10, Right = 20, Bottom = 12 })
    local column = Ui.construct("VerticalBox", tree)
    back:SetContent(column)
    local n = { widget = widget, world = addr(pc:GetWorld()), shown = {} }
    for _, part in ipairs({ { "title", 15, 1 }, { "big", 28, 1 }, { "small", 12, 0.85 } }) do
        local text = Ui.label(tree, { size = part[2], alpha = part[3], color = part[1] == "big" and { 1, 0.8, 0.35 } or nil })
        column:AddChildToVerticalBox(text):SetHorizontalAlignment(2)
        n[part[1]] = text
    end
    n.slot = canvas:AddChildToCanvas(back)
    n.slot:SetAutoSize(true)
    widget:AddToViewport(4)
    return n
end

-- info: { title, big, small, stopped } or nil to hide it
function Ui.notice(pc, info)
    if note and (note.world ~= addr(pc:GetWorld()) or not valid(note.widget)) then note = nil end
    if not info then
        if note and note.visible ~= false then note.visible = false note.widget:SetVisibility(Ui.COLLAPSED) end
        return
    end
    if not note then note = buildNote(pc) end
    for _, part in ipairs({ "title", "big", "small" }) do
        if note.shown[part] ~= info[part] then
            note.shown[part] = info[part]
            note[part]:SetText(FText(info[part]))
            note[part]:SetVisibility(info[part] == "" and Ui.COLLAPSED or Ui.NOT_CLICKABLE)
        end
    end
    local x = info.stopped and 0.5 or 1
    if note.x ~= x then
        note.x = x
        note.slot:SetAnchors({ Minimum = { X = x, Y = 0 }, Maximum = { X = x, Y = 0 } })
        note.slot:SetAlignment({ X = x, Y = 0 })
        note.slot:SetPosition({ X = info.stopped and 0 or -28, Y = 28 })
    end
    if note.visible ~= true then note.visible = true note.widget:SetVisibility(Ui.NOT_CLICKABLE) end
end

-- --------------------------------------------------------------- key prompts
-- "E  Call it back", low in the middle. Each kind has its own place on screen.
local PROMPT_AT = { ride = 0.84, practice = 0.92, race = 0.92, watch = 0.13 }
local prompts = {}          -- kind -> { widget, key, text, words, world }
local function buildPrompt(pc, height)
    local widget, tree = Ui.newWidget(pc)
    local canvas = Ui.construct("CanvasPanel", tree)
    tree.RootWidget = canvas
    local back = Ui.construct("Border", tree)
    back:SetBrushColor({ R = 0, G = 0, B = 0, A = 0.45 })
    back:SetPadding({ Left = 12, Top = 8, Right = 18, Bottom = 8 })
    local row = Ui.construct("HorizontalBox", tree)
    back:SetContent(row)
    local key = Ui.construct("Border", tree)
    key:SetBrushColor({ R = 1, G = 1, B = 1, A = 0.9 })
    key:SetPadding({ Left = 11, Top = 2, Right = 11, Bottom = 3 })
    key:SetContent(Ui.label(tree, { size = 16, color = { 0.02, 0.02, 0.02 }, shadow = 0 }))
    row:AddChildToHorizontalBox(key):SetVerticalAlignment(2)
    local text = Ui.label(tree, { size = 16 })
    local slot = row:AddChildToHorizontalBox(text)
    slot:SetVerticalAlignment(2)
    slot:SetPadding({ Left = 12, Top = 0, Right = 0, Bottom = 0 })
    local place = canvas:AddChildToCanvas(back)
    place:SetAnchors({ Minimum = { X = 0.5, Y = height }, Maximum = { X = 0.5, Y = height } })
    place:SetAlignment({ X = 0.5, Y = 0.5 })
    place:SetAutoSize(true)
    widget:SetVisibility(Ui.COLLAPSED)
    widget:AddToViewport(3)
    return { widget = widget, key = key, text = text, world = addr(pc:GetWorld()) }
end

-- words: what to say, or nil to hide it. key: the key to press, or nil for words only.
function Ui.prompt(pc, kind, words, key)
    local p = prompts[kind]
    if p and (p.world ~= addr(pc:GetWorld()) or not valid(p.widget)) then p, prompts[kind] = nil, nil end
    if not words then
        if p and p.words then p.words = nil p.widget:SetVisibility(Ui.COLLAPSED) end
        return
    end
    if not p then p = buildPrompt(pc, PROMPT_AT[kind]) prompts[kind] = p end
    if p.words == words then return end
    if not p.words then p.widget:SetVisibility(Ui.NOT_CLICKABLE) end
    p.words = words
    p.text:SetText(FText(words))
    p.key:SetVisibility(key and Ui.NOT_CLICKABLE or Ui.COLLAPSED)
    if key then p.key:GetContent():SetText(FText(key)) end
end

-- ---------------------------------------------------------------- plain texts
-- Large words or a clock, without a backing.
local TEXT_AT = { count = { y = 0.36, size = 96, color = { 1, 0.8, 0.35 } }, clock = { y = 0.045, size = 24 } }
local texts = {}            -- kind -> { widget, text, words, world }
function Ui.text(pc, kind, words)
    local t = texts[kind]
    if t and (t.world ~= addr(pc:GetWorld()) or not valid(t.widget)) then t, texts[kind] = nil, nil end
    if not words and not (t and t.words) then return end
    if not t then
        local look = TEXT_AT[kind]
        local widget, tree = Ui.newWidget(pc)
        local canvas = Ui.construct("CanvasPanel", tree)
        tree.RootWidget = canvas
        local text = Ui.label(tree, { size = look.size, color = look.color, shadow = 0.9 })
        local slot = canvas:AddChildToCanvas(text)
        slot:SetAnchors({ Minimum = { X = 0.5, Y = look.y }, Maximum = { X = 0.5, Y = look.y } })
        slot:SetAlignment({ X = 0.5, Y = 0.5 })
        slot:SetAutoSize(true)
        widget:SetVisibility(Ui.COLLAPSED)
        widget:AddToViewport(4)
        t = { widget = widget, text = text, world = addr(pc:GetWorld()) }
        texts[kind] = t
    end
    if t.words == words then return end
    if not words or not t.words then t.widget:SetVisibility(words and Ui.NOT_CLICKABLE or Ui.COLLAPSED) end
    t.words = words
    if words then t.text:SetText(FText(words)) end
end

-- --------------------------------------------------------------------- table
local COLUMNS, LINES = 8, 5
local grid = nil
local function buildTable(pc)
    local widget, tree = Ui.newWidget(pc)
    local canvas = Ui.construct("CanvasPanel", tree)
    tree.RootWidget = canvas
    local back = Ui.construct("Border", tree)
    back:SetBrushColor({ R = 0, G = 0, B = 0, A = 0.62 })
    back:SetPadding({ Left = 26, Top = 14, Right = 26, Bottom = 16 })
    local row = Ui.construct("HorizontalBox", tree)
    back:SetContent(row)
    local g = { widget = widget, world = addr(pc:GetWorld()), columns = {}, cells = {}, shown = {} }
    for c = 1, COLUMNS do
        local column = Ui.construct("VerticalBox", tree)
        row:AddChildToHorizontalBox(column):SetPadding({ Left = c == 1 and 0 or 26, Top = 0, Right = 0, Bottom = 0 })
        g.columns[c], g.cells[c], g.shown[c] = column, {}, {}
        for l = 1, LINES do
            local text = Ui.label(tree, l == 1 and { size = 10, color = { 1, 0.8, 0.35 }, spacing = 60 } or { size = 15 })
            local slot = column:AddChildToVerticalBox(text)
            slot:SetPadding({ Left = 0, Top = l == 1 and 0 or 7, Right = 0, Bottom = 0 })
            slot:SetHorizontalAlignment(c == 1 and 1 or 3)
            g.cells[c][l] = text
        end
    end
    local slot = canvas:AddChildToCanvas(back)
    slot:SetAnchors({ Minimum = { X = 0.5, Y = 0.1 }, Maximum = { X = 0.5, Y = 0.1 } })
    slot:SetAlignment({ X = 0.5, Y = 0 })
    slot:SetAutoSize(true)
    widget:SetVisibility(Ui.COLLAPSED)
    widget:AddToViewport(6)
    return g
end

-- columns: lists of texts, the first being the heading. nil hides the table.
function Ui.table(pc, columns)
    if grid and (grid.world ~= addr(pc:GetWorld()) or not valid(grid.widget)) then grid = nil end
    if not columns then
        if grid and grid.on then grid.on = false grid.widget:SetVisibility(Ui.COLLAPSED) end
        return
    end
    grid = grid or buildTable(pc)
    for c = 1, COLUMNS do
        for l = 1, LINES do
            local words = columns[c] and columns[c][l] or ""
            if grid.shown[c][l] ~= words then
                grid.shown[c][l] = words
                grid.cells[c][l]:SetText(FText(words))
                grid.cells[c][l]:SetVisibility(words == "" and Ui.COLLAPSED or Ui.NOT_CLICKABLE)
            end
        end
        local used = columns[c] ~= nil
        if grid.shown[c].used ~= used then
            grid.shown[c].used = used
            grid.columns[c]:SetVisibility(used and Ui.NOT_CLICKABLE or Ui.COLLAPSED)
        end
    end
    if not grid.on then grid.on = true grid.widget:SetVisibility(Ui.NOT_CLICKABLE) end
end

-- --------------------------------------------------------------------- marks
-- A place in the world that somebody points out, visible through walls.
local marks = {}            -- player id -> { part, text, name, at, untilTime }
local MARK_COLOR = { 1, 0.8, 0.35 }
function Ui.mark(pc, id, name, at, seconds)
    local m = marks[id]
    if m and not valid(m.part) then m = nil end
    if not m then
        local widget, tree = Ui.newWidget(pc)
        local column = Ui.construct("VerticalBox", tree)
        tree.RootWidget = column
        local text = Ui.label(tree, { size = 13, shadow = 0.9 })
        local arrow = Ui.label(tree, { size = 20, color = MARK_COLOR, shadow = 0.9 })
        arrow:SetText(FText("\u{25BC}"))
        column:AddChildToVerticalBox(text):SetHorizontalAlignment(2)
        column:AddChildToVerticalBox(arrow):SetHorizontalAlignment(2)
        local zero = { Rotation = { X = 0, Y = 0, Z = 0, W = 1 }, Translation = { X = 0, Y = 0, Z = 0 }, Scale3D = { X = 1, Y = 1, Z = 1 } }
        local part = pc.Pawn:AddComponentByClass(StaticFindObject("/Script/UMG.WidgetComponent"), false, zero, false)
        if not valid(part) then error("the game did not add the mark") end
        part:SetCollisionEnabled(0)
        part:SetWidgetSpace(SCREEN_SPACE)
        part:SetDrawAtDesiredSize(true)
        part:SetPivot({ X = 0.5, Y = 1 })
        part:SetAbsolute(true, true, true)          -- stays in the world while the character moves
        part:SetWidget(widget)
        m = { part = part, text = text, widget = widget }
        marks[id] = m
    end
    m.part:K2_SetWorldLocation(at, false, {}, true)
    m.name, m.at, m.untilTime, m.words = name, at, os.clock() + seconds, nil
    m.part:SetVisibility(true, true)
end

function Ui.drawMarks(pc)
    if next(marks) == nil then return end
    local l = pc.Pawn:K2_GetActorLocation()
    for id, m in pairs(marks) do
        local left = m.untilTime and m.untilTime - os.clock()
        if not valid(m.part) then marks[id] = nil
        elseif left and left <= 0 then
            m.untilTime = nil
            m.part:SetVisibility(false, true)
        elseif left then
            local metres = math.sqrt((l.X - m.at.X) ^ 2 + (l.Y - m.at.Y) ^ 2 + (l.Z - m.at.Z) ^ 2) / 100
            local words = string.format("%s  %.0f m", m.name, metres)
            if m.words ~= words then m.words = words m.text:SetText(FText(words)) end
            m.widget:SetRenderOpacity(math.min(left, 1))
        end
    end
end

-- ---------------------------------------------------------------- name tags
local ABOVE_FEET = 192      -- just above the hair
local tags = {}             -- pawn address -> { part, text, name, scale }

local function makeTag(pc, pawn, name)
    local widget, tree = Ui.newWidget(pc)
    local text = Ui.label(tree, { size = 13, shadow = 0.9 })
    text:SetText(FText(name))
    tree.RootWidget = text
    local at = { Rotation = { X = 0, Y = 0, Z = 0, W = 1 }, Translation = { X = 0, Y = 0, Z = 0 }, Scale3D = { X = 1, Y = 1, Z = 1 } }
    local part = pawn:AddComponentByClass(StaticFindObject("/Script/UMG.WidgetComponent"), false, at, false)
    if not valid(part) then error("the game did not add the name tag") end
    part:SetCollisionEnabled(0)
    part:SetWidgetSpace(SCREEN_SPACE)
    part:SetDrawAtDesiredSize(true)
    part:SetPivot({ X = 0.5, Y = 1 })
    -- The visible body moves more smoothly than the invisible capsule around it.
    part:K2_AttachToComponent(pawn.Mesh, FName("None"), 0, 0, 0, false)
    part:K2_SetRelativeLocation({ X = 0, Y = 0, Z = ABOVE_FEET }, false, {}, true)
    part:SetWidget(widget)
    net.log("name tag added")
    return { part = part, text = text, name = name }
end

-- players: list of { pawn, name, mine }
function Ui.nameTags(pc, players)
    local here = {}
    for _, p in ipairs(players) do
        if not p.mine then
            local key = addr(p.pawn)
            here[key] = true
            local tag = tags[key]
            if not tag or not valid(tag.part) then
                tag = makeTag(pc, p.pawn, p.name)
                tags[key] = tag
            end
            if tag.name ~= p.name then
                tag.name = p.name
                tag.text:SetText(FText(p.name))
            end
            -- Far away players get a slightly smaller, fainter name.
            local a, b = p.pawn:K2_GetActorLocation(), pc.Pawn:K2_GetActorLocation()
            local metres = math.sqrt((a.X - b.X) ^ 2 + (a.Y - b.Y) ^ 2 + (a.Z - b.Z) ^ 2) / 100
            local s = 1 - 0.3 * math.min(metres / 100, 1)
            if math.abs((tag.scale or 0) - s) > 0.01 then
                tag.scale = s
                tag.text:SetRenderScale({ X = s, Y = s })
                tag.text:SetRenderOpacity(s)
            end
        end
    end
    for key in pairs(tags) do if not here[key] then tags[key] = nil end end
end

-- ---------------------------------------------------------------------- loop
function Ui.reset() banner, queue, playing, tags, note, prompts, texts, grid, marks = nil, {}, nil, {}, nil, {}, {}, nil, {} end

function Ui.start(api)
    net = api
    LoopInGameThreadWithDelay(16, function()
        if not playing and #queue == 0 then return end
        net.try("banner", function()
            local pc = net.controller()
            if pc then drawBanner(pc) end
        end)
    end)
end

return Ui
