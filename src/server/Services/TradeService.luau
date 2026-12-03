--[[
	TradeService  (ServerScriptService.Server.Services.TradeService)
	🔄 Trading cosmetic items between two players in the same server.
	Only items bought with Coins can be traded (Catalog.IsTradable); VIP
	items, Coins and anything bought with Robux never change hands.

	Flow (every step checked on the server):
	  1. TradeRequestSend(userId) → the other player gets a request (30 s).
	     Requests follow the receiver's "Requests" privacy setting, and after
	     a "no" (or an ignored request) the same sender has to wait before
	     asking that player again (Lib/RequestGuard).
	  2. TradeRespond(requestId, true) opens a trade window for both.
	  3. TradeSetOffer(sessionId, { itemIds }) — up to MaxItems you own that
	     the other player doesn't. Any change un-readies BOTH players and
	     bumps the offer Version.
	  4. TradeReady(sessionId, version, true) — you lock in the exact version
	     you saw, so nobody can switch items after you agree. When both are
	     ready a short countdown runs; either player can still cancel.
	  5. The server re-checks everything, then finishes the trade so that it
	     happens completely or not at all, even if the server crashes:
	       a. both profiles record the trade as pending (nothing moves yet)
	          and both are SAVED;
	       b. one record in the trade ledger (Lib/TradeLedger) marks it
	          Committed: this is the moment the trade happens;
	       c. both inventories change, the pending note is removed and the
	          trade id is kept in ProcessedTrades (applied at most once).
	     If a save in (a) fails, nothing is exchanged. If the server stops
	     after (a), the next time each player joins the ledger is checked:
	     a Committed trade is finished for them, anything else is cancelled
	     (and the ledger then refuses a late commit), so both sides always
	     end up agreeing.
]]

local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared.Net)
local Signal = require(Shared.Util.Signal)
local Catalog = require(Shared.Data.Catalog)
local TableUtil = require(Shared.Util.TableUtil)
local Config = require(Shared.Config)

local Server = script.Parent.Parent
local Validate = require(Server.Lib.Validate)
local RequestGuard = require(Server.Lib.RequestGuard)
local TradeLedger = require(Server.Lib.TradeLedger)
local DataService = require(script.Parent.DataService)
local ShopService = require(script.Parent.ShopService)
local SettingsService = require(script.Parent.SettingsService)
local RevealService = require(script.Parent.RevealService)

local TradeService = {}
TradeService.Priority = 28
TradeService.MaxItems = 6
TradeService.RequestSeconds = 30
TradeService.RequestCooldown = 8
TradeService.MaxPendingRequests = 3 -- trade requests one player can have waiting at once
TradeService.CountdownSeconds = 3
TradeService.MaxLog = 20
TradeService.LedgerAttempts = 4
TradeService.LedgerRetryDelay = 2
TradeService.ResolveRetries = 40 -- background attempts when the ledger can't be reached
TradeService.ResolveRetryDelay = 15
TradeService.Completed = Signal.new() -- (playerA, playerB, tradeId)

local requests = {}
local sessions = {}
local sessionOf: { [Player]: any } = {}
local lastRequest: { [Player]: number } = {}
local requestGuard = RequestGuard.new()
local counter = 0
local ledger: any = nil -- the trade ledger DataStore

local function nextId(prefix: string): string
	counter += 1
	return prefix .. counter
end

local function name(player: Player): string
	return player.DisplayName or player.Name
end

local function playerById(userId: number): Player?
	for _, player in ipairs(Players:GetPlayers()) do
		if player.UserId == userId then
			return player
		end
	end
	return nil
end

local function other(session, player: Player): Player
	return if session.A == player then session.B else session.A
end

local function hasPending(player: Player): boolean
	local data = DataService.Get(player)
	return data ~= nil and type(data.PendingTrades) == "table" and next(data.PendingTrades) ~= nil
end

local function ledgerOptions(attempts: number?)
	return { Attempts = attempts or TradeService.LedgerAttempts, RetryDelay = TradeService.LedgerRetryDelay, BeforeCall = function()
		DataService.WaitForBudget(Enum.DataStoreRequestType.UpdateAsync)
	end }
end

local function itemInfo(ids: { string })
	local out = {}
	for _, id in ipairs(ids) do
		local item = Catalog.Get(id)
		if item then
			table.insert(out, { Id = id, Name = item.Name, Icon = item.Icon, Rarity = item.Rarity })
		end
	end
	return out
