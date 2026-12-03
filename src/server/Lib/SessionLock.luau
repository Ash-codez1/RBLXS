--[[
	SessionLock  (ServerScriptService.Server.Lib.SessionLock)
	Pure transform functions used inside DataStore:UpdateAsync so only one
	session can own a player's data at a time. This prevents item and coin
	duplication when a player hops servers quickly.

	Stored record shape:
	  { Data = profile, Lock = { JobId, Session, Time } | nil, Corrupt = { Value, Time }? }

	• Session is unique for every load, so even a quick rejoin on the SAME
	  server waits for the previous session's final save instead of reading
	  older data.
	• A write only succeeds while the lock still belongs to the session doing
	  it, so a server that lost its lock can never overwrite newer data.
	• Data saved by a newer version of the game is never locked or changed.
	• An unreadable value is kept in the record (Corrupt) rather than thrown
	  away, and the player starts fresh.
]]

local SessionLock = {}

SessionLock.Result = {
	Acquired = "Acquired",
	Locked = "Locked", -- another live session owns it; the caller should wait and retry
	TooNew = "TooNew", -- saved by a newer version of the game; left untouched
}

SessionLock.MaxCorruptBackup = 1_000_000 -- characters kept from an unreadable value

local function ownerOf(lock): any
	return lock.Session or lock.JobId
end

-- True if `record` is currently locked by `session`.
function SessionLock.Owns(record: any, session: string): boolean
	return type(record) == "table" and type(record.Lock) == "table" and ownerOf(record.Lock) == session
end

local function backup(value: any, now: number)
	if type(value) == "string" and #value > SessionLock.MaxCorruptBackup then
		value = value:sub(1, SessionLock.MaxCorruptBackup)
	end
	return { Value = value, Time = now }
end

--[[
	Attempt to claim `record` for `session` (defaults to `jobId`).
	Returns newRecord (to write, or nil to cancel the write), result, info.
	  • info.LockAge: how old the lock that blocked us is (Locked).
	  • info.Corrupt: true if unreadable data was set aside.
	A lock older than `expiry` seconds is considered abandoned and is taken over.
	With `maxVersion`, data saved by a newer schema is refused (TooNew) without locking it.
]]
function SessionLock.Acquire(record: any, jobId: string, now: number, expiry: number, session: string?, maxVersion: number?)
	local me = session or jobId
	local info = {}
	if record ~= nil and type(record) ~= "table" then
		record = { Corrupt = backup(record, now) }
		info.Corrupt = true
	elseif record == nil then
		record = {}
	end
	local lock = record.Lock
	if type(lock) == "table" and ownerOf(lock) ~= me and type(lock.Time) == "number" and now - lock.Time < expiry then
		info.LockAge = now - lock.Time
		return nil, SessionLock.Result.Locked, info
	end
	if maxVersion and type(record.Data) == "table" and (tonumber(record.Data.Version) or 1) > maxVersion then
		return nil, SessionLock.Result.TooNew, info
	end
	if record.Data ~= nil and type(record.Data) ~= "table" then
		record.Corrupt = backup(record.Data, now)
		record.Data = nil
		info.Corrupt = true
	end
	record.Lock = { JobId = jobId, Session = me, Time = now }
	return record, SessionLock.Result.Acquired, info
end

--[[
	Write `data` back. If `release` the lock is cleared, otherwise refreshed.
	Returns nil (cancel the write) unless this session still owns the lock,
	so a server that lost its lock can never overwrite newer data.
]]
function SessionLock.Write(record: any, jobId: string, data: any, now: number, release: boolean, session: string?)
	local me = session or jobId
	if not SessionLock.Owns(record, me) then
		return nil, "LockStolen"
	end
	local newRecord = { Data = data, Lock = nil, Corrupt = record.Corrupt }
	if not release then
		newRecord.Lock = { JobId = jobId, Session = me, Time = now }
	end
	return newRecord, "Written"
end

-- Gives the lock back without touching the data (a load that was abandoned).
function SessionLock.Release(record: any, session: string)
	if not SessionLock.Owns(record, session) then
		return nil, "NotOwner"
	end
	record.Lock = nil
	return record, "Released"
end

return SessionLock
