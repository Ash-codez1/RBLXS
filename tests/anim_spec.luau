--[[
	Phase 11 animation polish:
	  • numbers that change (money in the HUD, stat values) count to the new
	    value instead of jumping, and always end on the right number;
	  • a new count on the same label replaces the one running;
	  • with "Reduce animations" on, playing a decision, opening panels and
	    changing screens starts no tweens at all (every client tween goes
	    through UILib/Anim), and every number is still right.
	Called from tests/run.luau.
]]

local task = require("@lune/task")
local App = require("./client_app")

return function(H)
	local test, ok, eq, section = H.test, H.ok, H.eq, H.section

	section("Phase 11: animation polish")
	local server = App.newServer(H, "anim")
	local app = App.boot(H, server, 9951, "Ani", {})
	local Anim, UI, DS = app.Anim, app.UI, app.DataService
	local Format = app.client.require("ReplicatedStorage.Shared.Util.Format")
	local Settings = app.controller("SettingsController")
	local TweenService = app.client.game:GetService("TweenService")
	local realCreate = TweenService.Create

	-- Records every tween the client starts while `fn` runs.
	local function tweensDuring(fn)
		local made = {}
		TweenService.Create = function(service, inst, info, props)
			table.insert(made, { Inst = inst, Props = props })
			return realCreate(service, inst, info, props)
		end
		local good, err = pcall(fn)
		TweenService.Create = realCreate
		assert(good, err)
		return made
	end

	app.startLife("Ani")
	local hud = app.screen("Game").HUD
	-- The money chip (the action bar also has a "Money" button, for the panel).
	local function findMoney()
		local chip = H.find(app.screen("Game").HUD, function(d)
			local label = d.Name == "Money" and d:FindFirstChild("Label")
			return label and tostring(label.Text):find("$", 1, true) ~= nil
		end)
		return chip and chip:FindFirstChild("Label")
	end
	local moneyLabel = findMoney()

	test("Money in the HUD counts to the new amount, and ends on it", function()
		local before = app.life().Money
		local made = tweensDuring(function()
			DS.Update(app.player, function(d)
				d.Slots[d.ActiveSlot].Money += 750
			end)
			task.wait(0.5)
		end)
		local counted = false
		for _, t in ipairs(made) do
			if t.Inst.ClassName == "NumberValue" and t.Props.Value == before + 750 then
				counted = true
			end
		end
		ok(counted, "a count from " .. before .. " to " .. (before + 750))
		eq(moneyLabel.Text, "💰 " .. Format.Money(before + 750), "the final amount")
	end)

	test("A count running on a label is replaced by a new one; the last number wins", function()
		-- Tweens that only move when told to, to see a count part-way.
		local pending = {}
		TweenService.Create = function(_, inst, _info, props)
			local tween = {}
			local done = {}
			tween.Completed = {
				Connect = function(_, fn)
					table.insert(done, fn)
				end,
			}
			function tween:Play()
				table.insert(pending, { Inst = inst, Props = props, Done = done })
			end
			function tween:Cancel() end
			return tween
		end
		local function finish(entry)
			for key, value in pairs(entry.Props) do
				entry.Inst[key] = value
			end
			for _, fn in ipairs(entry.Done) do
				fn()
			end
		end
		local good, err = pcall(function()
			Anim.Count(moneyLabel, 0, 100, tostring)
			eq(moneyLabel.Text, "0", "starts from the old number")
			pending[1].Inst.Value = 42.4
			eq(moneyLabel.Text, "42", "shows whole numbers on the way")
			Anim.Count(moneyLabel, 42, 300, tostring)
			ok(pending[1].Inst.Parent == nil and #pending == 2, "the first count was stopped")
			finish(pending[1]) -- a late finish from the replaced count changes nothing
			eq(moneyLabel.Text, "42")
			finish(pending[2])
			eq(moneyLabel.Text, "300", "ends on the new number")
		end)
		TweenService.Create = realCreate
		assert(good, err)
		Anim.Count(moneyLabel, nil, app.life().Money, function(n)
			return "💰 " .. Format.Money(n)
		end)
	end)

	test("Stat values count too, and match the life after a decision", function()
		app.decide()
		task.wait(0.4)
		app.continue()
		task.wait(0.4)
		local life = app.life()
		local happiness = hud:FindFirstChild("Happiness", true)
		local value = happiness and happiness:FindFirstChild("Value", true)
		ok(value ~= nil, "the HUD's Happiness bar")
		if value then
			eq(value.Text, tostring(math.floor(math.clamp(life.Stats.Happiness, 0, 100) + 0.5)), "the right number")
		end
		eq(findMoney().Text, "💰 " .. Format.Money(life.Money))
	end)

	test("With Reduce animations on, a decision, panels and screens start no tweens", function()
		Settings.Set("ReduceAnimations", true)
		task.wait(0.2)
		ok(Anim.Reduced, "reduced")
		eq(Anim.ActiveLoops(), 0, "ambient loops stopped")
		local made = tweensDuring(function()
			app.decide()
			app.continue()
			DS.Update(app.player, function(d)
				d.Slots[d.ActiveSlot].Money += 120
			end)
			task.wait(0.3)
			app.click(hud:FindFirstChild("Stats", true), 0.4)
			UI.ClosePanel()
			task.wait(0.3)
			app.click(app.screen("Game").HUD:FindFirstChild("Menu", true), 0.5)
			app.click(app.button(app.screen("Menu"), "Shop"), 0.5)
			UI.Back()
			task.wait(0.4)
			app.click(app.button(app.screen("Menu"), "Play as"), 0.6)
		end)
		local names = {}
		for i = 1, math.min(#made, 8) do
			table.insert(names, tostring(made[i].Inst.Name) .. "(" .. made[i].Inst.ClassName .. ")")
		end
		eq(#made, 0, "tweens started: " .. table.concat(names, ", "))
		eq(UI.Current(), "Game")
		local life = app.life()
		eq(findMoney().Text, "💰 " .. Format.Money(life.Money), "money still right")
		Settings.Set("ReduceAnimations", false)
		local good, errors = app.noErrors()
		ok(good, errors)
	end)

	server.close()
end
