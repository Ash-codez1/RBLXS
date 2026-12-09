--[[
	client_app: boots the real game for tests and drives it like a player.
	Shared by the Phase 11 leak, stress, random-tap and full-session specs.

	local App = require("./client_app")
	local server, store = App.newServer(H, "job-id", extraOptions?)
	local app = App.boot(H, server, userId, name, options?)
	  options: Viewport, Touch, Gamepad, SafeInsets, Latency, World (copy the
	  town to the client), Others ({ { UserId, Name } } seen by this client)

	app.screen(name)            a menu screen (also while it fades)
	app.button(root, text)      the first button whose label contains text
	app.click(button, wait?)    press it (Activated), then wait
	app.startLife(name?)        Play → name entry → Start Life
	app.decide()                pick the first open card and confirm it
	app.continue()              from an outcome to the next scenario, through
	                            event cards, Life Reveals and transitions
	app.noErrors()              true, or false + every error and warning
	app.counts()                connections, threads, GUI objects, 3D instances
	App.diff(before, after)     what changed between two counts(), as text
]]

local task = require("@lune/task")

local App = {}

function App.newServer(H, jobId: string, extra)
	local MockDataStore = H.new({ Quiet = true }).require("ServerScriptService.Server.Lib.MockDataStore")
	local store = MockDataStore.new()
	local options = {
		Quiet = true,
		JobId = jobId,
		DataStoreService = {
			GetDataStore = function()
				return store
			end,
			GetRequestBudgetForRequestType = function()
				return 100
			end,
		},
	}
	for key, value in pairs(extra or {}) do
		options[key] = value
	end
	local server = H.new(options)
	server.run("ServerScriptService.Server.Main")
	return server, store
end

