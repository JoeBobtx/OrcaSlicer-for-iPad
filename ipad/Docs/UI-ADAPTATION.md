# iPad interface adaptation spec

## The goal
> Make OrcaSlicer for iPad with **the lowest learning curve from the Mac app**, taking full advantage of everything Apple offers to keep it **lean and smooth**. Mimic the standard Orca interface as closely as possible, changing only what the limited screen space requires.

The other requirements agreed in this project still apply. They are listed at the end of this file.

## The rules that keep the learning curve low
1. **Same words.** All labels come from upstream strings, through the core's `translate`. Nothing gets renamed for iPad.
2. **Same icons and colour.** Use Orca's own icons (SVGs from `resources/images`, AGPL) for Orca's tools and the Orca accent **#009688**. Use SF Symbols only for system actions (share, Files, settings).
3. **Same order.** Toolbars, sidebar sections, settings pages and menus keep the Mac order. Smaller windows **fold items away, never rename or reorder them.**
4. **Same controls with a mouse and keyboard.** Left-drag rotates, right- or middle-drag pans, the wheel zooms at the cursor. The menu bar has the Mac's menu names and shortcuts.
5. **Touch adds, never replaces.** Every touch gesture maps to a Mac action, for example long press = right-click and pinch = wheel. A one-time "Coming from the Mac?" card shows the mapping.
6. **Same flows.** Dialogs keep their titles, fields and order. On iPad they appear as sheets or popovers anchored where the Mac's would be.

## Size tiers (by window width, not device)
The M4 11-inch screen is 1210×834 pt in landscape and 834×1210 in portrait. Stage Manager windows can be any size; external monitors are larger.

| Region (Mac) | **Wide** ≥ 1180 pt (landscape, external monitor) | **Medium** 820–1180 pt (portrait, mid windows) | **Compact** < 820 pt (narrow windows) |
|---|---|---|---|
| Top bar: tabs Home · Prepare · Preview · Device · Project | As on the Mac | As on the Mac; Home folds into the app menu | Segmented control: Prepare · Preview · Device, plus "…" |
| Top-right: **Slice plate** ▾ (Slice all) and **Print plate** ▾ (Print all · Export G-code file · Send · Export plate sliced file) | As on the Mac | As on the Mac | Slice button + one menu button; never hidden |
| Left sidebar: Printer (preset, nozzle, plate type) · Filament (slots) · Process (presets, Global/Objects, settings tabs) | Pinned, 320 pt (300 pt at Mac density), adjustable | Slides over the canvas (sidebar toggle; View menu item with the same shortcut) | A sheet with the same sections in the same order |
| Canvas toolbar: add · add plate · orient · arrange · more/fewer instances · split to objects/parts · variable layer height · assembly view | Full | Primary items, the rest in "More" (same order) | A single "Tools" palette |
| Gizmo bar: move · rotate · scale · lay on face · cut · boolean · support/seam/fuzzy-skin/colour painting · texture · text · SVG · measure · assembly · simplify · brim ears | Full, in the Mac's position (check against the reference captures) | Full | One tool button that opens a palette; the active gizmo's panel becomes a bottom sheet |
| Gizmo option panels (ImGui on the Mac) | Floating panel near the gizmo (SwiftUI) | Same | Bottom sheet |
| Plate list (thumbnails at the canvas edge) | As on the Mac | Collapsible strip | Plate picker in the tools palette |
| Preview: legend · layer slider (vertical) · move slider (horizontal) | As on the Mac | Legend collapses to a button | Sliders stay; legend in a sheet |
| Notifications (bottom of the canvas) | As on the Mac | Same | Same, single line |
| View cube (navigator) | As on the Mac | Same | Smaller |

## Landscape and portrait: both first-class
The Mac app only knows landscape-shaped windows; the iPad must also feel right in portrait. On the M4 11-inch, full-screen landscape is 1210×834 pt, which is the **Wide** tier. Full-screen portrait is 834×1210 pt, which is the **Medium** tier, with lots of height.

**Portrait layout (Medium tier with extra height):**
- **Sidebar:** it slides over the canvas from the left, at the same width and with the same sections. A pin button keeps it docked even in portrait; it is remembered per orientation.
- **Top bar:** the tabs and the Slice/Print buttons still fit. Rarely used canvas-toolbar items fold into "More", in the same order.
- **Preview:** the vertical layer slider gets the extra height, which is better than on the Mac. The horizontal move slider stays at the bottom, and the legend collapses to a button.
- **Gizmo panels:** they stand at the bottom of the canvas, at most 60 % of it high, with a handle that folds them to their title, and the view moves until the selected model is clear of them (T77, `UI/PanelDock.swift`). A panel and not a system sheet: a sheet would take the canvas' touches or the panel's. A window narrower than 820 pt has the same.

**Short windows** (landscape with a keyboard, or short Stage Manager windows; vertical size class compact):
- the top bar drops its tab labels and shows icons with tooltips;
- the legend and the notifications shrink.