end

local function stateFor(session, player: Player)
	local them = other(session, player)
	return {
		SessionId = session.Id,
		Version = session.Version,
		With = { UserId = them.UserId, Name = name(them) },
		Mine = itemInfo(session.Offers[player]),
		Theirs = itemInfo(session.Offers[them]),
		MyReady = session.Ready[player] == true,
		TheirReady = session.Ready[them] == true,
		Countdown = session.CountdownEnds and math.max(0, math.ceil(session.CountdownEnds - os.clock())) or nil,
		Finishing = session.Executing == true or nil,
	}
end

local function broadcast(session)
	for _, player in ipairs({ session.A, session.B }) do
		Net.Fire("TradeUpdate", player, stateFor(session, player))
	end
end

local function close(session, reason: string, extra)
	if session.Done then
		return
	end
	session.Done = true
	sessions[session.Id] = nil
	for _, player in ipairs({ session.A, session.B }) do
		if sessionOf[player] == session then
			sessionOf[player] = nil
		end
		local payload = { Closed = true, Reason = reason, SessionId = session.Id }
		if extra then
			payload.Completed = true
			payload.Gave = itemInfo(session.Offers[player])
			payload.Got = itemInfo(session.Offers[other(session, player)])
		end
		Net.Fire("TradeUpdate", player, payload)
	end
end

function TradeService.SessionOf(player: Player)
	return sessionOf[player]
end

-- ===== Requests =====
-- An ignored request counts as a "no" for RequestGuard.
local function expireRequests()
	local now = os.clock()
	for id, request in pairs(requests) do
		if now > request.Expires then
			requests[id] = nil
			requestGuard:Declined(request.From, request.To)
		end
	end
end

function TradeService.Request(player: Player, targetUserId: number)
	expireRequests()
	local target = playerById(targetUserId)
	if not target or target == player then
		return false, "NotHere"
	end
	if not DataService.Get(player) or not DataService.Get(target) then
		return false, "NotLoaded"
	end
	if sessionOf[player] then
		return false, "AlreadyTrading"
	end
	if hasPending(player) then
		return false, "TradeFinishing"
	end
	if sessionOf[target] or hasPending(target) then
		return false, "TheyAreTrading"
	end
	local now = os.clock()
	if lastRequest[player] and now - lastRequest[player] < TradeService.RequestCooldown then
		return false, "Cooldown"
	end
	local waiting = 0
	for _, request in pairs(requests) do
		if request.From == player and request.To == target then
			return false, "AlreadyAsked"
		end
		if request.To == target then
			waiting += 1
		end
	end
	if not SettingsService.CanView(target, "Requests", RevealService.Relation(target, player)) then
		return false, "NotAccepting"
	end
	local allowed, why, seconds = requestGuard:Check(player, target)
	if not allowed then
		return false, why, seconds
	end
	if waiting >= TradeService.MaxPendingRequests then
		return false, "TheyHaveRequests"
	end
	lastRequest[player] = now
	local id = nextId("tr")
	requests[id] = { Id = id, From = player, To = target, Expires = now + TradeService.RequestSeconds }
	Net.Fire("TradeRequest", target, { RequestId = id, FromUserId = player.UserId, FromName = name(player), Seconds = TradeService.RequestSeconds })
	return true, id
end

function TradeService.Respond(player: Player, requestId: string, accept: boolean)
	local request = requests[requestId]
	if not request or request.To ~= player then
		return false, "NoRequest"
	end
	requests[requestId] = nil
	local from = request.From
	if os.clock() > request.Expires then
		if not accept then
			requestGuard:Declined(from, player)
		end
		return false, "Expired"
	end
	if not accept then
		requestGuard:Declined(from, player)
		Net.Fire("Notify", from, { Title = "🔄 Trade", Text = name(player) .. " declined your trade request.", Kind = "Info" })
		return true, "Declined"
	end
	requestGuard:Accepted(from, player)
	if not from.Parent then
		return false, "NotHere"
	end
	if sessionOf[player] or sessionOf[from] then
		return false, "AlreadyTrading"
	end
	if hasPending(player) or hasPending(from) then
		return false, "TradeFinishing"
	end
	local session = { Id = nextId("ts"), A = from, B = player, Offers = { [from] = {}, [player] = {} }, Ready = {}, Version = 1 }
	sessions[session.Id] = session
	sessionOf[from] = session
	sessionOf[player] = session
	broadcast(session)
	return true, session.Id
