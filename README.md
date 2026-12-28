# PLUS Companion

**Built for WoW Forever. Made for players.**

A lightweight profession companion and optional local game data collector for World of Warcraft: Forever (1.60.1, interface 16001). This repository contains the exact addon source of **PLUS Companion 1.3.0 Beta**, submitted to CurseForge for review. Submission is not a statement of approval or public availability.

## Features

- Cooking and the currently open, owned primary crafting profession: skill, useful next recipes, estimated material requirements, and alternative routes.
- Compare missing materials using locally observed vendor and auction-house prices, known crafting recipes, and observed possible NPC loot sources. Missing prices, drop rates and locations are not invented.
- Trainer guidance based on observed offers and verified unlearned recipes; location assistance is optional and disabled by default.
- Minimap access with collection status, start/stop controls, and a separate, optional local collector.
- Collection of supported game observations, including items, spells, talents, recipes, quests, NPCs, vendors, trainers and limited auction-house observations. A full auction-house scan is manual, separately confirmed and rate-limited.
- English and German localization, bounded background work, and no collection during combat.

## Installation

1. Exit World of Warcraft.
2. Copy the `PlusDataCollector` folder into `<World of Warcraft>/_forever_/Interface/AddOns/`.
3. Launch the game, enable the addon and click **PLUS** near the minimap.
4. Open your cooking window or another owned crafting profession. Collecting additional game data is optional and requires consent.

## Privacy

The addon stores its own observations locally in its SavedVariables file. It does not automatically transmit data or automate gameplay. Optional location assistance reads the current map and position only transiently in memory; it is not saved, logged, shared with the collector or transmitted. For collection instructions, see [the included readme](PlusDataCollector/LIESMICH.txt).

## Feedback

Report issues using the GitHub Issues tab. Please include the addon version, game version, language and steps to reproduce. Do not attach account information or full SavedVariables files containing private data.

Visit the independent PLUS fan portal: [plus.kraeftiq.de](https://plus.kraeftiq.de/).

## License

All Rights Reserved. Free to play with; see [LICENSE](LICENSE).
