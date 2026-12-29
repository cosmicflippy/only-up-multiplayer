-- ============================================================================
--  Multiplayer pages inside the game's own main menu.
--
--  Buttons are added to the game's menu widget and copy the style of its PLAY
--  button. Nothing is ever written on screen except the buttons themselves:
--  problems go to the log file only.
-- ============================================================================
local Menu = {}

local MENU_CLASS  = "OU_MAINMENU_WB_C"
local PAUSE_CLASS = "OU_PAUSEMENU_WB_C"
local PREFIX      = "OUMP_"                  -- marks this mod's buttons
local CLICK_FN    = "ForceLayoutPrepass"     -- harmless function that buttons call when clicked
local VISIBLE, COLLAPSED = 0, 1
local MAX_NAME    = 20

local net                       -- functions supplied by main.lua
local current = nil             -- pieces of the menu on screen now
local friendIds = {}            -- button name -> SteamID64
local placeNames = {}           -- button name -> milestone to practise from
local friendCount = 0           -- never reused, so every button in a list gets a new name
local pending = nil             -- friend being joined: { id, untilTime }
local base = nil                -- the menu area's original position and size

local function valid(o) return o ~= nil and o:IsValid() end

-- ------------------------------------------------------------- Steam friends
-- Steam keeps the signed-in player's friend names in a local settings file.
local STEAM_BASE = 76561197960265728

local function unescape(s) return (s:gsub("\\(.)", "%1")) end

