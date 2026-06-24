# FigBlox — a Figma-style UI editor, built as a Roblox Studio plugin

FigBlox is a Studio plugin that gives you a Figma-like workflow for authoring Roblox
`GuiObject` interfaces: a dockable editor with a **Layers** tree, an interactive
**Canvas** (pan / zoom / drag / resize), and a **Properties** inspector. You design
with **scale-based** layout by default (responsive UI), then **export to real Roblox
Instances** or **import an existing GUI** to keep editing it.

This document is the plan. It explains how Roblox plugins are built, how the Argon
file layout maps to the in-Studio instance tree, the architecture of the editor, and
the full Figma→Roblox feature map with a phased roadmap.

---

## 1. How a Roblox plugin works (and how we build it)

A plugin is just Luau code that Studio runs with a global `plugin` object in scope.
It can create toolbars/buttons (`plugin:CreateToolbar`, `Toolbar:CreateButton`) and
dockable windows (`plugin:CreateDockWidgetPluginGui(id, DockWidgetPluginGuiInfo.new(...))`).
You parent normal `Frame`/`TextLabel`/… instances into the widget to build the UI.

Distribution / dev loop:

- A plugin is a model (`.rbxm`) placed in the local Studio **Plugins** folder. Studio
  runs every `Script`/`LocalScript` inside it as a plugin.
- We develop with **Argon** (a Rojo-compatible sync tool). Argon turns files on disk
  into instances:
  - `*.server.luau` → `Script`, `*.client.luau` → `LocalScript`, `*.luau` → `ModuleScript`.
  - A folder containing `init.server.luau` becomes a `Script` (named after the folder /
    project) **with the other files in that folder as its children**. This is exactly
    what we need: one entry `Script` named `FigBlox` with all modules nested inside it.
- Build the plugin with `argon build --plugin` (drops the `.rbxm` straight into the
  Studio plugins folder) or `argon serve` for live two-way sync. See README.

### Our instance tree (what Studio sees)

```
FigBlox            (Script, the plugin entry — from src/init.server.luau)
├── Core           (Folder)
│   ├── Signal     (ModuleScript)  · tiny event emitter
│   ├── Util       (ModuleScript)  · ids, deep copy, clamp, color/udim math
│   ├── NodeTypes  (ModuleScript)  · node kind registry (class, defaults, icon)
│   ├── Document   (ModuleScript)  · the node tree + tree ops (insert/remove/move/find)
│   ├── History    (ModuleScript)  · snapshot-based undo/redo
│   ├── Store      (ModuleScript)  · single source of truth + mutations + signals
│   └── Serializer (ModuleScript)  · node tree ⇆ Instances, and ⇆ JSON-safe table
├── UI             (Folder)
│   ├── Theme      (ModuleScript)  · Studio-theme-aware colors / metrics / fonts
│   ├── Create     (ModuleScript)  · declarative Instance.new helper
│   ├── Widgets    (ModuleScript)  · buttons, inputs, rows, collapsible sections
│   └── ColorPicker(ModuleScript)  · HSV color picker popup
└── Editor         (Folder)
    ├── Renderer   (ModuleScript)  · materialises the node tree into live canvas Instances
    ├── Canvas     (ModuleScript)  · viewport, pan/zoom, the artboard
    ├── Handles    (ModuleScript)  · selection box + 8 resize handles + move drag
    ├── Toolbar    (ModuleScript)  · top tool/insert strip
    ├── LayersPanel(ModuleScript)  · the docked tree browser
    ├── PropertiesPanel (ModuleScript) · the inspector
    └── App        (ModuleScript)  · lays out the three panels, wires everything
```

---

## 2. Core idea: a document model, rendered live, that round-trips to Instances

The editor never edits live game instances directly while you drag (that would be
fragile and would spam ChangeHistoryService). Instead there is a **document model** —
a plain tree of *nodes* — which is the single source of truth.

```lua
node = {
  id        = "n_17",          -- stable unique id
  kind      = "Frame",         -- key into NodeTypes
  className  = "Frame",        -- the Roblox ClassName it renders/exports as
  name      = "Header",        -- Instance.Name
  locked    = false,           -- editor-only: ignore in canvas hit-testing
  props     = { ... },         -- managed Roblox properties (real datatypes)
  children  = { <node>, ... },
}
```

- The **Renderer** walks the tree and builds matching Instances inside the Canvas
  artboard, keeping an `id → Instance` map so selection handles can read
  `AbsolutePosition`/`AbsoluteSize`.
- **Export** (`Serializer.toInstances`) builds the same tree under a real parent
  (a `ScreenGui` in `StarterGui`, or the currently selected instance) and commits it
  through `ChangeHistoryService` so Studio's own undo works.
- **Import** (`Serializer.fromInstance`) reads a selected `ScreenGui`/`GuiObject` into
  a document so you can keep editing existing UI — this is the "browse GUI" path.
- A JSON-safe encode/decode (`Serializer.encode/decode`) powers autosave to
  `plugin:SetSetting` and copy/paste.

Modifiers (`UICorner`, `UIStroke`, `UIGradient`, `UIListLayout`, `UIGridLayout`,
`UIPadding`, `UIAspectRatioConstraint`) are modelled as ordinary child nodes so the
model stays uniform and round-trips losslessly. The Layers panel hides them by default
(toggle to reveal); the Properties panel surfaces friendly editors that create/update
those child nodes on demand (e.g. the "Corner radius" slider manages a `UICorner` child).