function App.boot(H, server, userId: number, name: string, options)
	options = options or {}
	local serverPlayer = server.addPlayer(userId, name)
	task.wait(0.05)
	local client = H.new({
		Quiet = true,
		IsServer = false,
		Viewport = options.Viewport,
		Touch = options.Touch,
		Gamepad = options.Gamepad,
		SafeInsets = options.SafeInsets,
	})
	client.makeLocalPlayer(userId, name)
	for _, other in ipairs(options.Others or {}) do
		client.addOtherPlayer(other.UserId, other.Name)
	end
	H.bridge(server, client, serverPlayer, options.Latency)
	client.run("StarterPlayerScripts.Client.Main")
	task.wait(1.3) -- the loading screen hands over to the menu
	if options.World then
		H.replicate(server, client, "World")
	end

	local function controller(controllerName: string)
		return client.require("StarterPlayerScripts.Client.Controllers." .. controllerName)
	end
	local app = {
		H = H,
		server = server,
		client = client,
		player = serverPlayer,
		userId = userId,
		name = name,
		gui = client.game.Players.LocalPlayer.PlayerGui,
		UI = controller("UIController"),
		Decision = controller("DecisionController"),
		Data = controller("DataController"),
		Anim = client.require("StarterPlayerScripts.Client.UILib.Anim"),
		DataService = server.require("ServerScriptService.Server.Services.DataService"),
		controller = controller,
	}

	function app.screen(screenName: string)
		return H.screen(app.gui, screenName)
	end
	function app.button(root, text: string)
		if root == nil then
			return nil
		end
		return H.find(root, function(d)
			local label = d:IsA("GuiButton") and d:FindFirstChild("Label")
			return label and type(label.Text) == "string" and label.Text:find(text, 1, true) ~= nil
		end)
	end
	function app.label(root, text: string)
		return H.find(root, function(d)
			return d.ClassName == "TextLabel" and type(d.Text) == "string" and d.Text:find(text, 1, true) ~= nil
		end)
	end
	function app.click(button, wait: number?)
		assert(button, "click: no such button")
		button.Activated:Fire()
		task.wait(wait or 0.15)
	end
	function app.data()
		return app.DataService.Get(serverPlayer)
	end
	function app.life()
		return app.DataService.GetActiveLife(serverPlayer)
	end

	function app.startLife(lifeName: string?)
		app.click(app.button(app.screen("Menu"), "Play"), 0.3)
		if app.UI.Current() == "NameEntry" then
			if lifeName then
				local box = H.find(app.screen("NameEntry"), function(d)
					return d.ClassName == "TextBox"
				end)
				box.Text = lifeName
			end
			app.click(app.button(app.screen("NameEntry"), "Start Life"), 0.8)
		end
		assert(app.UI.Current() == "Game", "startLife: on " .. tostring(app.UI.Current()))
	end

	function app.waitMode(predicate, timeout: number?)
		local deadline = os.clock() + (timeout or 4)
		while not predicate(app.Decision.GetMode()) and os.clock() < deadline do
			task.wait(0.03)
		end
		return predicate(app.Decision.GetMode())
	end

	-- Picks the first open card of the current scenario and confirms it.
	function app.decide()
		local gameScreen = app.screen("Game")
		local card = H.find(gameScreen, function(d)
			return d.ClassName == "TextButton" and d.Parent and d.Parent.Name == "Choices" and d.BackgroundTransparency < 0.4
		end)
		assert(card, "decide: no open card (mode " .. tostring(app.Decision.GetMode()) .. ")")
		app.click(card, 0.05) -- select
		app.click(card, 0.05) -- tap again to confirm
		assert(app.waitMode(function(m)
			return m == "Outcome"
		end, 6), "decide: no outcome (mode " .. tostring(app.Decision.GetMode()) .. ")")
		return card.Name
	end

	-- Skips a playing Life Reveal and presses its end-card button.
	function app.finishReveal(buttonName: string?)
		local revealGui = app.gui:FindFirstChild("CYL_Reveal")
		local deadline = os.clock() + 8
		while revealGui and os.clock() < deadline do
			local skip = revealGui:FindFirstChild("RevealSkip", true)
			local finish = revealGui:FindFirstChild(buttonName or "RevealContinue", true) or (not buttonName and revealGui:FindFirstChild("RevealMenu", true))
			if finish then
				app.click(finish, 0.2)
				return true
			elseif skip then
				skip.Activated:Fire()
			end
			task.wait(0.1)
		end
		return false
	end

	-- From an outcome to the next scenario (or the end of the life).
	app.revealsSeen = 0
	function app.continue()
		local gameScreen = app.screen("Game")
		app.click(app.button(gameScreen, "Continue"), 0.1)
		if app.Decision.GetMode() == "Event" then
			app.click(app.button(gameScreen, "Continue"), 0.1)
		end
		if app.Decision.GetMode() == "Reveal" then
			app.revealsSeen += 1
			app.finishReveal()
		end
		if app.Decision.GetMode() == "Transition" then
			local skipper = H.find(gameScreen, function(d)
				return d.ClassName == "TextButton" and d.Text == "" and d.Parent and d.Parent.Name == "View"
			end)
			if skipper then
				app.click(skipper, 0.05)
			end
		end
		app.waitMode(function(m)
			return m == "Scenario" or m == "Message"
		end)
		task.wait(0.15)
	end

	function app.noErrors()
		local all = {}
		for _, e in ipairs(client.errors) do
			table.insert(all, "client: " .. e)
		end
		for _, e in ipairs(server.errors) do
			table.insert(all, "server: " .. e)
		end
		for _, e in ipairs(H.eventErrors) do
			table.insert(all, "event: " .. e)
		end
		for _, w in ipairs(client.warnings) do
			if w:find("failed") or w:find("Failed") or w:find("error") then
				table.insert(all, "client warn: " .. w)
			end
		end
		for _, w in ipairs(server.warnings) do
			if w:find("handler error") then
				table.insert(all, "server warn: " .. w)
			end
		end
		return #all == 0, table.concat(all, "\n")
	end

	-- What a leak would pile up, on this client and its server.
	function app.counts()
		local connections, connectionTotal = client.connections()
		local threads, threadTotal = client.threads()
		local serverConnections, serverConnectionTotal = server.connections()
		local serverThreads, serverThreadTotal = server.threads()
		return {
			Connections = connections,
			ConnectionTotal = connectionTotal,
			Threads = threads,
			ThreadTotal = threadTotal,
			ServerConnections = serverConnections,
			ServerConnectionTotal = serverConnectionTotal,
			ServerThreads = serverThreads,
			ServerThreadTotal = serverThreadTotal,
			Gui = #app.gui:GetDescendants(),
			World = #client.workspace:GetDescendants(),
			Loops = app.Anim.ActiveLoops(),
		}
	end

	return app