function Menu.parseFriends(text, ownAccount)
    local friends = {}
    local start = text:find('\n%s*"friends"%s*\n%s*{')
    if not start then return friends end
    local depth, id, name, isGroup = 0, nil, nil, false
    local pos = text:find("{", start, true)
    for line in text:sub(pos):gmatch("[^\r\n]+") do
        local trimmed = line:match("^%s*(.-)%s*$")
        if trimmed == "{" then
            depth = depth + 1
        elseif trimmed == "}" then
            depth = depth - 1
            if depth == 1 and id then
                if name and name ~= "" and not isGroup and id ~= ownAccount then
                    friends[#friends + 1] = { id = string.format("%d", STEAM_BASE + id), name = name }
                end
                id, name, isGroup = nil, nil, false
            elseif depth <= 0 then
                break
            end
        elseif depth == 1 then
            local key = trimmed:match('^"(%d+)"$')
            id, name, isGroup = key and math.tointeger(tonumber(key)), nil, false
            -- Steam groups are in the same section, with much larger numbers.
            if id and id >= 4294967296 then id = nil end
        elseif depth == 2 and id then
            local key, value = trimmed:match('^"([^"]+)"%s+"(.*)"$')
            if key == "name" then name = unescape(value) elseif key == "tag" then isGroup = true end
        end
    end
    return friends
end

local function readRecent()
    local order, n = {}, 0
    local f = io.open(net.root .. "recent.txt", "r")
    if f then
        for line in f:lines() do
            local id = line:match("^%d+$")
            if id and not order[id] then n = n + 1 order[id] = n end
        end
        f:close()
    end
    return order
end

local function remember(id)
    local order = readRecent()
    order[id] = 0
    local ids = {}
    for k in pairs(order) do ids[#ids + 1] = k end
    table.sort(ids, function(a, b) return order[a] < order[b] end)
    local f = io.open(net.root .. "recent.txt", "w")
    if f then f:write(table.concat(ids, "\n", 1, math.min(#ids, 10)), "\n") f:close() end
end

-- Friends you joined recently come first, then everyone else by name.
function Menu.friends()
    local me, steam = tonumber(os.getenv("STEAMID") or ""), os.getenv("SteamPath")
    if not me or not steam then net.log("friend list: Steam details not available") return {} end
    local account = math.tointeger(me) - STEAM_BASE
    local f = io.open(steam .. "/userdata/" .. account .. "/config/localconfig.vdf", "rb")
    if not f then net.log("friend list: Steam's friends file was not found") return {} end
    local text = f:read("*a")
    f:close()
    local list, recent = Menu.parseFriends(text, account), readRecent()
    table.sort(list, function(a, b)
        local ra, rb = recent[a.id] or 999, recent[b.id] or 999
        if ra ~= rb then return ra < rb end
        local na, nb = a.name:lower(), b.name:lower()
        if na ~= nb then return na < nb end
        return a.id < b.id
    end)
    net.log("friend list: " .. #list .. " friends")
    return list
end

local function shorten(name)
    local n = utf8.len(name)
    if not n or n <= MAX_NAME then return name end
    return name:sub(1, utf8.offset(name, MAX_NAME) - 1) .. "..."
end

-- ----------------------------------------------------------- building buttons
local function construct(class, tree, name)
    return StaticConstructObject(StaticFindObject("/Script/UMG." .. class), tree, FName(name))
end

local function makeButton(m, name, label)
    local button = construct("Button", m.tree, PREFIX .. name)
    button:SetStyle(m.play.WidgetStyle)
    local text = construct("TextBlock", m.tree, PREFIX .. name .. "_Text")
    text:SetFont(m.play:GetChildAt(0).Font)
    text:SetText(FText(label))
    button:AddChild(text)
    button.OnClicked:Add(button, FName(CLICK_FN))
    return button
end

local function copySlot(from)
    local p, s = from.Padding, from.Size
    return {
        pad = { Left = p.Left, Top = p.Top, Right = p.Right, Bottom = p.Bottom },
        size = { Value = s.Value, SizeRule = s.SizeRule },
        h = from.HorizontalAlignment, v = from.VerticalAlignment,
    }
end

local function addRow(m, widget, weight)
    local slot, look = m.area:AddChildToVerticalBox(widget), m.look
    slot:SetPadding(look.pad)
    slot:SetSize({ Value = weight or look.size.Value, SizeRule = look.size.SizeRule })
    slot:SetHorizontalAlignment(look.h)
    slot:SetVerticalAlignment(look.v)
end

local PAGES = {
    main    = { Play = true, Multiplayer = true, Settings = true, Exit = true },
    players = { Host = true, Join = true, Back = true },
    friends = { List = true, Back = true },
    climb   = { Continue = true, New = true, Race = true, Practice = true, TestMap = true, Back = true },
    places  = { List = true, Back = true },
}

local function showPage(page)
    local m = current
    m.page = page
    -- Continue and Practice only appear when there is something to continue or practise.
    local saved = page == "climb" and net.saved()
    if saved then m.rows.Continue:GetChildAt(0):SetText(FText("CONTINUE  " .. saved .. " M")) end
    local missing = { Continue = not saved, Practice = page == "climb" and #net.places() == 0 }
    local shown = 0
    for name in pairs(PAGES[page]) do if not missing[name] then shown = shown + 1 end end
    for name, widget in pairs(m.rows) do
        widget:SetVisibility(PAGES[page][name] and not missing[name] and VISIBLE or COLLAPSED)
    end
    -- A list needs more room, so the area grows downwards for it.
    local extra = (page == "friends" or page == "places") and 180 or math.max(shown - 4, 0) * m.height / 4
    m.area.Slot:SetSize({ X = m.width, Y = m.height + extra })
    m.area.Slot:SetPosition({ X = m.x, Y = m.y + extra / 2 })
end

local function fillFriends()
    local m = current
    m.rows.List:ClearChildren()
    friendIds = {}
    for _, friend in ipairs(Menu.friends()) do
        friendCount = friendCount + 1
        local name = "Friend" .. friendCount
        friendIds[PREFIX .. name] = friend.id
        local slot = m.rows.List:AddChild(makeButton(m, name, shorten(friend.name)))
        slot:SetPadding({ Left = 0, Top = 5, Right = 0, Bottom = 5 })
    end
end

local function fillPlaces()
    local m = current
    m.rows.List:ClearChildren()
    placeNames = {}
    for _, place in ipairs(net.places()) do
        friendCount = friendCount + 1
        local name = "Place" .. friendCount
        placeNames[PREFIX .. name] = place
        m.rows.List:AddChild(makeButton(m, name, place:upper())):SetPadding({ Left = 0, Top = 5, Right = 0, Bottom = 5 })
    end
end

local function install(widget)
    local play = widget.Play
    local area = play:GetParent()
    local layout = area.Slot.LayoutData.Offsets
    local m = {
        id = widget:GetAddress(), tree = widget.WidgetTree, area = area, play = play, look = copySlot(play.Slot),
        x = layout.Left, y = layout.Top, width = layout.Right, height = layout.Bottom,
    }
    -- The game keeps its menu and shows the same one again after a level, so our
    -- buttons may already be there. Creating them twice would corrupt the menu.
    local kept = { Play = play, Settings = widget.Settings, Exit = widget.Exit }
    local found = false
    for i = 0, area:GetChildrenCount() - 1 do
        local child = area:GetChildAt(i)
        local name = child:GetFName():ToString()
        if name:sub(1, #PREFIX) == PREFIX then
            kept[name:sub(#PREFIX + 1)] = child
            found = true
        end
    end
    if found then
        m.x, m.y, m.width, m.height = base.x, base.y, base.width, base.height
        m.rows = kept
        current = m
        showPage("main")
        return
    end
    base = { x = m.x, y = m.y, width = m.width, height = m.height }

    local list = construct("ScrollBox", m.tree, PREFIX .. "List")
    list:SetScrollbarThickness({ X = 4, Y = 4 })
    m.rows = {
        Play = play, Settings = widget.Settings, Exit = widget.Exit, List = list,
        Multiplayer = makeButton(m, "Multiplayer", "MULTIPLAYER"),
        Host = makeButton(m, "Host", "HOST"),
        Join = makeButton(m, "Join", "JOIN"),
        Continue = makeButton(m, "Continue", "CONTINUE"),
        New = makeButton(m, "New", "NEW CLIMB"),
        Race = makeButton(m, "Race", "RACE"),
        Practice = makeButton(m, "Practice", "PRACTICE"),
        TestMap = makeButton(m, "TestMap", "TEST MAP"),
        Back = makeButton(m, "Back", "BACK"),
    }
    -- Widgets can only be added at the end, so the last two rows are put back after ours.
    m.rows.Settings:RemoveFromParent()
    m.rows.Exit:RemoveFromParent()
    for _, name in ipairs({ "Multiplayer", "Settings", "Exit", "Host", "Join", "Continue", "New", "Race", "Practice", "TestMap" }) do addRow(m, m.rows[name]) end
    addRow(m, list, 6)
    addRow(m, m.rows.Back)
    current = m
    showPage("main")
    net.log("multiplayer button added to the main menu")
end

-- --------------------------------------------------------------------- clicks
local function onClick(name)
    if not current then return end
    if name == "Multiplayer" then showPage("players")
    elseif name == "Host" then showPage("climb")
    elseif name == "Continue" then net.host("continue")
    elseif name == "New" then net.host("new")
    elseif name == "Race" then net.host("race")
    elseif name == "TestMap" then net.host("test")
    elseif name == "Practice" then fillPlaces() showPage("places")
    elseif placeNames[PREFIX .. name] then net.host("practice " .. placeNames[PREFIX .. name])
    elseif name == "Join" then fillFriends() showPage("friends")
    elseif name == "Back" then
        pending = nil
        net.cancel()
        showPage(({ friends = "players", climb = "players", places = "climb" })[current.page] or "main")
    elseif friendIds[PREFIX .. name] then
        -- Clicking again would restart the attempt, so repeats are ignored for a while.
        local id = friendIds[PREFIX .. name]
        if pending and pending.id == id and os.time() < pending.untilTime then return end
        pending = { id = id, untilTime = os.time() + 20 }
        remember(id)
        net.join(id)
    end
end

-- ----------------------------------------------------------------------- loop
local function onScreen(class)
    for _, w in ipairs(FindAllOf(class) or {}) do
        if valid(w) and w:IsInViewport() then return w end
    end
end

local labelled = 0
local function tick()
    local menu = onScreen(MENU_CLASS)
    if not menu then
        current = nil
    elseif not current or current.id ~= menu:GetAddress() then
        current = nil
        install(menu)
    end

    if not net.connected() then return end
    local pause = onScreen(PAUSE_CLASS)
    if not pause then
        labelled = 0
    elseif labelled ~= pause:GetAddress() then
        labelled = pause:GetAddress()
        pause.Button_ExitToMenu:GetChildAt(0):SetText(FText("Leave Game"))
    end
end

function Menu.start(api)
    net = api
    if not os.getenv("STEAMID") then
        net.log("menu: the game was not started through Steam, so the multiplayer button is off")
        return
    end
    RegisterHook("/Script/UMG.Widget:" .. CLICK_FN, function(self)
        local name = self:get():GetFName():ToString()
        if name:sub(1, #PREFIX) ~= PREFIX then return end
        ExecuteInGameThread(function() net.try("menu click", function() onClick(name:sub(#PREFIX + 1)) end) end)
    end)
    LoopInGameThreadWithDelay(200, function() net.try("menu", tick) end)
end

return Menu
