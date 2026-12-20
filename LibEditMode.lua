local MINOR = 20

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

if lib.internal then
	-- hide existing dialogs and such when upgrading
	if lib.internal.dialog then
		lib.internal.dialog:Hide()
	end

	if lib.internal.extension then
		lib.internal.extension:Hide()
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

lib.hiddenSystemSettings = lib.hiddenSystemSettings or {}
lib.hiddenSubSystemSettings = lib.hiddenSubSystemSettings or {}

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
	__index = function(_, key)
		if type(key) == 'number' and key > #baseLayoutNames then
			-- the first indices are reserved for base layouts, and anything else are user-created,
			-- although GetLayouts() doesn't return data for the base layouts, so we'll have to
			-- substract and check
			local layout = lib.layoutCache[key - #baseLayoutNames]
			return layout and layout.layoutName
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

local function getDialog()
	if not internal.dialog then
		internal.dialog = internal:CreateDialog()
		internal.dialog:HookScript('OnHide', function()
			resetSelection()
		end)
	end

	return internal.dialog
end

local function getExtension()
	if not internal.extension then
		internal.extension = internal:CreateExtension()
	end

	return internal.extension
end

-- snapping logic, reusing EditModeMagnetismManager and bits from EditModeSystemMixin
local selectionMagnetismMixin, getSnapOffset, hideSnapPreview, updateSnapPreview; do
	selectionMagnetismMixin = {}

	local function isSnapEnabled()
		return EditModeManagerFrame and EditModeManagerFrame.IsSnapEnabled and EditModeManagerFrame:IsSnapEnabled()
	end

	-- the sides and center are scaled into UIParent's coordinate space, same as Blizzard's systems
	function selectionMagnetismMixin:GetScaledSelectionSides()
		local left, bottom, width, height = self:GetRect()
		local scale = self:GetEffectiveScale() / UIParent:GetEffectiveScale()
		return left * scale, (left + width) * scale, bottom * scale, (bottom + height) * scale
	end

	function selectionMagnetismMixin:GetScaledSelectionCenter()
		local centerX, centerY = self:GetCenter()
		local scale = self:GetEffectiveScale() / UIParent:GetEffectiveScale()
		return centerX * scale, centerY * scale
	end

	function selectionMagnetismMixin:HasValidSelectionRect()
		return self:GetRect() ~= nil
	end

	-- Blizzard's version checks for frames anchored to the system itself, but frames will be
	-- anchored to the selection's parent, not the selection
	function selectionMagnetismMixin:IsFrameAnchoredToMe(frame)
		for index = 1, frame:GetNumPoints() do
			local _, relativeTo = frame:GetPoint(index)
			if relativeTo and (relativeTo == self.parent or self:IsFrameAnchoredToMe(relativeTo)) then
				return true
			end
		end

		return false
	end

	-- re-use stateless geometry checks from EditModeSystemMixin
	for _, method in next, {
		'GetFrameMagneticEligibility',
		'IsToTheLeftOfFrame',
		'IsToTheRightOfFrame',
		'IsAboveFrame',
		'IsBelowFrame',
		'IsVerticallyAlignedWithFrame',
		'IsHorizontallyAlignedWithFrame',
	} do
		selectionMagnetismMixin[method] = EditModeSystemMixin[method]
	end


	-- add our frames when anyone asks for magnetic frames to snap to, for intercompatibility
	EventRegistry:RegisterCallback('EditModeExternal.addMagneticFrames', function(_, magneticFrames)
		if lib.hookVersion == MINOR then
			for _, selection in next, lib.frameSelections do
				if selection:IsVisible() and selection:HasValidSelectionRect() then
					magneticFrames[selection] = true
				end
			end
		end
	end)

	-- EditModeMagnetismManager's lookup methods only read state and return new tables, but they
	-- only consider frames registered with the manager, and registering ours would taint Edit Mode.
	-- Instead we call them on a proxy with its own list of magnetic frames (Blizzard's and those
	-- through the custom callback above), which reads everything else (range, grid lines, UIParent
	-- bounds) from the real manager.
	local magnetismProxy = setmetatable({magneticFrames = {}}, {__index = EditModeMagnetismManager})

	-- methods that are called on the frames we snap to, any frame added through the custom callback
	-- missing one of these would break dragging, so they're ignored instead
	local MAGNETIC_FRAME_METHODS = {
		'GetEffectiveScale',
		'GetNumPoints',
		'GetPoint',
		'GetScaledSelectionSides',
		'GetScaledSelectionCenter',
		'HasValidSelectionRect',
		'IsToTheLeftOfFrame',
		'IsAboveFrame',
	}

	local function isMagneticFrame(frame)
		if type(frame) ~= 'table' then
			return false
		end

		for _, method in next, MAGNETIC_FRAME_METHODS do
			if type(frame[method]) ~= 'function' then
				return false
			end
		end

		return true
	end

	local function getMagneticFrameInfos(selection)
		if not (isSnapEnabled() and selection:HasValidSelectionRect()) then
			return
		end

		local magneticFrames = magnetismProxy.magneticFrames
		table.wipe(magneticFrames)

		for frame in next, EditModeMagnetismManager.magneticFrames do
			magneticFrames[frame] = true
		end

		-- let all addons (including ourselves) add their frames
		EventRegistry:TriggerEvent('EditModeExternal.addMagneticFrames', magneticFrames, selection)

		for frame in next, magneticFrames do
			-- clearing fields while traversing is allowed
			if frame == selection or not isMagneticFrame(frame) then
				magneticFrames[frame] = nil
			end
		end

		return magnetismProxy:GetMagneticFrameInfos(selection)
	end

	-- mirrors EditModeSystemMixin:GetLeftOffset() and friends, which pad the selection edges outwards
	local SELECTION_PADDING = 2

	local function getScaledPadding(frame)
		return SELECTION_PADDING * frame:GetEffectiveScale() / UIParent:GetEffectiveScale()
	end

	local function getPointPosition(point, left, right, bottom, top, padding)
		local x = (point:find('LEFT') and left - padding) or (point:find('RIGHT') and right + padding) or (left + right) / 2
		local y = (point:find('TOP') and top + padding) or (point:find('BOTTOM') and bottom - padding) or (bottom + top) / 2
		return x, y
	end

	-- returns the offset (in the parent's coordinate space) needed to snap, mirroring what
	-- EditModeSystemMixin:SnapToFrame does, without anchoring to the frame we snap to
	function getSnapOffset(selection)
		local infos = getMagneticFrameInfos(selection)
		if not infos then
			return
		end

		local left, right, bottom, top = selection:GetScaledSelectionSides()
		local padding = getScaledPadding(selection)
		local offsetX, offsetY = 0, 0
		for _, info in next, infos do
			-- UIParent (which grid lines are relative to) has no selection to pad
			local targetLeft, targetRight, targetBottom, targetTop
			local targetPadding = 0
			if info.frame == UIParent then
				local uiLeft, uiBottom, uiWidth, uiHeight = UIParent:GetRect()
				targetLeft, targetRight, targetBottom, targetTop = uiLeft, uiLeft + uiWidth, uiBottom, uiBottom + uiHeight
			else
				targetLeft, targetRight, targetBottom, targetTop = info.frame:GetScaledSelectionSides()
				targetPadding = getScaledPadding(info.frame)
			end

			local x, y = getPointPosition(info.point, left, right, bottom, top, padding)
			local targetX, targetY = getPointPosition(info.relativePoint, targetLeft, targetRight, targetBottom, targetTop, targetPadding)
			if info.isCornerSnap then
				offsetX, offsetY = targetX - x, targetY - y
			elseif info.isHorizontal then
				offsetX = targetX + info.offset - x
			else
				offsetY = targetY + info.offset - y
			end
		end

		local scale = UIParent:GetEffectiveScale() / selection.parent:GetEffectiveScale()
		return offsetX * scale, offsetY * scale
	end

	local snapLinePool
	function hideSnapPreview()
		if snapLinePool then
			snapLinePool:ReleaseAll()
		end
	end

	function updateSnapPreview(selection)
		hideSnapPreview()

		local infos = getMagneticFrameInfos(selection)
		if not infos then
			return
		end

		if not snapLinePool then
			-- separate from EditModeManagerFrame's line pool to avoid tainting it
			local container = CreateFrame('Frame', nil, UIParent)
			container:SetFrameStrata('HIGH')
			container:SetAllPoints()
			snapLinePool = EditModeUtil.CreateLinePool(container, 'MagnetismPreviewLineTemplate')
		end

		for _, info in next, infos do
			for _, anchor in next, EditModeMagnetismManager:GetPreviewLineAnchors(info) do
				snapLinePool:Acquire():Setup(info, anchor)
			end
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

local function round(value, decimals)
	if math.round then
		value = math.round(value, decimals)
	else
		-- math.round is not available on all clients
		local multiplier = 10 ^ decimals
		value = Round(value * multiplier) / multiplier
	end

	return value + 0 -- avoid -0
end

local function getPrecision(frame)
	local default = lib.frameDefaults[frame]
	return default and default.precision or 0
end

local function roundPosition(frame, x, y)
	local precision = getPrecision(frame)
	return round(x, precision), round(y, precision)
end

local function updatePosition(selection, xDelta, yDelta)
	if InCombatLockdown() then
		-- TODO: maybe add a warning?
		return
	end

	local parent = selection.parent
	local point, x, y = normalizePosition(parent)
	x, y = roundPosition(parent, x + (xDelta or 0), y + (yDelta or 0))
	parent:ClearAllPoints()
	parent:SetPoint(point, x, y)

	internal:TriggerCallback(parent, point, x, y)

	local dialog = internal.dialog
	if selection.isSelected and dialog and dialog.selection == selection and dialog:IsVisible() then
		dialog:UpdatePosition(point, x, y)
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

	local snapX, snapY = getSnapOffset(self)
	if snapX then
		parent:AdjustPointsOffset(snapX, snapY)
	end

	updatePosition(self)
end

local function onMouseDown(self) -- replacement for EditModeSystemMixin:SelectSystem()
	if InCombatLockdown() then
		-- TODO: maybe add a warning?
		return
	end

	local dialog = internal.dialog
	if self.isSelected and dialog and dialog.selection == self and dialog:IsVisible() then
		dialog:ClearEditFocus()
		return
	end

	EventRegistry:TriggerEvent('EditModeExternal.hideDialog')
	EditModeManagerFrame:ClearSelectedSystem() -- would taint in combat, but we guard against it

	self.parent:SetMovable(true)
	self:ShowSelected(true)

	dialog = getDialog()
	if dialog.selection ~= self then
		dialog:Reset()
	end

	dialog:Update(self)
end

-- as of 11.2 the selection template requires a system name to work correctly
local function createSystemInfo(frame, name)
	return {
		GetSystemName = function()
			return name or frame.editModeName or frame:GetName()
		end
	}
end

local function setSelectionHandlers(selection)
	selection:SetScript('OnMouseDown', onMouseDown)
	selection:SetScript('OnDragStart', onDragStart)
	selection:SetScript('OnDragStop', onDragStop)
	selection:SetScript('OnEvent', onDragStop)
	Mixin(selection, selectionMagnetismMixin)
end

-- rebind selections created by older versions of the library
for frame, selection in next, lib.frameSelections do
	setSelectionHandlers(selection)

	if not selection.system then
		selection.system = createSystemInfo(frame)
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

local function onEditModeChanged(_, layoutInfo, refreshLayouts)
	local activeLayout = layoutInfo.activeLayout
	if activeLayout ~= lib.activeLayout then
		lib.activeLayout = activeLayout

		-- update cache
		if refreshLayouts then
			lib.layoutCache = C_EditMode.GetLayouts().layouts
		else
			lib.layoutCache = layoutInfo.layouts
		end

		-- trigger callbacks
		for _, callback in next, lib.anonCallbacksLayout do
			securecallfunction(callback, layoutNames[activeLayout], activeLayout)
		end

		-- update dialog, or hide it if the layout callbacks hid the selected frame
		local dialog = internal.dialog
		if dialog and dialog.selection and dialog:IsVisible() then
			if dialog.selection.parent:IsVisible() then
				dialog:Update(dialog.selection)
			else
				dialog:Hide() -- also resets the selection through the OnHide hook
			end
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
		-- a layout was created, which isn't necessarily the last one since the game sorts them by
		-- type (account before character), so find the one with a name we haven't seen before

		local oldNames = {}
		for _, layout in next, lib.layoutCache do
			oldNames[layout.layoutName] = true
		end

		for index, layout in next, layouts do
			if not oldNames[layout.layoutName] then
				for _, callback in next, lib.anonCallbacksCreate do
					securecallfunction(callback, layout.layoutName, index, lib._layoutCopySource and lib._layoutCopySource.layoutName)
				end

				break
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
	EventRegistry:RegisterFrameEventAndCallback('EDIT_MODE_LAYOUTS_UPDATED', function(_, layoutInfo)
		if lib.hookVersion == MINOR then
			-- Blizzard keeps and modifies this payload, don't cache it
			onEditModeChanged(nil, layoutInfo, true)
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
				getExtension():Update(systemID, isKnownSubSystem and subSystemID or nil)
			end
		end
	end)


	hooksecurefunc(EditModeSystemSettingsDialog, 'UpdateSettings', function(self, systemFrame)
		if lib.hookVersion == MINOR and systemFrame == self.attachedToSystem then
			local systemID = systemFrame.system
			local subSystemID = systemFrame.systemIndex
			local hiddenSystemSettings = lib.hiddenSystemSettings[systemID]
			local hiddenSubSystemSettings = subSystemID and (lib.hiddenSubSystemSettings[systemID] and lib.hiddenSubSystemSettings[systemID][subSystemID])
			if hiddenSystemSettings or hiddenSubSystemSettings then
				local hasSettings
				for _, control in next, {self.Settings:GetChildren()} do
					if control:IsShown() then
						local setting = control.setting
						if (hiddenSystemSettings and hiddenSystemSettings[setting]) or (hiddenSubSystemSettings and hiddenSubSystemSettings[setting]) then
							control:Hide()
						else
							hasSettings = true
						end
					end
				end

				if not hasSettings then
					-- mimic what UpdateSettings does for systems without settings
					self.Settings:Hide()
					self.Buttons:ClearAllPoints()
					self.Buttons:SetPoint('TOP', self.Title, 'BOTTOM', 0, -12)
				end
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
	if lib.hookVersion == MINOR then
		resetDialogs()
		resetSelection()
	end
end)

--[[ LibEditMode:AddFrame(_frame, callback, default[, name]_) ![](https://img.shields.io/badge/function-blue)
Register a frame to be controlled by the Edit Mode.

* `frame`: frame widget to be controlled
* `callback`: callback that triggers whenever the frame has been repositioned
* `default`: table containing the default position of the frame
* `name`: optional name of the system, defaults to the frame's `editModeName` field or its global name _(string)_

The `default` table must contain the following entries:

* `point`: relative anchor point, e.g. `"CENTER"` _(string)_
* `x`: horizontal offset from the anchor point _(number)_
* `y`: vertical offset from the anchor point _(number)_

The `default` table can optionally contain the following entries:

* `precision`: number of decimal places the `x` and `y` offsets are rounded to whenever the frame is moved, defaults to `0` (whole numbers) _(number)_

Rounding only applies to the offsets, so an offset of whole numbers is only pixel perfect if the anchor points of both the frame and its parent also align with the pixel grid. For true pixel alignment on retail, use `SetRoundLayoutToNearestPixel` on the frame.
--]]
function lib:AddFrame(frame, callback, default, name)
	if type(frame) ~= 'table' or type(frame.GetObjectType) ~= 'function' then
		error('frame must be a frame', 2)
	elseif type(callback) ~= 'function' then
		error('callback must be a function', 2)
	elseif default ~= nil and type(default) ~= 'table' then
		error('default must be a table', 2)
	elseif default and type(default.point) ~= 'string' then
		error('default.point must be a string', 2)
	elseif default and (type(default.x) ~= 'number' or type(default.y) ~= 'number') then
		error('default.x and default.y must be numbers', 2)
	elseif default and default.precision ~= nil and (type(default.precision) ~= 'number' or default.precision < 0 or default.precision % 1 ~= 0) then
		error('default.precision must be a non-negative integer', 2)
	end

	local selection = lib.frameSelections[frame]
	if not selection then
		selection = CreateFrame('Frame', nil, frame, 'EditModeSystemSelectionTemplate')
		selection:SetAllPoints()
		selection:Hide()
		setSelectionHandlers(selection)

		lib.frameSelections[frame] = selection
	end

	selection.system = createSystemInfo(frame, name)
	lib.frameCallbacks[frame] = callback
	lib.frameDefaults[frame] = default

	if not internal.dialog then
		getDialog()

		-- fetch layout info in case EDIT_MODE_LAYOUTS_UPDATED already fired
		onEditModeChanged(nil, C_EditMode.GetLayouts()) -- introduces a little latency
	end

	if lib.isEditing then
		-- refresh the selection if we're already in edit mode
		selection:ShowHighlighted()
	end
end

--[[ LibEditMode:AddFrameSettings(_frame, settings_) ![](https://img.shields.io/badge/function-blue)
Register extra settings that will be displayed in a dialog attached to the frame in the Edit Mode.

* `frame`: frame widget already registered with [AddFrame](#libeditmodeaddframeframe-callback-default-name-)
* `settings`: table containing [SettingObject](Types#settingobject) entries _(table, number indexed)_
--]]
function lib:AddFrameSettings(frame, settings)
	if not lib.frameSelections[frame] then
		error('frame must be registered', 2)
	elseif type(settings) ~= 'table' then
		error('settings must be a table', 2)
	end

	lib.frameSettings[frame] = settings
end

local function getFrameDialog(frame)
	local selection = lib.frameSelections[frame]
	local dialog = internal.dialog
	if selection and dialog and dialog.selection == selection and dialog:IsVisible() then
		return dialog, selection
	end
end

local function getSystemExtension(systemID, subSystemID)
	local extension = internal.extension
	if extension and extension.systemID == systemID and extension:IsVisible() then
		-- the extension falls back to the system's settings if the subsystem has none of its own
		if subSystemID == nil or extension.subSystemID == nil or extension.subSystemID == subSystemID then
			return extension
		end
	end
end

-- validates an optional array of settings, returning them as a lookup table
local function getSettingsLookup(settings)
	if settings == nil then
		return
	end

	-- catch a single setting passed without wrapping it in an array
	if type(settings) ~= 'table' or settings.kind ~= nil then
		error('settings must be an array of setting tables', 3)
	end

	local lookup = {}
	for _, setting in ipairs(settings) do
		if type(setting) ~= 'table' then
			error('settings must be an array of setting tables', 3)
		end

		lookup[setting] = true
	end

	return lookup
end

--[[ LibEditMode:EnableFrameSetting(_frame, settingName_) ![](https://img.shields.io/badge/function-blue)
Enables a setting on a frame.

* `frame`: frame widget already registered with [AddFrame](#libeditmodeaddframeframe-callback-default-name-)
* `settingName`: a setting already registered with [AddFrameSettings](#libeditmodeaddframesettingsframe-settings-)

Only the visibility and enabled state of the settings are refreshed, use [RefreshFrameSettings](#libeditmoderefreshframesettingsframe-settings-) to also refresh their values.

This replaces the setting's `disabled` field, including a `disabled` function.
--]]
function lib:EnableFrameSetting(frame, settingName)
	local settings = internal:GetFrameSettings(frame)
	if settings then
		for _, setting in next, settings do
			if setting.name == settingName then
				setting.disabled = false
				local dialog = getFrameDialog(frame)
				if dialog then
					dialog:RefreshWidgets(true)
				end
				break
			end
		end
	end
end

--[[ LibEditMode:DisableFrameSetting(_frame, settingName_) ![](https://img.shields.io/badge/function-blue)
Disables a setting on a frame.

* `frame`: frame widget already registered with [AddFrame](#libeditmodeaddframeframe-callback-default-name-)
* `settingName`: a setting already registered with [AddFrameSettings](#libeditmodeaddframesettingsframe-settings-)

Only the visibility and enabled state of the settings are refreshed, use [RefreshFrameSettings](#libeditmoderefreshframesettingsframe-settings-) to also refresh their values.

This replaces the setting's `disabled` field, including a `disabled` function.
--]]
function lib:DisableFrameSetting(frame, settingName)
	local settings = internal:GetFrameSettings(frame)
	if settings then
		for _, setting in next, settings do
			if setting.name == settingName then
				setting.disabled = true
				local dialog = getFrameDialog(frame)
				if dialog then
					dialog:RefreshWidgets(true)
				end
				break
			end
		end
	end
end

--[[ LibEditMode:AddFrameSettingsButton(_frame, data_) ![](https://img.shields.io/badge/function-blue)

> :warning: Deprecated. Please use [`LibEditMode:AddFrameSettingsButtons(frame, buttons)`](#libeditmodeaddframesettingsbuttonsframe-buttons-) instead.

Register extra button that will be displayed in a dialog attached to the frame in the Edit Mode.

* `frame`: frame widget already registered with [AddFrame](#libeditmodeaddframeframe-callback-default-name-)
* `data`: [ButtonObject](Types#buttonobject) _(table)_
--]]
function lib:AddFrameSettingsButton(frame, data)
	if not lib.frameSelections[frame] then
		error('frame must be registered', 2)
	elseif type(data) ~= 'table' then
		error('data must be a table', 2)
	end

	if not lib.frameButtons[frame] then
		lib.frameButtons[frame] = {}
	end

	table.insert(lib.frameButtons[frame], data)
end

--[[ LibEditMode:AddFrameSettingsButtons(_frame, buttons_) ![](https://img.shields.io/badge/function-blue)
Register extra buttons that will be displayed in a dialog attached to the frame in the Edit Mode.

* `frame`: frame widget already registered with [AddFrame](#libeditmodeaddframeframe-callback-default-name-)
* `buttons`: table containing [ButtonObject](Types#buttonobject) entries _(table, number indexed)_
--]]
function lib:AddFrameSettingsButtons(frame, buttons)
	if not lib.frameSelections[frame] then
		error('frame must be registered', 2)
	elseif type(buttons) ~= 'table' then
		error('buttons must be a table', 2)
	end

	if not lib.frameButtons[frame] then
		lib.frameButtons[frame] = {}
	end

	for _, button in next, buttons do
		table.insert(lib.frameButtons[frame], button)
	end
end

--[[ LibEditMode:RefreshFrameSettings(_frame[, settings]_) ![](https://img.shields.io/badge/function-blue)
Refresh the dialog attached to the frame.

* `frame`: frame widget already registered with [AddFrame](#libeditmodeaddframeframe-callback-default-name-)
* `settings`: optional table containing settings already registered with [AddFrameSettings](#libeditmodeaddframesettingsframe-settings-) _(table, number indexed)_

If `settings` is provided, the values of those settings are refreshed, along with the visibility and enabled state of all settings. An empty table does nothing.  
If `settings` is omitted, the whole dialog is rebuilt, e.g. after replacing the settings with [AddFrameSettings](#libeditmodeaddframesettingsframe-settings-).
--]]
function lib:RefreshFrameSettings(frame, settings)
	local targets = getSettingsLookup(settings)
	local dialog, selection = getFrameDialog(frame)
	if dialog then
		if targets then
			if next(targets) then
				dialog:RefreshWidgets(true, targets)
			end
		else
			dialog:Update(selection)
		end
	end
end

--[[ LibEditMode:AddSystemSettings(_systemID, settings[, subSystemID]_) ![](https://img.shields.io/badge/function-blue)
Register extra settings for a Blizzard system, it will be displayed in an dialog attached to the system's dialog in the Edit Mode.

* `systemID`: the ID of a system registered with the Edit Mode. See [`Enum.EditModeSystem`](https://warcraft.wiki.gg/wiki/EDIT_MODE_LAYOUTS_UPDATED).
* `settings`: table containing [SettingObject](Types#settingobject) entries _(table, number indexed)_
* `subSystemID`: optional ID of a subsystem of a system registered with the Edit Mode. See [`Enum.EditMode...SystemIndices`](https://github.com/Gethe/wow-ui-source/blob/live/Interface/AddOns/Blizzard_APIDocumentationGenerated/EditModeManagerConstantsDocumentation.lua).
--]]
function lib:AddSystemSettings(systemID, settings, subSystemID)
	if type(systemID) ~= 'number' then
		error('systemID must be a number', 2)
	elseif type(settings) ~= 'table' then
		error('settings must be a table', 2)
	end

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

	getExtension()

	-- fetch layout info in case EDIT_MODE_LAYOUTS_UPDATED already fired
	onEditModeChanged(nil, C_EditMode.GetLayouts()) -- introduces a little latency
end

--[[ LibEditMode:EnableSystemSetting(_systemID, settingName[, subSystemID]_) ![](https://img.shields.io/badge/function-blue)
Enables a setting on a system.

* `systemID`: the ID of a system registered with the Edit Mode. See [`Enum.EditModeSystem`](https://warcraft.wiki.gg/wiki/EDIT_MODE_LAYOUTS_UPDATED).
* `settingName`: a setting already registered with [AddSystemSettings](#libeditmodeaddsystemsettingssystemid-settings-subsystemid-)
* `subSystemID`: optional ID of a subsystem of a system registered with the Edit Mode. See [`Enum.EditMode...SystemIndices`](https://github.com/Gethe/wow-ui-source/blob/live/Interface/AddOns/Blizzard_APIDocumentationGenerated/EditModeManagerConstantsDocumentation.lua).

Only the visibility and enabled state of the settings are refreshed, use [RefreshSystemSettings](#libeditmoderefreshsystemsettingssystemid-settings-subsystemid-) to also refresh their values.

This replaces the setting's `disabled` field, including a `disabled` function.
--]]
function lib:EnableSystemSetting(systemID, settingName, subSystemID)
	local settings = internal:GetSystemSettings(systemID, subSystemID)
	if settings then
		for _, setting in next, settings do
			if setting.name == settingName then
				setting.disabled = false
				internal:RefreshSystemSettings(systemID, subSystemID)
				break
			end
		end
	end
end

--[[ LibEditMode:DisableSystemSetting(_systemID, settingName[, subSystemID]_) ![](https://img.shields.io/badge/function-blue)
Disables a setting on a system.

* `systemID`: the ID of a system registered with the Edit Mode. See [`Enum.EditModeSystem`](https://warcraft.wiki.gg/wiki/EDIT_MODE_LAYOUTS_UPDATED).
* `settingName`: a setting already registered with [AddSystemSettings](#libeditmodeaddsystemsettingssystemid-settings-subsystemid-)
* `subSystemID`: optional ID of a subsystem of a system registered with the Edit Mode. See [`Enum.EditMode...SystemIndices`](https://github.com/Gethe/wow-ui-source/blob/live/Interface/AddOns/Blizzard_APIDocumentationGenerated/EditModeManagerConstantsDocumentation.lua).

Only the visibility and enabled state of the settings are refreshed, use [RefreshSystemSettings](#libeditmoderefreshsystemsettingssystemid-settings-subsystemid-) to also refresh their values.

This replaces the setting's `disabled` field, including a `disabled` function.
--]]
function lib:DisableSystemSetting(systemID, settingName, subSystemID)
	local settings = internal:GetSystemSettings(systemID, subSystemID)
	if settings then
		for _, setting in next, settings do
			if setting.name == settingName then
				setting.disabled = true
				internal:RefreshSystemSettings(systemID, subSystemID)
				break
			end
		end
	end
end

--[[ LibEditMode:RefreshSystemSettings(_systemID[, settings][, subSystemID]_) ![](https://img.shields.io/badge/function-blue)
Refresh the dialog attached to the system's dialog.

* `systemID`: the ID of a system registered with the Edit Mode. See [`Enum.EditModeSystem`](https://warcraft.wiki.gg/wiki/EDIT_MODE_LAYOUTS_UPDATED).
* `settings`: optional table containing settings already registered with [AddSystemSettings](#libeditmodeaddsystemsettingssystemid-settings-subsystemid-) _(table, number indexed)_
* `subSystemID`: optional ID of a subsystem of a system registered with the Edit Mode. See [`Enum.EditMode...SystemIndices`](https://github.com/Gethe/wow-ui-source/blob/live/Interface/AddOns/Blizzard_APIDocumentationGenerated/EditModeManagerConstantsDocumentation.lua).

If `settings` is provided, the values of those settings are refreshed, along with the visibility and enabled state of all settings. An empty table does nothing.  
If `settings` is omitted, the whole dialog is rebuilt, e.g. after adding more settings with [AddSystemSettings](#libeditmodeaddsystemsettingssystemid-settings-subsystemid-).
--]]
function lib:RefreshSystemSettings(systemID, settings, subSystemID)
	if type(systemID) ~= 'number' then
		error('systemID must be a number', 2)
	end

	local targets = getSettingsLookup(settings)
	local extension = getSystemExtension(systemID, subSystemID)
	if extension then
		if targets then
			if next(targets) then
				extension:RefreshWidgets(true, targets)
			end
		else
			extension:Update(extension.systemID, extension.subSystemID)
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
	if type(systemID) ~= 'number' then
		error('systemID must be a number', 2)
	elseif type(buttons) ~= 'table' then
		error('buttons must be a table', 2)
	end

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

	getExtension()

	-- fetch layout info in case EDIT_MODE_LAYOUTS_UPDATED already fired
	onEditModeChanged(nil, C_EditMode.GetLayouts()) -- introduces a little latency
end

--[[ LibEditMode:RemoveDefaultSystemSetting(_systemID, setting[, subSystemID]_) ![](https://img.shields.io/badge/function-blue)
Hide a setting from a Blizzard system's dialog in the Edit Mode.

* `systemID`: the ID of a system registered with the Edit Mode. See [`Enum.EditModeSystem`](https://warcraft.wiki.gg/wiki/EDIT_MODE_LAYOUTS_UPDATED).
* `setting`: the ID of a setting belonging to the system. See `Enum.EditMode...Setting`.
* `subSystemID`: optional ID of a subsystem of a system registered with the Edit Mode. See [`Enum.EditMode...SystemIndices`](https://github.com/Gethe/wow-ui-source/blob/live/Interface/AddOns/Blizzard_APIDocumentationGenerated/EditModeManagerConstantsDocumentation.lua).

This only hides the setting from the dialog, its value in the layout still applies to the system.  
Settings hidden for a system are also hidden for all its subsystems, in addition to the ones hidden for the subsystem itself.

Example:

```lua
-- Hides the orientation setting for all action bars.
LibEditMode:RemoveDefaultSystemSetting(Enum.EditModeSystem.ActionBar, Enum.EditModeActionBarSetting.Orientation)

-- Hides the hide bar art setting for the main action bar only.
LibEditMode:RemoveDefaultSystemSetting(Enum.EditModeSystem.ActionBar, Enum.EditModeActionBarSetting.HideBarArt, Enum.EditModeActionBarSystemIndices.MainBar)
--]]
function lib:RemoveDefaultSystemSetting(systemID, setting, subSystemID)
	if type(systemID) ~= 'number' then
		error('systemID must be a number', 2)
	elseif type(setting) ~= 'number' then
		error('setting must be a number', 2)
	end

	if subSystemID then
		if not lib.hiddenSubSystemSettings[systemID] then
			lib.hiddenSubSystemSettings[systemID] = {}
		end

		if not lib.hiddenSubSystemSettings[systemID][subSystemID] then
			lib.hiddenSubSystemSettings[systemID][subSystemID] = {}
		end

		lib.hiddenSubSystemSettings[systemID][subSystemID][setting] = true
	else
		if not lib.hiddenSystemSettings[systemID] then
			lib.hiddenSystemSettings[systemID] = {}
		end

		lib.hiddenSystemSettings[systemID][setting] = true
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
	if type(event) ~= 'string' then
		error('event must be a string', 2)
	elseif type(callback) ~= 'function' then
		error('callback must be a function', 2)
	end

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
		error('invalid callback event "' .. event .. '"', 2)
	end
end

--[[ LibEditMode:GetActiveLayout() ![](https://img.shields.io/badge/function-blue)
Returns the active Edit Mode layout.

This will not return valid data until after the layout has been loaded from the server.  
Data will be available for the ["layout" callback](#libeditmoderegistercallbackevent-callback-).
--]]
function lib:GetActiveLayout()
	return lib.activeLayout
end

--[[ LibEditMode:GetActiveLayoutName() ![](https://img.shields.io/badge/function-blue)
Returns the active Edit Mode layout name.

This will not return valid data until after the layout has been loaded from the server.  
Data will be available for the ["layout" callback](#libeditmoderegistercallbackevent-callback-).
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

* `defaultPosition`: table registered with the frame in [AddFrame](#libeditmodeaddframeframe-callback-default-name-) _(table)_
--]]
function lib:GetFrameDefaultPosition(frame)
	return lib.frameDefaults[frame]
end

function internal:TriggerCallback(frame, ...)
	if lib.frameCallbacks[frame] then
		securecallfunction(lib.frameCallbacks[frame], frame, layoutNames[lib.activeLayout], ...)
	end
end

function internal:RefreshSystemSettings(systemID, subSystemID)
	local extension = getSystemExtension(systemID, subSystemID)
	if extension then
		extension:RefreshWidgets(true)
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
	if InCombatLockdown() then
		-- TODO: maybe add a warning?
		return
	end

	selection.parent:ClearAllPoints()
	selection.parent:SetPoint(point, x, y)

	-- actually recalculate and update the point
	updatePosition(selection)
end

function internal:CalculateParentPosition(selection)
	local point, x, y = normalizePosition(selection.parent)
	if point then
		x, y = roundPosition(selection.parent, x, y)
	end

	return point, x, y
end

function internal:RoundPosition(frame, x, y)
	return roundPosition(frame, x, y)
end

function internal:GetFramePrecision(frame)
	return getPrecision(frame)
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
