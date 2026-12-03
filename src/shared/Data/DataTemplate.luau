--[[
	DataTemplate  (ReplicatedStorage.Shared.Data.DataTemplate)
	The saved-data schema, new-life factory and version migrations.

	Shape of a saved profile (all keys are strings so it is DataStore-safe):

	Profile
	├─ Version            schema version, see DataTemplate.CurrentVersion
	├─ Coins              meta currency spent in the shop (persists across lives)
	├─ ActiveSlot         "Slot1" | "Slot2" | "Slot3"
	├─ Slots              { Slot1 = Life | false, ... }  (false = empty slot)
	├─ LifeHistory        array of completed-life summaries (capped)
	├─ Inventory          { Owned = { [itemId] = true }, Equipped = { [slot] = itemId } } (Data/Catalog)
	├─ Passes             game pass ownership (from Roblox on every join)
	├─ PassesUnverified   in-game pass purchases Roblox hasn't confirmed yet
	├─ Achievements       { [achievementId] = unlockUnixTime }
	├─ Collectibles       { [collectibleId] = true }
	├─ Daily              login streak / daily reward state
	├─ Challenges         daily + weekly challenge progress
	├─ Lifetime           totals across every life (for profiles + leaderboards)
	├─ Settings           client preferences (validated on the server)
	├─ Privacy            what others may see, and who may send you requests
	├─ Tutorial           onboarding progress
	├─ BadgesAwarded      Roblox badges already awarded
	├─ Cooldowns          per-player cooldowns that must survive server hops
	├─ TradeLog           recent cosmetic trades (for support)
	├─ PendingTrades      trades saved but not finished yet (TradeService
	│                     finishes or cancels them on the next join)
	├─ ProcessedTrades    recent trade ids (a trade is applied at most once)
	└─ ProcessedReceipts  recent developer-product receipt ids (duplicate guard)
]]

local Config = require(script.Parent.Parent.Config)
local StatDefinitions = require(script.Parent.StatDefinitions)
local TableUtil = require(script.Parent.Parent.Util.TableUtil)
local StatMath = require(script.Parent.Parent.Util.StatMath)
local People = require(script.Parent.Parent.Util.People)

local DataTemplate = {}

DataTemplate.CurrentVersion = 2

DataTemplate.SlotIds = {}
for i = 1, Config.SaveSlotCount do
	table.insert(DataTemplate.SlotIds, "Slot" .. i)
end

DataTemplate.DefaultSettings = {
	MusicVolume = 0.5, -- 0..1
	SfxVolume = 0.7, -- 0..1
	Graphics = "Auto", -- "Auto" | "Low" | "High"
	UIScale = 1, -- 0.75..1.25
	CameraSensitivity = 1, -- 0.2..2
	Notifications = true,
	ReduceAnimations = false,
}

DataTemplate.DefaultPrivacy = {
	ShareStats = "Friends", -- "Everyone" | "Friends" | "Nobody"
	ShareReveals = "Friends",
	ShareHistory = "Friends",
	Requests = "Everyone", -- who may send you trade requests and circle invites
}

