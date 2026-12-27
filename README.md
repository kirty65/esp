# esp

Universal ESP tab add-on for the `kirty65/gui-library` glass UI. Separate repo from the GUI library — this repo only holds the ESP.

## Load

```lua
loadstring(game:HttpGet("https://raw.githubusercontent.com/kirty65/esp/main/esp.lua"))()
```

`esp.lua` fetches the library from `https://raw.githubusercontent.com/kirty65/gui-library/main/gui_library.lua` (read-only load), opens an **ESP** window and builds the tab.

## How it works

No game-specific offsets. Works across PvP, prop hide-and-seek and NPC hunt games.

- **Box on the player only** — built from the rig's body parts (Head, Torso / UpperTorso / LowerTorso, arms, legs, hands, feet), direct children of the Character, with a bounded descendant scan for wrapped rigs. Tool handles, accessories, slap gloves and effect parts are never included. Custom rigs without standard part names fall back to every non-Tool/non-Accessory BasePart in the model.
- **Auto reset** — the cached Humanoid, rig parts and morph bounds re-resolve once a second; `CharacterAdded` / `CharacterRemoving` clear stale state instantly; a destroyed fallback ScreenGui rebuilds its renderers automatically. Toggle under **Auto reset** (default on), and a **Reset ESP** button rebuilds every renderer on demand.
- **Prop / Hide-and-Seek detection** — always on, no toggle. Players with no living Humanoid rig are matched to morphed props by name (`Name` / `DisplayName` / `UserId`), attributes (`Player`, `UserId`, `Owner`, `OwnerId`, `Character`, `Plr`, `PlayerName`, `PlayerUserId`, `MorphedPlayer`, `PropOwner`), tags, or child value objects (`StringValue` / `ObjectValue` / `IntValue` etc. named Player / Owner / UserId / Character). Scan is a bounded depth-3 BFS (450 nodes, throttled to once every 2 s per player). Actors are boxed orange and labelled `[prop]`; if no linked prop is found, the character model itself (if it has parts) is boxed. If the Humanoid stays alive while the rig is swapped for a prop, the whole-model fallback boxes it. Dead characters are not boxed.
- **NPCs** — toggle **NPCs (live + prop)** (default on). Tracks up to the nearest 36 non-player Humanoid NPCs (violet, `[npc]`) plus prop-form NPCs carrying `NPC` / `IsNPC` / `AI` / `IsAI` / `Hunter` / `Seeker` attributes or `NPC` / `AI` / `Hunter` / `Seeker` / `Hider` / `Monster` tags (pink, `[npc prop]`). NPC scan is a bounded BFS (500 nodes, every 2 s).
- **Team check** — builds a team signature per player, cached for 0.5 s. Order: `Player.Team` object; team attributes on the Player then Character (`Team`, `TeamId`, `TeamName`, `TeamColor`, `TeamColorName`, `Side`, `Faction`, `Allegiance`); Value objects with those names directly under the Player/Character or inside one Folder/Configuration such as `leaderstats`; non-default `Player.TeamColor` (default White / Medium stone grey ignored so no-team games don't hide everyone). Two players with the same source and value are treated as teammates. Local player is excluded by `UserId`.
- **Visuals** — Box, health bar (red → green), DisplayName, distance in studs, tracer, health colouring, team colouring, max distance slider.

## Perf

- Body-part / rig list cached per target; world AABB computed from cached parts and projected as 8 corners.
- Drawing property writes dirty-checked (only changed rounded values), same on the frame fallback.
- Distance string cached per integer stud.
- FPS cap dropdown: `30 FPS` / `60 FPS` / `120 FPS` (default 60).
- Nearest-NPC cap, bounded prop/NPC scans, hide pass only touches drawn states; disabled loop allocates nothing.

Uses the executor's `Drawing` API when available, otherwise falls back to ScreenGui frames. Cleans up drawings/frames and connections when players leave or `Library:Unload()` runs.