end

-- ===== Offers =====
-- Checks `ids` can go from `giver` to `receiver`: ok, reason.
function TradeService.CheckOffer(giver: Player, receiver: Player, ids: { string }): (boolean, string?)
	local giverData, receiverData = DataService.Get(giver), DataService.Get(receiver)
	if not giverData or not receiverData then
		return false, "NotLoaded"
	end
	local seen = {}
	for _, id in ipairs(ids) do
		local item = Catalog.Get(id)
		if seen[id] then
			return false, "Duplicate"
		end
		seen[id] = true
		if not Catalog.IsTradable(item) then
			return false, "NotTradable"
		end
		if not giverData.Inventory.Owned[id] then
			return false, "NotOwned"
		end
		if receiverData.Inventory.Owned[id] then
			return false, "TheyOwnIt"
		end
	end
	return true, nil
end

local function cancelCountdown(session)
	session.CountdownEnds = nil
	session.CountdownToken = nil
end

function TradeService.SetOffer(player: Player, sessionId: string, itemIds: any)
	local session = sessions[sessionId]
	if not session or sessionOf[player] ~= session or session.Done then
		return false, "NoTrade"
	end
	if session.Executing then
		return false, "Finishing"
	end
	if type(itemIds) ~= "table" or #itemIds > TradeService.MaxItems then
		return false, "TooMany"
	end
	local ids = {}
	for i = 1, #itemIds do
		local id = Validate.Id(itemIds[i], 40)
		if not id then
			return false, "BadArgs"
		end
		table.insert(ids, id)
	end
	local ok, reason = TradeService.CheckOffer(player, other(session, player), ids)
	if not ok then
		return false, reason
	end
	session.Offers[player] = ids
	session.Ready = {}
	session.Version += 1
	cancelCountdown(session)
	broadcast(session)
	return true, session.Version
end

-- ===== Completing a trade =====
local function applySide(d, gives: { string }, gets: { string }, tradeId: string, withName: string)
	for _, id in ipairs(gives) do
		d.Inventory.Owned[id] = nil
		for slot, equipped in pairs(d.Inventory.Equipped) do
			if equipped == id then
				d.Inventory.Equipped[slot] = nil
			end
		end
	end
	for _, id in ipairs(gets) do
		d.Inventory.Owned[id] = true
	end
	d.Lifetime.TradesCompleted += 1
	table.insert(d.ProcessedTrades, tradeId)
	TableUtil.TrimArray(d.ProcessedTrades, 50)
	table.insert(d.TradeLog, { Id = tradeId, With = withName, Gave = table.clone(gives), Got = table.clone(gets), Time = os.time() })
	TableUtil.TrimArray(d.TradeLog, TradeService.MaxLog)
end

-- (a) Remember the trade in a profile without moving anything yet.
local function markPending(player: Player, tradeId: string, gives: { string }, gets: { string }, with: Player): boolean
	return (DataService.Update(player, function(d)
		d.PendingTrades[tradeId] = { With = with.UserId, WithName = name(with), Gives = table.clone(gives), Gets = table.clone(gets), Time = os.time() }
	end))
end

local function dropPending(player: Player?, tradeId: string)
	if player then
		DataService.Update(player, function(d)
			d.PendingTrades[tradeId] = nil
		end)
	end
end

-- (c) Apply this player's side of a committed trade (once) and forget the note.
-- Returns true if their inventory changed here.
local function finishSide(player: Player?, tradeId: string): boolean
	if not player then
		return false
	end
	local applied = false
	DataService.Update(player, function(d)
		local pending = d.PendingTrades[tradeId]
		if type(pending) == "table" and not table.find(d.ProcessedTrades, tradeId) then
			applySide(d, pending.Gives or {}, pending.Gets or {}, tradeId, pending.WithName or "another player")
			applied = true
		end
		d.PendingTrades[tradeId] = nil
	end)
	if applied then
		ShopService.EquipmentChanged:Fire(player)
	end
	return applied
end

local function saveBoth(a: Player, b: Player): (boolean, boolean)
	local results, left = {}, 2
	for i, player in ipairs({ a, b }) do
		task.spawn(function()
			results[i] = DataService.SaveNow(player)
			left -= 1
		end)
	end
	while left > 0 do
		task.wait()
	end
	return results[1] == true, results[2] == true
end