local profileTemplate = {
	Version = DataTemplate.CurrentVersion,
	Coins = Config.StartingCoins,
	ActiveSlot = "Slot1",
	Slots = {},
	LifeHistory = {},
	Inventory = { Owned = {}, Equipped = {} }, -- cosmetics: Owned[itemId] = true, Equipped[slot] = itemId
	Passes = {}, -- game pass ownership { VIP = true, CoinBooster = true }, from Roblox on every join
	PassesUnverified = {}, -- passes bought in this session that Roblox hasn't confirmed yet (re-checked on join)
	Achievements = {}, -- { [achievementId] = unlock time } (Data/Achievements)
	BadgesAwarded = {}, -- { [badgeId] = true } Roblox badges already given (Data/Badges)
	Collectibles = {}, -- { [starId] = true } Memory Stars found in Lifeville
	Daily = { LastClaimDay = 0, Streak = 0, BestStreak = 0 },
	Challenges = { DailyDay = 0, Daily = {}, WeeklyWeek = 0, Weekly = {} },
	Lifetime = {
		LivesStarted = 0,
		LivesCompleted = 0,
		DecisionsMade = 0,
		CoinsEarned = 0,
		CoinsBought = 0,
		CoinsSpent = 0,
		HighestNetWorth = 0,
		RareEventsSeen = 0,
		FirstJoin = 0,
		-- Phase 9 (achievements, challenges, profiles, leaderboards)
		PlayCoins = 0, -- coins earned by playing (stages, lives, events), for challenges
		StagesCompleted = 0,
		TwistsSeen = 0,
		TopCareerLevel = 0,
		InvestActions = 0,
		LoansRepaid = 0,
		WorldActions = 0,
		ShiftsWorked = 0,
		Wishes = 0,
		Trips = 0,
		CirclesJoined = 0,
		GroupDecisions = 0,
		CityEvents = 0,
		TradesCompleted = 0,
		ChallengesCompleted = 0,
		DailyClaims = 0,
		Rebirths = 0,
		CareersHeld = {}, -- { [careerId] = true }
		AssetsOwned = {}, -- { [assetId] = true } homes and cars owned in any life
		EndingsSeen = {}, -- { [endingId] = true }
		NPCsTalked = {}, -- { [npcId] = true }
		DistrictsVisited = {}, -- { [districtId] = true }
	},
	Cooldowns = { GroupEvent = 0 }, -- os.time() of the last group event you took part in
	TradeLog = {}, -- recent trades { Id, With, Gave, Got, Time } (capped)
	PendingTrades = {}, -- { [tradeId] = { With, WithName, Gives, Gets, Time } } see TradeService
	ProcessedTrades = {}, -- recent trade ids (a trade is applied at most once)
	Settings = DataTemplate.DefaultSettings,
	Privacy = DataTemplate.DefaultPrivacy,
	Tutorial = { Completed = false, Step = 0 },
	ProcessedReceipts = {},
}
for _, slotId in ipairs(DataTemplate.SlotIds) do
	profileTemplate.Slots[slotId] = false
end

function DataTemplate.NewProfile()
	local profile = TableUtil.DeepCopy(profileTemplate)
	profile.Lifetime.FirstJoin = os.time()
	return profile
end

--[[
	A single life. Lives inside Profile.Slots[slotId].
	`Seed` drives this life's random events so results are reproducible for
	debugging; the server owns it and never trusts a client-supplied seed.
]]
function DataTemplate.NewLife(name: string, seed: number)
	local stats = {}
	for _, statName in ipairs(StatDefinitions.Order) do
		stats[statName] = Config.StatStart
	end
	-- Wealth is always derived from net worth (see StatMath.WealthFromNetWorth).
	stats.Wealth = StatMath.WealthFromNetWorth(Config.StartingMoney)

	local life = {
		Name = name,
		Seed = seed,
		StartedAt = os.time(),
		Age = 5,
		Stage = 1,
		ScenarioIndex = 0, -- scenarios completed in the current stage
		Stats = stats,
		Money = Config.StartingMoney,
		Assets = {}, -- { [assetId] = true } houses, cars bought in-life
		Career = { Id = "None", Level = 0, YearsInRole = 0 },
		PeakSalary = 0, -- highest yearly salary reached (sets the retirement pension)
		PeakCareerLevel = 0, -- highest career level ever reached (1–5)
		BestCareer = false, -- { Id, Level } best career ever held
		HistoryId = false, -- LifeHistory id once this life is completed
		Education = "None",
		Relationships = { Partner = false, Married = false, Children = 0, Friends = 0 },
		Traits = {}, -- { [traitId] = strength } personality built from choices
		Flags = {}, -- { [flagId] = true } story branches unlocked by decisions
		Decisions = {}, -- array of { Scenario, Choice, Age, Stage }
		Story = {}, -- array of short story lines for Life History
		Events = {}, -- array of random-event ids that happened
		Seen = {}, -- { [scenarioId] = true } scenarios already played this life
		Reveals = {}, -- array of Life Reveal snapshots per stage
		CurrentScenario = false, -- the scenario the server is waiting on, or false
		Completed = false,
		-- Phase 4: people, lifestyle and finances
		People = {}, -- array of Person (see Shared/Util/People)
		NextPersonId = 1,
		Focus = "Balanced", -- lifestyle focus (see Shared/Data/Lifestyle)
		Investments = 0, -- invested money (grows/shrinks with the market each year)
		Loans = {}, -- array of { Kind = "Student"|"Mortgage", Balance, Rate, Payment }
		ActionTurn = -1, -- decision count when ActionsUsed was last reset
		ActionsUsed = 0, -- People/Finance actions used since the last decision
		Shared = {}, -- moments shared with other players: { Title, Icon, With = {names}, Age } (capped)
	}
	-- Everyone starts with two parents.
	local rng = Random.new(seed % 2147483646 + 1)
	People.Add(life, "Parent", rng)
	People.Add(life, "Parent", rng)
	return life
