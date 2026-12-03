--[[
	TableUtil  (ReplicatedStorage.Shared.Util.TableUtil)
	Pure helpers for working with plain data tables.
]]

local TableUtil = {}

-- Deep-copies plain data. Metatables are not copied (data tables never use them).
function TableUtil.DeepCopy<T>(value: T): T
	if type(value) ~= "table" then
		return value
	end
	local copy = {}
	for k, v in pairs(value :: any) do
		copy[TableUtil.DeepCopy(k)] = TableUtil.DeepCopy(v)
	end
	return (copy :: any) :: T
end

--[[
	Fills keys that exist in `template` but are missing (nil) in `target`.
	Existing values are never overwritten. Recurses into nested dictionaries
	only when both sides are tables. Returns `target` for chaining.
	Array-like template entries are NOT merged element-by-element (an empty
	template array means "starts empty", not "must contain these").
]]
function TableUtil.Reconcile(target: { [any]: any }, template: { [any]: any })
	for k, templateValue in pairs(template) do
		local current = target[k]
		if current == nil then
			target[k] = TableUtil.DeepCopy(templateValue)
		elseif type(current) == "table" and type(templateValue) == "table" and not TableUtil.IsArray(templateValue) then
			TableUtil.Reconcile(current, templateValue)
		end
	end
	return target
end

-- True for {} and for tables whose keys are exactly 1..n.
function TableUtil.IsArray(t: { [any]: any }): boolean
	local count = 0
	for _ in pairs(t) do
		count += 1
	end
	return count == #t
end

function TableUtil.Count(t: { [any]: any }): number
	local n = 0
	for _ in pairs(t) do
		n += 1
	end
	return n
end

-- Keeps only the last `max` entries of an array, in place.
function TableUtil.TrimArray(t: { any }, max: number)
	local excess = #t - max
	if excess > 0 then
		table.move(t, excess + 1, #t, 1)
		for i = #t, #t - excess + 1, -1 do
			t[i] = nil
		end
	end
	return t
end

--[[
	Checks that a value can be stored in a DataStore: only strings, numbers
	(finite), booleans and tables with either all-string keys or array keys.
	Returns ok, problemPath.
]]
function TableUtil.IsSerializable(value: any, path: string?): (boolean, string?)
	local here = path or "root"
	local kind = type(value)
	if kind == "number" then
		if value ~= value or value == math.huge or value == -math.huge then
			return false, here .. " (non-finite number)"
		end
		return true
	elseif kind == "string" then
		if utf8.len(value) == nil then
			return false, here .. " (invalid text)"
		end
		return true
	elseif kind == "boolean" or kind == "nil" then
		return true
	elseif kind ~= "table" then
		return false, here .. " (" .. kind .. ")"
	end

	if getmetatable(value) ~= nil then
		return false, here .. " (has metatable)"
	end

	local isArray = TableUtil.IsArray(value)
	for k, v in pairs(value) do
		if not isArray and type(k) ~= "string" then
			return false, here .. " (mixed/non-string key " .. tostring(k) .. ")"
		end
		local ok, problem = TableUtil.IsSerializable(v, here .. "." .. tostring(k))
		if not ok then
			return false, problem
		end
	end
	return true
end

--[[
	Returns a copy of `value` that a DataStore can save, plus a list of what
	had to be fixed (empty when nothing was wrong). Used just before saving
	so one bad value can never stop a player's whole save:
	  • NaN and ±inf become 0
	  • functions, Instances and other userdata are dropped
	  • invalid UTF-8 text has its bad bytes replaced with "?"
	  • dictionaries' non-string keys become strings; holes are closed in arrays
	  • metatables are ignored and reference cycles are cut
]]
function TableUtil.Sanitize(value: any, path: string?, problems: { string }?, seen: { [any]: boolean }?): (any, { string })
	local found = problems or {}
	local visiting = seen or {}
	local here = path or "root"
	local kind = type(value)
	if kind == "number" then
		if value ~= value or value == math.huge or value == -math.huge then
			table.insert(found, here .. " (non-finite number)")
			return 0, found
		end
		return value, found
	elseif kind == "string" then
		if utf8.len(value) == nil then
			table.insert(found, here .. " (invalid text)")
			return (value:gsub("[\128-\255]", "?")), found
		end
		return value, found
	elseif kind == "boolean" or kind == "nil" then
		return value, found
	elseif kind ~= "table" then
		table.insert(found, here .. " (" .. kind .. ")")
		return nil, found
	end
	if visiting[value] then
		table.insert(found, here .. " (cycle)")
		return nil, found
	end
	visiting[value] = true
	local out = {}
	if TableUtil.IsArray(value) then
		for i, v in ipairs(value) do
			local clean = TableUtil.Sanitize(v, here .. "." .. i, found, visiting)
			if clean ~= nil then
				table.insert(out, clean)
			end
		end
	else
		for k, v in pairs(value) do
			local key = k
			if type(k) ~= "string" then
				table.insert(found, here .. " (non-string key " .. tostring(k) .. ")")
				key = tostring(k)
			end
			local clean = TableUtil.Sanitize(v, here .. "." .. tostring(k), found, visiting)
			if clean ~= nil then
				out[key] = clean
			end
		end
	end
	visiting[value] = nil
	return out, found
end

--[[
	Puts the template's default back wherever a saved value has the wrong
	type (text where a number belongs, a number where a table belongs...).
	A template value of `false` means "optional, any type" and is skipped.
	Recurses into nested dictionaries. Returns the list of repaired paths.
]]
function TableUtil.RepairTypes(target: { [any]: any }, template: { [any]: any }, path: string?, repaired: { string }?): { string }
	local fixed = repaired or {}
	local here = path or "root"
	for k, templateValue in pairs(template) do
		local current = target[k]
		local at = here .. "." .. tostring(k)
		if current ~= nil and templateValue ~= false and type(current) ~= type(templateValue) then
			target[k] = TableUtil.DeepCopy(templateValue)
			table.insert(fixed, at)
		elseif type(current) == "table" and type(templateValue) == "table" and not TableUtil.IsArray(templateValue) then
			TableUtil.RepairTypes(current, templateValue, at, fixed)
		end
	end
	return fixed
end

--[[
	Checkpoint / Rollback: undo every change made to a table tree, in place.
	A checkpoint remembers the contents of every table reachable from `root`.
	Rollback puts those contents back into the SAME table objects, so code
	holding a reference to any of them still sees the right values; tables
	added after the checkpoint are simply dropped.
]]
function TableUtil.Checkpoint(root: { [any]: any }): { [any]: any }
	local saved = {}
	local stack, n = { root }, 1
	while n > 0 do
		local t = stack[n]
		stack[n] = nil
		n -= 1
		if not saved[t] then
			saved[t] = table.clone(t)
			for _, v in next, t do
				if type(v) == "table" and not saved[v] then
					n += 1
					stack[n] = v
				end
			end
		end
	end
	return saved
end

function TableUtil.Rollback(checkpoint: { [any]: any })
	for t, contents in pairs(checkpoint) do
		table.clear(t)
		for k, v in next, contents do
			t[k] = v
		end
	end
end

return TableUtil
