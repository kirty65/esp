# esp

Universal ESP tab add-on for the `kirty65/gui-library` glass UI. Separate repo from the GUI library — this repo only holds the ESP.

## Load

```lua
loadstring(game:HttpGet("https://raw.githubusercontent.com/kirty65/esp/main/esp.lua"))()
```

`esp.lua` fetches the library from `https://raw.githubusercontent.com/kirty65/gui-library/main/gui_library.lua` (read-only load), opens an **ESP** window and builds the tab.

## How it works

No game-specific offsets.

- **Box on the player only** — built from the rig's body parts (Head, Torso / UpperTorso / LowerTorso, arms, legs, hands, feet), direct children of the Character. Tool handles, accessories, slap gloves and effect parts are never included, so the box does not swallow held items or grow with them.
- **Prop / Hide-and-Seek detection** — if a player has no living humanoid rig (morphed prop), the script boxes the character model itself or scans top-level Workspace models/parts for one named after the player or carrying a `Player` / `UserId` / `Owner` / `Character` attribute (throttled, max once every 2 s per player). Prop targets are boxed in orange and labelled `[prop]`.
- **Team check** — compares `Player.Team` with the local player's team; falls back to a `Team` attribute when Team objects are not used.
- **Visuals** — Box, health bar (red → green), DisplayName, distance in studs, tracer, health colouring, team colouring, max distance slider.

## Perf

- Body-part list cached per character; world AABB computed from cached parts and projected as 8 corners.
- Drawing property writes dirty-checked (only changed rounded values), same on the frame fallback.
- Distance string cached per integer stud.
- FPS cap dropdown: `30 FPS` / `60 FPS` / `120 FPS` (default 60).
- Hide pass only touches drawn states; disabled loop allocates nothing.

Uses the executor's `Drawing` API when available, otherwise falls back to ScreenGui frames. Cleans up drawings/frames when players leave or `Library:Unload()` runs.
