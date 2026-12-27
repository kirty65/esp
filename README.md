# esp

Universal ESP tab add-on for the `kirty65/gui-library` glass UI. Separate repo from the GUI library — this repo only holds the ESP.

## Load

```lua
loadstring(game:HttpGet("https://raw.githubusercontent.com/kirty65/esp/main/esp.lua"))()
```

`esp.lua` fetches the library from `https://raw.githubusercontent.com/kirty65/gui-library/main/gui_library.lua` (read-only load), opens an **ESP** window and builds the tab.

## How it works

No game-specific offsets. For every player it reads `Character`, the `Humanoid`, the model bounding box (`Model:GetBoundingBox`) and the active `Camera`, projects the 8 box corners with `WorldToViewportPoint`, and draws:

- Box
- Health bar (red → green)
- Name (`DisplayName`)
- Distance in studs
- Tracer from screen bottom centre to the box

Uses the executor's `Drawing` API when available, otherwise falls back to ScreenGui frames.

## Options (ESP tab)

- **Enable ESP** + key picker chip (default `RightControl`)
- Team check
- Box / Health bar / Name / Distance / Tracer
- Health colouring / Team colouring
- Max distance slider (50–5000 studs, default 1000)

Cleans up drawings/frames when players leave or `Library:Unload()` runs.
