-- QuestOrb. MIT-style, do what you like with it.
--
-- Quest-item orb for WoW Forever (Interface 16001), same visual family as
-- ShardOrb: masked discs, thin dark orbit buttons, macros set at CreateFrame.
-- Center is the usable item for the quest you are on. The ring is everyone
-- else's. Forever silently ignores later SetAttribute on a used
-- SecureActionButton, so a change hides the old button and creates a new
-- named frame with type/macrotext set once. That rewrite is out of combat only.

local ADDON = ...

local SPHERE_SIZE = 64
local BUTTON_SIZE = 30
local MAX_ORBIT = 8
local ORBIT_RADIUS = 54
local BORDER_THICKNESS = 3
local SPHERE_OUTER_THICKNESS = 3 -- solid black rim (no segmented gold)
-- Square item art sits inside this so corners stay under the round sphere.
local ICON_INSET = 8
local ICON_TEXCOORD = 0.08
local LOGIN_POLL_SECONDS = 20
local LOGIN_POLL_INTERVAL = 0.5
local SCAN_INTERVAL = 0.2

local CIRCLE_MASK = "Interface\\CharacterFrame\\TempPortraitAlphaMask"
local BORDER_COLOR = { 0, 0, 0, 1 }
local EMPTY_INNER = { 0.10, 0.08, 0.04, 1 }
local GLASS = { 0, 0, 0, 0.35 }
local PREFIX = "|cffffcc40QuestOrb|r: "

local sphere
local centerBtn
local centerSerial = 0
local orbitButtons = {}
local orbitSerial = {}
local innerFill, innerIcon, countText
local RestorePosition, ApplyScale, SavePosition
local ScanAndApply, RebuildCenter, RebuildOrbit
local applyDirty, centerSig, orbitSig
local lastCredit
local loginLeft = 0
local elapsedAcc = 0
local BuildError, didInit

----------------------------------------------------------------------
-- Secrets / helpers
----------------------------------------------------------------------

local function IsSecret(v)
    return issecretvalue ~= nil and issecretvalue(v)
end

local function ReadableNumber(v)
    if v == nil or IsSecret(v) then return nil end
    return tonumber(v)
end

local function ReadableString(v)
    if v == nil or IsSecret(v) then return nil end
    if type(v) ~= "string" then return nil end
    return v
end

local function FlagTrue(v)
    if v == nil or IsSecret(v) then return false end
    return v == true
end

local function CombatLocked()
    return InCombatLockdown ~= nil and InCombatLockdown()
end

local function Print(msg)
    print(PREFIX .. tostring(msg))
end

local function UnpackColor(c)
    if not c then return 0, 0, 0, 1 end
    return c[1] or 0, c[2] or 0, c[3] or 0, c[4] or 1
end

----------------------------------------------------------------------
-- Saved variables
----------------------------------------------------------------------

local function EnsureDB()
    if type(QuestOrbDB) ~= "table" then QuestOrbDB = {} end
    if QuestOrbDB.locked == nil then QuestOrbDB.locked = false end
    if QuestOrbDB.bags == nil then QuestOrbDB.bags = false end
    if QuestOrbDB.autohide == nil then QuestOrbDB.autohide = true end
    local mode = QuestOrbDB.mode
    if mode ~= "super" then mode = "auto" end
    QuestOrbDB.mode = mode
    local scale = ReadableNumber(QuestOrbDB.scale)
    if not scale then scale = 1 end
    if scale < 0.6 then scale = 0.6 end
    if scale > 2.0 then scale = 2.0 end
    QuestOrbDB.scale = scale
    return QuestOrbDB
end

----------------------------------------------------------------------
-- Circle art (MaskTexture objects; SetMask(path) is ignored here)
----------------------------------------------------------------------

