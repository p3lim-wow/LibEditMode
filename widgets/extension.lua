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

local internal = lib.internal

local MIN_SCROLL_HEIGHT = 100
local MAX_EXTENSION_HEIGHT = 400
local SCROLL_BAR_GUTTER = 16 -- room reserved for the scroll bar when the settings overflow

local extensionMixin = {}
function extensionMixin:Update(systemID, subSystemID)
	if self.systemID ~= systemID or self.subSystemID ~= subSystemID then
		self.SettingsScroll:SetVerticalScroll(0)
	end

	self.systemID = systemID
	self.subSystemID = subSystemID

	internal:ReleaseAllPools()

	local numSettings = self:UpdateSettings()
	if numSettings == 0 then
		self.Buttons:ClearAllPoints()
		self.Buttons:SetPoint('TOP', 0, -20)
	else
		self.Buttons:ClearAllPoints()
		self.Buttons:SetPoint('TOP', self.SettingsScroll, 'BOTTOM', 0, -2)
	end

	self:UpdateButtons(numSettings)

	-- skip BaseLayoutMixin's layout on show, we lay out right after
	local skipLayoutOnShow = self.skipLayoutOnShow
	self.skipLayoutOnShow = true
	self:Show()
	self.skipLayoutOnShow = skipLayoutOnShow
	self:Layout()
end

function extensionMixin:Layout()
	-- fit the scroll frame to the settings, but cap its height so the extension stays within
	-- MAX_EXTENSION_HEIGHT
	local settings = self.Settings
	settings:Layout()

	local scroll = self.SettingsScroll
	scroll:SetSize(settings:GetSize())
	ResizeLayoutMixin.Layout(self)

	local overflow = self:GetHeight() - MAX_EXTENSION_HEIGHT
	if overflow > 0 then
		scroll:SetSize(settings:GetWidth() + SCROLL_BAR_GUTTER, math.max(settings:GetHeight() - overflow, MIN_SCROLL_HEIGHT))
		ResizeLayoutMixin.Layout(self)
	end
end

function extensionMixin:RefreshWidgets(layoutIfVisibilityChanges, targets)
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

function extensionMixin:UpdateSettings()
	self.Settings.widgets = table.wipe(self.Settings.widgets or {})

	local settings, num = internal:GetSystemSettings(self.systemID, self.subSystemID)
	local isEmpty = num == 0
	if not isEmpty then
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

	self.SettingsScroll.ignoreInLayout = isEmpty
	self.Settings.ResetButton.layoutIndex = num + 1
	self.Settings.ResetButton.ignoreInLayout = isEmpty
	self.Settings.ResetButton:SetEnabled(not isEmpty)

	return num
end

function extensionMixin:UpdateButtons(numSettings)
	local buttons, num = internal:GetSystemSettingsButtons(self.systemID, self.subSystemID)
	local isEmpty = num == 0
	if not isEmpty then
		if numSettings > 0 then
			local divider = internal:GetPool(lib.SettingType.Divider):Acquire(self.Settings)
			divider.layoutIndex = numSettings + 2 -- + 1 is for the reset button
			divider:Show()
		end

		for index, data in next, buttons do
			local button = internal:GetPool('button'):Acquire(self.Buttons)
			button.layoutIndex = index
			button:SetText(data.text)
			button:SetOnClickHandler(data.click)
			button:Show()
			button:SetEnabled(true) -- reset from pool
		end
	end

	self.Buttons.ignoreInLayout = isEmpty
end

function extensionMixin:ResetSettings()
	local settings, num = internal:GetSystemSettings(self.systemID, self.subSystemID)
	if num > 0 then
		for _, data in next, settings do
			if data.set then
				data.set(lib:GetActiveLayoutName(), data.default, true)
			end
		end

		self:Update(self.systemID, self.subSystemID)
	end
end

function internal:CreateExtension()
	local extension = Mixin(CreateFrame('Frame', nil, UIParent, 'ResizeLayoutFrame'), extensionMixin)
	extension:SetSize(64, 64)
	extension:SetPoint('TOP', EditModeSystemSettingsDialog, 'BOTTOM', 0, 0)
	extension:SetFrameStrata('DIALOG')
	extension:SetFrameLevel(300)
	extension:EnableMouse(true)
	extension:Hide()
	extension.widthPadding = 40
	extension.heightPadding = 40

	local extensionBorder = CreateFrame('Frame', nil, extension, 'DialogBorderTranslucentTemplate')
	extensionBorder.ignoreInLayout = true
	extension.Border = extensionBorder

	local extensionScroll = CreateFrame('ScrollFrame', nil, extension)
	extensionScroll:SetPoint('TOP', 0, -15)
	extension.SettingsScroll = extensionScroll

	-- widgets call RefreshWidgets on their grandparent, which is now this scroll frame
	extensionScroll.RefreshWidgets = function(_, ...)
		return extension:RefreshWidgets(...)
	end

	local extensionScrollBar = CreateFrame('EventFrame', nil, extensionScroll, 'MinimalScrollBar')
	extensionScrollBar:SetPoint('TOPRIGHT', extensionScroll)
	extensionScrollBar:SetPoint('BOTTOMRIGHT', extensionScroll)
	extensionScrollBar:SetHideIfUnscrollable(true)
	ScrollUtil.InitScrollFrameWithScrollBar(extensionScroll, extensionScrollBar)
	extensionScrollBar:Update()
	extensionScroll.ScrollBar = extensionScrollBar

	local extensionSettings = CreateFrame('Frame', nil, extensionScroll, 'VerticalLayoutFrame')
	extensionSettings.spacing = 2
	extensionScroll:SetScrollChild(extensionSettings)
	extension.Settings = extensionSettings

	local resetSettingsButton = CreateFrame('Button', nil, extensionSettings, 'EditModeSystemSettingsDialogButtonTemplate')
	resetSettingsButton:SetText(RESET_TO_DEFAULT)
	resetSettingsButton:SetOnClickHandler(GenerateClosure(extension.ResetSettings, extension))
	extensionSettings.ResetButton = resetSettingsButton

	local extensionButtons = CreateFrame('Frame', nil, extension, 'VerticalLayoutFrame')
	extensionButtons.spacing = 2
	extension.Buttons = extensionButtons

	return extension
end
