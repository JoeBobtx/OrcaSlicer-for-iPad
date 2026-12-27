# How the app and the core talk

The Swift app (`App/`) and the C++ core (`Core/`) meet only here: `Core/Bridge/include/OrcaCore.h` has the Objective-C
protocols `OCEngine` and `OCViewport`, the factory and the errors; [commands.md](commands.md) has the commands with their
arguments and results, [events.md](events.md) the events, [cad.md](cad.md) the experimental Design tool. The header grows
by addition only.

## Threading
- `call` runs on the core's serial engine queue. The Android core's commands assume a single engine thread plus slicing workers, sharing one recursive mutex. Completions and events arrive on the **main queue**.
- `pure` runs synchronously on the caller's thread without the lock.
- `OCViewport` runs entirely on the **main thread**. The app's `CADisplayLink` calls `drawFrame`. The viewport may briefly wait on the engine mutex while a command runs, which is acceptable. While a question waits for the app's answer, the viewport never waits on that mutex (events.md, "Questions wait for the app's answer").
- Long work runs as core jobs that report through events (`progress`, `slice`, `project`), never by blocking `call`: import, arrange, slice, export.

## Crash guard
No C++ exception crosses the header.
- Each bridge method wraps its body in `try { } catch (const std::exception&) { } catch (...) { }`.
- Each job thread has its own catch-all, and its failures arrive as events.
- Errors map to `OCErrorCode` and carry the C++ type name (`OCErrorCxxTypeKey`) and the command (`OCErrorCommandKey`).

## Metal surface
- The app owns:
  - a `UIView` whose `layerClass` is `CAMetalLayer`;
  - the `MTLDevice` (`MTLCreateSystemDefaultDevice()`);
  - a `CADisplayLink` with `preferredFrameRateRange` up to 120 Hz.
- The core sets the layer's pixel format, requests drawables and encodes frames.
- `drawFrame` returning NO lets the app pause the display link. A `redraw` event or any input resumes it.
- Shaders ship as `OrcaCore.metallib` in the resources folder passed to `+engineWithResources:…`.

## Input mapping (`App/OrcaSlicerPad/Canvas/InputRouter.swift`, mirroring the Android port's `GLView.kt` plus the desktop's mouse)
| Input | Viewport call |
|---|---|
| Tap (touch / Pencil) or left click | `pickAtX:y:` then a select command |
| 1-finger drag, or left-drag | `dragStartAtX:y:`. If it returns NO: `orbitByDX:dy:` |
| 2-finger touch drag, right- or middle-drag, two-finger trackpad scroll with ⌥ | `panByDX:dy:` |
| Pinch (touch or trackpad), mouse wheel, two-finger trackpad scroll | `zoomBy:atX:y:` |
| Long press (touch), right click / secondary click | `pickAtX:y:`, then a native context menu (UIContextMenuInteraction) |
| Pointer or Pencil hover | `hoverAtX:y:` (NAN on exit) |
| Shift on a hardware keyboard | `setShift:` |
| Menu-bar shortcuts | engine commands (the same names the menus use) |

- Gestures use UIKit recognizers (`allowedScrollTypesMask` for wheel and trackpad, `buttonMask` for secondary clicks).
- The mapping lives in one Swift type, so later rounds can tune it.

## Packaging
- `Scripts/build-orcacore.sh package` builds `OrcaCore.xcframework` (iOS device arm64 + Simulator arm64, static) plus a `OrcaCoreResources/` folder (`OrcaCore.metallib`, the profiles and the other resources).
- Both go into `DepsBuild/`, which git ignores.
- The app links the framework only when its `ORCA_CORE` build setting is on, and copies the resources into the app bundle.

## Paths
- The core only ever sees **local sandbox paths**.
- The app handles the iCloud Drive folder: picking it, the bookmark, coordinated copies in and out.
- Import: the app copies the file from the folder into its working directory, then passes that path.
- Export: the core writes locally, then the app copies the result into the folder.
