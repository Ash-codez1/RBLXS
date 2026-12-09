# How to test-run CHOOSE YOUR LIFE

You need a **Windows or Mac computer** with **Roblox Studio** (free). Studio doesn't run on phones, iPads or Chromebooks, but you can test the phone and tablet layouts inside Studio (see below).

---

## Quickest way: open the ready-made place file (no extra tools)

1. **Install Roblox Studio** from <https://create.roblox.com> (Start Creating → download Studio) and sign in.
2. **Download the place file** `build/ChooseYourLife.rbxlx`:
   - Open <https://github.com/Ash-codez1/RBLXS/blob/main/build/ChooseYourLife.rbxlx>, then click **Download raw file** (the ⬇ button at the top right of the file view).
   - Or: on the repo's main page click **Code → Download ZIP**, unzip it, and find `build/ChooseYourLife.rbxlx`.
3. **Open it in Studio:** **File → Open from File…** and choose `ChooseYourLife.rbxlx`. Double-clicking the file also works.
4. **Press Play** (the ▶ button, or **F5**).

**What you should see:**
- **Output window** (View → Output):
  - `[Server] CHOOSE YOUR LIFE started with 20 services` and no red errors.
  - A yellow line saying DataStores are unavailable and the in-memory store is being used. That's expected: an unpublished place can't save, so progress resets each time you press Stop.
  - If filtering isn't available in Studio, a yellow line about text filtering. That's also expected and only happens in Studio.
- **On screen:** a loading screen, then the main menu. **Play** → choose a name → decision cards.
- **In the Explorer window:** `Workspace › World` appears once you press Play. The town is generated when the server starts, so in Edit mode Workspace only holds `SeaFloor` and `SpawnLocation` (README §1 shows how to bake the town in if you want to edit it).

**Things to try:**
- Play through Childhood to see your first **Life Reveal**.
- The HUD buttons: 🔮 Future, 🤝 Circle, 👥 People, 🎯 Lifestyle, 💰 Money, 📊 Stats.
- Settings, save slots, and Life History (after you finish a life).
- **🛍️ Shop** and **🎒 My Items** (main menu): you start with 100 Coins, enough for a baseball cap. Watch your look change on the menu card, in the HUD and on your character's name tag.
- **🌆 Explore Lifeville** (the first HUD button, or the main menu): see the next section.
- **Achievements, daily rewards, challenges, leaderboards, trading:** see "Test the extras" below.

> Tip: to rush through a life, tap each card twice (select + confirm) and press **Continue**. Settings → **Reduce animations** shortens the cinematics.

### Make progress save between tests

1. **File → Publish to Roblox** (create a new experience; it can stay private).
2. **Home → Game Settings → Security →** turn on **Enable Studio Access to API Services** → Save.
3. Press Play again. The "in-memory" warning disappears and your lives, coins and settings persist. The global leaderboards also start using real OrderedDataStores.

### Explore Lifeville (the 3D town)

1. Start a life, then press **🌆** in the HUD. The menus fade and you're standing in Lifeville Plaza.
2. Move with **WASD**, the touch thumbstick or a gamepad stick. Press **E** (tap, or **X** on a gamepad) when a prompt appears.
3. Things to try:
   - **Mayor Bloom** (just north of the spawn): talk to him, then try **Show me the town map** and tap a district to get a golden guide line.
   - **The wishing fountain:** you should hear a splash and see a result card (+Happiness). Note the **⚡ actions** counter in the top bar.
   - **Maple School** (west): study at a desk and read in the library. After 2 actions you're told to make your next decision. Press **📝 Next decision**, decide, then come back with 🌆 to get 2 more actions.
   - **Downtown** (north) is walled off for a child, with a sign saying when it opens. As a grown-up, try the bank, the café, The Golden Fork and the boutique (which opens the shop).
   - **Oak Street** (south): find the house with your name on the sign and go inside. Buy a house style or car in the shop and watch your house change within a few seconds.
   - **Day and night:** a full day lasts 12 minutes, so dusk is never more than 12 minutes away. At dusk the lamps and windows light up.
4. **Life Reveal flyover:** finish a life stage with Settings → **Reduce animations** off. After the cinematic preview, the camera flies over a real place in town.
5. **Two players** (Test → Clients and Servers): you should see each other walking around, and each of you gets your own house.

