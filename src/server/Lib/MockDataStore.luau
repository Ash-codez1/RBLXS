--[[
	MockDataStore  (ServerScriptService.Server.Lib.MockDataStore)
	In-memory stand-in with the same method signatures as a GlobalDataStore.
	DataService uses it automatically when DataStores are unavailable
	(Studio with "Enable Studio Access to API Services" off, or unit tests).
	Data is lost when the server stops.

	It follows the same rules as real DataStores, so a save that would fail
	on Roblox fails here too:
	  • keys are 1–50 characters
	  • values must be storable: finite numbers, valid UTF-8 text, and tables
	    that are either arrays (1..n with no holes) or dictionaries with
	    string keys; no functions, Instances, Vector3s or metatables
	  • the JSON-encoded value is at most 4,194,304 characters
	  • UpdateAsync runs its transform without yielding between the read and
	    the write, like the real thing; returning nil cancels the write

	For tests: set `Latency` (seconds, or a function(method, key) -> seconds)
	to make calls slow, `Fail` to a function(method, key) -> errorMessage?
	to make calls fail, and `RerunTransforms = true` to run every UpdateAsync
	transform twice (Roblox re-runs a transform when two servers write the
	same key at once, so transforms must give the same answer every time).
]]

local HttpService = game:GetService("HttpService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TableUtil = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Util"):WaitForChild("TableUtil"))

local MockDataStore = {}
MockDataStore.__index = MockDataStore
MockDataStore.MaxValueSize = 4_194_304
MockDataStore.MaxKeyLength = 50

local function deepCopy(v)
	if type(v) ~= "table" then
		return v
	end
	local c = {}
	for k, x in pairs(v) do
		c[k] = deepCopy(x)
	end
	return c
end

function MockDataStore.new()
	return setmetatable({ _data = {}, Latency = 0, Fail = nil, Writes = 0, RerunTransforms = false }, MockDataStore)
end

local function checkValue(value: any)
	local storable, problem = TableUtil.IsSerializable(value)
	if not storable then
		error("104: Cannot store " .. tostring(problem) .. " in data store.", 0)
	end
	local encoded, json = pcall(HttpService.JSONEncode, HttpService, value)
	if encoded and type(json) == "string" and #json > MockDataStore.MaxValueSize then
		error(("105: Serialized value exceeds 4MB limit (%d characters)."):format(#json), 0)
	end
end

function MockDataStore:_begin(method: string, key: any)
	if type(key) ~= "string" or #key == 0 then
		error("101: Key name can't be empty.", 0)
	elseif #key > MockDataStore.MaxKeyLength then
		error("102: Key name exceeds the 50 character limit.", 0)
	end
	local latency = if type(self.Latency) == "function" then self.Latency(method, key) else self.Latency
	if latency and latency > 0 then
		task.wait(latency)
	end
	if self.Fail then
		local message = self.Fail(method, key)
		if message then
			error(message, 0)
		end
	end
end

function MockDataStore:GetAsync(key: string)
	self:_begin("GetAsync", key)
	return deepCopy(self._data[key])
end

function MockDataStore:SetAsync(key: string, value: any)
	self:_begin("SetAsync", key)
	checkValue(value)
	self._data[key] = deepCopy(value)
	self.Writes += 1
end

function MockDataStore:UpdateAsync(key: string, transform: (any) -> any)
	self:_begin("UpdateAsync", key)
	if self.RerunTransforms then
		transform(deepCopy(self._data[key])) -- a run whose result Roblox would throw away
	end
	local result = transform(deepCopy(self._data[key]))
	if result ~= nil then
		checkValue(result)
		self._data[key] = deepCopy(result)
		self.Writes += 1
	end
	return deepCopy(result)
end

function MockDataStore:RemoveAsync(key: string)
	self:_begin("RemoveAsync", key)
	local old = self._data[key]
	self._data[key] = nil
	return old
end

return MockDataStore
