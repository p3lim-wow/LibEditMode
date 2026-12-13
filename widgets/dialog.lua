local _, ns = ...
local lib
if ns.LibEditMode then
	lib = ns.LibEditMode
else
	local MINOR = 20
	local prevMinor
	lib, prevMinor = LibStub('LibEditMode')
	if prevMinor > MINOR then
		return
	end
end

local CENTER = {
	point = 'CENTER',
	x = 0,
	y = 0,
}

local internal = lib.internal

local MIN_SCROLL_HEIGHT = 100
local MAX_DIALOG_HEIGHT = 600
local SCROLL_BAR_GUTTER = 16 -- room reserved for the scroll bar when the settings overflow
local COORDS_SPACING = 8 -- gap between the dialog and the coords frame above it
local COORDS_ARROW_OVERHANG = 10 -- how far the up arrow sticks out above the coords frame

-- replica of EditModeSystemSettingsDialog
local dialogMixin = {}
function dialogMixin:Update(selection, point, x, y)
	if self.selection ~= selection then
		self.SettingsScroll:SetVerticalScroll(0)
	end

	self.selection = selection

	self.Coords:Update(selection, point, x, y)
	self.Title:SetText(selection.system:GetSystemName())
	self:UpdateSettings()
	self:UpdateButtons()

	-- skip BaseLayoutMixin's layout on show, we lay out right after
	local skipLayoutOnShow = self.skipLayoutOnShow
	self.skipLayoutOnShow = true
	self:Show()
	self.skipLayoutOnShow = skipLayoutOnShow
	self:Layout()
end

function dialogMixin:Layout()
	-- fit the scroll frame to the settings, but cap its height so the dialog stays within
	-- MAX_DIALOG_HEIGHT, and never grows beyond the screen (including the coords frame above it)
	local settings = self.Settings
	settings:Layout()

	local scroll = self.SettingsScroll
	scroll:SetSize(settings:GetSize())
	ResizeLayoutMixin.Layout(self)

	local maxHeight = math.min(MAX_DIALOG_HEIGHT, UIParent:GetHeight() - self.coordsInset)
	local overflow = self:GetHeight() - maxHeight
	if overflow > 0 then
		scroll:SetSize(settings:GetWidth() + SCROLL_BAR_GUTTER, math.max(settings:GetHeight() - overflow, MIN_SCROLL_HEIGHT))
		ResizeLayoutMixin.Layout(self)
	end
end

function dialogMixin:RefreshWidgets(layoutIfVisibilityChanges, targets)
	local needsLayout = not layoutIfVisibilityChanges
	for _, widget in next, self.Settings.widgets do
		local isTarget = targets and targets[widget.setting]
		if isTarget or widget.Refresh then
			local wasShown = not needsLayout and widget:IsShown()
			if isTarget then
				widget:Setup(widget.setting)
			else
				widget:Refresh()
			end

			if not needsLayout and wasShown ~= widget:IsShown() then
				needsLayout = true
			end
		end
	end

	if needsLayout and self:IsShown() then
		self:Layout()
	end
end

function dialogMixin:UpdateSettings()
	internal:ReleaseAllPools()

	self.Settings.widgets = table.wipe(self.Settings.widgets or {})

	local settings, num = internal:GetFrameSettings(self.selection.parent)
	if num > 0 then
		for index, data in next, settings do
			local pool = internal:GetPool(data.kind)
			if pool then
				local widget = pool:Acquire(self.Settings)
				widget.layoutIndex = index
				widget:Setup(data)

				table.insert(self.Settings.widgets, widget)
			end
		end
	end

	self.Settings.ResetButton.layoutIndex = num + 1
	self.Settings.Divider.layoutIndex = num + 2
	self.Settings.ResetButton:SetEnabled(num > 0)
end

function dialogMixin:Reset()
	self.selection = nil
	self.Coords:Reset()
	self:ClearAllPoints()
	self:SetPoint('BOTTOMRIGHT', UIParent, -250, 250)
end

function dialogMixin:ClearEditFocus()
	-- only necessary on Classic, retail already clears keyboard focus on outside clicks
	self.Coords.XEditBox:ClearFocus()
	self.Coords.YEditBox:ClearFocus()

	for _, widget in next, self.Settings.widgets do
		if widget.EditBox then
			widget.EditBox:ClearFocus()
		end
	end
end

local function isDefaultPosition(parent)
	local point, _, _, x, y = parent:GetPoint()
	local default = lib:GetFrameDefaultPosition(parent)
	if not default then
		default = CopyTable(CENTER)
	end

	-- round both to the frame's precision, which also drops any float imprecision from GetPoint
	x, y = internal:RoundPosition(parent, x, y)
	local defaultX, defaultY = internal:RoundPosition(parent, default.x, default.y)
	return point == default.point and x == defaultX and y == defaultY
end

function dialogMixin:UpdatePosition(point, x, y)
	self.Coords:Update(self.selection, point, x, y)
	self.Buttons.ResetPositionButton:SetEnabled(not isDefaultPosition(self.selection.parent))
end

