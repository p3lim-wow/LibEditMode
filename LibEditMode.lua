local MINOR = 19

local _, ns = ...
local lib
if ns.LibEditMode then
	lib = ns.LibEditMode
else
	lib = LibStub:NewLibrary('LibEditMode', MINOR)
	if not lib then
		-- this or a newer version is already loaded
		return
	end
end

lib.internal = {} -- internal methods, do not use directly
local internal = lib.internal

-- keep a variable stored for the latest version, used to avoid hooks and events
-- firing for older versions of the library when it has been "globally" upgraded with LibStub
lib.hookVersion = MINOR

lib.frameSelections = lib.frameSelections or {}
lib.frameCallbacks = lib.frameCallbacks or {}
lib.frameDefaults = lib.frameDefaults or {}
lib.frameSettings = lib.frameSettings or {}
lib.frameButtons = lib.frameButtons or {}

lib.anonCallbacksEnter = lib.anonCallbacksEnter or {}
lib.anonCallbacksExit = lib.anonCallbacksExit or {}
lib.anonCallbacksLayout = lib.anonCallbacksLayout or {}
lib.anonCallbacksCreate = lib.anonCallbacksCreate or {}
lib.anonCallbacksRename = lib.anonCallbacksRename or {}
lib.anonCallbacksDelete = lib.anonCallbacksDelete or {}

lib.systemSettings = lib.systemSettings or {}
lib.subSystemSettings = lib.subSystemSettings or {}
lib.systemButtons = lib.systemButtons or {}
lib.subSystemButtons = lib.subSystemButtons or {}

lib.layoutCache = lib.layoutCache or {}

local baseLayoutNames = {}
for _, mapName in next, {
	{'EDIT_MODE_MODERN_SYSTEM_MAP', 'Modern'},
	{'EDIT_MODE_CLASSIC_SYSTEM_MAP', 'Classic'},
	{'EDIT_MODE_GAMEPAD_SYSTEM_MAP', 'Gamepad'},
} do
	if _G[mapName[1]] then
		table.insert(baseLayoutNames, mapName[2])
	end
end

