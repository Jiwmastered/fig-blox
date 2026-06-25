# FigBlox

A **Figma-style UI editor for Roblox**, packaged as a Studio plugin. Design GUIs
on a pan/zoom canvas with a Layers tree and a Properties inspector, using
**scale-based** (responsive) layout by default, then **export to real Roblox
Instances** — or **import an existing GUI** and keep editing it.

> Architecture, the full Figma→Roblox feature map, and the roadmap live in
> [DESIGN.md](DESIGN.md).

## What it does

- **Dockable editor widget** with three panels: Layers (left), Canvas (center),
  Properties (right), plus an insert/actions toolbar on top.
- **Canvas**: pan (right- or middle-drag), zoom (scroll wheel), click to select,
  Shift-click to multi-select, drag to move, 8-handle resize — all expressed in
  scale so designs stay responsive.
- **Layers**: tree browser with select / rename (double-click) / show-hide / lock
  / expand-collapse / reorder; reveal modifier nodes (corner, stroke, …) with the
  header toggle.
- **Properties**: name, transform (position/size in scale + offset, anchor,
  rotation), arrange & align, fill + gradient, stroke, corner radius, text, image,
  auto layout (UIListLayout) and padding.
- **Insert**: Frame, Text, Button, Image, Ellipse, Input, Scroll.
- **Undo/redo**, group, duplicate, delete, device presets, autosave to plugin
  settings.
- **Export** the design into `StarterGui` (or the selected container) as a real
  `ScreenGui`, committed through `ChangeHistoryService`. **Import** a selected
  `ScreenGui`/`GuiObject` back into the editor.

## Project layout

Built with [Argon](https://argon.wiki). The entry point `src/init.server.luau`
becomes a `Script` named **FigBlox** with every module nested inside it:

```
src/
  init.server.luau      → Script "FigBlox" (plugin entry)
  Core/                 → Signal, Util, NodeTypes, Document, History, Store, Serializer
  UI/                   → Theme, Create, Drag, Widgets, ColorPicker
  Editor/               → Renderer, Canvas, Handles, Toolbar, LayersPanel, PropertiesPanel, App
```

## Build & run

This is a **plugin**, so build it into Studio's local Plugins folder:

```bash
# one-off build into the Studio plugins folder
argon build FigBlox.project.json --plugin

# live dev loop: rebuild into the plugins folder on every change
argon build FigBlox.project.json --plugin --watch
```

Then in Roblox Studio open any place — a **FigBlox** button appears on the
plugin toolbar. Click it to toggle the editor widget.

> Note: do not use `argon serve` for this project. Live-sync injects the code into
> the DataModel where the `plugin` global doesn't exist; `--plugin` installs it as
> a real plugin so `plugin` is available. Studio auto-reloads local plugins when
> the `.rbxm` changes, so `--plugin --watch` is the dev loop.

To produce a distributable model instead of installing locally:

```bash
argon build FigBlox.project.json --output FigBlox.rbxm
```

## Quick start (in Studio)

1. Click **FigBlox** on the toolbar to open the editor.
2. Use the toolbar shapes to insert elements; drag/resize them on the canvas.
3. Tune them in **Properties** (everything defaults to Scale).
4. Click **Export** to drop a real `ScreenGui` into `StarterGui`.
5. Or select an existing `ScreenGui` in the Explorer and click **Import** to edit it.

## Selection (like Figma)

- **Click** selects the outermost group/element; **double-click** drills one level
  deeper; **Ctrl-click** selects the deepest element directly.
- **Shift-click** adds/removes from the selection; **drag on empty space** is a
  marquee select. Hovering shows a highlight of what a click would select.
- **Drag** a selected element to move it (press-hold-release). While moving or
  resizing, edges/centers **snap** to siblings and the artboard with red guides —
  hold **Alt** to bypass snapping, **Shift** to constrain to one axis.

## Shortcuts (while the widget is focused)

| | |
|---|---|
| Insert | `R`/`F` Frame · `O` Ellipse · `T` Text · `B` Button · `I` Image |
| Edit | `Delete`/`Backspace` remove · `Ctrl+D` duplicate · `Ctrl+G` group · `Esc` deselect |
| History | `Ctrl+Z` undo · `Ctrl+Shift+Z` / `Ctrl+Y` redo |
| Select | `Ctrl+A` select all |
| Order | `Ctrl+]` / `Ctrl+[` forward/back · `Ctrl+Shift+]` / `Ctrl+Shift+[` front/back |
| Move | Arrow keys nudge 1px · `Shift`+Arrow nudge 10px |
| Zoom | `Ctrl+=` / `Ctrl+-` in/out · `Shift+0` 100% · `Shift+1` fit |