end

--[[
	A stand-in for a client on the server side: calls the real remotes as
	`player` (rate limits and argument checks included).
	local R = App.remotes(server)
	R.invoke(player, "GetScenario") · R.fire(player, "SomeEvent", ...)
	R.last(player, "TradeRequest") -> the latest payload that remote sent them
	R.decide(player, pick?) -> the outcome of one decision, or nil + reason
	R.circle(a, b) -> b accepts a's Life Circle invite
	R.trade(a, b) -> b accepts a's trade request; returns the session id
]]
function App.remotes(server)
	local R = {}
	function R.invoke(player, name: string, ...)
		return server.remote(name).OnServerInvoke(player, ...)
	end
	function R.fire(player, name: string, ...)
		server.remote(name).OnServerEvent:Fire(player, ...)
	end
	function R.last(player, remoteName: string)
		local fired = server.remote(remoteName).Fired
		for i = #fired, 1, -1 do
			if fired[i].Player == player then
				return fired[i].Args[1]
			end
		end
		return nil
	end
	function R.decide(player, pick: ((count: number) -> number)?)
		local okScenario, scenario = R.invoke(player, "GetScenario")
		if not okScenario or type(scenario) ~= "table" then
			return nil, scenario
		end
		local open = {}
		for _, choice in ipairs(scenario.Choices or {}) do
			if not choice.Locked then
				table.insert(open, choice)
			end
		end
		if #open == 0 then
			return nil, "NoOpenChoice"
		end
		local choice = open[if pick then pick(#open) else 1]
		local okChoice, outcome = R.invoke(player, "MakeChoice", scenario.Id, choice.Id)
		if not okChoice then
			return nil, outcome
		end
		return outcome
	end
	function R.circle(a, b): boolean
		R.invoke(a, "PartyInvite", b.UserId)
		local invite = R.last(b, "PartyInviteReceived")
		if not invite then
			return false
		end
		return (R.invoke(b, "PartyRespond", invite.InviteId, true)) == true
	end
	function R.trade(a, b): string?
		R.invoke(a, "TradeRequestSend", b.UserId)
		local request = R.last(b, "TradeRequest")
		if not request then
			return nil
		end
		R.invoke(b, "TradeRespond", request.RequestId, true)
		local update = R.last(a, "TradeUpdate")
		return update and update.SessionId
	end
	return R
end

-- The labels whose counts changed between two reports ({ [label] = n }).
function App.changes(before, after): { string }
	local labels, lines = {}, {}
	for label in pairs(before) do
		labels[label] = true
	end
	for label in pairs(after) do
		labels[label] = true
	end
	for label in pairs(labels) do
		local change = (after[label] or 0) - (before[label] or 0)
		if change ~= 0 then
			table.insert(lines, ("%+d %s"):format(change, label))
		end
	end
	table.sort(lines)
	return lines
end

-- Everything that changed between two app.counts(), as text ("" if nothing).
function App.diff(before, after): string
	local out = {}
	local function section(title: string, a, b)
		local lines = App.changes(a, b)
		if #lines > 0 then
			table.insert(out, title .. ":")
			for i = 1, math.min(#lines, 12) do
				table.insert(out, "  " .. lines[i])
			end
			if #lines > 12 then
				table.insert(out, ("  … %d more"):format(#lines - 12))
			end
		end
	end
	section("client connections", before.Connections, after.Connections)
	section("client threads", before.Threads, after.Threads)
	section("server connections", before.ServerConnections, after.ServerConnections)
	section("server threads", before.ServerThreads, after.ServerThreads)
	for _, key in ipairs({ "Gui", "World", "Loops" }) do
		if before[key] ~= after[key] then
			table.insert(out, ("%s: %d → %d"):format(key, before[key], after[key]))
		end
	end
	return table.concat(out, "\n")
end

return App