> If a townsperson can't be built in Studio, Output shows a yellow `[NPCService] Using a simple character for …` line and a block figure stands there instead. Please report it if you see it.

### Test the extras (achievements, rewards, leaderboards, trading)

1. **Tutorial:** on your first visit a gold-edged tip card appears near the bottom of the screen. Follow it through your first decisions. **Got it** moves on and **Skip tutorial** turns it off. **❓ Help → Replay the tutorial** starts it again.
2. **🎁 Daily Reward** (main menu): claim Day 1 (+20 Coins). The window then shows how long until the next one. Claiming again the same day is refused by the server.
3. **🏆 Achievements** (main menu):
   - Make your first decision and **First Steps** unlocks, with a notification and +Coins. Finish Childhood for **Growing Up**. Bars show how close you are to the rest.
   - Secret ones show **???** with a hint.
   - **Challenges** tab: today's 3 and this week's 3, with progress bars. Make decisions or do things in Lifeville and watch them fill. The Coins arrive on their own.
   - **Memory Stars** tab: hints for the 20 stars.
4. **✨ Memory Stars:** in Lifeville, walk up to a glowing star (in the Plaza there's one behind the Hall of Lives and one at the foot of the welcome arch). Press **E** to collect it: a card shows "1 of 20 found · +15 🪙" and the star disappears for you.
5. **🌟 Rebirth:** after finishing a life, start a new one. On the name screen, the **Legacy** selector offers the perks you've unlocked (two after your first life, more later). Pick **Head Start** and your new life begins with +5 Intelligence.
6. **📈 Leaderboards** (main menu): switch boards and **Global** / **Friends**. In Studio, the Global boards use a temporary in-memory board unless saving is on (see "Make progress save between tests"), and the screen says so. The **Hall of Fame** board in Lifeville Plaza shows the top players by lives lived. Lives and trophies also appear in the Roblox player list (Tab key).
7. **👤 Profile** (main menu): your look, Legacy level and lifetime stats.
8. **🔄 Trading** needs two players (**Test → Clients and Servers → 2 Players**):
   - Give both players a tradable item: earn Coins and buy something in the shop. Starting Coins cover a cap.
   - In Player1's window: **Play With Friends → 🔄 Trade** next to Player2. Player2 gets a request card: press **Trade**.
   - Both windows show the trade window. Tap items to offer them, then press **Ready** in both. After a 3-second countdown the items swap, and both players get "Trade complete!".
   - Try changing an offer after the other player pressed Ready: both go back to "Not ready".
9. **🔔 Notifications** (main menu): every notice from this visit, with an unread count on the button.
10. **❓ Help:** answers about stats, actions, the Life Reveal, Coins, rebirth, friends and safety, and the game version under "Something not working?".

> **Roblox badges** only work in a published place with real badge ids (README §3). Until you add ids, achievements still unlock and pay Coins; they just don't award a Roblox badge.

### Test the shop and Robux purchases

**Coins and cosmetics** work straight away: finish stages (+15 Coins each) and lives, then buy, equip and remove items. Coins only save between tests if saving is on (see above).

**Robux purchases** need your own passes and products first (README §3 explains how):
1. Publish the place, then create the **VIP** and **2× Coins** passes and the three coin packs under Creator Dashboard → your experience → **Monetization**.
2. Paste each id into `ReplicatedStorage › Shared › Data › Monetisation`, then press Play.
3. Shop → **🪙 Get Coins**. Studio shows Roblox's purchase window as a **test purchase**, so no Robux are charged.
   - **Coin pack:** the Coins arrive once the purchase finishes, with a "Thank you!" notice.
   - **VIP:** the VIP items become free to claim (⭐ Claim free with VIP).
   - **2× Coins:** the next stage reveal shows "(2× Coins)".
4. Press Stop, then Play again. Roblox reports that you don't really own a pass you test-bought, so it's removed when you rejoin. That's the same check that stops anyone faking a pass.

### Test saving and security (Phase 10)

Turn saving on first (see "Make progress save between tests"). Then:

1. **Everything comes back:** play a few decisions, buy and equip an item, change a setting and claim the daily reward. Press **Stop**, then **Play**: you should be on the same decision with the same age, stats, money, Coins, items and settings. Finished lives are in Life History.
2. **A trade is saved on both sides:** trade between two players (see "Test the extras"). Just before the swap, the trade window may briefly show "💾 Saving the trade on both accounts…"; nothing can be changed while it does.
3. **Requests:** in Player2's window, open **Settings**, and under **Who can send me requests** set **Trade requests and circle invites** to **Nobody**. When Player1 invites Player2 or asks to trade, Player1 is told "They aren't accepting circle invites right now." (or "…trade requests…"). Set it back to **Everyone**, and have Player2 decline an invite. If Player1 invites again straight away, they're told "They said no a moment ago…".
4. **Privacy in a circle:** put both players in a Life Circle, then set Player2's **My life stats** to **Nobody**. In Player1's **Play With Friends** list, Player2's row says "Keeps their life private". If Player2's life is an adult with a home of their own, within a few seconds their house on Oak Street changes back to the family home (the cosmetics they've equipped stay).

**Only the live game can show:** a player moving between two real servers (the session lock makes the new server wait for the old one's final save), Roblox's real DataStore errors and limits, and purchases with real Robux. The automated tests simulate all of these (see "Automated tests" below), but they haven't been seen in a live server yet.

**A data deletion request** ("Right to be forgotten") from Roblox: open the published place with API access on, and run this in the Command Bar (View → Command Bar), using the user id from the request:

```lua
require(game.ServerScriptService.Server.Lib.DataErasure).Erase(123456789)
```

Output then shows how many entries were removed.

### Test phones, tablets and consoles

**Test** tab → **Device** (the device emulator). Pick e.g. *iPhone 14* or *iPad*, and rotate it with the rotate button. The layout adapts to portrait, landscape and tablet. On PC you can also plug in a gamepad: D-pad/stick to move, **A** to press, **B** to go back or cancel.

### Test multiplayer (Life Circles, group decisions, city events)

1. **Test** tab → **Clients and Servers** → choose **2 Players** → **Start**. Studio opens a local server plus two player windows (Player1 and Player2).
2. In each window, press **Play** and start a life.
3. In Player1's window: **🤝** (in the HUD) or the menu's **Play With Friends** → **Invite** next to Player2.
4. In Player2's window an invite card appears at the top: press **Join**.
5. Now try:
   - **🎲 Group decision:** both windows get a vote. Vote in each window and watch the live tally. The majority decides, and each life gets its own result.
   - **🔮 Group reveal:** both windows play a Group Life Reveal with a "most likely to…" board.
   - **⚖️ Compare:** side-by-side futures, stats, homes and cars.
6. **City events** pop up for everyone in the server every 90 seconds in Studio (every 8 minutes in the live game). Press **Join** or **Skip**.

> Test players in Studio aren't Roblox friends. Players in the same Life Circle count as friends for privacy, so they can see each other's futures. Anyone outside your circle sees "keeps their future private" unless you set Settings → Privacy → *My Life Reveals* to **Everyone**.
> **Invite friends** (the Roblox invite prompt) and **Join their server** only work in the published game, not in Studio.

### Test what's new in Phase 11

1. **Friends' Life Reveals:** start two players and put them in a Life Circle (see above).
   - In Player1's window, play to the end of Childhood (6 decisions) and watch the Life Reveal.
   - Player2's window then shows "Player1 just had a Life Reveal…". Press **Watch** to see Player1's most likely futures (and the plot twist, if there was one).
   - At the end, press **Compare with mine**. Both lives appear side by side, with **How you each got here** listing each life's choices.
   - Now in Player1's **Settings**, set **My Life Reveals** to **Nobody** and finish the next stage. This time Player2 gets no card.
2. **Free time:** in Childhood, look for **After School** ("Do your homework first"), **A Hidden Spark** ("Practise music every day") or **The Online Game** ("Grind to the top of the leaderboard").
   - These choices show "⏳ Less free time" on the card. Pick one, then open **👥 People**: it says "1 action left before your next decision" and why.
   - "Take a break from screens" (in The Online Game) shows "🌴 More free time" and gives you 3 actions instead.
3. **The criminal path** is random, so it may take a few lives to find.
   - As a teen, if **The Wrong Crowd** comes up, choose **Join them**. In Young Adulthood, **An Offer You Should Refuse** is then more likely to appear. Choose **Join the crew**.
   - Your career is now crime: the **🔮 Future** panel shows your yearly risk of being caught, and heists and cons can come up. If you're caught, the outcome card says "🚓 Arrested!" and you lose most of your money.
   - The automated tests play through all of it (arrests, the ways out, and the three new endings), so you don't need to.
4. **Graphics:** open **Settings → Graphics**. The first option shows what Auto picked for this device, for example **Auto · High**.
   - Choose **Low (faster)** and walk around Lifeville:
     - there are no shadows and no fountain spray;
     - windows and doors are solid colour, and the locked-area walls are plain;
     - townspeople stand still, but walkers still walk;
     - the lamps inside buildings give no light (easiest to see at night).
   - Choose **High** to bring it all back. Townspeople near you shift as they stand, some wave or point now and then, and the busker dances.
   - Auto also follows Roblox's own **Graphics Quality** (Esc → Settings) when it's set by hand: 1–3 bars means Low. Studio may treat that setting differently from the live game, so this is easiest to check in the published game.
   - On a device that runs Lifeville below 40 frames a second, Auto switches to Low by itself about 12 seconds after you enter, and a "Graphics set to Low" message says so. Studio's device emulator doesn't slow the game down, so you won't see this there.
5. **A phone held sideways:** in Studio's **Test** tab, open the **Device** emulator, pick a phone such as iPhone 14 and turn it to landscape. On the main menu, **Play** and the first rows of buttons should show without scrolling; your current life's card is below the buttons.
6. **Numbers that count:** make a decision that changes your money, or open **💰 Money** and invest. The money in the HUD counts to its new amount, and the Happiness and Health numbers count with their bars. Turn on **Settings → Reduce animations** and the numbers change at once, with no motion anywhere.
7. **Leave and come back:** play a few decisions, buy something, change a setting, then press **Stop** and **Play** again (with saving on; see "Make progress save between tests"). The menu shows **Play as** your life's name, the tutorial doesn't come back, and **Play** continues from the same decision.

---

## For ongoing development: live sync with Rojo

Use this if you (or Claude on your computer) will keep editing the code. Studio updates instantly when files change.

1. Install **Rojo 7**, for example with the VS Code extension *"Rojo – Roblox Studio Sync"*, or download `rojo` from <https://github.com/rojo-rbx/rojo/releases>.
2. Install the Studio plugin:

```bash
rojo plugin install
```

3. Get the code:

```bash
git clone https://github.com/Ash-codez1/RBLXS.git
```

```bash
cd RBLXS
```

4. Start the sync server:

```bash
rojo serve
```

5. In Studio, open the place, then **Plugins → Rojo → Connect**.

To rebuild the place file yourself:

```bash
rojo build default.project.json -o build/ChooseYourLife.rbxlx
```

---

## Automated tests (no Studio needed)

The game's real scripts run against a simulated Roblox in [Lune](https://lune-org.github.io). This includes a full playthrough of the UI on desktop, phone and gamepad layouts, and 400 simulated lives.

Install Lune once:

```bash
cargo install lune --locked
```

Then run the tests:

```bash
lune run tests/run.luau
```

The whole suite takes about 15 minutes and ends with a line like `387 passed, 0 failed`. Each failure is marked ✗ with the reason under it. To run only some parts, name their files in `tests/`:

```bash
lune run tests/only.luau save_spec security_spec
```

How much the server sends a long-time player (the full copy, and each change after it):

```bash
lune run tests/tools/netsize.luau
```

Prediction-accuracy report for the Life Reveal:

```bash
lune run tests/tools/calibrate.luau 600 555
```

---

## If something goes wrong

- **Red error in Output:** copy the whole red line (and the lines under it) and paste it to Claude. It will point straight at the problem.
- **The screen stays on "Loading your life…":** check Output for errors starting with `[DataService]`.
- **Text looks like a different font:** harmless. Studio is still downloading the font.
- **No sound:** expected until the six sound files are uploaded and their ids pasted into `ReplicatedStorage › Shared › Data › SoundIds` (README §3, "Adding the sound"). If only one sound is missing, check that its id is pasted on the right line. In a group game, also check that the sound belongs to, or is shared with, that group.
