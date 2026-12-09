# CHOOSE YOUR LIFE — Roblox life-simulation game

> Every choice you make shapes your future.

**▶ Try it:** download [`build/ChooseYourLife.rbxlx`](build/ChooseYourLife.rbxlx), open it in Roblox Studio and press Play. Full instructions (saving, phone/tablet emulation, multiplayer testing, live sync) are in **[TESTING.md](TESTING.md)**.

Built in Luau as a [Rojo](https://rojo.space) project, so every script is a plain file you can sync into Roblox Studio (or create by hand; see §1).

## Build progress

| Phase | System | Status |
|---|---|---|
| 1 | Architecture: bootstrap, networking, saving, stats, settings | ✅ Done |
| 2 | Main menu, HUD, decision UI, settings, responsive layout (PC / mobile / tablet / console) | ✅ Done |
| 3 | All six life stages (85 scenarios), 34 random events, branching, consequences, yearly income & ageing | ✅ Done |
| 4 | People & bonds, People/Lifestyle/Money panels, investments, loans & mortgages, a scenario for every career | ✅ Done |
| 5 | **Life Reveal**: calibrated predictions, twists, stage & final cinematics, ending titles, Life History, comparisons | ✅ Done |
| 6 | **Multiplayer**: Life Circles, invites, group decisions with voting, group Life Reveals, city events, joining friends | ✅ Done |
| 7 | **Shop & monetisation**: Coins, 81 cosmetics, previews, My Items, look shown in-game, Robux coin packs & passes | ✅ Done |
| 8 | **Lifeville, the 3D town**: 9 districts that open as you grow, 55 things to do, 34 townspeople, your own home, day & night, Life Reveal flyovers | ✅ Done |
| 9 | **Extras**: 50 achievements (7 secret) + Roblox badges, daily rewards & streaks, daily/weekly challenges, Memory Stars, rebirth, leaderboards, profiles, safe trading, tutorial, help, notifications inbox | ✅ Done |
| 10 | **Saving & security**: session-locked saves, safe loading and shutdown, all-or-nothing changes, crash-safe trades, safe purchases, anti-exploit checks, request limits, privacy, data deletion | ✅ Done |
| 11 | **Testing & polish**: bug fixes, gamepad & touch fixes, original sound and music, friends' Life Reveals, a criminal path, free time, measured performance work, random-tap, stress, leak and full-session tests, animation polish | ✅ Done |

**387 automated tests pass** (`lune run tests/run.luau`). They include:
- a simulation of 400 random lives from age 5 to 85;
- a full life played through the real UI;
- UI click-throughs on desktop, phone portrait, phone landscape and gamepad;
- two players in one server (Life Circles, group votes, city events);
- the shop and Robux purchases (receipts, passes, failed saves, spoofing attempts);
- the generated town (layout, budgets, every spot and person in place) and walking it as a player: prompts, the server's checks, the map, day and night, doors, traffic, homes and the Life Reveal flyover;
- achievements, badges, daily streaks, challenges, Memory Stars, rebirth, leaderboards, profiles and a two-player trade through the real UI;
- saving: a real playthrough saved and loaded again on another server, session locks between servers, crashed servers, failed and oversized saves, shutdowns, and saves from older and newer versions;
- security: five players at once only ever changing their own data, garbage and other players' ids sent to every remote, request spam, privacy settings, Life Circle and city-event loopholes, trades interrupted at every step (including a server crash just before and just after the commit), and data deletion;
- Phase 11: every fix found in testing; screen layouts on phones, tablets and PC (nothing overlapping or off screen); sound and music on every screen; friends' Life Reveals and what privacy settings hide from them; the criminal path (arrest rates, prison, ways out, endings); free time; performance (what each change sends over the network, screens that skip needless rebuilds, Auto graphics, what Low graphics turns off, and which townspeople animate); random taps on five device shapes; 8 players at once; leak checks; a full session with a rejoin on another server; and animations.

Nothing has been play-tested inside Roblox Studio yet; see §4.

### Testing, polish and new features (Phase 11)

New in Phase 11:
- **🔊 Sound and music:** original sound effects, four music tracks, Lifeville ambience and a busker's song, all made by a script in this project (no samples). They need a one-time upload to Roblox; see §3, "Adding the sound".
- **🔮 Friends' Life Reveals:** when someone in your Life Circle finishes a stage or a whole life, a card asks if you want to watch ("Eve just had a Life Reveal… Watch it?").
  - **Watch** plays their reveal, with their reveal effect from the shop if they have one. For a stage, it shows their most likely futures and any plot twist. For a finished life, it shows their ending title, their career and what came true.
  - **Compare with mine** puts both lives side by side. The comparison now includes **how you each got here**: your biggest choices, strongest traits and achievements.
  - Privacy settings decide what's shared, and circle members count as friends. Stage reveals need *My Life Reveals*, finished lives need *My past lives*, and net worth and happiness need *My life stats*. The server only sends a friend what they're allowed to see.
- **🦹 A criminal path**, the "criminal" from the brief's list of futures:
  - A young adult who fell in with the wrong crowd, or has a rebellious past, can be asked to join a crew. Crime then becomes their career: heists and cons that pay well, with no violence.
  - **Crime rarely ends well.** Every year there is a chance of being caught. It starts at about 5%, rises as you climb the ranks and drops if you're clever. Risky jobs can also go wrong on the spot.
  - Getting caught means prison and a criminal record. You lose your job and 60% of your money, your reputation and happiness drop, and so does every bond.
  - **Ways out:** quit (or try "one last job"), warn the museum, take a second chance as a security expert, or visit schools to help young people avoid your mistakes. The old crew may call again later.
  - There are three new endings, **The Mastermind** (never caught), **The Jailbird** and **The Reformed Rogue**, each with a secret achievement.
  - Choice cards warn "🚓 Risk of arrest", and the Future panel shows your yearly risk of being caught.
- **⏳ Free time:** you usually get 2 actions between decisions.
  - A busy choice leaves you just 1 before the next decision. There are 22 of them, such as studying every day, overtime, a new baby or a world tour.
  - A relaxed choice gives you 3. There are 9, such as a beach day, a holiday or retiring.
  - Career/School focus takes one away (never below 1).
  - Choice cards show "⏳ Less free time" or "🌴 More free time", and the People panel says why.

**⚡ Performance.** Each change below has tests, and the network sizes were measured before and after:
- **Only changes go over the network.** The server used to send your whole save again after every change (everything except Life History, unless that had changed too). It still sends one full copy when you join. After that, it sends only the values that changed, numbered so the client can notice a missing one and ask for a fresh copy. For a long-time player (30 past lives, three save slots in use):

  | What happens | Sent before | Sent now |
  |---|---|---|
  | You make a decision | 20.0 KB | 1.2 KB |
  | You do something in the People panel | 19.7 KB | 0.2 KB |
  | You join (the full copy) | 94.4 KB | 94.4 KB |

  Sizes are measured as JSON, which is close to what Roblox sends. `lune run tests/tools/netsize.luau` measures them.
- **Screens only rebuild when something they show changes.**
  - Searching the shop shows and hides the cards it already has instead of building new ones for every letter typed.
  - Buying something updates the shop once.
  - Open screens ignore changes they don't show. For example, a settings change no longer rebuilds the shop, and a coin change no longer rebuilds Life History or the save slots.
  - Re-applying the same UI scale no longer rebuilds the screen.
- **Auto graphics now decides for each device:**
  1. If you've set Roblox's own graphics quality by hand (Esc → Settings), 1–3 bars means Low and 4 or more means High.
  2. Otherwise touch-only devices (phones and tablets) start on Low and everything else on High.
  3. On High, it watches your first 10 seconds in Lifeville (after 2 seconds to settle). If the game averages fewer than 40 frames a second, it switches to Low once and tells you.

  The setting still says Auto, and Settings shows what Auto chose, for example "Auto · Low". Picking Low or High yourself always wins.
- **Low graphics turns off more:**
  - shadows, post-effects and the light cast by street lamps, as before;
  - the fountain spray and Memory Star sparkles;
  - the lights inside buildings;
  - see-through glass in doors and windows (they become solid colour);
  - the force-field look of locked-area walls;
  - the townspeople's idle movement and gestures (walkers still walk).

  On Low, the sky also moves every 10 seconds instead of every second. At dusk and dawn, on any setting, the lights switch over a few at a time instead of all in one frame.
- **Townspeople are animated by your own device, and only near you.** The server used to play their animations, so every device ran them for all 34 people, all the time, even behind the menus. Now the server plays none. Each device animates only the people within 80 studs of its camera (walkers within 50 on Low), and nobody while a menu covers the town.
- **No screen-sized CanvasGroups.** A CanvasGroup redraws its whole picture whenever anything in it changes, which is costly on phones when it covers the screen. Screens and dialogs are now plain frames, put inside a CanvasGroup only for the fraction of a second they fade.
- **Smaller savings:**
  - Signs and labels in town are only drawn within 160 studs.
  - The sea is no longer filled underneath the island.
  - The leaderboard name and score caches are capped at 2,000 entries each.

Fixed and polished (each fix has a test that fails on the old behaviour):
- **Gamepad:**
  - Every screen and panel selects one of its own controls.
  - The selection survives rebuilds and goes back to the button that opened a panel when it closes.
  - Reveals keep the selection on Skip, Y answers city-event cards, and B leaves Lifeville.
- **Touch:**
  - The tutorial tip in Lifeville stays clear of the thumbstick and jump button.
  - Upright phones show the occupation line in the HUD.
  - Small phones with a bigger UI scale still fit every HUD button.
- **Multiplayer:**
  - Quick taps in a trade offer every item tapped, even with network lag.
  - A stage reveal that arrives during a Group Life Reveal plays afterwards.
  - Life Circle cooldown timers and group vote rollback are fixed.
- **Everything else:**
  - Lifeville walkers keep walking past Roblox's 8-second `MoveTo` limit.
  - Replaying the tutorial works when the server replies slowly.
  - The final Life Reveal shows how happy the life was.
  - Settings changed before the saved copy arrives are no longer reset.
  - The menu coin badge, the shop's Get Coins button, the reveal flyover and Life History replays are fixed.
  - On a phone held sideways, the main menu's title and life card used to fill the screen, so Play and every other menu button started below it. Short screens now get a smaller title, with the life card below the buttons.
  - A player who left during a Life Circle vote was kept in memory by the vote (and its timer) until the server closed. Leaving now removes them from the vote at once.

**🎞️ Animation polish:**
- Money in the HUD and stat values count up or down to their new value instead of jumping, and always end on the right number.
- With **Settings → Reduce animations** on, nothing on screen is tweened at all: a test plays decisions, opens panels and changes screens and checks that no animation starts.

New testing tools:
- A GUI layout engine (`tests/gui_layout.luau`) checks that nothing overlaps or runs off the screen on phones, tablets and PC.
- The tests can add network lag between client and server, and `Destroy` and `MoveTo` behave as they do in Roblox.
- The new tests for friends' reveals, crime and free time were checked by breaking the code on purpose in 20 different ways (mutation testing). Each broken version made at least one test fail.
- The performance tests were checked the same way, with 42 broken versions. 41 made a test fail. The last one turned out to behave exactly like the real code, so no test could tell them apart.
- **Random taps** (`monkey_spec`): on an upright phone, a sideways phone, a tablet, a laptop and a console, the real client is tapped 120 times at random. Each tap lands on a button a player could really press at that moment (showing and on top), sometimes text is typed into a box, and the waits are random so taps land mid-animation. It checks that there are no errors, that exactly one screen shows at a time, and that there's always something to press. Afterwards the game's own buttons must lead back to the menu, and play must go on.
- **8 players at once** (`stress_spec`): four tap through the UI and four call the server directly, all at once for 14 seconds, buying, equipping, trading, inviting and deciding. Afterwards no item has been duplicated or lost, equipped items are owned, stats are in range, every circle is consistent, each client's copy matches the server, and everyone's save is written and unlocked when they leave.
- **Leak checks** (`leak_spec`): visiting every screen, panel and setting again and again, making decisions, and players joining and leaving, must not pile up event handlers, running threads or GUI objects. Players who have left must be forgotten. This found the Life Circle vote leak above.
- **A full session, then a rejoin** (`session_spec`): one player goes through the tutorial, a life, the daily reward, the Shop, settings, the town, people, a leaderboard, a Life Circle and a trade, then leaves and joins a second server. Their data must be identical, the new client must show it (Play as…, coins, the traded item, settings, no tutorial again), and the life must carry on from the same decision.

### Saving and security (Phase 10)

Everything is decided and stored on the server. The client only sends requests ("I pick choice 2"), and the server checks each one against the saved data before anything changes.

**What's saved:** one profile per player (`Shared › Data › DataTemplate`):
- every life in its save slot: age, stage, statistics, money, decisions, story, people and Life Reveal history;
- previous lives (Life History);
- Coins, items, purchases, achievements, challenges, Memory Stars, settings and privacy.

A test plays a real life, leaves, and checks that rejoining on another server brings back exactly the same data.

**Loading and saving safely**
- **One server at a time.** Loading takes a *session lock*, so two servers can never both change a player's data (the usual way items get duplicated).
  - Each visit is its own session. Even rejoining the same server waits for the last visit's final save.
  - A server that has lost its lock can't overwrite newer data.
  - The lock of a server that crashed is taken over after 5 minutes.
- **Never play on blank data.** If a save can't be loaded, the player is told why and asked to rejoin, rather than starting from nothing.
  - A save made by a newer version of the game is left untouched.
  - Unreadable data is kept aside in the record, and the player starts fresh.
  - Values of the wrong type are repaired, with a warning.
  - If updating an old save fails, the save is left unchanged and its lock is given back at once.
- **Saving** happens every minute, when you leave, and for everyone at once when a server shuts down. The shutdown save fits in Roblox's 30 seconds and includes players who were still loading.
  - A failed final save keeps retrying in the background.
  - Anything a DataStore can't store is fixed rather than failing the whole save.
  - An oversized save trims the oldest Life History.
- **All or nothing.** If anything goes wrong half-way through a change (a reward, a decision, a trade), every part of it is undone. A save never holds half a reward.

**Robux purchases**
- **Coin packs:** each receipt is granted once. Roblox is only told "granted" after the Coins are saved. A purchase that arrives as you leave is granted on your next visit (Roblox asks again).
- **Passes** are checked with Roblox on every join. A pass bought during a visit applies straight away. It's checked again on your next join, because Roblox's ownership check can stay out of date for the rest of the visit where it was bought.
- No remote can grant Coins, passes or items.

**Trades can't half-happen.** A trade finishes in three steps, so both players end up agreeing even if a server crashes at any moment:
1. Both saves record the trade as pending (nothing moves yet), and both are saved.
2. One record in the trade ledger (its own DataStore) marks it committed. That is the moment it happens.
3. Both inventories change, and the trade id is kept so it can never apply twice.

What happens when something fails:
- If a save fails in step 1, nothing is exchanged.
- If the server stops after step 1, the ledger is checked the next time each player joins. A committed trade is finished for them; anything else is cancelled, and the ledger then refuses a late commit.
- If the ledger can't be reached, the trade waits safely and finishes in the background.
- While a trade is saving, it can't be changed or cancelled.

**Exploit protection**
- **Remotes:** every remote has a rate limit and validates every argument. Tests call all of them with garbage (wrong types, NaN, huge text, other players' ids and objects) and check that nothing breaks or changes.
- **Rewards that depend on where you stand** (Memory Stars, world actions, talking to people, visiting districts) check three things:
  - you're close enough;
  - the district is open for your life;
  - you could have walked there since your last one (teleporting doesn't count).
- **Group events:**
  - The cooldown belongs to each player and is saved, so leaving and re-forming a circle doesn't skip it.
  - Only the players asked to vote are affected. Switching to another life during the vote leaves you out.
  - City events re-check the life they're about to change.
- **Request spam:** after you decline (or ignore) an invite or trade request, that player has to wait before asking you again: 20 seconds, then twice as long each time, up to 10 minutes. At most 3 of each can be waiting for you at once.
- **Names:** names with `<` or `>` are refused, because they could add formatting on other players' screens. Every name is also filtered by Roblox.

**Privacy (Settings → Privacy)**
- **My life stats:** who sees your current life. With **Nobody**:
  - circle friends see "Keeps their life private";
  - you appear in their lives under your display name;
  - you're left off the leaderboards;
  - your house on Oak Street doesn't show your life.
- **My Life Reveals** and **My past lives:** who sees your predicted futures and your past lives.
- **Who can send me requests → Trade requests and circle invites** (new): Everyone, Friends (Roblox friends and your Life Circle) or Nobody.
- Your data is only ever sent to you. Other players get only what your settings allow.

**Leaderboards:** opening a board never writes anything. Each top list is read from Roblox at most once every 2 minutes, however many players look. Your own row always shows your live score.

**Data deletion requests.** If Roblox sends you a "Right to be forgotten" request, open the published place with API access on (TESTING.md) and run this in the Studio command bar, using the user id from the request:

```lua
require(game.ServerScriptService.Server.Lib.DataErasure).Erase(123456789)
```

It removes their save and their leaderboard entries. The trade ledger never stores who traded.

### Achievements, rewards, leaderboards and trading (Phase 9)

- **🏆 Achievements** (main menu): 53 achievements in 9 categories.
  - They cover lives, careers, family, wealth, the Life Reveal, Lifeville, friends and collecting. Each shows a progress bar and pays Coins once.
  - **10 are secret:** they show "???" and a hint until you unlock them (for example, a wish at the fountain at night).
  - Progress comes from what you actually do, recorded on the server. **Roblox badges** are optional: paste badge ids into `Shared › Data › Badges` (see §3).
- **🎁 Daily rewards and login streaks:**
  - Claim once per day (UTC, from the server clock) for 20 → 150 Coins over a 7-day cycle.
  - Miss a day and the streak starts again. Your best streak is kept.
- **🎯 Daily and weekly challenges:**
  - 3 new ones each day and 3 each week, the same for everyone. For example: "Make 5 decisions" or "Do 20 things around Lifeville".
  - If you can't do one any more (say, "visit a district you've never been to" when you've been everywhere), you get the next one instead.
  - Only progress made after a challenge starts counts. The Coins arrive automatically when you finish.
- **⭐ Memory Stars:** 20 collectibles hidden around Lifeville, one of them secret. The server checks you're next to a star before it counts. Hints are in Achievements → Memory Stars.
- **🌟 Rebirth (Legacy perks):**
  - Every completed life raises your Legacy level and unlocks perks, such as +5 Intelligence, +5 Health or $500 in savings.
  - When starting a new life you can be reborn with one. Perks are earned by playing only, and the server checks you've unlocked the one you pick.
- **📈 Leaderboards:**
  - Five boards: lives lived, richest life, achievements, best login streak and Memory Stars.
  - Each shows **Global** (OrderedDataStores) or **Friends** (your Roblox friends) rankings.
  - A **Hall of Fame** board stands in Lifeville Plaza, and lives and trophies appear in the Roblox player list.
  - Players whose privacy is set to Nobody are left off all of them.
- **👤 Profiles and statistics:**
  - Your profile, or anyone's in the server: look, title, Legacy level, achievements, stars, and lifetime stats (decisions, richest life, endings collected, careers, shifts, trades...).
  - Other players see only what your privacy settings allow.
- **🔄 Trading** cosmetic items between players in the same server, from Play With Friends or a profile:
  - Only items bought with Coins can be traded. VIP items, Coins and anything bought with Robux can't.
  - Pressing Ready locks in exactly the offer you see. Any change un-readies both players, and a 3-second countdown gives time to cancel.
  - The server re-checks everything and finishes the trade so it happens completely or not at all, even if a server crashes (see Phase 10). Both players' trade logs keep a record.
- **🎓 Tutorial:** six short tips that appear at the right moments (first visit, first decision, first outcome, actions, exploring, first Life Reveal). You can skip it, and replay it from Help.
- **❓ Help and support:**
  - Answers to the common questions, built from the real game data (stats, unlock ages, action counts).
  - How to report a player or a bug, and the game version.
- **🔔 Notifications inbox:** everything announced this visit (achievements, challenges, rewards, invites, trades), with an unread count on the menu.

### Lifeville: the 3D town (Phase 8)

![Lifeville from above](docs/lifeville-map.png)

*The real generated layout, drawn from above by the test tools (`tests/tools/worldmap.luau` + `render_map.py`).*

- **🌆 Explore** from the HUD (its first button) or the main menu. The menus fade away and you walk round Lifeville with your character. **📝 Next decision** takes you back to the cards.
- **An island town of 9 districts, built by code when the server starts** (about 2,400 parts including people and houses):
  - **Lifeville Plaza:** the spawn, the wishing fountain, the **Hall of Lives** (a pedestal for each save slot) and the town map.
  - **Maple School:** classroom, library, staff room, playground and sports field.
  - **Willow Park:** running track, duck pond, swings, outdoor gym, Willow Arena and the Sunset Club.
  - **Oak Street:** player homes and the apartments.
  - **St. Hope Hospital:** reception, wards, ambulance bay and helipad.
  - **Downtown:** Lifeville Tower offices, the bank, the café, The Golden Fork, the boutique, and the cinema and arcade.
  - **Harbour & Hilltop:** the beach, the pier, boats, the lighthouse and Hilltop Mansion.
  - **Lifeville University:** lecture hall, campus library, evening classes and the student union.
  - **Career Row:** the police station, Starlight Studios & Theatre, the science lab, the courthouse, the workshop and the town hall.
- **The town grows with you:**
  - Downtown and the harbour open at 13, the university and Career Row at 19, and the Sunset Club at 61.
  - Until then a shimmering wall with a sign says when each one opens. The wall is only on your screen, and the server checks as well.
- **Buildings you can walk into**, with sliding doors, furnished rooms, and chairs and benches you can sit on.
- **55 things to do** (press **E**, tap, or press **X** on a gamepad). Each action uses one of your **actions between decisions** (usually 2; see *Free time* in Phase 11), the same allowance as the People panel, so nothing can be farmed:
  - study, read, play football, lectures (if you have a university place), evening classes, runs, workouts, feeding the ducks, family picnics, check-ups, volunteering, eating out, chatting in the café, the arcade, films, shows, open-mic night, fishing, swimming, and a trip abroad (which makes you a Traveller);
  - **work an extra shift** at your own workplace (every career has one except crime) for part of your salary and some Career Success;
  - shortcuts: the boutique opens the shop, the bank opens your money, the Hall of Lives lets you choose a life, and the notice board opens the map.
  - Before anything happens, the server checks where you're standing, your age, job, university place, money and unlocks.
- **28 townspeople to talk to**, plus 6 who walk round town. They include the mayor, teachers, a professor, a doctor and nurse, a waiter, a stylist, a judge and a harbour master.
  - What they say depends on your age and career.
  - They can do things with you (help you study, sell you an ice cream, book your trip), open screens, or show you the way.
- **Your home on Oak Street:**
  - Every player gets a plot (8 per server).
  - The house matches your life: the family home as a child, then your own place, a family house or a mansion. Your shop house style, car and pet show up too.
  - "Rest at home" and family dinners only work in your own house.
- **🗺️ Town map:** what's open for you, where you are, and waypoints with a golden guide line.
- **Day and night:**
  - A full day lasts 12 minutes and is the same for everyone in the server (it runs from the server clock).
  - Lamps and windows light up at night.
  - Cars drive the roads, doors slide open, and each district has its own background sound once you add sound ids.
- **Life Reveal flyover:** after the cinematic preview, the camera glides over the real place in Lifeville that matches your likely future: Hilltop Mansion, Lifeville Tower, Starlight Studios, the duck pond and so on.
- **Performance:** everything is anchored, small props don't cast shadows, and streaming is off because the town is small. On Low graphics (automatic on phones), lamps glow without casting light and there are fewer cars.

### Playing with friends (Phase 6)

Every player always has their **own independent life**. Multiplayer adds things to do *together* without ever letting someone else write to your life.

- **🤝 Life Circles** (Play With Friends, or 🤝 in the HUD): invite players in your server (invites expire after 45 s), up to 4 per circle.
  - The leader can remove members, and leadership passes on if the leader leaves; a circle of one dissolves.
  - You can **invite Roblox friends** with the Roblox invite prompt, and **join friends playing in other servers** (teleport).
- **🎲 Group decisions:** the server picks a scenario everyone qualifies for, from 15 group scenarios (start a business together, holiday, band, sleepover, escape room…).
  - Choices someone can't afford are locked for the group.
  - Everyone votes, with a live tally and a 40 s timer. The majority decides; ties and no-shows are settled fairly at random.
  - Chance outcomes are rolled **once for the group** (shared fate). The effects are applied to **each member's own life**, with their own stats, traits and money.
  - Group decisions don't use up a turn or age anyone.
  - Your friends' characters join your People list, and the shared moment shows up in your Final Reveal.
- **🔮 Group Life Reveal:** everyone watches each member's predicted futures, then a **"most likely to…"** board. Privacy settings still apply, and circle members count as friends.
- **📣 Friends' reveals** (Phase 11): when a circle member finishes a stage or a life, you can watch their reveal and compare it with yours.
- **⚖️ Compare:** side-by-side futures, stats, net worth and **homes & cars** with anyone whose privacy allows it.
- **🎪 City events:** every 8 minutes the whole server is invited to something (festival, marathon, free concert, market frenzy…). Join or skip; joiners share one city-wide outcome, applied to their own lives.

### Shop, Coins and fair monetisation (Phase 7)

Everything you can buy is **cosmetic**. Nothing changes your choices, stats, money or outcomes, so there's no pay-to-win.

- **🪙 Coins** are earned by playing, and they carry over between lives:
  - +15 for each finished life stage;
  - a payout for each completed life (40 + your overall life score + 5 per future that came true + an ending bonus);
  - +5 for taking part in a group decision or city event.
- **🛍️ Shop** (main menu) has 81 items in 10 categories: clothing, hairstyles, accessories, houses, apartments, cars, pets, furniture, lifestyle (titles, name colours, menu themes) and effects (Life Reveal effects, character auras).
  - Search and category tabs; cards show the rarity, price or Owned/Equipped.
  - Each item **previews on your look** before you buy, and every purchase asks for confirmation.
- **🎒 My Items** (main menu) shows what's equipped in every slot (Change or Remove) and everything you own.
- **Where your look shows up:**
  - **Menu card and HUD:** your face, outfit, accessory and pet, plus your name colour and title.
  - **Your character:** a name tag with your title and name colour, which every player sees, and an aura if you've equipped one.
  - **Other players' screens:** Life Circles, Compare and Group Reveals.
  - **Your Life Reveal:** your home, car and pet appear in your future scenes, and an equipped Reveal effect rains down.
  - **Menus:** an equipped theme recolours the background.
- **Robux (optional, through Roblox's own purchase prompts):**
  - **Coin packs** (developer products): 500, 1,500 or 4,000 Coins.
  - **⭐ VIP** (game pass): 6 exclusive cosmetics for free.
  - **🪙 2× Coins** (game pass): doubles the Coins you earn by playing. Bought Coins are never doubled.
  - Prices are read from Roblox. Until you paste your own ids into `Shared/Data/Monetisation` (see §3), no Robux buttons appear at all.
- **Security:**
  - The server checks every shop purchase: the item exists, you have enough Coins, you don't already own it, and VIP items need VIP. You can only equip items you own, and on load anything unknown or not owned is removed from your loadout.
  - Coin packs are granted in `ProcessReceipt`, at most once per receipt. Roblox is told the purchase succeeded only after your profile has saved; otherwise Roblox retries.
  - Game passes are checked with Roblox every time you join. A pass bought mid-game works straight away. Roblox caches ownership, so it can still report a new pass as "not owned" until you rejoin. The pass is then re-checked on your next join, and removed if Roblox says you don't own it.
  - No remote can grant Coins or passes.

### LIFE REVEAL (Phase 5): the signature feature

**Predictions you can trust.** `Shared/Util/Futures` estimates 11 possible futures: Millionaire, Top of your field, Happy family, Famous, Brilliant mind, Long healthy life, Widely respected, Truly happy, Adventurer, plus two risks (Hard times, Lonely).
- The estimates come from the life's actual state: stats and their trend, money, investments, property, debt, career, level, education, partner, children, bonds, traits, flags, lifestyle focus and age.
- Raw model scores are calibrated (Platt scaling) on simulated lives, then checked on a separate set of lives the fit never saw.
- The test suite proves that from Young Adulthood onward, every common future's predictions beat "just guess the average" and are within 10 points of reality. Odds sharpen as life goes on and change with every decision.
- Re-fit after big balance changes:

```bash
lune run tests/tools/calibrate.luau --fit 800
```

- Report on held-out lives:

```bash
lune run tests/tools/calibrate.luau 600 555
```

**Stage reveals.** At the end of each of the first five stages a cinematic plays:
1. Title with light rays.
2. Who you became.
3. Your possible futures, as counting bars with ▲▼ trend arrows versus the last reveal.
4. A typewriter prediction, such as *"Your decisions suggest you could become a millionaire."*, *"Your financial decisions could put your future at risk."* or *"Your future is uncertain. One major decision could change everything."*
5. An animated preview of the most likely future (11 scenes, e.g. a mansion and sports car for Luxury, a stage with camera flashes for Fame, rain for Hard times… "but it's not too late"), with a slow camera push-in.
6. *"The future is never decided."*

Tap to speed up, Skip to jump ahead, and Reduce animations is respected.

**Twists.** At 22% of reveals something unexpected really happens (`Content/Twists`, 16 twists):
- If one future looks very likely, a **setback** works against it: a crash, a scandal, an illness, a heartbreak.
- If a risk looks likely, a **rescue** helps: a secret inheritance, a new circle of friends.
- Otherwise, a **surprise**: a child prodigy, the big idea, a long-lost sibling.

The reveal shows the odds before and after; on average, setbacks cut the top future's odds by about 28 points.

**Final reveal & ending titles.** At 85, the final reveal covers:
- the choices that shaped you (the most consequential decisions, measured when you made them);
- the people in your life, a net worth count-up, and your career and education;
- achievements, greatest moments and biggest regrets;
- what was predicted vs. what came true;
- your **ending title**, chosen from 27 by what actually happened (The Space Explorer, The Billionaire, The Mastermind, The Family Legend, The Celebrity, The Comeback Kid, The Reformed Rogue, The Unknown Legend, The Unlucky One, The Quiet Life…), plus coins.

It ends by asking *"What if you had chosen differently?"*, with **Live Again**, **Life History** and **Main Menu** buttons.

**Life History** (menu → 📜). Your last 30 lives, each with a full detail view: replay its final reveal, or **compare two lives side by side**. Completed save slots offer "View Final Reveal".

**🔮 Future panel.** Live odds for every future, how your predictions changed at each reveal, and **compare with players in this server**. Comparisons respect privacy settings: *Everyone / Friends / Nobody* for reveals, exact stats and past lives, using Roblox friendships. Group reveals for Life Circles are described under *Playing with friends*.

### People, lifestyle and money (Phase 4)

- **Named people with bonds (0–100):** every life starts with two parents. Siblings, partners, children and friends join through choices, events and actions; an ex can come back.
  - Bonds fade each year unless you make time for people.
  - Close bonds raise Happiness and pull the Relationships stat up; being alone after 25 hurts.
  - A partner bond below 15 can end the relationship, and ending a marriage costs money too.
- **👥 People panel:** you usually get **2 actions between decisions** (1 after a busy choice, 3 after a relaxed one; the panel says why): *Spend time*, *Give a gift* (the cost scales with age) or *Talk* (sometimes a heart-to-heart). There are also *Meet new friends* and, from 18, *Look for love*. Chance-based actions use the life's seeded RNG, so retrying can't reroll them.
- **🎯 Lifestyle focus:** Balanced, Career/School, Family, Health, Social or Save Money. It applies every simulated year; for example, Career focus means faster promotions, fading bonds and one less action of free time, and Family focus means growing bonds and a slower career.
- **💰 Money panel:**
  - Net worth (cash + investments + property − debt) and this year's budget line by line. It uses `Shared/Util/Budget`, the same maths the server runs.
  - Invest or withdraw from age 18. Markets average about 6% a year with swings, and crash 5% of the time.
  - Repay loans early.
- **Loans:** university adds a $27,000 student loan, and homes can be bought with a mortgage (deposit plus 25 years). Repayments come out every year.
- **Save upgrade:** save format v2 adds people, focus, investments and loans. The v1→v2 migration turns old saves' partner, children and friend counts into named people.

### What a life looks like now

| Stage | Ages | Decisions | Scenarios | Highlights |
|---|---|---|---|---|
| Childhood | 5–12 | 6 | 11 | first friends, clubs, hidden talents, pocket money |
| Teenage Years | 13–18 | 7 | 14 | friend groups, exams, first job, crushes, going viral, subjects, university plans |
| Young Adulthood | 19–25 | 7 | 18 | university or work or travel, graduation, **career choice** (professional, creative, business or service), moving out, love, an offer from a crew |
| Adulthood | 26–40 | 7 | 18 (+ multi-stage) | promotions, marriage, children, buying homes, investing, career crossroads, job-specific dramas, **astronaut** |
| Middle Age | 41–60 | 6 | 15 | running a business, raising teens, old regrets, dreams, health, wealth, divorce or late love |
| Retirement | 61–85 | 5 | 10 | retiring (or not), grandchildren, giving back, legacy, looking back |

Between decisions, years pass:
- Salaries are paid, with a savings rate that the Thrifty trait raises.
- Rent is due until you own a home.
- Children cost money while they're young.
- Pensions are based on your career peak.
- Strong performers can be promoted automatically.
- Health declines after 50.

**Multi-stage "Life & Work" scenarios (34):** there is a dilemma for every career, such as a police stakeout, a teacher's struggling student, a chef facing a food critic, a startup pitch, an emergency in orbit and an esports world final. There are also relationship moments (a best friend's wedding, growing apart, work vs. family, lonely evenings, saying goodbye to a parent), a mortgage-debt dilemma, and six for the criminal path (a museum heist, a fake painting, going straight, a second chance, the old crew calling, and a familiar face on the security cameras).

After each decision there is a 28% chance of a **random life event**. There are 43 of them, rated Common, Uncommon, Rare or Legendary, and each is gated by your real situation: you can only be laid off if you have a job, and twins need a marriage. Legendary events, like a lottery win or a call from the space agency, happen in only a small fraction of lives.

Results from the 400-life simulation with random choices:
- 117 of 120 scenarios and 41 of 43 events appeared. The missing ones are rare paths: the astronaut path needs a legendary event, and the pro gamer's world final needs a career that random choices rarely reach.
- 21 of the 23 careers were reached, and 22 of the 27 endings, including The Jailbird (4 lives) and The Reformed Rogue (13).
- A player's whole save stays under 90 KB after 400 lives, with 30 of them in Life History. Roblox allows 4 MB.
- About 37% of lives ended owning a home and 11% as millionaires.

---

## 1. Where everything goes in Roblox Studio

```
ReplicatedStorage
└─ Shared                              Folder
   ├─ Config                           ModuleScript   constants, credits, loading tips
   ├─ Data                             Folder
   │  ├─ Achievements                  ModuleScript   53 achievements (progress rules, rewards, secrets)
   │  ├─ Assets                        ModuleScript   homes/cars you can buy in a life
   │  ├─ Badges                        ModuleScript   optional Roblox badge ids (paste yours, see §3)
   │  ├─ Catalog                       ModuleScript   81 shop cosmetics, slots, rarities, search, tradability
   │  ├─ Challenges                    ModuleScript   daily and weekly challenge pools
   │  ├─ Collectibles                  ModuleScript   the 20 Memory Stars
   │  ├─ Lifestyle                     ModuleScript   lifestyle focus options
   │  ├─ Careers                       ModuleScript   23 careers, salaries, level titles, education, arrest risk
   │  ├─ DataTemplate                  ModuleScript   save schema, new life, migrations
   │  ├─ Leaderboards                  ModuleScript   the 5 leaderboards
   │  ├─ Legacy                        ModuleScript   rebirth perks
   │  ├─ LifeStages                    ModuleScript   6 stages, ages, decisions per stage
   │  ├─ Monetisation                  ModuleScript   game pass + developer product ids (paste yours, see §3)
   │  ├─ NamePool                      ModuleScript   names for the "Random" button
   │  ├─ NPCs                          ModuleScript   Lifeville's townspeople: looks, lines, options
   │  ├─ SoundIds                      ModuleScript   audio asset ids (paste the six upload ids, see §3)
   │  ├─ SoundSheet                    ModuleScript   where each sound sits in the two sound sheets (generated)
   │  ├─ StatDefinitions               ModuleScript   the 8 stats
   │  ├─ Traits                        ModuleScript   13 personality traits
   │  ├─ World                         ModuleScript   districts, unlock ages, workplaces, flyover shots, day clock
   │  └─ WorldSpots                    ModuleScript   the 55 things to do in town (effects, ages, costs)
   ├─ Net                              ModuleScript   (src/shared/Net/init.luau)
   │  └─ RemoteDefinitions             ModuleScript   every remote + rate limits
   └─ Util                             Folder
      ├─ Budget, Daily, Delta, Endings, Format, Futures,
      │  People, Signal, StatMath, Style, TableUtil           ModuleScripts

ServerScriptService
└─ Server                              Folder
   ├─ Main                             Script         (Main.server.luau)
   ├─ Content                          Folder
   │  ├─ CityEvents                    ModuleScript   7 server-wide shared events
   │  ├─ Events                        ModuleScript   43 random life events
   │  ├─ GroupScenarios                ModuleScript   15 group decisions for Life Circles
   │  ├─ Twists                        ModuleScript   16 Life Reveal twists
   │  └─ Scenarios                     ModuleScript   (Scenarios/init.luau) loads + validates everything
   │     ├─ Childhood, Teen, YoungAdult,
   │     │  Adult, MiddleAge, Retirement  ModuleScripts  one per life stage
   │     └─ LifeAndWork                ModuleScript   multi-stage career & relationship scenarios
   ├─ Lib                              Folder
   │  ├─ Actions, CoinRewards, Conditions, Consequences, DataErasure, MockDataStore,
   │  │  MockOrderedDataStore, RandomEvents, RequestGuard, Reveal, ScenarioPicker,
   │  │  SessionLock, TradeLedger, TravelCheck, Validate, Yearly   ModuleScripts
   ├─ Services                         Folder
   │  ├─ ChallengeService, CityEventService, CollectibleService, CosmeticsService,
   │  │  DailyService, DataService, LeaderboardService, LifeService, NPCService,
   │  │  PartyService, PlotService, ProfileService, ProgressService, RevealService,
   │  │  SettingsService, ShopService, StatService, StoreService, TradeService,
   │  │  WorldService                                              ModuleScripts
   └─ World                            Folder         builds Lifeville
      ├─ Builder                       ModuleScript   parts, buildings with doorways, furniture, trees, lamps, cars, prompts
      ├─ Homes                         ModuleScript   player houses on Oak Street
      ├─ Town                          ModuleScript   island, sea, roads, lamps, locked-area walls, every district
      └─ Districts                     Folder
         ├─ CareerRow, Downtown, Harbour, Hospital, Park, Plaza,
         │  Residential, School, University                        ModuleScripts

StarterPlayer
└─ StarterPlayerScripts
   └─ Client                           Folder
      ├─ Main                          LocalScript    (Main.client.luau)
      ├─ Controllers                   Folder
      │  ├─ AchievementsController, AmbienceController, AudioController, CollectiblesController,
      │  │  ControlsController, DailyController, DataController, DayNightController,
      │  │  DecisionController, DialogueController, DoorsController, ExploreController,
      │  │  FinanceController, FriendsController, FutureController, GatesController,
      │  │  GraphicsController, HelpController, HUDController, InventoryController,
      │  │  LeaderboardController, LifeHistoryController, LifestyleController,
      │  │  LoadingController, MapController, MenuController, NotificationController,
      │  │  NPCAnimController, PartyController, PeopleController, ProfileController,
      │  │  RevealController, SettingsController, SettingsMenu, ShopController,
      │  │  ShowcaseController, StyleController, TradeController, TrafficController,
      │  │  TutorialController, UIController                         ModuleScripts
      └─ UILib                         Folder
         ├─ Anim, Avatar, Components, Create, Layout, Theme            ModuleScripts
```

```
Workspace
├─ SeaFloor                            Part           sand under the sea (from default.project.json)
└─ SpawnLocation                       SpawnLocation  in Lifeville Plaza
Lighting                                              ShadowMap lighting (project file)
```

At runtime the game also creates:
- **server:** `ReplicatedStorage.Remotes`, **`Workspace.World` (the whole town)**, the sea (Terrain water), and the Lighting effects Atmosphere, Bloom, SunRays and WorldColour;
- **client:** the `CYL_*` ScreenGuis in PlayerGui, the `CYL_Music` / `CYL_SFX` SoundGroups, and `Workspace.CYL_Traffic` (cars only you see).

**Don't create those yourself.** All UI and the town are generated by code; there are no hand-made GUIs or models.

**Want to edit the town by hand?** In Studio (not playing), run this in the Command Bar to bake it into your place:

```lua
require(game.ServerScriptService.Server.World.Town).Build(workspace)
```

WorldService then keeps your `Workspace.World` instead of generating a new one. People and houses still appear when the game runs. Code changes to the districts won't show until you delete the baked `World` and bake again.

File naming (Rojo): `X.server.luau` → **Script**, `X.client.luau` → **LocalScript**, `X.luau` → **ModuleScript**, and a folder containing `init.luau` → a **ModuleScript** with children.

**Option 0, just play it:** open `build/ChooseYourLife.rbxlx` in Studio (see [TESTING.md](TESTING.md)). It's rebuilt from `src/` with:

```bash
rojo build default.project.json -o build/ChooseYourLife.rbxlx
```

**Option A, Rojo (recommended for development):** install the Rojo plugin + CLI 7.x, run `rojo serve` in this folder, then in Studio go to Plugins → Rojo → Connect.
**Option B, manual:** create every object above with exactly those names and classes, and paste in each file's contents.

**Studio settings:** publish the place, then turn on Game Settings → Security → **Enable Studio Access to API Services** to test real saving. With it off, the game warns once and uses memory-only saving.

---

## 2. How the systems connect

```
 CLIENT                                             SERVER
 Main.client → Controllers (Init → Start)           Main.server → Net.Init() → Services (Init → Start)

 LoadingController ─ waits for DataController ──┐
 DataController ── Invoke GetData ─────────────►│ DataService   save/load, session lock, autosave,
        ▲ ◄── DataSnapshot, then DataPatch ─────┤               own data only; after the first copy, only changes
 MenuController ── StartNewLife / ContinueLife ─►│ LifeService   slots, scenarios, choices
                   DeleteLife                    │   ├ Content/Scenarios  (server-only text + effects)
 DecisionController ─ GetScenario / MakeChoice ─►│   ├ Lib/ScenarioPicker (eligibility + weights)
                                                 │   ├ Lib/Conditions     (flags/stats/traits gates)
                                                 │   └ Lib/Consequences   (stats, money, flags, traits, chance)
 SettingsController ─ UpdateSettings/Privacy ───►│ SettingsService (validated against a schema)
 UIController   screens, scaling, modals          │ StatService   authoritative stat changes
 HUDController  HUD + stats panel
```

**The decision loop.**
1. `GetScenario` picks the next scenario: highest `Priority` first, otherwise a weighted pick. Weights are boosted by flags and traits from earlier choices, and scenarios you can't qualify for are skipped. The pick is saved as `life.CurrentScenario`, so reconnecting shows the same one.
2. The client gets titles, choices and **arrow-only previews** (▲▲ Intelligence, ▼ Happiness, 🎲 Risky). It never sees exact numbers or chances.
3. Locked choices are shown with their unlock hint (🔒 "Requires an athletic background"), so players know hidden paths exist.
4. `MakeChoice(scenarioId, choiceId)` is checked against the saved pending scenario and re-checks locks. It then applies all effects in one atomic update:
   - **Short term:** stat changes, with diminishing returns near 0 and 100 and trait multipliers on gains.
   - **Long term:** flags (which unlock or close off later scenarios and choices) and traits (which make related gains worth more later).
   - It also updates money, the story log and the decision log.
   - **Free time:** a choice tagged `FreeTime = -1` or `1` is saved as `life.FreeTime`. `Shared/Util/People.FreeTime` reads it, together with the lifestyle focus, to work out how many actions you get before the next decision. The server's `Lib/Actions` and the client's People and Explore panels all use that one function.
5. **Years pass** (`Lib/Yearly`): income, rent, children's costs, pension, career years, automatic promotions and ageing. A crime career also rolls each year for an arrest: `Careers.ArrestChance` gives the odds, and `Consequences.Arrest` applies the prison sentence. Scenario outcomes with `Arrest = true` use the same function.
6. **Random events** (`Lib/RandomEvents`) may then fire. The outcome card shows what changed, and an event card follows if one happened.
7. Chance rolls use a per-life server seed plus the decision count, so leaving and rejoining can't reroll a bad outcome.
8. After the last decision of a stage, the stats are snapshotted into `life.Reveals` and `StageCompleted` fires. This is where Life Reveal plugs in during Phase 5.
9. **Friends' reveals:** `PartyService` listens to `StageCompleted` and `LifeCompleted`. For each other member of the player's Life Circle, it builds the moment that member may see (`SettingsService.CanView` for each part) and sends it with the `FriendMoment` remote. On their side, `PartyController` shows the card, `RevealController.PlayFriend` plays it, and **Compare with mine** opens `FutureController`'s compare view. That view gets both lives' key choices, traits and achievements from `Lib/Reveal`'s card, which is also privacy-checked.

**What the client is told.** A client only ever gets its own player's data, without the server-only parts (purchase receipts and each life's random seed).
- **The first copy.** `DataController` asks for a full copy (`GetData`) as soon as the client's scripts start. If it hasn't asked within 8 seconds of the save loading (`Config.FirstCopyFallback`), `DataService` sends one anyway (`DataSnapshot`).
- **After that, only changes.** `DataService` keeps a copy of what it last sent. After each change, `Shared/Util/Delta` compares the two and sends only the values that differ, as a numbered `DataPatch`.
- **Applying changes.** The client applies patches strictly in number order. A patch that arrives early waits for the ones before it. If one is still missing after 2 seconds (`DataController.ResyncAfter`), the client asks for a fresh full copy.
- **Redrawing.** `DataController.Changed` tells each screen which parts changed, so screens skip changes they don't show (`DataController.Touches`, `DataController.LifeChanged`).

**Branching between stages.** Choices set *flags* (Athlete, MusicTalent, PlanUni, Cheater…) and *traits* (Studious, Kind…). Later scenarios and choices use `Requires` to test flags, traits, stats, money, career, education, relationship status, children and assets. Examples:
- A childhood swimmer can beat the bully in a race.
- A teen who started a channel gets the brand deal at 22.
- A childhood chess player can win the senior championship at 75.
- A science grad can be invited to train as an astronaut.

**Content validation.** At startup, `Content/Scenarios` checks every scenario and event: unique ids, 3–5 choices, valid stats, traits, careers, education and assets, and outcome chances that add up to 1 or less. It also checks that every purchase of $10,000 or more is guarded by a `MinMoney` requirement. Any problem prints a warning in Output, and the test suite fails on it.

**Responsive UI.** Every screen is laid out in virtual pixels on a 1280×720, 960×540 (phone landscape) or 540×960 (portrait) canvas, then scaled with `UIScale` to fill the safe area. Below 900 virtual pixels wide, layouts stack: the decision cards become a list, the HUD uses two rows and the menu becomes one column. Screens rebuild live when the device rotates or the UI-scale setting changes. All controls are buttons, so touch, mouse and gamepad all work. Sliders also have −/+ buttons.

**Input.**
- **Mouse/touch:** tap a card to select it, then tap again or press Confirm.
- **Keyboard:** `1`–`5` selects a choice, `Enter` confirms or continues.
- **Gamepad:** D-pad to move, A to press, and B to cancel a selection or go back.

**Settings** apply instantly and save about 0.8 s after the last change (failed saves retry with the next change).
- **Graphics:** Low / High switches shadows, post-effects, particles, lights, glass and the townspeople's animation (the full list is under Phase 11, "Performance"). Auto starts from the player's Roblox graphics quality, or Low on touch-only devices, and drops to Low if their first 10 seconds in Lifeville run slowly (`GraphicsController`).
- **Camera sensitivity:** saved and exposed for the game's own camera systems. Roblox doesn't let games change the default camera's mouse sensitivity.

**Saving and security.** Every change to a player's data goes through `DataService.Update`, on the server:

```
 join ──► DataService ─ UpdateAsync + Lib/SessionLock.Acquire (one session at a time)
             │          ─ DataTemplate.Upgrade (migrate + repair; on failure: lock given back, player told)
             ├─► ProfileLoaded ─► TradeService.Reconcile (trades a crash left pending)
             │                 ─► StoreService (passes re-checked with Roblox)
 any change ─► DataService.Update(fn): checkpoint → fn → error? undo all → patch to the owner only
 autosave (60 s) · leave · shutdown ─► UpdateAsync + SessionLock.Write (only while this session owns the lock)

 trade ─► TradeService.Execute: both saves hold it as pending ─► Lib/TradeLedger.Decide("Committed")
                                ─► both inventories change once (ProcessedTrades) ─► saved
 receipt ─► StoreService.ProcessReceipt: grant once (ProcessedReceipts) ─► SaveNow ─► PurchaseGranted
 request ─► Net (rate limit) ─► Service validates arguments ─► privacy (SettingsService.CanView)
            ─► Lib/RequestGuard (invites, trade requests) · Lib/TravelCheck (position rewards)
```

---

## 3. Things you need to add in Studio

- **Sound and music:** the game comes with its own sounds, in six files you upload once. The steps are under "Adding the sound" below. Until then the game is silent, except for `Splash` (the wishing fountain), which uses a sound built into Roblox.
- **Animations:** the townspeople use Roblox's default character animations (idle, walk, wave, point, dance), so there's nothing to add. Their ids are in `Shared/Data/NPCs` (`NPCs.Animations`), and each player's own device plays them (`NPCAnimController`).
- **Roblox badges (optional):** the game works without them.
  1. Creator Dashboard → your experience → **Associated Items → Badges** → Create a Badge. Roblox limits how many free badges you can create per day.
  2. Copy each badge's id into `ReplicatedStorage › Shared › Data › Badges`: `Welcome` (first time playing) and `ForAchievement` (one per achievement you choose; 12 are listed ready to fill in).
  3. Players who already unlocked an achievement get its badge the next time they join.
- **Leaderboards:** they need DataStores, so publish the place and turn on Studio API access (see TESTING.md). Without that, Studio uses a temporary board that resets when you press Stop.
- **Support text:** edit `Config.Support` (shown in Help) to tell players how to reach you.
- **Max players (optional):** Oak Street has 8 house plots. If you want every player to get a home, set Game Settings → Places → Max Players to 8 or fewer. Anyone beyond 8 can still do everything except the home actions.
- **Credits:** edit `Config.Credits`.
- **Robux products (optional):** the game works fully without them, using Coins earned by playing.
  1. Publish the place (File → Publish to Roblox).
  2. In the [Creator Dashboard](https://create.roblox.com/dashboard/creations), open the experience → **Monetization**:
     - **Passes:** create **VIP** and **2× Coins**, and set each one's price and put it on sale.
     - **Developer Products:** create the three coin packs (500, 1,500 and 4,000 Coins) with prices.
  3. Copy each id into `ReplicatedStorage › Shared › Data › Monetisation` (`Id = 0` → your id).
  The **Get Coins** button and the VIP offers appear once at least one id is set. Names shown in-game come from that file, and prices come from Roblox.

### Adding the sound

Every sound effect, all four music tracks and the Lifeville ambience are original. They were made from scratch by a script (`tools/audio/make_audio.py`, no samples), so you are free to use them. They are in the project's `audio/` folder as six files. Roblox only plays sounds that have been uploaded to it, so upload these six once and paste their ids into the game:

| File (in `audio/`) | What's in it | Its id goes in `SoundIds` as |
|---|---|---|
| `cyl_sfx.ogg` | all 9 sound effects (click, select, confirm, locked, good/bad outcome, age up, stage complete, notification), one after another | `SfxSheet` |
| `cyl_ambience.ogg` | the 8 ambience loops (plaza, school, park, Oak Street, hospital, city, harbour, night) and the busker's guitar song | `AmbienceSheet` |
| `cyl_music_menu.ogg` | menu music (46 s loop) | `MenuMusic` |
| `cyl_music_game.ogg` | music while you make decisions (49 s loop) | `GameMusic` |
| `cyl_music_world.ogg` | music while you explore Lifeville (34 s loop) | `WorldMusic` |
| `cyl_music_reveal.ogg` | music for the Life Reveals (55 s loop) | `RevealMusic` |

The effects and the ambience are each packed into one file (a "sheet"), which keeps it to six uploads. `Shared/Data/SoundSheet` records where each sound starts and ends, and the game plays just that part.

1. In Studio, open your game. If you haven't published it yet, use **File → Publish to Roblox** first, because uploads belong to a published game's owner.
2. Open the **Asset Manager** (**View → Asset Manager**; newer Studio versions have it in the **Window** menu).
3. Click **Import**, select the six `.ogg` files from the project's `audio` folder, and confirm. Wait for each one to get a green check mark.
4. In the Asset Manager's **Audio** folder, right-click a sound, choose **Copy Asset ID**, and paste it into `ReplicatedStorage › Shared › Data › SoundIds` on that file's line from the table: `SfxSheet = "rbxassetid://` + the id + `",`. Do the same for all six. If you use Rojo, edit `src/shared/Data/SoundIds.luau` instead, so the ids are saved in the project.
5. Press **Play**. You should hear the menu music, a soft click on every button, a chime when you confirm a choice, the decision music during a life, the reveal music during a Life Reveal, and the walking music, district sounds and the busker in Lifeville. The **Music** and **Sound effects** sliders in Settings control them.

Good to know:
- **Upload limits.** Roblox limits how many audio files you can import every 30 days. Its docs currently say 100 without ID verification and 2,000 with it; older pages say 10 and 100. Six files fit either way.
- **Group games.** An uploaded sound is private: it plays in games owned by whoever uploaded it. If your game belongs to a group, the sounds must belong to, or be shared with, that group. If a sound stays silent in the published game, open it on the Creator Hub (**Creations → Development Items → Audio**) and check its permissions.
- **Replacing a sound.** To use a different sound for something, put that sound's id on its own line in `SoundIds` (for example `Click = "rbxassetid://…"`, or `AmbientPark`). An id there wins over the sheet.
- **Changing the sounds.** Edit `tools/audio/make_audio.py` and run `python3 tools/audio/make_audio.py` from the project folder. It needs Python 3 with numpy, and ffmpeg. It rewrites the six files and `SoundSheet`. Upload the files that changed again and update their ids.
- **Not heard yet.** I checked the sounds by measuring them (levels, no clipping, loops that join without a click, nothing harsh at high frequencies) and by looking at their spectrograms. I couldn't listen to them, and they haven't been played inside Roblox yet. Listen in Studio and replace anything you don't like.
- **Sheets in Roblox.** The sheets use Roblox's `PlaybackRegion` and `LoopRegion`. Developers have reported bugs in those, so the game also protects itself: it waits for a sheet to load before playing it, stops each effect at the end of its part, and puts an ambience loop back if it ever runs past its part.

---

## 4. Testing

```bash
lune run tests/run.luau
```

```bash
selene src
```

To run only some parts (quicker), name their spec files: `lune run tests/only.luau save_spec security_spec`.

Tests run the **real** `src/` files outside Roblox using [Lune](https://lune-org.github.io) and a fake Roblox API (`tests/harness.luau`). The client tests boot the real client against a real server harness, with remotes bridged and data deep-copied. They then click through the loading screen, menu, name entry, a whole life, the stats panel, settings, credits, save slots and delete confirmation, the shop (search, tabs, previews, buying, VIP, coin packs) and My Items. This runs at desktop, phone-portrait, phone-landscape (including rotating mid-decision) and gamepad layouts, and the tests fail on any script error.

The layout tests (`tests/mobile_spec.luau`) use `tests/gui_layout.luau`, which works out where every element lands on screen the way Roblox's layout engine does (sizes, positions, UIScale, padding, list and grid layouts, automatic sizes, scrolling and clipping). That lets them tap the button that's really on top at that spot, and check that nothing overlaps or runs off the screen on each device. Text sizes are estimated, so the real look still needs a check in Studio.

The sound tests (`tests/audio_spec.luau`) check that every sound the game plays has a place in the sound sheets and that the `.ogg` files are in the project. They also check which music plays on each screen and that the volume sliders work.

The performance tests (`tests/perf_spec.luau` and `tests/graphics_spec.luau`) count what the server sends after each change. They check that the client's copy ends up exactly like the server's, even when patches arrive late, out of order or not at all. They also check:
- that screens skip rebuilds they don't need;
- that a screen only sits in a CanvasGroup while it fades;
- what Auto graphics picks, and when it switches to Low;
- what Low turns off in town, and which townspeople animate.

`lune run tests/tools/netsize.luau` prints how much the server sends for a long-time player's save.

The end-of-phase tests share one driver (`tests/client_app.luau`) that boots a real client against a real server and plays it the way a player would. They are the random-tap tests (`monkey_spec`), 8 players at once (`stress_spec`), leak checks (`leak_spec`, which counts handlers, threads and GUI objects), a full session with a rejoin on a second server (`session_spec`) and animations (`anim_spec`). Phase 11 above describes what each one checks.

The saving and security tests use a mock DataStore that behaves like Roblox's: the same limits on keys and sizes, slow calls, injected failures, and update functions that may run twice. They run several simulated servers over the same stores to act out crashes and handovers.

**What the harness can't check:** how things actually look, fonts, real tween timing, and real DataStore and text-filter behaviour. Please play-test in Studio. You should see:
- Output shows `[Server] CHOOSE YOUR LIFE started with 20 services` and no red errors.
- The loading screen leads to the main menu. **Play** leads to name entry, then to decision cards.
- Use Studio's **device emulator** (Test → Device) to check a phone and a tablet.