local layoutNames = setmetatable(baseLayoutNames, {
	__index = function(t, key)
		if key > #baseLayoutNames then
			-- the first indices are reserved for base layouts, and anything else are user-created,
			-- although GetLayouts() doesn't return data for the base layouts, so we'll have to
			-- substract and check
			local layouts = lib.layoutCache
			if (key - #baseLayoutNames) <= #layouts then
				return layouts[key - #baseLayoutNames].layoutName
			end
		else
			-- also work for 'Modern' and 'Classic'
			rawget(t, key)
		end
	end
})

local function resetDialogs()
	if internal.dialog then
		internal.dialog:Hide()
	end

	if internal.extension then
		internal.extension:Hide()
	end
end

local function resetSelection()
	for frame, selection in next, lib.frameSelections do
		if selection.isSelected then
			frame:SetMovable(false)
		end

		if not lib.isEditing then
			selection:SetScript('OnUpdate', nil)
			selection:Hide()
			selection.isSelected = false
		else
			selection:ShowHighlighted()
		end
	end
end

local function isSnapEnabled()
	return EditModeManagerFrame and EditModeManagerFrame.IsSnapEnabled and EditModeManagerFrame:IsSnapEnabled()
end

local function getScaledSides(frame)
	local left, bottom, width, height = frame:GetRect()
	if not left then
		return
	end

	local scale = frame:GetEffectiveScale() / UIParent:GetEffectiveScale()
	return left * scale, (left + width) * scale, bottom * scale, (bottom + height) * scale
end

local function getScaledCenter(frame)
	local centerX, centerY = frame:GetCenter()
	if not centerX then
		return
	end

	local scale = frame:GetEffectiveScale() / UIParent:GetEffectiveScale()
	return centerX * scale, centerY * scale
end

for _, selection in next, lib.frameSelections do
	selection.GetScaledSelectionSides = getScaledSides
	selection.GetScaledSelectionCenter = getScaledCenter
end

local function getTargetSides(frame)
	if frame.GetScaledSelectionSides then
		local ok, left, right, bottom, top = pcall(frame.GetScaledSelectionSides, frame)
		if ok and left then
			return left, right, bottom, top
		end
	end

	return getScaledSides(frame)
end

local DIAGONAL_CORNERS = {
	TOPLEFT = 'BOTTOMRIGHT',
	TOPRIGHT = 'BOTTOMLEFT',
	BOTTOMLEFT = 'TOPRIGHT',
	BOTTOMRIGHT = 'TOPLEFT',
}

local function isFrameAnchoredTo(frame, target, seen)
	if not (frame and frame.GetNumPoints) then
		return false
	end

	seen = seen or {}
	if seen[frame] then
		return false
	end
	seen[frame] = true

	for i = 1, frame:GetNumPoints() do
		local _, relativeTo = frame:GetPoint(i)
		if relativeTo == target or isFrameAnchoredTo(relativeTo, target, seen) then
			return true
		end
	end

	return false
end

local function getMagneticFrameInfos(selection)
	if not (isSnapEnabled() and EditModeMagnetismManager) then
		return
	end

	local myLeft, myRight, myBottom, myTop = getScaledSides(selection)
	if not myLeft then
		return
	end

	local myCenterX, myCenterY = (myLeft + myRight) / 2, (myBottom + myTop) / 2
	local uiLeft, uiBottom, uiWidth, uiHeight = UIParent:GetRect()
	if not uiLeft then
		return
	end

	local uiRight, uiTop = uiLeft + uiWidth, uiBottom + uiHeight
	local uiCenterX, uiCenterY = uiLeft + uiWidth / 2, uiBottom + uiHeight / 2
	local uiScale = UIParent:GetEffectiveScale()
	local range = EditModeMagnetismManager.magnetismRange or 8

	local function checkReplace(current, frame, point, relativePoint, distance, offset, isHorizontal)
		local scaledDistance = math.abs(distance) * uiScale
		if scaledDistance > range then
			return current
		end

		if not current or scaledDistance < current.distance then
			return {
				frame = frame,
				point = point,
				relativePoint = relativePoint,
				distance = scaledDistance,
				offset = offset,
				isHorizontal = isHorizontal,
			}
		end

		return current
	end

	local horizontalInfo, verticalInfo
	horizontalInfo = checkReplace(horizontalInfo, UIParent, 'LEFT', 'LEFT', myLeft - uiLeft, 0, true)
	horizontalInfo = checkReplace(horizontalInfo, UIParent, 'RIGHT', 'RIGHT', myRight - uiRight, 0, true)
	horizontalInfo = checkReplace(horizontalInfo, UIParent, 'CENTER', 'CENTER', myCenterX - uiCenterX, 0, true)
	horizontalInfo = checkReplace(horizontalInfo, UIParent, 'LEFT', 'CENTER', myLeft - uiCenterX, 0, true)
	horizontalInfo = checkReplace(horizontalInfo, UIParent, 'RIGHT', 'CENTER', myRight - uiCenterX, 0, true)

	verticalInfo = checkReplace(verticalInfo, UIParent, 'TOP', 'TOP', myTop - uiTop, 0, false)
	verticalInfo = checkReplace(verticalInfo, UIParent, 'BOTTOM', 'BOTTOM', myBottom - uiBottom, 0, false)
	verticalInfo = checkReplace(verticalInfo, UIParent, 'CENTER', 'CENTER', myCenterY - uiCenterY, 0, false)
	verticalInfo = checkReplace(verticalInfo, UIParent, 'TOP', 'CENTER', myTop - uiCenterY, 0, false)
	verticalInfo = checkReplace(verticalInfo, UIParent, 'BOTTOM', 'CENTER', myBottom - uiCenterY, 0, false)

	local grid = EditModeMagnetismManager.magneticGridLines
	if grid then
		if grid.vertical then
			for _, gridX in next, grid.vertical do
				horizontalInfo = checkReplace(horizontalInfo, UIParent, 'LEFT', 'LEFT', myLeft - gridX, gridX - uiLeft, true)
				horizontalInfo = checkReplace(horizontalInfo, UIParent, 'RIGHT', 'RIGHT', myRight - gridX, gridX - uiRight, true)
				horizontalInfo = checkReplace(horizontalInfo, UIParent, 'CENTER', 'CENTER', myCenterX - gridX, gridX - uiCenterX, true)
			end
		end

		if grid.horizontal then
			for _, gridY in next, grid.horizontal do
				verticalInfo = checkReplace(verticalInfo, UIParent, 'TOP', 'TOP', myTop - gridY, gridY - uiTop, false)
				verticalInfo = checkReplace(verticalInfo, UIParent, 'BOTTOM', 'BOTTOM', myBottom - gridY, gridY - uiBottom, false)
				verticalInfo = checkReplace(verticalInfo, UIParent, 'CENTER', 'CENTER', myCenterY - gridY, gridY - uiCenterY, false)
			end
		end
	end

	local potentialHorizontalCorner, potentialVerticalCorner
	local function checkFrame(target)
		local oLeft, oRight, oBottom, oTop = getTargetSides(target)
		if not oLeft then
			return
		end

		if myTop >= oBottom and myBottom <= oTop then
			if oRight < myLeft then
				local distance = myLeft - oRight
				horizontalInfo = checkReplace(horizontalInfo, target, 'LEFT', 'RIGHT', distance, 0, true)
				potentialHorizontalCorner = checkReplace(potentialHorizontalCorner, target, 'LEFT', 'RIGHT', distance, 0, true)
			elseif oLeft > myRight then
				local distance = oLeft - myRight
				horizontalInfo = checkReplace(horizontalInfo, target, 'RIGHT', 'LEFT', distance, 0, true)
				potentialHorizontalCorner = checkReplace(potentialHorizontalCorner, target, 'RIGHT', 'LEFT', distance, 0, true)
			end
		end

		if myRight >= oLeft and myLeft <= oRight then
			if oBottom > myTop then
				local distance = oBottom - myTop
				verticalInfo = checkReplace(verticalInfo, target, 'TOP', 'BOTTOM', distance, 0, false)
				potentialVerticalCorner = checkReplace(potentialVerticalCorner, target, 'TOP', 'BOTTOM', distance, 0, false)
			elseif oTop < myBottom then
				local distance = myBottom - oTop
				verticalInfo = checkReplace(verticalInfo, target, 'BOTTOM', 'TOP', distance, 0, false)
				potentialVerticalCorner = checkReplace(potentialVerticalCorner, target, 'BOTTOM', 'TOP', distance, 0, false)
			end
		end
	end

	if EditModeMagnetismManager.magneticFrames then
		for frame in next, EditModeMagnetismManager.magneticFrames do
			if frame ~= selection.parent and frame ~= selection and frame:IsVisible() and not isFrameAnchoredTo(frame, selection.parent) then
				checkFrame(frame)
			end
		end
	end

	for otherFrame, otherSelection in next, lib.frameSelections do
		if otherFrame ~= selection.parent and otherFrame:IsVisible() and otherSelection:IsVisible() and otherSelection.GetScaledSelectionSides and not isFrameAnchoredTo(otherFrame, selection.parent) then
			checkFrame(otherSelection)
		end
	end

	local myCorners = {
		TOPLEFT = { x = myLeft, y = myTop },
		TOPRIGHT = { x = myRight, y = myTop },
		BOTTOMLEFT = { x = myLeft, y = myBottom },
		BOTTOMRIGHT = { x = myRight, y = myBottom },
	}
	local maxCornerSq = range * range * 2

	local function getCornerInfo(candidate)
		if not candidate then
			return
		end

		local oLeft, oRight, oBottom, oTop = getTargetSides(candidate.frame)
		if not oLeft then
			return
		end

		local targetCorners = {
			TOPLEFT = { x = oLeft, y = oTop },
			TOPRIGHT = { x = oRight, y = oTop },
			BOTTOMLEFT = { x = oLeft, y = oBottom },
			BOTTOMRIGHT = { x = oRight, y = oBottom },
		}

		local bestPoint, bestRelativePoint, bestSq
		for myPoint, myPos in next, myCorners do
			for targetPoint, targetPos in next, targetCorners do
				if DIAGONAL_CORNERS[myPoint] ~= targetPoint then
					local dx = (myPos.x - targetPos.x) * uiScale
					local dy = (myPos.y - targetPos.y) * uiScale
					local sq = dx * dx + dy * dy
					if sq <= maxCornerSq and (not bestSq or sq < bestSq) then
						bestPoint, bestRelativePoint, bestSq = myPoint, targetPoint, sq
					end
				end
			end
		end

		if bestSq then
			return {
				frame = candidate.frame,
				point = bestPoint,
				relativePoint = bestRelativePoint,
				distance = math.sqrt(bestSq),
				offset = 0,
				isHorizontal = candidate.isHorizontal,
				isCornerSnap = true,
			}
		end
	end

	local horizontalCorner = getCornerInfo(potentialHorizontalCorner)
	local verticalCorner = getCornerInfo(potentialVerticalCorner)
	local cornerInfo
	if horizontalCorner and (not verticalCorner or horizontalCorner.distance < verticalCorner.distance) then
		cornerInfo = horizontalCorner
	elseif verticalCorner then
		cornerInfo = verticalCorner
	end

	if cornerInfo then
		return { cornerInfo }
	elseif horizontalInfo and horizontalInfo.frame == UIParent and verticalInfo and verticalInfo.frame == UIParent then
		return { horizontalInfo, verticalInfo }
	elseif horizontalInfo and (not verticalInfo or horizontalInfo.distance < verticalInfo.distance) then
		return { horizontalInfo }
	elseif verticalInfo then
		return { verticalInfo }
	end
end

local function applySnap(selection)
	local infos = getMagneticFrameInfos(selection)
	if not infos then
		return
	end

	local myLeft, myRight, myBottom, myTop = getScaledSides(selection)
	if not myLeft then
		return
	end

	local cx, cy = (myLeft + myRight) / 2, (myBottom + myTop) / 2
	local hw, hh = (myRight - myLeft) / 2, (myTop - myBottom) / 2
	local uiLeft, uiBottom, uiWidth, uiHeight = UIParent:GetRect()
	local uiRight, uiTop = uiLeft + uiWidth, uiBottom + uiHeight
	local uiCenterX, uiCenterY = uiLeft + uiWidth / 2, uiBottom + uiHeight / 2

	for _, info in next, infos do
		if info.frame == UIParent then
			if info.isHorizontal then
				local targetX
				if info.relativePoint == 'LEFT' then
					targetX = uiLeft + info.offset
				elseif info.relativePoint == 'RIGHT' then
					targetX = uiRight + info.offset
				else
					targetX = uiCenterX + info.offset
				end

				if info.point == 'LEFT' then
					cx = targetX + hw
				elseif info.point == 'RIGHT' then
					cx = targetX - hw
				else
					cx = targetX
				end
			else
				local targetY
				if info.relativePoint == 'TOP' then
					targetY = uiTop + info.offset
				elseif info.relativePoint == 'BOTTOM' then
					targetY = uiBottom + info.offset
				else
					targetY = uiCenterY + info.offset
				end

				if info.point == 'TOP' then
					cy = targetY - hh
				elseif info.point == 'BOTTOM' then
					cy = targetY + hh
				else
					cy = targetY
				end
			end
		else
			local oLeft, oRight, oBottom, oTop = getTargetSides(info.frame)
			if oLeft then
				if info.isCornerSnap then
					local targetX = info.relativePoint:find('LEFT') and oLeft or oRight
					local targetY = info.relativePoint:find('TOP') and oTop or oBottom
					cx = info.point:find('LEFT') and (targetX + hw) or (targetX - hw)
					cy = info.point:find('TOP') and (targetY - hh) or (targetY + hh)
				elseif info.isHorizontal then
					local targetX = info.relativePoint == 'RIGHT' and oRight or oLeft
					cx = info.point == 'LEFT' and (targetX + hw) or (targetX - hw)
				else
					local targetY = info.relativePoint == 'TOP' and oTop or oBottom
					cy = info.point == 'BOTTOM' and (targetY + hh) or (targetY - hh)
				end
			end
		end
	end

	local parent = selection.parent
	local scale = parent:GetEffectiveScale() / UIParent:GetEffectiveScale()
	parent:ClearAllPoints()
	parent:SetPoint('CENTER', UIParent, 'BOTTOMLEFT', (cx - uiLeft) / scale, (cy - uiBottom) / scale)
end

local snapLinePool
local function getSnapLinePool()
	if not snapLinePool and EditModeUtil and EditModeUtil.CreateLinePool then
		local container = CreateFrame('Frame', nil, UIParent)
		container:SetFrameStrata('HIGH')
		container:SetAllPoints(UIParent)
		snapLinePool = EditModeUtil.CreateLinePool(container, 'MagnetismPreviewLineTemplate')
	end

	return snapLinePool
end

local function hideSnapPreview()
	if snapLinePool then
		snapLinePool:ReleaseAll()
	end
end

local function updateSnapPreview(selection)
	hideSnapPreview()

	if not (EditModeMagnetismManager and EditModeMagnetismManager.topLevelParentWidth) then
		return
	end

	local pool = getSnapLinePool()
	if not pool then
		return
	end

	local infos = getMagneticFrameInfos(selection)
	if not infos then
		return
	end

	for _, info in next, infos do
		local anchors = EditModeMagnetismManager:GetPreviewLineAnchors(info)
		for _, anchor in next, anchors do
			local line = pool:Acquire()
			line:Setup(info, anchor)
		end
	end
end

local function onDragStart(self)
	if InCombatLockdown() then
		-- TODO: maybe add a warning?
		return
	end

	self:RegisterEvent('PLAYER_REGEN_DISABLED')
	self.parent:StartMoving()
	self:SetScript('OnUpdate', updateSnapPreview)
end

local function normalizePosition(frame)
	-- ripped out of LibWindow-1.1, which is Public Domain
	local parent = frame:GetParent()
	if not parent then
		return
	end

	local scale = frame:GetScale()
	if not scale then
		return
	end

	local left = frame:GetLeft() * scale
	local top = frame:GetTop() * scale
	local right = frame:GetRight() * scale
	local bottom = frame:GetBottom() * scale

	local parentWidth, parentHeight = parent:GetSize()

	local x, y, point
	if left < (parentWidth - right) and left < math.abs((left + right) / 2 - parentWidth / 2) then
		x = left
		point = 'LEFT'
	elseif (parentWidth - right) < math.abs((left + right) / 2 - parentWidth / 2) then
		x = right - parentWidth
		point = 'RIGHT'
	else
		x = (left + right) / 2 - parentWidth / 2
		point = ''
	end

	if bottom < (parentHeight - top) and bottom < math.abs((bottom + top) / 2 - parentHeight / 2) then
		y = bottom
		point = 'BOTTOM' .. point
	elseif (parentHeight - top) < math.abs((bottom + top) / 2 - parentHeight / 2) then
		y = top - parentHeight
		point = 'TOP' .. point
	else
		y = (bottom + top) / 2 - parentHeight / 2
		point = '' .. point
	end

	if point == '' then
		point = 'CENTER'
	end

	return point, x / scale, y / scale
end

local function updatePosition(selection, xDelta, yDelta)
	if InCombatLockdown() then
		-- TODO: maybe add a warning?
		return
	end

	local parent = selection.parent
	local point, x, y = normalizePosition(parent)
	x, y = x + (xDelta or 0), y + (yDelta or 0)
	parent:ClearAllPoints()
	parent:SetPoint(point, x, y)

	internal:TriggerCallback(parent, point, x, y)

	if selection.isSelected then
		internal.dialog:Update(selection, point, x, y)
	end
end

local function onDragStop(self)
	self:SetScript('OnUpdate', nil)
	hideSnapPreview()

	if InCombatLockdown() then
		return
	end

	local parent = self.parent
	parent:StopMovingOrSizing()
	self:UnregisterEvent('PLAYER_REGEN_DISABLED')

	if isSnapEnabled() then
		applySnap(self)
	end

	updatePosition(self)
end

local function onMouseDown(self) -- replacement for EditModeSystemMixin:SelectSystem()
	if InCombatLockdown() then
		-- TODO: maybe add a warning?
		return
	end

	EventRegistry:TriggerEvent('EditModeExternal.hideDialog')
	EditModeManagerFrame:ClearSelectedSystem() -- taint

	if not self.isSelected then
		self.parent:SetMovable(true)
		self:ShowSelected(true)

		if internal.dialog.selection ~= self then
			internal.dialog:Reset()
		end

		internal.dialog:Update(self)
	end
end

local function onEditModeEnter()
	lib.isEditing = true

	resetDialogs()
	resetSelection()

	for _, callback in next, lib.anonCallbacksEnter do
		securecallfunction(callback)
	end
end

local function onEditModeExit()
	lib.isEditing = false

	hideSnapPreview()
	resetDialogs()
	resetSelection()

	for _, callback in next, lib.anonCallbacksExit do
		securecallfunction(callback)
	end
end

local function onEditModeChanged(_, layoutInfo)
	local activeLayout = layoutInfo.activeLayout
	if activeLayout ~= lib.activeLayout then
		lib.activeLayout = activeLayout

		-- update cache
		lib.layoutCache = C_EditMode.GetLayouts().layouts

		-- trigger callbacks
		for _, callback in next, lib.anonCallbacksLayout do
			securecallfunction(callback, layoutNames[activeLayout], activeLayout)
		end

		-- update dialog
		if internal.dialog and internal.dialog.selection then
			internal.dialog:Update(internal.dialog.selection)
		end

		-- TODO: we should update the position of the button here, let the user not deal with that
	end
end

local function onSpecChanged(_, unit)
	if unit ~= 'player' then
		return
	end

	onEditModeChanged(nil, C_EditMode.GetLayouts())
end

local function onEditModeLayoutChanged()
	local layoutInfo = C_EditMode.GetLayouts()
	local layouts = layoutInfo.layouts

	if #layouts > #lib.layoutCache then
		-- a layout was created

		for index, layout in next, layouts do
			if not lib.layoutCache[index] then
				for _, callback in next, lib.anonCallbacksCreate do
					securecallfunction(callback, layout.layoutName, index, lib._layoutCopySource and lib._layoutCopySource.layoutName)
				end
			end
		end

		-- the game automatically switches to the newly created layout, which triggers
		-- onEditModeChanged so we don't have to deal with that
	elseif #layouts < #lib.layoutCache then
		-- a layout was deleted

		local newNames = {}
		for _, layout in next, layouts do
			newNames[layout.layoutName] = true
		end

		for _, layout in next, lib.layoutCache do
			if not newNames[layout.layoutName] then
				for _, callback in next, lib.anonCallbacksDelete do
					securecallfunction(callback, layout.layoutName)
				end

				break
			end
		end

		-- if the deleted layout was the current one the game automatically switches to Modern,
		-- which triggers onEditModeChanged so we don't have to deal with that
	else
		-- a layout was renamed

		for index, layout in next, layouts do
			if layout.layoutName ~= lib.layoutCache[index].layoutName then
				for _, callback in next, lib.anonCallbacksRename do
					securecallfunction(callback, lib.layoutCache[index].layoutName, layout.layoutName, index)
				end

				if index == (lib.activeLayout - #baseLayoutNames) then
					-- the currently active layout was renamed, we trigger a layout update
					lib.activeLayout = nil
					onEditModeChanged(nil, layoutInfo)
					return -- no need to proceed, the remaining tasks are already handled
				end

				break
			end
		end
	end

	lib._layoutCopySource = nil
	lib.layoutCache = layouts
end

do -- deal with hooks and events
	-- listen for layout changes
	EventRegistry:RegisterFrameEventAndCallback('EDIT_MODE_LAYOUTS_UPDATED', function(...)
		if lib.hookVersion == MINOR then
			onEditModeChanged(...)
		end
	end)

	EventRegistry:RegisterFrameEventAndCallback('PLAYER_SPECIALIZATION_CHANGED', function(...)
		if lib.hookVersion == MINOR then
			onSpecChanged(...)
		end
	end)
	EventRegistry:RegisterCallback('EditMode.SavedLayouts', function(...)
		if lib.hookVersion == MINOR then
			onEditModeLayoutChanged(...)
		end
	end)

	-- hook EditMode shown state, since QuickKeybindMode will hide/show EditMode
	EditModeManagerFrame:HookScript('OnShow', function(...)
		if lib.hookVersion == MINOR then
			onEditModeEnter(...)
		end
	end)
	EditModeManagerFrame:HookScript('OnHide', function(...)
		if lib.hookVersion == MINOR then
			onEditModeExit(...)
		end
	end)

	-- we don't want any custom frames dangling around
	EditModeSystemSettingsDialog:HookScript('OnHide', function(...)
		if lib.hookVersion == MINOR then
			resetDialogs(...)
		end
	end)

	-- unselect our selections whenever a system is selected and try to add an extension
	hooksecurefunc(EditModeManagerFrame, 'SelectSystem', function(_, systemFrame)
		if lib.hookVersion == MINOR then
			resetDialogs()
			resetSelection()

			if internal.dialog then
				internal.dialog:Reset() -- can this be moved to resetDialogs ?
			end

			local systemID = systemFrame.system
			local subSystemID = systemFrame.systemIndex
			local isKnownSystem = lib.systemSettings[systemID] or lib.systemButtons[systemID]
			local isKnownSubSystem = subSystemID and ((lib.subSystemSettings[systemID] and lib.subSystemSettings[systemID][subSystemID]) or (lib.subSystemButtons[systemID] and lib.subSystemButtons[systemID][subSystemID]))
			if isKnownSystem or isKnownSubSystem then
				internal.extension:Update(systemID, isKnownSubSystem and subSystemID or nil)
			end
		end
	end)

	hooksecurefunc(EditModeManagerFrame, 'ShowNewLayoutDialog', function(_, sourceLayout)
		if lib.hookVersion == MINOR then
			lib._layoutCopySource = sourceLayout
		end
	end)
end

-- custom global callback hook that all addons that add custom dialogs should respond to
EventRegistry:RegisterCallback('EditModeExternal.hideDialog', function()
	resetDialogs()
	resetSelection()
end)

--[[ LibEditMode:AddFrame(_frame, callback, default_) ![](https://img.shields.io/badge/function-blue)
Register a frame to be controlled by the Edit Mode.

* `frame`: frame widget to be controlled
* `callback`: callback that triggers whenever the frame has been repositioned
* `default`: table containing the default position of the frame
* `name`: name of the system, if nil, the frame's name will be used

The `default` table must contain the following entries:

* `point`: relative anchor point, e.g. `"CENTER"` _(string)_
* `x`: horizontal offset from the anchor point _(number)_
* `y`: vertical offset from the anchor point _(number)_
--]]
function lib:AddFrame(frame, callback, default, name)
	local selection = CreateFrame('Frame', nil, frame, 'EditModeSystemSelectionTemplate')
	selection:SetAllPoints()
	selection:SetScript('OnMouseDown', onMouseDown)
	selection:SetScript('OnDragStart', onDragStart)
	selection:SetScript('OnDragStop', onDragStop)
	selection:SetScript('OnEvent', onDragStop)
	selection:Hide()
	selection.GetScaledSelectionSides = getScaledSides
	selection.GetScaledSelectionCenter = getScaledCenter

	-- as of 11.2 the template requires a system name to work correctly
	selection.system = {
		GetSystemName = function()
			return name or frame.editModeName or frame:GetName()
		end
	}

	lib.frameSelections[frame] = selection
	lib.frameCallbacks[frame] = callback
	lib.frameDefaults[frame] = default

	if not internal.dialog then
		internal.dialog = internal:CreateDialog()
		internal.dialog:HookScript('OnHide', function()
			resetSelection()
		end)

		-- fetch layout info in case EDIT_MODE_LAYOUTS_UPDATED already fired
		if lib.layoutCache then
			onEditModeChanged(nil, C_EditMode.GetLayouts()) -- introduces a little latency
		end
	end

	if lib.isEditing then
		-- refresh the selection if we're already in edit mode
		selection:ShowHighlighted()
	end
end

--[[ LibEditMode:AddFrameSettings(_frame, settings_) ![](https://img.shields.io/badge/function-blue)
Register extra settings that will be displayed in a dialog attached to the frame in the Edit Mode.

* `frame`: frame widget already registered with [AddFrame](#libeditmodeaddframeframe-callback-default-)
* `settings`: table containing [SettingObject](Types#settingobject) entries _(table, number indexed)_
--]]
function lib:AddFrameSettings(frame, settings)
	if not lib.frameSelections[frame] then
		error('frame must be registered')
	end

	lib.frameSettings[frame] = settings
end

--[[ LibEditMode:EnableFrameSetting(_frame, settingName_) ![](https://img.shields.io/badge/function-blue)
Enables a setting on a frame.

* `frame`: frame widget already registered with [AddFrame](#libeditmodeaddframeframe-callback-default-)
* `settingName`: a setting already registered with [AddFrameSettings](#libeditmodeaddframesettingsframe-settings-)
--]]
function lib:EnableFrameSetting(frame, settingName)
	local settings = internal:GetFrameSettings(frame)
	if settings then
		for _, setting in next, settings do
			if setting.name == settingName then
				setting.disabled = false
				internal.dialog:Update(internal.dialog.selection)
				break
			end
		end
	end
end

--[[ LibEditMode:DisableFrameSetting(_frame, settingName_) ![](https://img.shields.io/badge/function-blue)
Disables a setting on a frame.

* `frame`: frame widget already registered with [AddFrame](#libeditmodeaddframeframe-callback-default-)
* `settingName`: a setting already registered with [AddFrameSettings](#libeditmodeaddframesettingsframe-settings-)
--]]
function lib:DisableFrameSetting(frame, settingName)
	local settings = internal:GetFrameSettings(frame)
	if settings then
		for _, setting in next, settings do
			if setting.name == settingName then
				setting.disabled = true
				internal.dialog:Update(internal.dialog.selection)
				break
			end
		end
	end
end

--[[ LibEditMode:AddFrameSettingsButton(_frame, data_) ![](https://img.shields.io/badge/function-blue)

> :warning: Deprecated. Please use [`LibEditMode:AddFrameSettingsButtons(frame, buttons)`](#libeditmodeaddframesettingsbuttonsframe-buttons-) instead.

Register extra button that will be displayed in a dialog attached to the frame in the Edit Mode.

* `frame`: frame widget already registered with [AddFrame](#libeditmodeaddframeframe-callback-default-)
* `data`: [ButtonObject](Types#buttonobject) _(table)_
--]]
function lib:AddFrameSettingsButton(frame, data)
	if not lib.frameButtons[frame] then
		lib.frameButtons[frame] = {}
	end

	table.insert(lib.frameButtons[frame], data)
end

--[[ LibEditMode:AddFrameSettingsButtons(_frame, buttons_) ![](https://img.shields.io/badge/function-blue)
Register extra buttons that will be displayed in a dialog attached to the frame in the Edit Mode.

* `frame`: frame widget already registered with [AddFrame](#libeditmodeaddframeframe-callback-default-)
* `buttons`: table containing [ButtonObject](Types#buttonobject) entries _(table, number indexed)_
--]]
function lib:AddFrameSettingsButtons(frame, buttons)
	if not lib.frameButtons[frame] then
		lib.frameButtons[frame] = {}
	end

	for _, button in next, buttons do
		table.insert(lib.frameButtons[frame], button)
	end
end

--[[ LibEditMode:RefreshFrameSettings(_frame_) ![](https://img.shields.io/badge/function-blue)
Refresh the dialog attached to the frame.
--]]
function lib:RefreshFrameSettings(frame)
	local selection = lib.frameSelections[frame]
	if selection and internal.dialog and internal.dialog.selection == selection and internal.dialog:IsVisible() then
		internal.dialog:Update(selection)
	end
end

--[[ LibEditMode:AddSystemSettings(_systemID, settings[, subSystemID]_) ![](https://img.shields.io/badge/function-blue)
Register extra settings for a Blizzard system, it will be displayed in an dialog attached to the system's dialog in the Edit Mode.

* `systemID`: the ID of a system registered with the Edit Mode. See [`Enum.EditModeSystem`](https://warcraft.wiki.gg/wiki/EDIT_MODE_LAYOUTS_UPDATED).
* `settings`: table containing [SettingObject](Types#settingobject) entries _(table, number indexed)_
* `subSystemID`: optional ID of a subsystem of a system registered with the Edit Mode. See [`Enum.EditMode...SystemIndices`](https://github.com/Gethe/wow-ui-source/blob/live/Interface/AddOns/Blizzard_APIDocumentationGenerated/EditModeManagerConstantsDocumentation.lua).
--]]
function lib:AddSystemSettings(systemID, settings, subSystemID)
	if subSystemID then
		if not lib.subSystemSettings[systemID] then
			lib.subSystemSettings[systemID] = {}
		end

		if not lib.subSystemSettings[systemID][subSystemID] then
			lib.subSystemSettings[systemID][subSystemID] = {}
		end

		for _, setting in next, settings do
			table.insert(lib.subSystemSettings[systemID][subSystemID], setting)
		end
	else
		if not lib.systemSettings[systemID] then
			lib.systemSettings[systemID] = {}
		end

		for _, setting in next, settings do
			table.insert(lib.systemSettings[systemID], setting)
		end
	end

	if not internal.extension then
		internal.extension = internal:CreateExtension()
	end

	-- fetch layout info in case EDIT_MODE_LAYOUTS_UPDATED already fired
	if lib.layoutCache then
		onEditModeChanged(nil, C_EditMode.GetLayouts()) -- introduces a little latency
	end
end

--[[ LibEditMode:EnableSystemSetting(_systemID, settingName[, subSystemID]_) ![](https://img.shields.io/badge/function-blue)
Enables a setting on a frame.

* `systemID`: the ID of a system registered with the Edit Mode. See [`Enum.EditModeSystem`](https://warcraft.wiki.gg/wiki/EDIT_MODE_LAYOUTS_UPDATED).
* `settingName`: a setting already registered with [AddSystemSettings](#libeditmodeaddsystemsettingssystemid-settings-)
* `subSystemID`: optional ID of a subsystem of a system registered with the Edit Mode. See [`Enum.EditMode...SystemIndices`](https://github.com/Gethe/wow-ui-source/blob/live/Interface/AddOns/Blizzard_APIDocumentationGenerated/EditModeManagerConstantsDocumentation.lua).
--]]
function lib:EnableSystemSetting(systemID, settingName, subSystemID)
	local settings = internal:GetSystemSettings(systemID, subSystemID)
	if settings then
		for _, setting in next, settings do
			if setting.name == settingName then
				setting.disabled = false
				internal.extension:Update(internal.extension.systemID, internal.extension.subSystemID)
				break
			end
		end
	end
end

--[[ LibEditMode:DisableSystemSetting(_systemID, settingName[, subSystemID]_) ![](https://img.shields.io/badge/function-blue)
Disables a setting on a frame.

* `systemID`: the ID of a system registered with the Edit Mode. See [`Enum.EditModeSystem`](https://warcraft.wiki.gg/wiki/EDIT_MODE_LAYOUTS_UPDATED).
* `settingName`: a setting already registered with [AddSystemSettings](#libeditmodeaddsystemsettingssystemid-settings-)
* `subSystemID`: optional ID of a subsystem of a system registered with the Edit Mode. See [`Enum.EditMode...SystemIndices`](https://github.com/Gethe/wow-ui-source/blob/live/Interface/AddOns/Blizzard_APIDocumentationGenerated/EditModeManagerConstantsDocumentation.lua).
--]]
function lib:DisableSystemSetting(systemID, settingName, subSystemID)
	local settings = internal:GetSystemSettings(systemID, subSystemID)
	if settings then
		for _, setting in next, settings do
			if setting.name == settingName then
				setting.disabled = true
				internal.extension:Update(internal.extension.systemID, internal.extension.subSystemID)
				break
			end
		end
	end
end

--[[ LibEditMode:AddSystemSettingsButtons(_systemID, buttons[, subSystemID]_) ![](https://img.shields.io/badge/function-blue)
Register extra buttons for a Blizzard system, it will be displayed in a dialog attached to the system's dialog in the Edit Mode.

* `systemID`: the ID of a system registered with the Edit Mode. See [`Enum.EditModeSystem`](https://warcraft.wiki.gg/wiki/EDIT_MODE_LAYOUTS_UPDATED).
* `buttons`: table containing [ButtonObject](Types#buttonobject) entries _(table, number indexed)_
* `subSystemID`: optional ID of a subsystem of a system registered with the Edit Mode. See [`Enum.EditMode...SystemIndices`](https://github.com/Gethe/wow-ui-source/blob/live/Interface/AddOns/Blizzard_APIDocumentationGenerated/EditModeManagerConstantsDocumentation.lua).
--]]
function lib:AddSystemSettingsButtons(systemID, buttons, subSystemID)
	if subSystemID then
		if not lib.subSystemButtons[systemID] then
			lib.subSystemButtons[systemID] = {}
		end

		if not lib.subSystemButtons[systemID][subSystemID] then
			lib.subSystemButtons[systemID][subSystemID] = {}
		end

		for _, setting in next, buttons do
			table.insert(lib.subSystemButtons[systemID][subSystemID], setting)
		end
	else
		if not lib.systemButtons[systemID] then
			lib.systemButtons[systemID] = {}
		end

		for _, button in next, buttons do
			table.insert(lib.systemButtons[systemID], button)
		end
	end

	if not internal.extension then
		internal.extension = internal:CreateExtension()
	end

	-- fetch layout info in case EDIT_MODE_LAYOUTS_UPDATED already fired
	if lib.layoutCache then
		onEditModeChanged(nil, C_EditMode.GetLayouts()) -- introduces a little latency
	end
end

--[[ LibEditMode:RegisterCallback(_event, callback_) ![](https://img.shields.io/badge/function-blue)
Register extra callbacks whenever an event within the Edit Mode triggers.

* `event`: event name _(string)_
* `callback`: function that will be triggered with the event _(function)_

Possible events:

* `enter`: triggered when the Edit Mode is entered
* `exit`: triggered when the Edit Mode is exited
* `layout`: triggered when the Edit Mode layout is changed (which also occurs at login)
    * signature:
        * `layoutName`: name of the layout
        * `layoutIndex`: index of the layout
* `create`: triggered when a Edit Mode layout has been created
    * signature:
        * `layoutName`: name of the new layout
        * `layoutIndex`: index of the layout
        * `sourceLayoutName`: name of the layout it was copied from, if it was copied
* `rename`: triggered when a Edit Mode layout has been renamed
    * signature:
        * `oldLayoutName`: name of the layout that got renamed
        * `newLayoutName`: new name of the layout
        * `layoutIndex`: index of the layout
* `delete`: triggered when a Edit Mode layout has been deleted
    * signature:
        * `layoutName`: name of the layout that got deleted

Example:

```lua
LibEditMode:RegisterCallback('rename', function(oldLayoutName, newLayoutName, layoutIndex)
    -- do something
end)
```
--]]
function lib:RegisterCallback(event, callback)
	assert(event and type(event) == 'string', 'event must be a string')
	assert(callback and type(callback) == 'function', 'callback must be a function')

	if event == 'enter' then
		table.insert(lib.anonCallbacksEnter, callback)
	elseif event == 'exit' then
		table.insert(lib.anonCallbacksExit, callback)
	elseif event == 'layout' then
		table.insert(lib.anonCallbacksLayout, callback)

		-- if there's none, then onEditModeChanged will take care of it
		if lib.activeLayout then
			securecallfunction(callback, layoutNames[lib.activeLayout], lib.activeLayout)
		end
	elseif event == 'create' then
		table.insert(lib.anonCallbacksCreate, callback)
	elseif event == 'rename' then
		table.insert(lib.anonCallbacksRename, callback)
	elseif event == 'delete' then
		table.insert(lib.anonCallbacksDelete, callback)
	else
		error('invalid callback event "' .. event .. '"')
	end
end

--[[ LibEditMode:GetActiveLayout() ![](https://img.shields.io/badge/function-blue)
Returns the active Edit Mode layout.

This will not return valid data until after the layout has been loaded from the server.  
Data will be available for the ["layout" callback](#libeditmoderegistercallbackevent-callback).
--]]
function lib:GetActiveLayout()
	return lib.activeLayout
end

--[[ LibEditMode:GetActiveLayoutName() ![](https://img.shields.io/badge/function-blue)
Returns the active Edit Mode layout name.

This will not return valid data until after the layout has been loaded from the server.  
Data will be available for the ["layout" callback](#libeditmoderegistercallbackevent-callback).
--]]
function lib:GetActiveLayoutName()
	return lib.activeLayout and layoutNames[lib.activeLayout]
end

--[[ LibEditMode:IsInEditMode() ![](https://img.shields.io/badge/function-blue)
Returns whether the Edit Mode is currently active.
--]]
function lib:IsInEditMode()
	return not not lib.isEditing
end

--[[ LibEditMode:GetFrameDefaultPosition(_frame_) ![](https://img.shields.io/badge/function-blue)
Returns the default position table registered with the frame.

* `frame`: registered frame to return positions for

Returns:

* `defaultPosition`: table registered with the frame in [AddFrame](#libeditmodeaddframeframe-callback-default-) _(table)_
--]]
function lib:GetFrameDefaultPosition(frame)
	return lib.frameDefaults[frame]
end

function internal:TriggerCallback(frame, ...)
	if lib.frameCallbacks[frame] then
		securecallfunction(lib.frameCallbacks[frame], frame, layoutNames[lib.activeLayout], ...)
	end
end

function internal:GetFrameSettings(frame)
	if lib.frameSettings[frame] then
		return lib.frameSettings[frame], #lib.frameSettings[frame]
	else
		return nil, 0
	end
end

function internal:GetFrameButtons(frame)
	if lib.frameButtons[frame] then
		return lib.frameButtons[frame], #lib.frameButtons[frame]
	else
		return nil, 0
	end
end

function internal:MoveParent(selection, x, y)
	updatePosition(selection, x, y)
end

function internal:MoveParentToPoint(selection, point, x, y)
	selection.parent:ClearAllPoints()
	selection.parent:SetPoint(point, x, y)

	-- actually recalculate and update the point
	updatePosition(selection)
end

function internal:CalculateParentPosition(selection)
	return normalizePosition(selection.parent)
end

function internal:GetSystemSettings(systemID, subSystemID)
	if subSystemID and lib.subSystemSettings[systemID] and lib.subSystemSettings[systemID][subSystemID] then
		return lib.subSystemSettings[systemID][subSystemID], #lib.subSystemSettings[systemID][subSystemID]
	elseif lib.systemSettings[systemID] then
		return lib.systemSettings[systemID], #lib.systemSettings[systemID]
	else
		return nil, 0
	end
end

function internal:GetSystemSettingsButtons(systemID, subSystemID)
	if subSystemID and lib.subSystemButtons[systemID] and lib.subSystemButtons[systemID][subSystemID] then
		return lib.subSystemButtons[systemID][subSystemID], #lib.subSystemButtons[systemID][subSystemID]
	elseif lib.systemButtons[systemID] then
		return lib.systemButtons[systemID], #lib.systemButtons[systemID]
	else
		return nil, 0
	end
end

--[[ Types:header

## SettingObject ![](https://img.shields.io/badge/object-teal)

Table containing the following entries:

| key      | value                                  | type                        | required |
|:---------|:---------------------------------------|:----------------------------|:---------|
| kind     | setting type                           | [SettingType](#settingtype) | yes      |
| name     | label for the setting                  | string                      | yes      |
| desc     | description for the setting            | string                      | no       |
| default  | default value for the setting          | any                         | yes      |
| get      | getter for the current value           | function                    | yes      |
| set      | setter for the new value               | function                    | yes      |
| disabled | whether the setting should be disabled | boolean/function            | no       |
| hidden   | whether the setting should be hidden   | boolean/function            | no       |

- The getter passes `layoutName` as the sole argument and expects a value in return.
- The setter passes (`layoutName`, `newValue`, `fromReset`) and expects no returns.
- The description is shown in a tooltip.
- The `disabled` and `hidden` options, if added as functions, must return a boolean

Depending on the setting type there are additional required and optional entries:

### Dropdown ![](https://img.shields.io/badge/object-teal)

| key       | value                                                                                                                 | type           | required |
|:----------|:----------------------------------------------------------------------------------------------------------------------|:---------------|:---------|
| values    | indexed table containing [DropdownOption](#dropdownoption)s or a function that returns a compatible table             | table/function | no       |
| multiple  | whether the dropdown should allow selecing multiple options                                                           | boolean        | no       |
| generator | [Dropdown `SetupMenu` "generator" (callback)](https://warcraft.wiki.gg/wiki/Patch_11.0.0/API_changes#New_menu_system) | function       | no       |
| height    | max height of the menu                                                                                                | integer        | no       |

- Either `values` or `generator` is required, the former for simple menues and the latter for complex ones.
    - They are not exclusive, but `generator` takes precedence (e.g. `values` will be available but not used).
- `generator` signature is `(dropdown, rootDescription, settingObject)` - `settingObject` being the addition to the default arguments.
	- getters and setters are not handled using `generator`, and must be handled by the layout

## DropdownOption ![](https://img.shields.io/badge/object-teal)

Table containing the following entries:

| key     | value                                                              | type    | required |
|:--------|:-------------------------------------------------------------------|---------|:---------|
| text    | text rendered in the dropdown                                      | string  | yes      |
| value   | value the text represents, defaults to the text if not provided    | any     | no       |

### Slider ![](https://img.shields.io/badge/object-teal)

| key       | value                             | type     | required | default |
|:----------|:----------------------------------|:---------|:---------|:--------|
| minValue  | lower bound for the slider        | number   | no       | 0       |
| maxValue  | upper bound for the slider        | number   | no       | 1       |
| valueStep | step increment between each value | number   | no       | 1       |
| formatter | formatter for the display value   | function | no       |         |

- The formatter passes `value` as the sole argument and expects a number value in return.

### ColorPicker ![](https://img.shields.io/badge/object-teal)

| key        | value                            | type    | required | default |
|:-----------|:---------------------------------|:--------|:---------|:--------|
| hasOpacity | whether or not to enable opacity | boolean | no       | false   |

The `default` field and the getter expects a [ColorMixin](https://warcraft.wiki.gg/wiki/ColorMixin) object, and the setter will pass one as its value.  
Even if `hasOpacity` is set to `false` (which is the default value) the ColorMixin object will contain an alpha value, this is the default behavior of the ColorMixin.

### Divider

| key       | value                            | type    | required | default |
|:----------|:---------------------------------|:--------|:---------|:--------|
| hideLabel | whether or not to hide the label | boolean | no       | false   |

### Expander

| key            | value                            | type    | required | default |
|:---------------|:---------------------------------|:--------|:---------|:--------|
| hideArrow      | whether or not to hide the arrow | boolean | no       | false   |
| expandedLabel  | text to display when expanded    | string  | no       |         |
| collapsedLabel | text to display when collapsed   | string  | no       |         |

For `expandedLabel` or `collapsedLabel` to work _both_ have to be defined. Otherwise the setting `name` will be used.

## ButtonObject ![](https://img.shields.io/badge/object-teal)

Table containing the following entries:

| key   | value                           | type     | required |
|:------|:--------------------------------|----------|:---------|
| text  | text rendered on the button     | string   | yes      |
| click | callback when button is clicked | function | yes      |

## SettingType ![](https://img.shields.io/badge/object-teal)
Table containing available setting types.

One of:
- `Dropdown`
- `Checkbox`
- `Slider`
- `Divider`
- `ColorPicker`
- `Expander`
--]]
lib.SettingType = CopyTable(Enum.EditModeSettingDisplayType)
lib.SettingType.ColorPicker = 10 -- leave some room for blizzard expansion
