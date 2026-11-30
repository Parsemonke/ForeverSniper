# Forever Sniper

A WoW Forever addon for sniping cheap auctions. Keep a watchlist, and Forever Sniper scans the auction house for those items and flags every listing under your max price. Prices come from TradeSkillMaster, and it reminds you when your TSM data is getting old.

## Features

- **Watchlist search**: find any item in your TSM price data by name, even if it isn't listed right now. Press Enter to search the auction house too, with current lowest prices.
- **Several ways to add items**: Shift-click from bags or chat, type an item ID, add one of your TSM groups, or paste a TSM group export and pick which subgroups you want.
- **Max price per item**: a gold amount (`5g`, `1g 50s`) or any TSM price (`60% DBMarket`, `min(5g, 70% DBRecent)`). Empty uses your default.
- **Auto-scan**: scans your whole watchlist every 30 seconds while the AH is open.
- **Deal alerts**: deals show in green with a sound, a chat line and a taskbar flash. The best deal's listings are loaded in advance, so your first click buys.
- **One-click buying**: each click (or key press) buys the cheapest auction under your max.
- **TSM data reminder**: shows how old your prices are and nags you to update them before you snipe on stale data.
- **Forever look**: built on Blizzard's own frame and auction house art, and docks next to the AH window.

## Requirements

- WoW Forever
- [TradeSkillMaster](https://tradeskillmaster.com) with the TSM desktop app (recommended). Without TSM, max prices have to be plain gold amounts.

## Installation

1. Download the `ForeverSniper-x.y.z.zip` file from the [latest release](../../releases/latest).
2. Unzip it into `World of Warcraft\_forever_\Interface\AddOns`. You should end up with `AddOns\ForeverSniper\ForeverSniper.toc`.
3. Restart the game or type `/reload`.

## Usage

1. Open the auction house. The Sniper window docks next to it. If you close the window, the **Sniper** button under the AH brings it back.
2. On the **Watchlist** tab, search for an item and click **Watch**.
3. Set a max price per item, or leave it empty to use the default: 75% of DBMarket, or of the region average if your realm has no price.
4. On the **Sniper** tab, deals show in green. Click **Buy** to buy the cheapest auction under your max.

On Forever every item is listed as a separate auction, so each Buy click buys one. To snipe faster, bind a key under **Key Bindings → AddOns → Forever Sniper → Buy next deal**.

### Scanning

- Auto-scan runs every 30 seconds while the AH is open. You can change the interval on the Options tab.
- It pauses for 30 seconds after you search in Blizzard's AH window, so it doesn't replace your search results.
- It stays under the AH's limit of about 100 item searches a minute, counting searches from TSM and Blizzard's window as well.

### TSM data reminder

TSM only loads new prices when you log in or `/reload`, and only if the TSM desktop app has downloaded them. Forever Sniper shows how old your prices are at the top of the window. Once they're older than 2 hours, it:

- posts a reminder in chat, repeated every 30 minutes,
- turns the age red and shows a **Reload UI** button,
- shows a popup with a Reload button when you open the AH.

It also tells you at login if the TSM app hasn't synced in over an hour. You can change all of this on the Options tab.

## Commands

| Command | What it does |
|---|---|
| `/snipe` | Show or hide the window |
| `/snipe add <link, ID or name> [max]` | Watch an item, e.g. `/snipe add 2447 60% DBMarket` |
| `/snipe remove <link or ID>` | Stop watching an item |
| `/snipe clear` | Empty the whole watchlist (asks first) |
| `/snipe scan` | Scan your watchlist now |
| `/snipe buy` | Buy the next deal |
| `/snipe price <price>` | Set the default max price |
| `/snipe tsm` | Show how old your TSM prices are |
| `/snipe reset` | Move the window back to the middle |

`/fsnipe` works too, in case another addon uses `/snipe`.

## Importing and sharing watchlists

The Watchlist tab has **Import**, **Export** and **Clear** buttons.

**Import** accepts:

- **TSM group exports**: in TSM, open Groups, select a group and export it, then paste the string here. You get a checklist of the group and its subgroups with item counts. Untick what you don't want, optionally set a max price for the whole batch, and click **Add**. TSM has to be loaded for this, because the export is compressed with TSM's libraries.
- Forever Sniper exports, from **Export** on another character or from a friend.
- TSM item lists like `i:2447,i:2449`, item links, and lines of plain item IDs.

IDs that aren't real items are skipped. **Clear** removes everything from the watchlist after asking you first.

## Key bindings

Under **Key Bindings → AddOns → Forever Sniper**:

- **Buy next deal**
- **Scan watchlist**
- **Show/hide window**
