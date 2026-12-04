--[[
	Delta  (ReplicatedStorage.Shared.Util.Delta)
	Works out what changed between two copies of a table, as a short list of
	operations, and applies such a list to a copy. DataService uses it to send
	a player's client only the parts of their data that changed, and
	DataController applies them to the client's copy.

	Delta.Diff(old, new) -> ops
	  Each op is one of:
	    { P = path, V = value }   set the value at `path` (V is a fresh copy)
	    { P = path, X = true }    remove the value at `path`
	    { P = path, S = n }       drop the first n items of the list at `path`
	  A path is a list of keys from the root, e.g. { "Slots", "Slot1", "Money" }.
	  When a capped list (Life History, a log) loses items from the front, that
	  is sent as one S op instead of every item again. Items are matched by
	  their Id field (tables) or their value (strings and numbers).

	Delta.Apply(root, ops) -> (newRoot, changed) or (nil, problem)
	  Never changes `root` or anything inside it: tables along each changed
	  path are copied and everything else is shared, so code still holding the
	  old copy keeps seeing the old values. `changed` is a set of the top-level
	  keys that were touched, plus "Key.SubKey" for the second level
	  (e.g. changed["Slots.Slot2"]). Returns nil if an op doesn't fit `root`
	  (the copies were out of step), so the caller can ask for a full copy.

	Tables are treated as plain data: lists (1..n) or string-keyed records,
	like everything in a save.
]]

local Delta = {}

Delta.MaxShift = 8 -- how far back to look for items dropped from the front of a list

local function copy(value)
	if type(value) ~= "table" then
		return value
	end
	local result = {}
	for key, item in pairs(value) do
		result[key] = copy(item)
	end
	return result
end

-- What identifies a list item when looking for items dropped from the front.
local function keyOf(value)
	if type(value) == "table" then
		return value.Id
	end
	return value
end

local function emit(ops, path, depth: number, op)
	op.P = table.move(path, 1, depth, 1, {})
	table.insert(ops, op)
end

local diffValue

local function diffTable(old, new, path, depth: number, ops)
	-- A list that lost items from its front?
	local shift = 0
	if old[1] ~= nil and new[1] ~= nil then
		local first = keyOf(new[1])
		if first ~= nil and keyOf(old[1]) ~= first then
			for k = 1, math.min(Delta.MaxShift, #old - 1) do
				if keyOf(old[k + 1]) == first then
					shift = k
					break
				end
			end
		end
	end
	if shift > 0 then
		emit(ops, path, depth, { S = shift })
		local newCount, oldCount = #new, #old - shift
		for i = 1, newCount do
			path[depth + 1] = i
			diffValue(old[i + shift], new[i], path, depth + 1, ops)
		end
		for i = newCount + 1, oldCount do
			path[depth + 1] = i
			emit(ops, path, depth + 1, { X = true })
		end
		return
	end
	for key, value in pairs(new) do
		path[depth + 1] = key
		diffValue(old[key], value, path, depth + 1, ops)
	end
	for key in pairs(old) do
		if new[key] == nil then
			path[depth + 1] = key
			emit(ops, path, depth + 1, { X = true })
		end
	end
end

function diffValue(old, new, path, depth: number, ops)
	if old == new then
		return
	end
	if type(old) == "table" and type(new) == "table" then
		if next(new) ~= nil then
			diffTable(old, new, path, depth, ops)
		elseif next(old) ~= nil then
			emit(ops, path, depth, { V = {} }) -- emptied: one op, not one per item
		end
	else
		emit(ops, path, depth, { V = copy(new) })
	end
end

function Delta.Diff(old, new)
	local ops = {}
	diffTable(old, new, {}, 0, ops)
	return ops
end

function Delta.Apply(root, ops)
	if type(root) ~= "table" or type(ops) ~= "table" then
		return nil, "bad arguments"
	end
	local owned = {} -- tables copied during this Apply, which are safe to change
	local function own(t)
		if owned[t] then
			return t
		end
		local c = table.clone(t)
		owned[c] = true
		return c
	end
	local newRoot = own(root)
	local changed = {}
	for _, op in ipairs(ops) do
		local path = type(op) == "table" and op.P
		if type(path) ~= "table" or #path == 0 then
			return nil, "bad op"
		end
		local last = #path
		-- Walk to the table that holds the target, copying on the way down.
		local node = newRoot
		for i = 1, last - 1 do
			local child = node[path[i]]
			if type(child) ~= "table" then
				return nil, "missing " .. tostring(path[i])
			end
			child = own(child)
			node[path[i]] = child
			node = child
		end
		local key = path[last]
		if op.S ~= nil then
			local list = node[key]
			if type(list) ~= "table" or type(op.S) ~= "number" or op.S < 1 or op.S > #list then
				return nil, "bad shift"
			end
			local shifted = table.move(list, op.S + 1, #list, 1, {})
			owned[shifted] = true
			node[key] = shifted
		elseif op.X then
			node[key] = nil
		else
			node[key] = op.V
		end
		changed[path[1]] = true
		if last >= 2 then
			changed[tostring(path[1]) .. "." .. tostring(path[2])] = true
		end
	end
	return newRoot, changed
end

return Delta