-- Finishes a decided trade for whichever of the two players are in this server
-- now. Anyone who has left gets their side on their next join (Reconcile).
local function settle(tradeId: string, decision: string, userA: number, userB: number)
	local a, b = playerById(userA), playerById(userB)
	if decision == "Committed" then
		finishSide(a, tradeId)
		finishSide(b, tradeId)
		for _, player in ipairs({ a, b }) do
			if player then
				task.spawn(function()
					if not DataService.SaveNow(player) then
						warn("[TradeService] Save after trade " .. tradeId .. " failed for " .. player.Name .. "; the next autosave will try again")
					end
				end)
			end
		end
	else
		dropPending(a, tradeId)
		dropPending(b, tradeId)
	end
end

-- Keeps asking the ledger when it couldn't be reached during a trade.
local function resolveLater(tradeId: string, userA: number, userB: number)
	for _ = 1, TradeService.ResolveRetries do
		task.wait(TradeService.ResolveRetryDelay)
		local decision = TradeLedger.Decide(ledger, tradeId, "Committed", ledgerOptions(1))
		if decision then
			settle(tradeId, decision, userA, userB)
			for _, userId in ipairs({ userA, userB }) do
				local player = playerById(userId)
				if player then
					Net.Fire("Notify", player, if decision == "Committed"
						then { Title = "✅ Trade complete!", Text = "Your trade has finished saving.", Kind = "Important" }
						else { Title = "🔄 Trade cancelled", Text = "The trade couldn't be finished, so nothing was exchanged.", Kind = "Info" })
				end
			end
			return
		end
	end
	-- Still unreachable: both saves hold the trade, and it's settled when they next join.
end

function TradeService.Execute(session)
	local a, b = session.A, session.B
	if session.Done or session.Executing then
		return false, "Busy"
	end
	if not a.Parent or not b.Parent then
		close(session, "A player left.")
		return false, "Gone"
	end
	local giveA, giveB = table.clone(session.Offers[a]), table.clone(session.Offers[b])
	if #giveA + #giveB == 0 then
		return false, "Empty"
	end
	local okA, reasonA = TradeService.CheckOffer(a, b, giveA)
	local okB, reasonB = TradeService.CheckOffer(b, a, giveB)
	if not okA or not okB or hasPending(a) or hasPending(b) then
		session.Ready = {}
		cancelCountdown(session)
		broadcast(session)
		return false, reasonA or reasonB or "TradeFinishing"
	end
	session.Executing = true
	cancelCountdown(session)
	broadcast(session)
	local tradeId = HttpService:GenerateGUID(false)

	-- (a) Both saves hold the trade before anything moves.
	local marked = markPending(a, tradeId, giveA, giveB, b) and markPending(b, tradeId, giveB, giveA, a)
	local savedA, savedB = false, false
	if marked then
		savedA, savedB = saveBoth(a, b)
	end
	if not (marked and savedA and savedB and a.Parent and b.Parent) then
		dropPending(playerById(a.UserId), tradeId)
		dropPending(playerById(b.UserId), tradeId)
		session.Executing = false
		close(session, if a.Parent and b.Parent then "Roblox's save servers didn't answer in time, so nothing was exchanged. Please try again." else "A player left, so nothing was exchanged.")
		return false, "NotSaved"
	end

	-- (b) One ledger record decides it, once and for all.
	local decision = TradeLedger.Decide(ledger, tradeId, "Committed", ledgerOptions())
	session.Executing = false
	if decision == nil then
		close(session, "Your trade is saved and will finish as soon as Roblox's save servers answer.")
		task.spawn(resolveLater, tradeId, a.UserId, b.UserId)
		return false, "Pending"
	end

	-- (c) Apply it (or forget it) on both sides.
	settle(tradeId, decision, a.UserId, b.UserId)
	if decision ~= "Committed" then
		close(session, "The trade was cancelled, so nothing was exchanged.")
		return false, "Cancelled"
	end
	close(session, "Trade complete!", true)
	TradeService.Completed:Fire(a, b, tradeId)
	return true, tradeId
end