### Why scale, not offset

Figma layouts are relative. Roblox `UDim2` carries both `Scale` (fraction of parent)
and `Offset` (pixels). FigBlox **defaults every position/size to Scale** so designs are
resolution-independent, which is what makes a single layout look right on phone and
desktop. The inspector shows Scale as the primary field (Offset is available but
secondary), new elements are created with scale sizes, and drag/resize math converts
pixel deltas into scale deltas relative to the parent's absolute size. The artboard is
rendered at a chosen reference resolution and zoomed with a single `UIScale`, so
scale-based children scale perfectly while you zoom.

---

## 3. Data flow

```
user input ─▶ Store mutation ─▶ History.snapshot ─▶ Store.changed signal
                                                          │
        ┌─────────────────────────────────────────────────┼───────────────┐
        ▼                         ▼                         ▼               ▼
   Renderer (rebuild        LayersPanel (rebuild      PropertiesPanel   Handles
   canvas instances)         tree rows)                (rebuild fields)  (reposition)
```

`Store` is the only thing that mutates the document. Every mutation goes through it,
which (a) records an undo snapshot and (b) fires `Store.changed` with a tag
(`"document"`, `"selection"`, or `"view"`) so each panel can cheaply decide whether to
refresh. Panels are dumb renderers of store state — no panel talks to another panel.

---

## 4. Figma → Roblox feature map

| Figma concept            | Roblox mapping in FigBlox                                            | Phase |
|--------------------------|---------------------------------------------------------------------|-------|
| Frame / Artboard         | Root "Screen" node (reference resolution) → `ScreenGui` on export    | 1 |
| Rectangle                | `Frame` (+ optional `UICorner`)                                      | 1 |
| Ellipse                  | `Frame` + `UICorner` radius `1.0`                                    | 1 |
| Text                     | `TextLabel`                                                          | 1 |
| Button                   | `TextButton` / `ImageButton`                                         | 1 |
| Input field              | `TextBox`                                                            | 1 |
| Image                    | `ImageLabel` (asset id)                                              | 1 |
| Group / nesting          | `Frame` containing children                                          | 1 |
| Scroll area              | `ScrollingFrame`                                                     | 1 |
| Fill (solid)             | `BackgroundColor3` + `BackgroundTransparency`                        | 1 |
| Fill (gradient)          | `UIGradient` (color + transparency sequence, rotation)              | 2 |
| Stroke / border          | `UIStroke` (color, thickness, transparency)                         | 1 |
| Corner radius            | `UICorner`                                                           | 1 |
| Opacity                  | `*Transparency` (1 − alpha)                                          | 1 |
| Rotation                 | `Rotation`                                                           | 1 |
| Constraints / responsive | Scale `UDim2` + `AnchorPoint` + `UIAspectRatioConstraint`           | 1/2 |
| Auto layout              | `UIListLayout` / `UIGridLayout` + `UIPadding`                       | 2 |
| Z-order                  | sibling order + `ZIndex`                                             | 1 |
| Layers panel             | LayersPanel tree (select, rename, hide, lock, reorder)              | 1 |
| Color styles / tokens    | named palette stored in document; apply to fills                    | 3 |
| Text styles              | named text presets                                                   | 3 |
| Components / instances    | reusable node templates with overrides                              | 3 |
| Align & distribute       | toolbar ops over multi-selection                                    | 2 |
| Snapping & guides        | snap to artboard edges / siblings / grid                           | 2 |
| Drop shadow / blur       | shadow via 9-slice `ImageLabel`; blur not supported (approximate)   | 3 |
| Boolean ops / pen / vector | not supported (out of scope for Roblox GUI)                       | — |
| Undo / redo              | snapshot history in-editor; `ChangeHistoryService` on export        | 1 |
| Export                   | `Serializer.toInstances` → StarterGui / selection                  | 1 |
| Import ("browse GUI")    | `Serializer.fromInstance` of a selected GUI                         | 1 |
| Autosave / persistence   | `plugin:SetSetting` via JSON-safe encode                           | 2 |

## 5. Roadmap / phases

- **Phase 1 (this commit):** plugin scaffold + dock widget, theme, store + history,
  document model, all Phase-1 node kinds, live canvas with pan/zoom, click-select,
  drag-move, 8-handle resize (scale-based), Layers tree (select/rename/hide/lock/
  reorder/delete/duplicate), Properties inspector (transform, fill, stroke, corner,
  text, image, z-index), insert toolbar, export to Instances, import from selection,
  undo/redo.
- **Phase 2:** auto layout editors, gradients, align/distribute, snapping & smart
  guides, multi-select transforms, marquee selection, JSON autosave, copy/paste.
- **Phase 3:** color/text styles & tokens, reusable components, shadow effects,
  device presets, plugin settings (grid size, default fonts), keyboard shortcuts.

## 6. Conventions

- Modules find the plugin root with `script:FindFirstAncestor("FigBlox")` and require
  siblings as `FigBlox.Core.X` / `FigBlox.UI.X` / `FigBlox.Editor.X`.
- Plugin chrome (panels, buttons) uses pixel `Offset` and Studio theme colors.
  Designed content (the artboard children) uses `Scale`.
- All document mutation goes through `Store`. Panels only read store state and call
  store methods. No cross-panel coupling.
