--[[
	Config  (ReplicatedStorage.Shared.Config)
	Game-wide constants shared by server and client.
	Nothing in here is secret: the client can read it, but only the server acts on it.
]]

local Config = {}

Config.GameName = "CHOOSE YOUR LIFE"
Config.Version = "0.11.0"
-- Shown in Help → "Something not working?". Edit to point players to you.
Config.Support = "Found a bug or need help? Message the game's creator on Roblox (their profile is on this game's page) and include the version number below. To report another player, open the Roblox menu (☰ or Esc) and choose Report."

-- ===== Data =====
Config.DataStoreName = "ChooseYourLife_PlayerData_v1"
Config.DataKeyPrefix = "Player_"
Config.TradeStoreName = "ChooseYourLife_Trades_v1" -- one record per trade: Committed or Cancelled (Lib/TradeLedger)
Config.AutosaveInterval = 60 -- seconds between automatic saves (each one also refreshes the session lock)
-- A lock not refreshed for this long is treated as abandoned (its server crashed).
-- Live servers refresh it every autosave, so this only matters after a crash.
Config.SessionLockExpiry = 5 * 60
Config.LockRetryDelay = 5 -- seconds between checks while waiting for another server to finish saving
Config.LoadRetries = 5 -- attempts when DataStores return errors
Config.LoadRetryDelay = 6 -- seconds; multiplied by attempt number
Config.SaveRetries = 4
Config.ReleaseRetries = 8 -- extra attempts (in the background) when a player's final save fails
Config.ReleaseRetryDelay = 20 -- seconds between those attempts
Config.MaxSaveSize = 4_000_000 -- characters; Roblox's limit per key is 4,194,304
Config.MaxLifeHistory = 30 -- completed-life summaries kept per player
Config.MaxStoryEntries = 120 -- story log entries kept in the active life
Config.MaxProcessedReceipts = 50 -- dev-product receipts remembered to block duplicates
Config.SaveSlotCount = 3

-- ===== Stats =====
Config.StatMin = 0
Config.StatMax = 100
Config.StatStart = 50

-- ===== Economy =====
Config.StartingCoins = 100 -- meta currency (shop), persists across lives
Config.StartingMoney = 0 -- in-life money, resets every new life

-- ===== Life simulation =====
Config.EventChance = 0.28 -- chance of a random life event after each decision
Config.TwistChance = 0.22 -- chance of a twist at each stage's Life Reveal

-- ===== Coins (cosmetic currency) earned by playing =====
Config.StageCoins = 15 -- for every completed life stage
-- Daily rewards (DailyService): coins for days 1–7 of a login streak, then the cycle repeats.
Config.DailyRewards = { 20, 30, 40, 50, 60, 80, 150 }
Config.DailyChallengeCount = 3
Config.WeeklyChallengeCount = 3
Config.GroupEventCoins = 5 -- taking part in a group decision
Config.CityEventCoins = 5 -- joining a city event

-- ===== Multiplayer =====
Config.CityEventInterval = 480 -- seconds between server-wide city events (90 in Studio)
Config.CityEventJoinSeconds = 45
Config.CityEventMinPlayers = 2 -- with an active life (1 in Studio, so solo testing works)

-- ===== Networking =====
-- Default token-bucket limits for remotes (requests per second, burst size).
Config.DefaultRateLimit = { Rate = 4, Burst = 8 }

-- ===== Replication =====
Config.ReplicationThrottle = 0.15 -- min seconds between data pushes to a client
Config.FirstCopyFallback = 8 -- push a full copy if the client hasn't asked for one (GetData) by then

-- ===== Credits (shown on the Credits screen; edit freely) =====
Config.Credits = {
	{ Heading = "Created by", Lines = { "The CHOOSE YOUR LIFE team" } },
	{ Heading = "Game design & development", Lines = { "Built in Roblox Studio with Luau" } },
	{ Heading = "Special thanks", Lines = { "Everyone who played, tested and shared their lives with friends" } },
}

-- ===== Loading tips =====
Config.LoadingTips = {
	"Every choice shapes your future. There are no wrong answers, only different lives.",
	"Locked choices hint at hidden paths. Make different decisions to unlock them!",
	"Traits you build as a child make similar choices pay off more later in life.",
	"You have three save slots, so try living three completely different lives.",
	"Some outcomes are risky. Look for the 🎲 on a choice.",
	"Press 🌆 to explore Lifeville: study, work out, eat out or work a shift around town.",
	"More of Lifeville opens as you grow up: Downtown at 13, the university and Career Row at 19.",
	"Your house on Oak Street changes with your life, and with the style you pick in the shop.",
}

return Config
