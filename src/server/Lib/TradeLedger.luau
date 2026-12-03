--[[
	TradeLedger  (ServerScriptService.Server.Lib.TradeLedger)
	The single place where a trade's fate is decided, so a trade can never
	half-happen, even if a server crashes in the middle (see TradeService).

	Every trade id gets one record in its own DataStore (Config.TradeStoreName):
	  { State = "Committed" | "Cancelled", Time }
	It holds no player ids or items (each player's own save has those), so
	there's nothing in it to delete for a data-erasure request.

	  TradeLedger.Decide(store, tradeId, "Committed")
	      by the trading server, once BOTH players' saves hold the trade
	  TradeLedger.Decide(store, tradeId, "Cancelled")
	      by a later session that finds a trade nobody finished

	Decide uses UpdateAsync, so the first decision written wins and is never
	changed; a later call just gets that answer back. It returns
	"Committed", "Cancelled", or nil when the DataStore couldn't be reached
	(the trade stays pending and is decided later).
]]

local TradeLedger = {}
TradeLedger.KeyPrefix = "Trade_"

function TradeLedger.Key(tradeId: string): string
	return TradeLedger.KeyPrefix .. tradeId
end

-- The UpdateAsync transform (pure). Returns newRecord (nil = leave it), decision.
function TradeLedger.Transform(record: any, wanted: string, now: number): (any, string)
	if type(record) == "table" and (record.State == "Committed" or record.State == "Cancelled") then
		return nil, record.State -- already decided
	end
	return { State = wanted, Time = now }, wanted
end

--[[
	options: { Attempts = 3, RetryDelay = 2, BeforeCall = fn? (waits for budget) }
]]
function TradeLedger.Decide(store: any, tradeId: string, wanted: string, options: { [string]: any }?): string?
	local opts = options or {}
	local attempts = opts.Attempts or 3
	for attempt = 1, attempts do
		local decision = nil
		if opts.BeforeCall then
			opts.BeforeCall()
		end
		local ok, err = pcall(function()
			store:UpdateAsync(TradeLedger.Key(tradeId), function(record)
				-- UpdateAsync may run this more than once; the last run is what counts.
				local new, result = TradeLedger.Transform(record, wanted, os.time())
				decision = result
				return new
			end)
		end)
		if ok and decision then
			return decision
		end
		warn(("[TradeLedger] Couldn't record trade %s (attempt %d): %s"):format(tradeId, attempt, tostring(err)))
		if attempt < attempts then
			task.wait((opts.RetryDelay or 2) * attempt)
		end
	end
	return nil
end

return TradeLedger