--[[
	On join: settles trades this player's save still holds from a session
	that didn't finish them (a crash, or the ledger was unreachable).
	Committed → their side is applied now; anything else is cancelled, and
	the "Cancelled" record stops the other server from committing it later.
]]
function TradeService.Reconcile(player: Player)
	for _ = 1, TradeService.ResolveRetries do
		local data = DataService.Get(player)
		if not data or not player.Parent or next(data.PendingTrades) == nil then
			return
		end
		local unresolved = false
		for tradeId in pairs(table.clone(data.PendingTrades)) do
			local decision = TradeLedger.Decide(ledger, tradeId, "Cancelled", ledgerOptions())
			if DataService.Get(player) ~= data then
				return -- they left meanwhile; their next join tries again
			end
			if decision == "Committed" then
				if finishSide(player, tradeId) then
					Net.Fire("Notify", player, { Title = "✅ Trade complete!", Text = "A trade from your last visit has finished.", Kind = "Important" })
				end
			elseif decision == "Cancelled" then
				dropPending(player, tradeId)
				Net.Fire("Notify", player, { Title = "🔄 Trade cancelled", Text = "A trade from your last visit didn't finish, so nothing was exchanged.", Kind = "Info" })
			else
				unresolved = true
			end
		end
		if not unresolved then
			DataService.SaveNow(player)
			return
		end
		task.wait(TradeService.ResolveRetryDelay)
	end
end

function TradeService.SetReady(player: Player, sessionId: string, version: any, ready: any)
	local session = sessions[sessionId]
	if not session or sessionOf[player] ~= session or session.Done then
		return false, "NoTrade"
	end
	if session.Executing then
		return false, "Finishing"
	end
	if version ~= session.Version then
		return false, "Changed" -- the offer changed since you looked
	end
	session.Ready[player] = ready == true
	if not session.Ready[player] then
		cancelCountdown(session)
		broadcast(session)
		return true
	end
	local them = other(session, player)
	if session.Ready[them] and #session.Offers[player] + #session.Offers[them] > 0 then
		local token = {}
		session.CountdownToken = token
		session.CountdownEnds = os.clock() + TradeService.CountdownSeconds
		local lockedVersion = session.Version
		task.delay(TradeService.CountdownSeconds, function()
			if session.CountdownToken == token and session.Version == lockedVersion and session.Ready[session.A] and session.Ready[session.B] then
				TradeService.Execute(session)
			end
		end)
	end
	broadcast(session)
	return true
end

function TradeService.Cancel(player: Player, sessionId: any)
	local session = sessionOf[player]
	if not session or (sessionId ~= nil and session.Id ~= sessionId) then
		return false, "NoTrade"
	end
	if session.Executing then
		return false, "Finishing"
	end
	close(session, name(player) .. " cancelled the trade.")
	return true
end

function TradeService.Init()
	ledger = DataService.GetStore(Config.TradeStoreName)
	DataService.ProfileLoaded:Connect(function(player, data)
		if type(data.PendingTrades) == "table" and next(data.PendingTrades) ~= nil then
			task.spawn(TradeService.Reconcile, player)
		end
	end)
	Players.PlayerRemoving:Connect(function(player)
		local session = sessionOf[player]
		if session and not session.Executing then
			close(session, name(player) .. " left the server.")
		end
		for id, request in pairs(requests) do
			if request.From == player or request.To == player then
				requests[id] = nil
			end
		end
		lastRequest[player] = nil
	end)
end

function TradeService.Start()
	Net.Handle("TradeRequestSend", function(player, userId)
		local id = Validate.Integer(userId, -1e12, 1e12)
		if not id then
			return false, "BadArgs"
		end
		return TradeService.Request(player, id)
	end)
	Net.Handle("TradeRespond", function(player, requestId, accept)
		local id = Validate.Id(requestId, 16)
		if not id or type(accept) ~= "boolean" then
			return false, "BadArgs"
		end
		return TradeService.Respond(player, id, accept)
	end)
	Net.Handle("TradeSetOffer", function(player, sessionId, itemIds)
		local id = Validate.Id(sessionId, 16)
		if not id then
			return false, "BadArgs"
		end
		return TradeService.SetOffer(player, id, itemIds)
	end)
	Net.Handle("TradeReady", function(player, sessionId, version, ready)
		local id = Validate.Id(sessionId, 16)
		if not id or type(version) ~= "number" then
			return false, "BadArgs"
		end
		return TradeService.SetReady(player, id, version, ready)
	end)
	Net.Handle("TradeCancel", function(player, sessionId)
		return TradeService.Cancel(player, Validate.Id(sessionId, 16))
	end)
	-- Tidy ignored requests now and then.
	task.spawn(function()
		while true do
			task.wait(30)
			expireRequests()
			requestGuard:Prune()
		end
	end)
end

-- For tests.
TradeService._requestGuard = requestGuard
TradeService._ledger = function()
	return ledger
end

return TradeService
