local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")

local PlayerDataClient = require(ReplicatedStorage.PlayerData.PlayerDataClient)
local DailyRewardConfig = require(ReplicatedStorage.DailyRewardConfig)
local IconMapping = require(ReplicatedStorage.IconMapping)
local NotificationSender = require(ReplicatedStorage.NotificationSender)
local AudioController = require(ReplicatedStorage.AudioController)
local StatefulObjectController = require(ReplicatedStorage.StatefulObjectController)
local Remotes = ReplicatedStorage.Remotes

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

local menuGui = playerGui:WaitForChild("MenuGui")
local upgradeWindow = menuGui:WaitForChild("Upgrade")
local dailyRewardContainer = upgradeWindow:WaitForChild("DailyReward")

local messageGui = playerGui:WaitForChild("MessageGui")
local messageBackground = messageGui:WaitForChild("Background")

local itemRewardAvailableTemplate = ReplicatedStorage.UI.Objects.ItemRewardAvailable
local itemRewardClaimedTemplate = ReplicatedStorage.UI.Objects.ItemRewardClaimed
local itemRewardVisibleTemplate = ReplicatedStorage.UI.Objects.ItemRewardVisible
local itemRewardUnavailableTemplate = ReplicatedStorage.UI.Objects.ItemRewardUnavailable
local confirmationMenuTemplate = ReplicatedStorage.UI.Objects.ConfirmationMenu

local MAX_DAILY_TILES = 7

local DailyRewardController = {}

local TWEEN_INFO_PULSE = TweenInfo.new(0.4, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true)
local TWEEN_INFO_INTERRUPT = TweenInfo.new(0.5, Enum.EasingStyle.Elastic, Enum.EasingDirection.Out, 0)

local cachedNextDay = nil
local updateThread = nil
local isNotificationShowed = false

function DailyRewardController._formatCountdown(seconds)
	if seconds >= 3600 then
		return string.format("%02d:%02d", math.floor(seconds / 3600), math.floor((seconds % 3600) / 60))
	else
		return string.format("%02d:%02d", math.floor(seconds / 60), math.floor(seconds % 60))
	end
end

function DailyRewardController._makeInterruptTile(itemTile)
	local tween = TweenService:Create(itemTile, TWEEN_INFO_INTERRUPT, {
		Position = UDim2.fromScale(0.1, 0),
	})
	tween:Play()
	
	task.wait()
	
	local tween = TweenService:Create(itemTile, TWEEN_INFO_INTERRUPT, {
		Position = UDim2.fromScale(0, 0),
	})
	tween:Play()
	return tween
end

function DailyRewardController._startPricePulse(priceFrame)
	local tween = TweenService:Create(priceFrame, TWEEN_INFO_PULSE, {
		Size = UDim2.fromScale(0, 0.3),
	})
	tween:Play()
	return tween
end

function DailyRewardController._startTimerPulse(timeLabel)
	local tween = TweenService:Create(timeLabel, TWEEN_INFO_PULSE, {
		TextTransparency = 0.3,
	})
	tween:Play()
	return tween
end

function DailyRewardController._showNotificationPrompt()
	local menu = confirmationMenuTemplate:Clone()
	menu.Body.Frame.CancelButton.Visible = true
	menu.TopBar.Frame.CloseButton.Visible = false
	menu.Body.MessageLabel.Text = "Should I warn you when your reward is ready to be received??"
	menu.Body.Frame.ConfirmButton.Activated:Connect(function()
		NotificationSender._onPromptNotification()
		messageBackground.Visible = false
		menu:Destroy()
	end)
	menu.Body.Frame.CancelButton.Activated:Connect(function()
		messageBackground.Visible = false
		menu:Destroy()
	end)
	menu.Parent = messageBackground
	messageBackground.Visible = true
end

