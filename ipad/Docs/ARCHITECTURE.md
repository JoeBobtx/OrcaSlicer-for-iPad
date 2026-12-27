# How the iPad app is built

OrcaSlicer's engine is C++ and works without a window. Its interface is made with wxWidgets, which does not exist for the iPad. So this port keeps the engine as it is, replaces the interface with a native one, and puts a C++ layer between the two.

```
App/            Swift: UIKit shell, SwiftUI panels, canvas and touch input
   |  commands as JSON            ^  events (progress, slice results, questions)
Core/Bridge/    Objective-C++: the only door between Swift and C++
   |
Core/src/       OrcaCore, C++: projects, presets, settings rules, tools, printers, cloud
Core/Metal/     the renderer: plate, models, toolpaths
   |
libslic3r       OrcaSlicer's engine, from the top folder of this repository
```

## The engine

`src/libslic3r` is OrcaSlicer's own code. The first commits of the branch `ipad` after the release hold every change to code outside `ipad/`, and they are all about building for iPadOS. OpenVDB is left out, so hollowing for resin printers is not available.

Not everything outside the engine is about windows. A lot of OrcaSlicer's interface code holds rules: which settings are shown, what a change implies, how a printer is reached. The core compiles that code from the original files, against small stand-ins for the wxWidgets headers in `Core/shim`. Where a file mixes rules and windows, `Core/tools/extract_functions.py` picks out single functions at build time. The settings pages come from OrcaSlicer's `Tab.cpp` in the same way. This keeps the wording and the behaviour equal, and a new release needs less work.

## The core

`Core/src` began as the core of the [Android port](https://github.com/LucasCoraca/orcaslicer-android). Changes made to it for the iPad are marked `iOS:` or `ORCA_IOS`.

- **Commands.** Swift calls the core with a name and JSON. Each file in `Core/src` registers its own commands. They are listed in [contracts/commands.md](contracts/commands.md).
- **Events.** Slicing, importing and other long work run on background threads and report through events: [contracts/events.md](contracts/events.md). Questions that the desktop shows as dialogs arrive as events too, and the core waits for the answer.
- **View.** The camera, picking, dragging and the tools' geometry are C++. Swift passes on touches and pointer moves.

## The bridge

Swift can't catch C++ exceptions, and the engine uses them, even for a cancelled slice. So every call through `Core/Bridge` and every background job is wrapped: an exception becomes an error or an event, not a crash. Keep it that way when you add a call. The interface is in [`Core/Bridge/include`](../Core/Bridge/include).

## The renderer

`Core/Metal` draws with Metal. The toolpaths' data comes from OrcaSlicer's libvgcode, without its OpenGL part. A frame is drawn only when something changed. Large previews skip the segments that nobody can see.

## The app

- `UI/` holds the screens. The shell is UIKit, most panels are SwiftUI.
- `Canvas/` turns fingers, Apple Pencil, trackpad, mouse and keys into view and tool actions.
- `Model/` keeps the state the panels show, filled from the core's events.
- `Storage/` handles files. The core works only with a local copy. The folder you pick in iCloud Drive or Files is read and written with Apple's file coordination.
- `Mock/` is a stand-in engine, for work on the interface without building the C++ part.
- `Testing/` runs scripted tests inside the app.

The interface follows the desktop program as closely as the screen allows: [UI-ADAPTATION.md](UI-ADAPTATION.md) and [TOUCH_UX_SPEC.md](../TOUCH_UX_SPEC.md).

## Printers, cloud and plugins

- Sending to printers uses OrcaSlicer's own clients. Bambu Lab's cloud and network plug-in are not included.
- The Orca Cloud sign-in opens in the browser and returns to the app through an address on the iPad itself (`localhost`).
- Plugins run in CPython 3.12 inside the app. iPadOS doesn't let an app start other programs or load new binaries, so plugins that need either don't work.

## Names in the comments

Comments mention "round 5", "r2-core", "T45" and similar. These are labels from this project's own development notes, which are not in the repository. You can ignore them.

## Moving to a new OrcaSlicer release

The branch `main` follows the official repository. To update, merge the new release's tag into `ipad`, build the libraries again, and look at three places: the changes to `deps/` and `src/`, the functions that `extract_functions.py` picks out, and the settings pages. The build stops with a message when a picked function no longer exists.
