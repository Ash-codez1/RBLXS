--[[
	Phase 11 random-tap tests. On each device shape (phone upright and
	sideways, tablet, laptop, console with a gamepad) the real client is
	tapped at random: each step picks one of the buttons a player could
	really tap at that moment (showing, and on top at its centre, worked out
	by tests/gui_layout.luau), sometimes types into a text box, and waits a
	random moment, so taps also land mid-animation and mid-request.
	Checked as it goes:
	  • no script errors on the client or the server;
	  • once things settle, exactly one screen is showing, and it's the one
	    the UI thinks is current;
	  • something is always tappable (no dead end with nothing to press).
	At the end, the player must still be able to get back to the main menu
	with the game's own buttons, and play on.
	Called from tests/run.luau.
]]

local task = require("@lune/task")
local App = require("./client_app")
local GL = require("./gui_layout")

return function(H)
	local test, ok, section = H.test, H.ok, H.section
	local V2 = H.Datatypes.Vector2.new

	local STEPS = 120
	local PROFILES = {
		{ Name = "phone upright", Viewport = V2(390, 844), Touch = true, Safe = { Top = 105, Bottom = 34, DeviceTop = 47 }, Seed = 11 },
		{ Name = "phone sideways", Viewport = V2(844, 390), Touch = true, Safe = { Top = 58, Left = 47, Right = 47, Bottom = 21 }, Seed = 22 },
		{ Name = "tablet", Viewport = V2(1180, 820), Touch = true, Safe = { Top = 82, Bottom = 20, DeviceTop = 24 }, Seed = 33 },
		{ Name = "laptop", Viewport = V2(1366, 768), Safe = { Top = 58 }, Seed = 44 },
		{ Name = "console", Viewport = V2(1920, 1080), Gamepad = true, Safe = { Top = 58 }, Seed = 55 },
	}
	local TYPED = { "Sam", "A very long name that goes on and on", "🦊 Fox", "", "   ", "Ünïcødé", "12345" }

	-- The menu screens showing now (a fading one sits in a CanvasGroup of the same name).
	local function showing(app)
		local list = {}
		for _, child in ipairs(app.gui.CYL_Main.Root:GetChildren()) do
			local frame = if child:GetAttribute("CYL_Fade") then child:FindFirstChild(child.Name) else child
			if frame and frame.Visible and app.UI.HasScreen(child.Name) then
				table.insert(list, child.Name)
			end
		end
		table.sort(list)
		return list
	end

	-- Buttons a finger (or cursor) could press right now.
	local function tappable(app, profile)
		local screen = { X = 0, Y = 0, W = profile.Viewport.X, H = profile.Viewport.Y }
		local L = GL.compute(app.gui, screen)
		local list = {}
		for _, b in ipairs(GL.buttons(L)) do
			local r = L.rects[b]
			if r.VX2 - r.VX1 > 1 and r.VY2 - r.VY1 > 1 then
				local hit = GL.topmostAt(L, (r.VX1 + r.VX2) / 2, (r.VY1 + r.VY2) / 2)
				if hit == b then
					table.insert(list, b)
				end
			end
		end
		return list
	end

	for _, profile in ipairs(PROFILES) do
		section("Phase 11 random taps: " .. profile.Name)
		local server = App.newServer(H, "monkey-" .. profile.Seed)
		local app = App.boot(H, server, 9800 + profile.Seed, "Monkey", {
			Viewport = profile.Viewport,
			Touch = profile.Touch,
			Gamepad = profile.Gamepad,
			SafeInsets = profile.Safe,
			World = true,
		})
		local rng = H.Random.new(profile.Seed)
		local log = {} -- the last taps, for a failure report

		test(("%d random taps: no errors, one screen at a time, never a dead end"):format(STEPS), function()
			local problems = {}
			local screensSeen = {}
			for step = 1, STEPS do
				local buttons = tappable(app, profile)
				if #buttons == 0 then
					task.wait(0.6) -- a cinematic or a reply may still be on its way
					buttons = tappable(app, profile)
				end
				if #buttons == 0 then
					table.insert(problems, ("step %d: nothing to tap on %s\n  after: %s"):format(step, tostring(app.UI.Current()), table.concat(log, " → ")))
					break
				end
				-- Pick a kind of button first (all 81 shop cards are one kind,
				-- "Item"), then one of that kind, so long lists don't swallow
				-- every tap.
				local kinds, order = {}, {}
				for _, candidate in ipairs(buttons) do
					local kind = tostring(candidate.Name):match("^([^_]+)_") or candidate.Name
					if not kinds[kind] then
						kinds[kind] = {}
						table.insert(order, kind)
					end
					table.insert(kinds[kind], candidate)
				end
				local pool = kinds[order[rng:NextInteger(1, #order)]]
				local b = pool[rng:NextInteger(1, #pool)]
				if b.ClassName == "TextBox" then
					b.Text = TYPED[rng:NextInteger(1, #TYPED)]
					table.insert(log, "typed into " .. GL.path(b))
				else
					table.insert(log, GL.path(b))
					b.Activated:Fire()
				end
				if #log > 12 then
					table.remove(log, 1)
				end
				task.wait(rng:NextNumber(0.03, 0.35))
				local good, errors = app.noErrors()
				if not good then
					table.insert(problems, ("step %d: %s\n  after: %s"):format(step, errors, table.concat(log, " → ")))
					break
				end
				if step % 10 == 0 then
					task.wait(0.6) -- settle: fades end, replies arrive
					local list = showing(app)
					local current = app.UI.Current()
					screensSeen[tostring(current)] = true
					if #list ~= 1 or list[1] ~= current then
						table.insert(problems, ("step %d: showing {%s} but the current screen is %s\n  after: %s"):format(step, table.concat(list, ", "), tostring(current), table.concat(log, " → ")))
					end
				end
			end
			local seen = {}
			for name in pairs(screensSeen) do
				table.insert(seen, name)
			end
			table.sort(seen)
			print("    (screens visited: " .. table.concat(seen, ", ") .. ")")
			ok(#problems == 0, table.concat(problems, "\n"))
		end)

		test("Afterwards the game's own buttons lead back to the menu, and play goes on", function()
			local UI = app.UI
			for _ = 1, 20 do
				if UI.Current() == "Menu" and not UI.IsModalOpen() and not UI.CurrentPanel() then
					break
				end
				local revealGui = app.gui:FindFirstChild("CYL_Reveal")
				if revealGui and revealGui.Enabled ~= false and (revealGui:FindFirstChild("RevealSkip", true) or revealGui:FindFirstChild("RevealContinue", true) or revealGui:FindFirstChild("RevealMenu", true)) then
					app.finishReveal()
				elseif UI.IsModalOpen() then
					local overlay = UI.GetOverlay()
					local answer = app.button(overlay, "Cancel") or app.button(overlay, "No") or app.button(overlay, "Close") or app.button(overlay, "OK") or app.button(overlay, "Got it")
					if answer then
						app.click(answer, 0.4)
					else
						task.wait(0.4)
					end
				elseif UI.CurrentPanel() then
					UI.ClosePanel()
					task.wait(0.4)
				elseif UI.Current() == "Game" then
					local menuButton = app.screen("Game").HUD:FindFirstChild("Menu", true)
					app.click(menuButton, 0.5)
				else
					UI.Back()
					task.wait(0.5)
				end
			end
			ok(UI.Current() == "Menu", "back at the menu (on " .. tostring(UI.Current()) .. ")")
			-- Play on: continue (or start) a life and make a decision.
			app.click(app.button(app.screen("Menu"), "Play"), 0.6)
			if UI.Current() == "SlotSelect" then
				local slot = app.button(app.screen("SlotSelect"), "Continue") or app.button(app.screen("SlotSelect"), "Start New Life")
				app.click(slot, 0.6)
			end
			if UI.Current() == "NameEntry" then
				local box = H.find(app.screen("NameEntry"), function(d)
					return d.ClassName == "TextBox"
				end)
				box.Text = "Again"
				app.click(app.button(app.screen("NameEntry"), "Start Life"), 0.8)
			end
			ok(UI.Current() == "Game", "playing again (on " .. tostring(UI.Current()) .. ")")
			if app.Decision.GetMode() == "Outcome" then
				app.continue()
			end
			if app.Decision.GetMode() == "Scenario" then
				local okDecide, err = pcall(app.decide)
				ok(okDecide, tostring(err))
			end
			local good, errors = app.noErrors()
			ok(good, errors)
		end)

		server.close()
	end
end