end

--[[
	Migrations: Migrations[n] upgrades a profile from version n to n + 1.
	Add a new function whenever CurrentVersion is bumped; never edit old ones.
]]
DataTemplate.Migrations = {
	-- v1 → v2: lives gained named People, Focus, Investments and Loans.
	-- Build People from the old counters so existing partners/children keep existing.
	[1] = function(profile)
		for _, life in pairs(profile.Slots or {}) do
			if type(life) == "table" and life.People == nil then
				local rel = life.Relationships or { Partner = false, Married = false, Children = 0, Friends = 0 }
				local counts = { Partner = rel.Partner, Married = rel.Married, Children = rel.Children or 0, Friends = rel.Friends or 0 }
				life.Relationships = rel
				life.People = {}
				life.NextPersonId = 1
				life.Age = life.Age or 30
				life.Name = life.Name or "You"
				local rng = Random.new(((life.Seed or 1) % 2147483646) + 1)
				People.Add(life, "Parent", rng)
				People.Add(life, "Parent", rng)
				if counts.Partner then
					local partner = People.Add(life, "Partner", rng)
					partner.Married = counts.Married == true
				end
				for _ = 1, math.min(counts.Children, 12) do
					local child = People.Add(life, "Child", rng)
					child.BornAge = math.max(0, life.Age - 5)
				end
				for _ = 1, math.min(counts.Friends, People.MaxFriends) do
					People.Add(life, "Friend", rng)
				end
				People.Sync(life)
			end
		end
	end,
}

--[[
	Brings any loaded profile up to date:
	  1. run migrations from its version to CurrentVersion
	  2. fill any keys added to the template since it was saved
	  3. repair values of the wrong type (back to their defaults) and make
	     sure Coins is a whole, non-negative number
	Returns the profile (mutated in place), nil, repairedPaths
	or nil + reason if unusable.
]]
function DataTemplate.Upgrade(profile: any)
	if type(profile) ~= "table" then
		return nil, "profile is not a table"
	end
	local version = tonumber(profile.Version) or 1
	if version > DataTemplate.CurrentVersion then
		-- Saved by a newer server build. Refuse rather than corrupt it.
		return nil, ("profile version %d is newer than server version %d"):format(version, DataTemplate.CurrentVersion)
	end
	while version < DataTemplate.CurrentVersion do
		local migrate = DataTemplate.Migrations[version]
		if not migrate then
			return nil, "missing migration for version " .. version
		end
		migrate(profile)
		version += 1
		profile.Version = version
	end
	local repaired = TableUtil.RepairTypes(profile, profileTemplate)
	TableUtil.Reconcile(profile, profileTemplate)
	if profile.Coins < 0 or profile.Coins % 1 ~= 0 then
		table.insert(repaired, "root.Coins (" .. tostring(profile.Coins) .. ")")
		profile.Coins = math.max(0, math.floor(profile.Coins))
	end

	-- Reconcile active lives too, so lives saved before new fields existed keep working.
	local lifeTemplate = DataTemplate.NewLife("", 0)
	for _, slotId in ipairs(DataTemplate.SlotIds) do
		local life = profile.Slots[slotId]
		if type(life) == "table" then
			TableUtil.RepairTypes(life, lifeTemplate, "root.Slots." .. slotId, repaired)
			TableUtil.Reconcile(life, lifeTemplate)
		elseif life ~= false then
			profile.Slots[slotId] = false
		end
	end
	if profile.Slots[profile.ActiveSlot] == nil then
		profile.ActiveSlot = DataTemplate.SlotIds[1]
	end
	return profile, nil, repaired
end

return DataTemplate