local function MaskedDisc(parent, layer, inset, color, sub)
    local tex = parent:CreateTexture(nil, layer, nil, sub)
    tex:SetPoint("TOPLEFT", parent, "TOPLEFT", inset, -inset)
    tex:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -inset, inset)
    local mask = parent:CreateMaskTexture()
    mask:SetAllPoints(tex)
    mask:SetTexture(CIRCLE_MASK, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
    tex:AddMaskTexture(mask)
    tex._qoMask = mask
    if color then tex:SetColorTexture(UnpackColor(color)) end
    return tex
end

local function MakeBorderedCircle(parent, opts)
    opts = opts or {}
    local thickness = opts.thickness or BORDER_THICKNESS
    MaskedDisc(parent, "BACKGROUND", 0, opts.border or BORDER_COLOR)
    local fill = MaskedDisc(parent, "ARTWORK", thickness, opts.fill)
    return fill
end

-- Circular hover/press (square SetHighlightTexture looks wrong on these).
local function AttachClickFeel(b)
    if not b or b._clickFeel then return end
    b._clickFeel = true
    local function Glow(alpha)
        local tex = b:CreateTexture(nil, "OVERLAY", nil, 7)
        tex:SetPoint("TOPLEFT", 1, -1)
        tex:SetPoint("BOTTOMRIGHT", -1, 1)
        local mask = b:CreateMaskTexture()
        mask:SetAllPoints(tex)
        mask:SetTexture(CIRCLE_MASK, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
        tex:AddMaskTexture(mask)
        tex:SetColorTexture(1, 1, 1, alpha)
        if tex.SetBlendMode then tex:SetBlendMode("ADD") end
        tex:Hide()
        return tex
    end
    local hover, pushed = Glow(0.28), Glow(0.55)
    b:HookScript("OnEnter", function() hover:Show() end)
    b:HookScript("OnLeave", function() hover:Hide(); pushed:Hide() end)
    b:HookScript("OnMouseDown", function() pushed:Show() end)
    b:HookScript("OnMouseUp", function() pushed:Hide() end)
end

local function DestroyButton(b)
    if not b then return end
    b:Hide()
    b:EnableMouse(false)
    b:SetParent(nil)
    b:ClearAllPoints()
end

----------------------------------------------------------------------
-- Bags / items
----------------------------------------------------------------------

local function LastBagIndex()
    local last = 4
    if type(NUM_BAG_SLOTS) == "number" then
        last = NUM_BAG_SLOTS
    end
    local reagent = Enum and Enum.BagIndex and ReadableNumber(Enum.BagIndex.ReagentBag)
    if reagent and reagent > last then last = reagent end
    return last
end

local function ItemCount(itemID)
    if not itemID then return 0 end
    local n
    if C_Item and C_Item.GetItemCount then
        n = ReadableNumber(C_Item.GetItemCount(itemID))
    elseif GetItemCount then
        n = ReadableNumber(GetItemCount(itemID))
    end
    return n or 0
end

local function ItemIcon(itemID, fallback)
    if itemID and C_Item and C_Item.GetItemIconByID then
        local tex = C_Item.GetItemIconByID(itemID)
        if tex and not IsSecret(tex) then return tex end
    end
    return fallback
end

local function ItemName(itemID, link)
    if itemID and C_Item and C_Item.GetItemNameByID then
        local n = C_Item.GetItemNameByID(itemID)
        n = ReadableString(n)
        if n then return n end
    end
    local s = ReadableString(link)
    if s then
        local name = s:match("%[(.-)%]")
        if name then return name end
    end
    return "Quest item"
end

local function ItemIDFromLink(link)
    local s = ReadableString(link)
    if not s then return nil end
    if C_Item and C_Item.GetItemInfoInstant then
        local id = ReadableNumber(C_Item.GetItemInfoInstant(s))
        if id then return id end
    end
    return ReadableNumber(s:match("item:(%d+)"))
end

local function ItemHasUse(itemID)
    if not itemID then return false end
    if C_Item and C_Item.GetItemSpell then
        local spell = C_Item.GetItemSpell(itemID)
        if spell and not IsSecret(spell) then return true end
    elseif GetItemSpell then
        local spell = GetItemSpell(itemID)
        if spell and not IsSecret(spell) then return true end
    end
    return false
end

local function ItemCooldown(itemID, logIndex)
    if logIndex and GetQuestLogSpecialItemCooldown then
        local start, duration, enable = GetQuestLogSpecialItemCooldown(logIndex)
        start, duration = ReadableNumber(start), ReadableNumber(duration)
        if start and duration and duration > 1.4 then
            return start, duration
        end
    end
    if itemID and C_Item and C_Item.GetItemCooldown then
        local start, duration = C_Item.GetItemCooldown(itemID)
        start, duration = ReadableNumber(start), ReadableNumber(duration)
        if start and duration and duration > 1.4 then
            return start, duration
        end
    end
    if itemID and C_Container and C_Container.GetItemCooldown then
        local start, duration = C_Container.GetItemCooldown(itemID)
        start, duration = ReadableNumber(start), ReadableNumber(duration)
        if start and duration and duration > 1.4 then
            return start, duration
        end
    end
    return nil, nil
end

----------------------------------------------------------------------
-- Quest log scan
----------------------------------------------------------------------

local function SuperQuestID()
    if not (C_SuperTrack and C_SuperTrack.GetSuperTrackedQuestID) then return nil end
    local id = ReadableNumber(C_SuperTrack.GetSuperTrackedQuestID())
    if not id or id <= 0 then return nil end
    return id
end

local function QuestTitle(questID)
    if not questID then return nil end
    if C_QuestLog and C_QuestLog.GetTitleForQuestID then
        local t = ReadableString(C_QuestLog.GetTitleForQuestID(questID))
        if t then return t end
    end
    return nil
end

local function LogIndexFor(questID, fallback)
    if questID and C_QuestLog and C_QuestLog.GetLogIndexForQuestID then
        local idx = ReadableNumber(C_QuestLog.GetLogIndexForQuestID(questID))
        if idx then return idx end
    end
    return fallback
end

local function InInstance()
    if not IsInInstance then return false end
    local inside = IsInInstance()
    if IsSecret(inside) then return false end
    return inside and true or false
end

local function CurrentZoneNames()
    local zone = (GetZoneText and ReadableString(GetZoneText())) or ""
    local sub = (GetMinimapZoneText and ReadableString(GetMinimapZoneText())) or ""
    local inst = ""
    if GetInstanceInfo then
        inst = ReadableString(GetInstanceInfo()) or ""
    end
    return zone, sub, inst
end

local function InArea(info, header, zone, sub, inst, inInst)
    if header and header ~= "" then
        if header == zone or header == sub or (inInst and header == inst) then
            return true
        end
    end
    if inInst then return false end
    return FlagTrue(info and info.isOnMap) or FlagTrue(info and info.hasLocalPOI)
end

local function SpecialItem(questID, fallbackIndex)
    local logIdx = LogIndexFor(questID, fallbackIndex)
    if not logIdx or not GetQuestLogSpecialItemInfo then return nil end
    local link, tex, charges, showDone = GetQuestLogSpecialItemInfo(logIdx)
    local itemID = ItemIDFromLink(link)
    if not itemID then return nil end
    charges = ReadableNumber(charges)
    if tex and IsSecret(tex) then tex = nil end
    return {
        itemID = itemID,
        questID = questID,
        logIndex = logIdx,
        tex = tex or ItemIcon(itemID),
        charges = charges,
        showDone = FlagTrue(showDone),
        link = ReadableString(link),
        name = ItemName(itemID, link),
        title = QuestTitle(questID),
    }
end

local function PlayerMapPos()
    if not (C_Map and C_Map.GetBestMapForUnit and C_Map.GetPlayerMapPosition) then
        return nil
    end
    local mapID = ReadableNumber(C_Map.GetBestMapForUnit("player"))
    if not mapID then return nil end
    local pos = C_Map.GetPlayerMapPosition(mapID, "player")
    if not pos or IsSecret(pos) then return mapID, nil, nil end
    local x, y
    if pos.GetXY then
        x, y = pos:GetXY()
    else
        x, y = pos.x, pos.y
    end
    x, y = ReadableNumber(x), ReadableNumber(y)
    return mapID, x, y
end

local function ClosestQuestID(candidates)
    local mapID, px, py = PlayerMapPos()
    if not mapID or not px or not py then return nil end
    if not (C_QuestLog and C_QuestLog.GetQuestsOnMap) then return nil end
    local list = C_QuestLog.GetQuestsOnMap(mapID)
    if type(list) ~= "table" then return nil end
    local bestID, bestD
    for i = 1, #list do
        local info = list[i]
        local qid = info and ReadableNumber(info.questID)
        if qid and candidates[qid] then
            local x, y = ReadableNumber(info.x), ReadableNumber(info.y)
            if x and y then
                local dx, dy = x - px, y - py
                local d = dx * dx + dy * dy
                if not bestD or d < bestD then
                    bestD, bestID = d, qid
                end
            end
        end
    end
    return bestID
end

local function ScanBagItems(seen, extras)
    if not EnsureDB().bags then return end
    if not (C_Container and C_Container.GetContainerNumSlots and C_Container.GetContainerItemInfo) then
        return
    end
    if not (C_Item and C_Item.GetItemInfoInstant) then return end
    local questClass = Enum and Enum.ItemClass and ReadableNumber(Enum.ItemClass.Questitem)
    if not questClass then return end
    local last = LastBagIndex()
    for bag = 0, last do
        local slots = ReadableNumber(C_Container.GetContainerNumSlots(bag))
        if slots then
            for slot = 1, slots do
                local info = C_Container.GetContainerItemInfo(bag, slot)
                local itemID = info and ReadableNumber(info.itemID)
                if itemID and not seen[itemID] then
                    local classID = ReadableNumber(select(6, C_Item.GetItemInfoInstant(itemID)))
                    if classID == questClass and ItemHasUse(itemID) then
                        seen[itemID] = true
                        local tex = info.iconFileID
                        if tex and IsSecret(tex) then tex = nil end
                        extras[#extras + 1] = {
                            itemID = itemID,
                            questID = nil,
                            logIndex = nil,
                            tex = tex or ItemIcon(itemID),
                            charges = ItemCount(itemID),
                            showDone = true,
                            link = nil,
                            name = ItemName(itemID),
                            title = nil,
                            bag = true,
                        }
                    end
                end
            end
        end
    end
end

local function CollectItems()
    local byQuest = {}
    local byItem = {}
    local order = {}
    local areaSet = {}
    if not (C_QuestLog and C_QuestLog.GetNumQuestLogEntries and C_QuestLog.GetInfo) then
        return byQuest, byItem, order, areaSet
    end
    local n = ReadableNumber(C_QuestLog.GetNumQuestLogEntries()) or 0
    local header
    local zone, sub, inst = CurrentZoneNames()
    local inInst = InInstance()
    for i = 1, n do
        local info = C_QuestLog.GetInfo(i)
        if info and not IsSecret(info) then
            if FlagTrue(info.isHeader) then
                header = ReadableString(info.title)
            elseif not FlagTrue(info.isHidden) and not FlagTrue(info.isTask) and not FlagTrue(info.isBounty) then
                local questID = ReadableNumber(info.questID)
                if questID then
                    if InArea(info, header, zone, sub, inst, inInst) then
                        areaSet[questID] = true
                    end
                    local complete = false
                    if C_QuestLog.IsComplete then
                        complete = FlagTrue(C_QuestLog.IsComplete(questID))
                    end
                    local item = SpecialItem(questID, i)
                    if item then
                        if ItemCount(item.itemID) <= 0 then
                            item = nil
                        elseif complete and not item.showDone then
                            item = nil
                        end
                    end
                    if item then
                        item.inArea = areaSet[questID] and true or false
                        if item.charges == nil then item.charges = ItemCount(item.itemID) end
                        byQuest[questID] = item
                        if not byItem[item.itemID] then
                            byItem[item.itemID] = item
                            order[#order + 1] = item
                        end
                    end
                end
            end
        end
    end
    local extras = {}
    ScanBagItems(byItem, extras)
    for i = 1, #extras do
        order[#order + 1] = extras[i]
    end
    return byQuest, byItem, order, areaSet
end

local function PickCenter(byQuest, areaSet)
    local db = EnsureDB()
    local superID = SuperQuestID()
    if superID and byQuest[superID] then
        return byQuest[superID], "super"
    end
    if db.mode == "super" then
        return nil, "super-empty"
    end
    if lastCredit and byQuest[lastCredit] then
        return byQuest[lastCredit], "credit"
    end
    local closest = ClosestQuestID(byQuest)
    if closest and byQuest[closest] then
        return byQuest[closest], "closest"
    end
    for questID, item in pairs(byQuest) do
        if areaSet[questID] then
            return item, "area"
        end
    end
    local first
    for _, item in pairs(byQuest) do
        first = item
        break
    end
    if first then return first, "first" end
    return nil, "none"
end

----------------------------------------------------------------------
-- Paint / cooldowns (safe in combat)
----------------------------------------------------------------------

local function PaintIcon(tex, path)
    if not tex then return end
    if path then
        tex:SetTexture(path)
        tex:SetTexCoord(ICON_TEXCOORD, 1 - ICON_TEXCOORD, ICON_TEXCOORD, 1 - ICON_TEXCOORD)
    else
        tex:SetTexture(nil)
        tex:SetColorTexture(UnpackColor(EMPTY_INNER))
        tex:SetTexCoord(0, 1, 0, 1)
    end
    if tex._qoMask then
        pcall(tex.AddMaskTexture, tex, tex._qoMask)
    end
end

local function UpdateCooldown(b, item)
    if not (b and b.cd) then return end
    if not item then
        b.cd:Hide()
        return
    end
    local start, duration = ItemCooldown(item.itemID, item.logIndex)
    if start and duration then
        b.cd:SetCooldown(start, duration)
        b.cd:Show()
    else
        b.cd:Hide()
    end
end

local function UpdateCount(fs, item)
    if not fs then return end
    local n = item and (item.charges or ItemCount(item.itemID)) or 0
    n = ReadableNumber(n) or 0
    if n > 1 then
        fs:SetText(tostring(n))
    else
        fs:SetText("")
    end
end

local function Desaturate(tex, item)
    if not (tex and tex.SetDesaturated) then return end
    if not item then
        tex:SetDesaturated(false)
        return
    end
    local usable = ItemCount(item.itemID) > 0
    if usable and C_Item and C_Item.IsUsableItem then
        local u = C_Item.IsUsableItem(item.itemID)
        if u == false then usable = false end
    end
    tex:SetDesaturated(not usable)
end

local function RefreshPaint()
    if centerBtn and centerBtn.item then
        PaintIcon(innerIcon, centerBtn.item.tex or ItemIcon(centerBtn.item.itemID))
        if innerIcon then innerIcon:Show() end
        UpdateCount(countText, centerBtn.item)
        UpdateCooldown(centerBtn, centerBtn.item)
        Desaturate(innerIcon, centerBtn.item)
    else
        if innerIcon then innerIcon:Hide() end
        if countText then countText:SetText("") end
        if centerBtn then UpdateCooldown(centerBtn, nil) end
    end
    for i = 1, #orbitButtons do
        local b = orbitButtons[i]
        if b and b.item then
            PaintIcon(b.icon, b.item.tex or ItemIcon(b.item.itemID))
            UpdateCount(b.countText, b.item)
            UpdateCooldown(b, b.item)
            Desaturate(b.icon, b.item)
        end
    end
end

----------------------------------------------------------------------
-- Secure buttons
----------------------------------------------------------------------

local function UseMacro(item)
    if not item or not item.itemID then return "" end
    return "/use [nomod:alt] item:" .. tostring(item.itemID)
end

local function ItemTooltip(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    local item = self.item
    if not item then
        GameTooltip:SetText("QuestOrb")
        local superID = SuperQuestID()
        if superID then
            GameTooltip:AddLine(QuestTitle(superID) or ("Quest " .. tostring(superID)), 1, 1, 1)
            GameTooltip:AddLine("No use-item for the super-tracked quest.", 0.8, 0.8, 0.8)
        else
            local db = EnsureDB()
            if db.mode == "super" then
                GameTooltip:AddLine("Click a quest in the tracker to pin it here.", 1, 1, 1)
            else
                GameTooltip:AddLine("No usable quest item right now.", 1, 1, 1)
            end
        end
        GameTooltip:AddLine("Drag to move. /qo lock toggles the anchor.", 0.6, 0.6, 0.6)
        GameTooltip:Show()
        return
    end
    local shown = false
    if item.logIndex and GameTooltip.SetQuestLogSpecialItem then
        shown = pcall(GameTooltip.SetQuestLogSpecialItem, GameTooltip, item.logIndex)
    end
    if not shown and item.itemID then
        shown = pcall(GameTooltip.SetItemByID, GameTooltip, item.itemID)
    end
    if not shown then
        GameTooltip:SetText(item.name or "Quest item")
        if item.title then
            GameTooltip:AddLine(item.title, 1, 0.82, 0)
        end
    elseif item.title then
        GameTooltip:AddLine(item.title, 1, 0.82, 0)
    end
    if self.isOrbit then
        GameTooltip:AddLine("Alt-click to super-track this quest.", 0.6, 0.6, 0.6)
    end
    GameTooltip:Show()
end

local function PinQuest(questID)
    if not questID then return end
    if C_SuperTrack and C_SuperTrack.SetSuperTrackedQuestID then
        C_SuperTrack.SetSuperTrackedQuestID(questID)
        applyDirty = true
    end
end

local function MakeSecureUse(name, parent, size, item, isOrbit, angle)
    local b = CreateFrame("Button", name, parent, "SecureActionButtonTemplate")
    b:SetSize(size, size)
    if isOrbit then
        b:SetPoint("CENTER", parent, "CENTER", math.cos(angle) * ORBIT_RADIUS, math.sin(angle) * ORBIT_RADIUS)
        b:SetFrameLevel(parent:GetFrameLevel() + 3)
    else
        local inset = SPHERE_OUTER_THICKNESS
        b:SetPoint("TOPLEFT", parent, "TOPLEFT", inset, -inset)
        b:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -inset, inset)
        b:SetFrameLevel(parent:GetFrameLevel() + 2)
    end
    b:RegisterForClicks("AnyUp", "AnyDown")
    b:RegisterForDrag("LeftButton")
    pcall(function()
        if b.SetNormalTexture then b:SetNormalTexture("") end
        if b.SetPushedTexture then b:SetPushedTexture("") end
        if b.SetHighlightTexture then b:SetHighlightTexture("") end
    end)
    b:SetAttribute("type", "macro")
    b:SetAttribute("macrotext", UseMacro(item))
    b.item = item
    b.isOrbit = isOrbit and true or false

    if isOrbit then
        local fill = MakeBorderedCircle(b)
        b.icon = fill
        PaintIcon(fill, item and (item.tex or ItemIcon(item.itemID)))
        local count = b:CreateFontString(nil, "OVERLAY", "NumberFontNormalSmall")
        count:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", -2, 2)
        count:SetTextColor(1, 1, 1, 1)
        b.countText = count
        UpdateCount(count, item)
        Desaturate(fill, item)
    end

    local cd = CreateFrame("Cooldown", nil, b, "CooldownFrameTemplate")
    if isOrbit then
        cd:SetAllPoints(b)
    else
        cd:ClearAllPoints()
        cd:SetPoint("TOPLEFT", b, "TOPLEFT", ICON_INSET, -ICON_INSET)
        cd:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", -ICON_INSET, ICON_INSET)
    end
    cd:SetDrawEdge(false)
    cd:EnableMouse(false)
    if cd.SetHideCountdownNumbers then pcall(cd.SetHideCountdownNumbers, cd, true) end
    if cd.SetUseCircularEdge then pcall(cd.SetUseCircularEdge, cd, true) end
    cd:Hide()
    b.cd = cd
    UpdateCooldown(b, item)

    b:SetScript("OnEnter", ItemTooltip)
    b:SetScript("OnLeave", GameTooltip_Hide)
    b:SetScript("OnDragStart", function()
        if EnsureDB().locked then return end
        if sphere then sphere:StartMoving() end
    end)
    b:SetScript("OnDragStop", function()
        if sphere then
            sphere:StopMovingOrSizing()
            if SavePosition then SavePosition() end
        end
    end)
    b:SetScript("OnMouseUp", function(self, button)
        if button == "LeftButton" and IsAltKeyDown and IsAltKeyDown() then
            if self.item and self.item.questID then
                PinQuest(self.item.questID)
            end
        end
    end)
    AttachClickFeel(b)
    return b
end

RebuildCenter = function(item)
    if CombatLocked() then
        applyDirty = true
        return
    end
    if not sphere then return end
    DestroyButton(centerBtn)
    centerBtn = nil
    centerSerial = centerSerial + 1
    local fname = "QuestOrbCenterN" .. tostring(centerSerial)
    local ok, btn = pcall(MakeSecureUse, fname, sphere, SPHERE_SIZE, item, false)
    if not ok then
        BuildError = tostring(btn)
        Print("center button failed: " .. BuildError)
        return
    end
    centerBtn = btn
    if not item then
        centerBtn:SetAttribute("macrotext", "")
    end
    if item then
        PaintIcon(innerIcon, item.tex or ItemIcon(item.itemID))
        if innerIcon then innerIcon:Show() end
    else
        if innerIcon then innerIcon:Hide() end
    end
    UpdateCount(countText, item)
    centerSig = item and (tostring(item.itemID) .. ":" .. tostring(item.questID or 0)) or ""
end

RebuildOrbit = function(items)
    if CombatLocked() then
        applyDirty = true
        return
    end
    if not sphere then return end
    for i = 1, #orbitButtons do
        DestroyButton(orbitButtons[i])
        orbitButtons[i] = nil
    end
    local n = #items
    if n > MAX_ORBIT then n = MAX_ORBIT end
    local parts = {}
    for i = 1, n do
        local item = items[i]
        orbitSerial[i] = (orbitSerial[i] or 0) + 1
        local fname = "QuestOrbSlot" .. tostring(i) .. "n" .. tostring(orbitSerial[i])
        local angle = math.rad(270 + (i - 1) * (360 / n))
        orbitButtons[i] = MakeSecureUse(fname, sphere, BUTTON_SIZE, item, true, angle)
        parts[#parts + 1] = tostring(item.itemID) .. ":" .. tostring(item.questID or 0)
    end
    orbitSig = table.concat(parts, "|")
end

local function RingList(order, centerItem)
    local skipID = centerItem and centerItem.itemID
    local out = {}
    for i = 1, #order do
        local item = order[i]
        if item and item.itemID ~= skipID then
            out[#out + 1] = item
            if #out >= MAX_ORBIT then break end
        end
    end
    return out
end

local function ApplyVisibility(hasItems)
    if not sphere then return end
    if CombatLocked() then
        applyDirty = true
        return
    end
    local db = EnsureDB()
    -- Unlocked: keep it up so they can drag. Autohide only when locked and empty.
    local show = hasItems or (not db.autohide) or (not db.locked)
    if show then
        if not sphere:IsShown() then sphere:Show() end
    else
        if sphere:IsShown() then sphere:Hide() end
    end
end

ScanAndApply = function()
    local byQuest, _, order, areaSet = CollectItems()
    local centerItem = PickCenter(byQuest, areaSet)
    local ring = RingList(order, centerItem)
    local wantCenter = centerItem and (tostring(centerItem.itemID) .. ":" .. tostring(centerItem.questID or 0)) or ""
    local parts = {}
    for i = 1, #ring do
        parts[#parts + 1] = tostring(ring[i].itemID) .. ":" .. tostring(ring[i].questID or 0)
    end
    local wantOrbit = table.concat(parts, "|")

    if CombatLocked() then
        if wantCenter ~= (centerSig or "") or wantOrbit ~= (orbitSig or "") then
            applyDirty = true
        end
        RefreshPaint()
        return
    end

    if wantCenter ~= (centerSig or "") then
        RebuildCenter(centerItem)
    else
        if centerBtn then centerBtn.item = centerItem end
    end
    if wantOrbit ~= (orbitSig or "") then
        RebuildOrbit(ring)
    else
        for i = 1, #ring do
            if orbitButtons[i] then orbitButtons[i].item = ring[i] end
        end
    end
    applyDirty = false
    RefreshPaint()
    ApplyVisibility((centerItem ~= nil) or (#ring > 0))
end

----------------------------------------------------------------------
-- Position
----------------------------------------------------------------------

SavePosition = function()
    if not sphere then return end
    local point, _, relativePoint, x, y = sphere:GetPoint(1)
    x, y = ReadableNumber(x), ReadableNumber(y)
    if type(point) ~= "string" or x == nil or y == nil then return end
    if type(relativePoint) ~= "string" then relativePoint = point end
    local db = EnsureDB()
    db.point = point
    db.relPoint = relativePoint
    db.x = x
    db.y = y
    db.posKind = "point"
end

ApplyScale = function()
    if not sphere then return end
    sphere:SetScale(EnsureDB().scale or 1)
end

RestorePosition = function()
    if not sphere then return end
    ApplyScale()
    local db = EnsureDB()
    if db.posKind == "point" and type(db.point) == "string" then
        local x, y = ReadableNumber(db.x), ReadableNumber(db.y)
        local rel = db.relPoint
        if type(rel) ~= "string" then rel = db.point end
        if x ~= nil and y ~= nil then
            sphere:ClearAllPoints()
            sphere:SetPoint(db.point, UIParent, rel, x, y)
            return
        end
    end
    sphere:ClearAllPoints()
    sphere:SetPoint("CENTER", UIParent, "CENTER", -180, -150)
end

----------------------------------------------------------------------
-- Frames
----------------------------------------------------------------------

local function BuildFrames()
    sphere = CreateFrame("Button", "QuestOrbSphere", UIParent)
    sphere:SetSize(SPHERE_SIZE, SPHERE_SIZE)
    sphere:SetFrameStrata("MEDIUM")
    sphere:SetMovable(true)
    sphere:EnableMouse(true)
    sphere:RegisterForDrag("LeftButton")

    -- Solid black circle, glass/icon inset so a smooth black rim shows.
    MaskedDisc(sphere, "BACKGROUND", 0, BORDER_COLOR)
    innerFill = MaskedDisc(sphere, "ARTWORK", SPHERE_OUTER_THICKNESS, GLASS)
    innerIcon = MaskedDisc(sphere, "ARTWORK", ICON_INSET)
    innerIcon:Hide()

    countText = sphere:CreateFontString(nil, "OVERLAY", "NumberFontNormalLarge")
    countText:SetPoint("CENTER", sphere, "CENTER", 0, 0)
    countText:SetTextColor(1, 1, 1, 1)
    countText:SetText("")

    sphere:SetScript("OnDragStart", function(self)
        if EnsureDB().locked then return end
        self:StartMoving()
    end)
    sphere:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        if SavePosition then SavePosition() end
    end)
    sphere:SetScript("OnEnter", function(self)
        if centerBtn then
            ItemTooltip(centerBtn)
            return
        end
        ItemTooltip(self)
    end)
    sphere:SetScript("OnLeave", GameTooltip_Hide)
end

----------------------------------------------------------------------
-- Events
----------------------------------------------------------------------

local eventFrame = CreateFrame("Frame")

local function NoteCredit(arg1)
    local id = ReadableNumber(arg1)
    if not id then return end
    if C_QuestLog and C_QuestLog.IsOnQuest and C_QuestLog.IsOnQuest(id) then
        lastCredit = id
        return
    end
    if C_QuestLog and C_QuestLog.GetInfo then
        local info = C_QuestLog.GetInfo(id)
        local qid = info and ReadableNumber(info.questID)
        if qid then
            lastCredit = qid
            return
        end
    end
    lastCredit = id
end

eventFrame:SetScript("OnEvent", function(_, event, arg1)
    if event == "PLAYER_LOGIN" then
        EnsureDB()
        if not didInit then
            local ok, err = pcall(BuildFrames)
            if not ok then
                BuildError = tostring(err)
                Print("frame build failed: " .. BuildError)
                return
            end
            didInit = true
            RestorePosition()
            RebuildCenter(nil)
            loginLeft = LOGIN_POLL_SECONDS
            applyDirty = true
        end
        return
    end
    if event == "PLAYER_REGEN_ENABLED" then
        if applyDirty then ScanAndApply() end
        return
    end
    if event == "QUEST_WATCH_UPDATE" then
        NoteCredit(arg1)
    end
    if event == "QUEST_REMOVED" or event == "QUEST_TURNED_IN" then
        local id = ReadableNumber(arg1)
        if id and lastCredit == id then lastCredit = nil end
    end
    applyDirty = true
end)

local EVENTS = {
    "PLAYER_LOGIN",
    "PLAYER_REGEN_ENABLED",
    "QUEST_LOG_UPDATE",
    "QUEST_WATCH_UPDATE",
    "QUEST_WATCH_LIST_CHANGED",
    "QUEST_ACCEPTED",
    "QUEST_REMOVED",
    "QUEST_TURNED_IN",
    "BAG_UPDATE",
    "BAG_UPDATE_DELAYED",
    "BAG_UPDATE_COOLDOWN",
    "ZONE_CHANGED",
    "ZONE_CHANGED_NEW_AREA",
    "ZONE_CHANGED_INDOORS",
    "SUPER_TRACKING_CHANGED",
    "PLAYER_ENTERING_WORLD",
}
for i = 1, #EVENTS do
    pcall(eventFrame.RegisterEvent, eventFrame, EVENTS[i])
end

eventFrame:SetScript("OnUpdate", function(_, elapsed)
    if not didInit then return end
    elapsedAcc = elapsedAcc + elapsed
    if loginLeft > 0 then
        loginLeft = loginLeft - elapsed
        if elapsedAcc >= LOGIN_POLL_INTERVAL then
            elapsedAcc = 0
            applyDirty = true
            ScanAndApply()
        end
        return
    end
    if elapsedAcc < SCAN_INTERVAL then return end
    elapsedAcc = 0
    if applyDirty then
        ScanAndApply()
    else
        RefreshPaint()
    end
end)

----------------------------------------------------------------------
-- Slash
----------------------------------------------------------------------

SLASH_QUESTORB1 = "/questorb"
SLASH_QUESTORB2 = "/qo"

SlashCmdList.QUESTORB = function(msg)
    local db = EnsureDB()
    msg = strtrim(msg or "")
    local cmd, rest = msg:match("^(%S+)%s*(.*)$")
    cmd = cmd and strlower(cmd) or ""
    rest = rest or ""

    if cmd == "lock" or cmd == "unlock" then
        db.locked = not db.locked
        if db.locked then
            Print("locked.")
        else
            Print("unlocked, drag it where you like.")
        end
        applyDirty = true
        ScanAndApply()
        return
    end
    if cmd == "reset" then
        db.point, db.relPoint, db.x, db.y, db.posKind = nil, nil, nil, nil, nil
        db.scale = 1
        if RestorePosition then RestorePosition() end
        Print("reset.")
        return
    end
    if cmd == "scale" then
        local n = ReadableNumber(rest)
        if not n then
            Print("scale=" .. tostring(db.scale))
            return
        end
        if n < 0.6 then n = 0.6 end
        if n > 2.0 then n = 2.0 end
        db.scale = n
        ApplyScale()
        RestorePosition()
        Print("scale=" .. tostring(n))
        return
    end
    if cmd == "mode" then
        rest = strlower(strtrim(rest))
        if rest == "super" or rest == "pin" then
            db.mode = "super"
            Print("center follows super-track only. Click a quest in the tracker.")
        elseif rest == "auto" then
            db.mode = "auto"
            Print("center: super-track, then last credit, then closest / on-map.")
        else
            Print("mode=" .. tostring(db.mode) .. " (auto | super)")
            return
        end
        applyDirty = true
        ScanAndApply()
        return
    end
    if cmd == "bags" then
        db.bags = not db.bags
        Print("bag fallback " .. (db.bags and "on" or "off") .. ".")
        applyDirty = true
        ScanAndApply()
        return
    end
    if cmd == "autohide" then
        db.autohide = not db.autohide
        Print("autohide " .. (db.autohide and "on" or "off") .. ".")
        applyDirty = true
        ScanAndApply()
        return
    end
    if cmd == "status" then
        local superID = SuperQuestID()
        print(PREFIX .. "mode=" .. tostring(db.mode)
            .. " bags=" .. tostring(db.bags)
            .. " autohide=" .. tostring(db.autohide)
            .. " locked=" .. tostring(db.locked)
            .. " scale=" .. tostring(db.scale))
        print(PREFIX .. "super=" .. tostring(superID)
            .. (superID and (" " .. (QuestTitle(superID) or "")) or "")
            .. " credit=" .. tostring(lastCredit))
        if centerBtn and centerBtn.item then
            local it = centerBtn.item
            print(PREFIX .. "center item=" .. tostring(it.itemID)
                .. " " .. tostring(it.name)
                .. " quest=" .. tostring(it.questID))
        else
            print(PREFIX .. "center empty")
        end
        for i = 1, #orbitButtons do
            local it = orbitButtons[i] and orbitButtons[i].item
            if it then
                print(PREFIX .. "ring" .. i .. " item=" .. tostring(it.itemID)
                    .. " " .. tostring(it.name)
                    .. " quest=" .. tostring(it.questID or "bag"))
            end
        end
        if BuildError then print(PREFIX .. "build error: " .. BuildError) end
        return
    end
    Print("/qo lock | reset | scale 1.2 | mode auto|super | bags | autohide | status")
end