### Apple's techniques to use for dynamic resizing
1. **Lay out from the window's size, never from orientation or device.** Use `UIWindowScene.effectiveGeometry` and size classes. A rotation is just a size change. Never use `UIScreen.main`, which Apple's iPadOS 26/27 guidance says to drop. Display Zoom ("More Space") and external monitors then just work.
2. **`UISplitViewController` (column style) for sidebar + canvas.**
   - Its behaviour fits the tiers: `.tile` when wide, `.overlay` in portrait or medium, collapsing to a single column when compact. The column widths (minimum, preferred, maximum) are all set to the sidebar's current width; the user changes it with `SidebarResizeHandle` on its trailing edge (drag, or double tap for the standard width).
   - It animates rotation and resizing natively and gives the standard sidebar toggle.
   - Migrate the current hand-made constraint layout to it.
3. **Desktop-class toolbar: `UINavigationItem.style = .editor` with `centerItemGroups`.**
   - When space runs out, iPadOS folds items into an overflow menu **in their original order**, which is exactly our "fold, never reorder" rule, for free.
   - With `customizationIdentifier`, users can also rearrange it the way Mac toolbars allow.
4. **SwiftUI `ViewThatFits` and `AnyLayout`** inside panels: pick the largest layout that fits, and switch layouts (for example an HStack ↔ VStack legend) without losing state.
5. **A smooth Metal view while resizing:**
   - During `isInteractivelyResizing`, keep drawing at the current drawable size; reallocate `drawableSize` only once resizing ends.
   - During rotation, set `CAMetalLayer.presentsWithTransaction = true` and animate alongside the transition coordinator, so the 3D view rotates in sync with no stretched frame. Set it back to `false` afterwards.
   - Update the camera's aspect ratio on every size change. Take `contentsScale` from `traitCollection.displayScale`, because it changes when a window moves to an external monitor.
6. **Minimum window size: ~600×500 pt** (`sizeRestrictions`), not 900×600. A 900 pt minimum is wider than the iPad in portrait (834 pt). The Compact tier covers narrow windows. Support all four orientations; never lock orientation.
7. **Testing both orientations automatically:**
   - The scripted flow calls `windowScene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))`, then `.landscape`, and screenshots each screen in both.
   - It also screenshots a narrow (Compact) and a short window. Emulate those in debug builds, for example by temporarily constraining the root view, if the system can't force a size.
8. **Lean when not in focus:** a window that isn't key (another Stage Manager window is active) drops to a low frame rate and draws only on change.

## Density: touch vs pointer 
The controls in the first screenshots were a bit large. Measured there in Touch density:
- sidebar rows ~47 pt;
- pickers ~45 pt;
- toolbar buttons ~45 pt;
- sidebar 320 pt wide until the user drags its edge.

The rule from now on: **draw controls smaller, keep the touch target at Apple's 44 pt minimum by enlarging the invisible hit area.**

| | **Touch** (default without a pointer) | **Mac** (mouse or trackpad in use) |
|---|---|---|
| Visible rows, pickers, toolbar buttons | **34–36 pt** | **26–28 pt** |
| Hit area | ≥ 44 pt (invisible padding) | = visible size (a pointer is precise) |
| Toolbar icon glyph | 20–22 pt | 18 pt |
| Sidebar width (until the user drags its edge: 280 pt to half the window, 560 pt at most) | 320 pt | 300 pt |
| Sidebar text | 15 pt labels, 13 pt secondary | 13 pt, like the desktop |
| Top bar height (below the window controls) | ~48 pt | ~40 pt |

How, with Apple's tools:
- In SwiftUI: `.controlSize(.small)` (Mac) / `.regular` (Touch), with `.contentShape(...)` enlarged so the hit area reaches 44 pt.
  - `.buttonStyle(.pointer)` does that by itself with a finger (T76, `UI/HitRoom.swift`). System buttons in panels: `.smallControl()`. Icon rows whose targets would overlap: `.fingerRoom(w:h:)`.
- In UIKit: `UIButton.Configuration` with tighter content insets, and hit-testing extended through `point(inside:with:)`.
- Size everything with `UIFontMetrics`/Dynamic Type, so accessibility text sizes still scale up.
- Settings keeps its override: Auto, Touch or Mac. Auto switches to Mac density on the first pointer event, as round 2 already does.

## Lean and smooth (Apple's platform)
- Redraw at up to 120 Hz only while something moves. Idle means no frames.
- Precompiled `.metallib`. Evaluate Metal 4 and MetalFX (see ARCHITECTURE).
- Settings pages load lazily. Long lists (2,000+ filaments) are virtualized and searchable.
- Watch memory with `os_proc_available_memory()`. Free Preview and GPU buffers for windows in the background.
- State restoration per window. BGContinuedProcessingTask for long slices, with system progress.
- Pointer hover effects, Pencil hover and squeeze, context menus, drag and drop from Files.

## Other agreed requirements (do not drop)
- **iPad only.** Built from source and signed by its user (AGPL; no App Store).
- **Windows:** resizable, Stage Manager, external monitors, multiple windows.
- **Input:** touch, Pencil, keyboard, mouse and trackpad.
- **Data:**
  - the same profiles as the desktop, synced live through **Orca Cloud**;
  - projects, models, G-code and a presets backup in a user-picked **iCloud Drive folder**.
- **Printer:** sends to the printer hosts the desktop app knows.
- **Slicing:** results match the desktop engine (upstream libslic3r, unchanged).
- **Reliability:**
  - no crashes from engine errors (the crash guard);
  - memory fits the **8 GB** M4 iPad Pro;
  - tracks upstream Orca updates over time.