function DailyRewardController._renderTiles(status)
	for _, child in dailyRewardContainer:GetChildren() do
		if child:IsA("CanvasGroup") then
			child:Destroy()
		end
	end

	local upgrades = PlayerDataClient.get("upgrades") or {}
	local permanentUpgrades = PlayerDataClient.get("permanentUpgrades") or {}
	if not upgrades["daily_reward_unlock"] and not permanentUpgrades["daily_reward_unlock"] then
		cachedNextDay = nil
		return
	end

	local maxTiles = status.maxCombo or MAX_DAILY_TILES
	local day = status.day
	local claimed = status.claimed or {}
	local rewards = status.rewards or DailyRewardConfig.rewards
	local icons = status.icons
	local nextAvailableTime = status.nextAvailableTime or 0
	local now = os.time()

	cachedNextDay = nil
	for i = 1, maxTiles do
		local tile : CanvasGroup

		if claimed[i] then
			tile = itemRewardClaimedTemplate:Clone()
			local tileButton = tile.TileButton
			tileButton.IconLabel.Image = icons[i]
		elseif i == day and nextAvailableTime > now then
			tile = itemRewardVisibleTemplate:Clone()
			tile.SizeConstraint = Enum.SizeConstraint.RelativeYY
			tile.Size = UDim2.fromScale(0.1, 0.1)

			local tileButton = tile.TileButton
			tileButton.IconLabel.Image = icons[i]
			tileButton.Price.PriceLabel.Text = rewards[i].amount
			tileButton.Price.CurrencyImage.Image = IconMapping[rewards[i].currency]
			tileButton.Active = true
			tileButton.Activated:Connect(function()
				DailyRewardController._makeInterruptTile(tileButton)
				AudioController.Play("UI.Unavailable")
				if not isNotificationShowed then
					DailyRewardController._showNotificationPrompt()
					isNotificationShowed = true
				end
			end)
			local timeLabel = tileButton:FindFirstChild("TimeLabel")
			local timeLeft = math.max(0, nextAvailableTime - now)
			if timeLabel then
				timeLabel.Text = DailyRewardController._formatCountdown(timeLeft)
			end
			cachedNextDay = {
				timeLeft = timeLeft,
				timeLabel = timeLabel,
				pulseTween = nil,
			}
			if timeLeft < 60 and timeLeft > 0 and timeLabel then
				cachedNextDay.pulseTween = DailyRewardController._startTimerPulse(timeLabel)
			end
		elseif i == day then
			tile = itemRewardAvailableTemplate:Clone()
			local tileButton = tile.TileButton
			tileButton.IconLabel.Image = icons[i]
			tileButton.Price.PriceLabel.Text = `+{rewards[i].amount}`
			tileButton.Price.CurrencyImage.Image = IconMapping[rewards[i].currency]
			DailyRewardController._startPricePulse(tileButton.Price)
			tileButton.Activated:Connect(function()
				AudioController.Play("UI.Claim")
				Remotes.ClaimDailyReward:FireServer({ tileIndex = i })
			end)
		elseif i == day + 1 and (claimed[day] or nextAvailableTime <= now) then
			tile = itemRewardVisibleTemplate:Clone()
			tile.SizeConstraint = Enum.SizeConstraint.RelativeYY
			tile.Size = UDim2.fromScale(0.1, 0.1)

			local tileButton = tile.TileButton
			tileButton.IconLabel.Image = icons[i]
			tileButton.Price.PriceLabel.Text = rewards[i].amount
			tileButton.Price.CurrencyImage.Image = IconMapping[rewards[i].currency]
			tileButton.Active = true
			tileButton.Activated:Connect(function()
				DailyRewardController._makeInterruptTile(tileButton)
				AudioController.Play("UI.Unavailable")
				if not isNotificationShowed then
					DailyRewardController._showNotificationPrompt()
					isNotificationShowed = true
				end
			end)
			local timeLabel = tileButton:FindFirstChild("TimeLabel")
			local timeLeft = math.max(0, nextAvailableTime - now)
			if timeLabel then
				timeLabel.Text = DailyRewardController._formatCountdown(timeLeft)
			end
			if nextAvailableTime > now then
				cachedNextDay = {
					timeLeft = timeLeft,
					timeLabel = timeLabel,
					pulseTween = nil,
				}
				if timeLeft < 60 and timeLeft > 0 and timeLabel then
					cachedNextDay.pulseTween = DailyRewardController._startTimerPulse(timeLabel)
				end
			end
		else
			tile = itemRewardUnavailableTemplate:Clone()
		end

		tile.LayoutOrder = MAX_DAILY_TILES - i
		tile.Parent = dailyRewardContainer
	end
end

function DailyRewardController._requestStatus()
	Remotes.DailyRewardStatus:FireServer()
end

function DailyRewardController.Start()
	Remotes.DailyRewardStatus.OnClientEvent:Connect(DailyRewardController._renderTiles)
	DailyRewardController._requestStatus()

	if updateThread then task.cancel(updateThread) end
	updateThread = task.spawn(function()
		while true do
			task.wait(1)
			if not cachedNextDay then continue end
			cachedNextDay.timeLeft = math.max(0, cachedNextDay.timeLeft - 1)
			if cachedNextDay.timeLabel then
				cachedNextDay.timeLabel.Text = DailyRewardController._formatCountdown(cachedNextDay.timeLeft)
			end
			if cachedNextDay.timeLeft < 60 and not cachedNextDay.pulseTween and cachedNextDay.timeLabel then
				cachedNextDay.pulseTween = DailyRewardController._startTimerPulse(cachedNextDay.timeLabel)
			end
			if cachedNextDay.timeLeft <= 0 then
				cachedNextDay = nil
				DailyRewardController._requestStatus()
			end
		end
	end)
end

return DailyRewardController