function dialogMixin:UpdateButtons()
	local parent = self.selection.parent
	local buttons, num = internal:GetFrameButtons(parent)
	if num > 0 then
		for index, data in next, buttons do
			local button = internal:GetPool('button'):Acquire(self.Buttons)
			button.layoutIndex = index
			button:SetText(data.text)
			button:SetOnClickHandler(data.click)
			button:Show()
			button:SetEnabled(true) -- reset from pool
		end
	end

	local resetPosition = internal:GetPool('button'):Acquire(self.Buttons)
	resetPosition.layoutIndex = num + 1
	resetPosition:SetText(HUD_EDIT_MODE_RESET_POSITION)
	resetPosition:SetOnClickHandler(GenerateClosure(self.ResetPosition, self))
	resetPosition:Show()
	resetPosition:SetEnabled(not isDefaultPosition(parent))
	self.Buttons.ResetPositionButton = resetPosition
end

function dialogMixin:ResetSettings()
	local settings, num = internal:GetFrameSettings(self.selection.parent)
	if num > 0 then
		for _, data in next, settings do
			if data.set then
				data.set(lib:GetActiveLayoutName(), data.default, true)
			end
		end

		self:Update(self.selection)
	end
end

function dialogMixin:ResetPosition()
	if InCombatLockdown() then
		-- TODO: maybe add a warning?
		return
	end

	local parent = self.selection.parent
	local pos = lib:GetFrameDefaultPosition(parent)
	if not pos then
		pos = CopyTable(CENTER)
	end

	internal:MoveParentToPoint(self.selection, pos.point, pos.x, pos.y)

	self.Buttons.ResetPositionButton:SetEnabled(false)
end

function internal:CreateDialog()
	local dialog = Mixin(CreateFrame('Frame', nil, UIParent, 'ResizeLayoutFrame'), dialogMixin)
	dialog:SetSize(300, 350)
	dialog:SetFrameStrata('DIALOG')
	dialog:SetFrameLevel(200)
	dialog:Hide()
	dialog.widthPadding = 40
	dialog.heightPadding = 40

	-- make draggable
	dialog:EnableMouse(true)
	dialog:SetMovable(true)
	dialog:SetClampedToScreen(true)
	dialog:SetDontSavePosition(true)
	dialog:RegisterForDrag('LeftButton')
	dialog:SetScript('OnDragStart', dialog.StartMoving)
	dialog:SetScript('OnDragStop', dialog.StopMovingOrSizing)

	local dialogTitle = dialog:CreateFontString(nil, nil, 'GameFontHighlightLarge')
	dialogTitle:SetPoint('TOP', 0, -15)
	dialog.Title = dialogTitle

	local dialogBorder = CreateFrame('Frame', nil, dialog, 'DialogBorderTranslucentTemplate')
	dialogBorder.ignoreInLayout = true
	dialog.Border = dialogBorder

	local dialogClose = CreateFrame('Button', nil, dialog, 'UIPanelCloseButton')
	dialogClose:SetPoint('TOPRIGHT')
	dialogClose.ignoreInLayout = true
	dialogClose:HookScript('OnClick', function()
		dialog:Reset()
	end)
	dialog.Close = dialogClose

	local dialogScroll = CreateFrame('ScrollFrame', nil, dialog)
	dialogScroll:SetPoint('TOP', dialogTitle, 'BOTTOM', 0, -12)
	dialog.SettingsScroll = dialogScroll

	-- widgets call RefreshWidgets on their grandparent, which is now this scroll frame
	dialogScroll.RefreshWidgets = function(_, ...)
		return dialog:RefreshWidgets(...)
	end

	local dialogScrollBar = CreateFrame('EventFrame', nil, dialogScroll, 'MinimalScrollBar')
	dialogScrollBar:SetPoint('TOPRIGHT', dialogScroll)
	dialogScrollBar:SetPoint('BOTTOMRIGHT', dialogScroll)
	dialogScrollBar:SetHideIfUnscrollable(true)
	ScrollUtil.InitScrollFrameWithScrollBar(dialogScroll, dialogScrollBar)
	dialogScrollBar:Update()
	dialogScroll.ScrollBar = dialogScrollBar

	local dialogSettings = CreateFrame('Frame', nil, dialogScroll, 'VerticalLayoutFrame')
	dialogSettings.spacing = 2
	dialogScroll:SetScrollChild(dialogSettings)
	dialog.Settings = dialogSettings

	local resetSettingsButton = CreateFrame('Button', nil, dialogSettings, 'EditModeSystemSettingsDialogButtonTemplate')
	resetSettingsButton:SetText(RESET_TO_DEFAULT)
	resetSettingsButton:SetOnClickHandler(GenerateClosure(dialog.ResetSettings, dialog))
	dialogSettings.ResetButton = resetSettingsButton

	local divider = dialogSettings:CreateTexture(nil, 'ARTWORK')
	divider:SetSize(330, 16)
	divider:SetTexture([[Interface\FriendsFrame\UI-FriendsFrame-OnlineDivider]])
	dialogSettings.Divider = divider

	local dialogButtons = CreateFrame('Frame', nil, dialog, 'VerticalLayoutFrame')
	dialogButtons:SetPoint('TOP', dialogScroll, 'BOTTOM', 0, -12)
	dialogButtons.spacing = 2
	dialog.Buttons = dialogButtons

	local coords = self:CreateCoords(dialog)
	coords:SetPoint('BOTTOM', dialog, 'TOP', 0, COORDS_SPACING)
	coords.ignoreInLayout = true
	dialog.Coords = coords

	-- extend the clamp rect so the coords frame is kept on screen too
	dialog.coordsInset = coords:GetHeight() + COORDS_SPACING + COORDS_ARROW_OVERHANG
	dialog:SetClampRectInsets(0, 0, dialog.coordsInset, 0)

	dialog:Reset()

	return dialog
end
