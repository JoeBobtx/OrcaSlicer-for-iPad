# OrcaSlicer for iPad

**OrcaSlicer, running natively on the iPad.** Import a model, arrange the plate, change any setting, slice on the iPad itself, check the toolpaths and send the G-code to your printer. No computer and no slicing server involved.

> [!IMPORTANT]
> This is an **unofficial** port by one person. It is not made, checked or supported by the OrcaSlicer team or by OrcaSlicer Pte Ltd. Please report problems with the iPad app [here](https://github.com/JoeBobtx/OrcaSlicer-for-iPad/issues), not to them. The original program is at [OrcaSlicer/OrcaSlicer](https://github.com/OrcaSlicer/OrcaSlicer).

<p align="center"><a href="https://buymeacoffee.com/joebob"><img src="../ipad/Docs/images/tip-button.svg" width="220" alt="Buy me a coffee"></a></p>

![A sliced 3DBenchy in the Preview tab on an iPad](../ipad/Docs/images/preview.jpg)

## What it does

- **The same engine.** It slices with OrcaSlicer 2.5.4's own code. In our comparison with the desktop program, 21 test models came out equal in layers, filament and seams.
- **The same settings and profiles.** All of OrcaSlicer's printer, filament and process profiles are included, with the same settings pages, rules and wording. Projects (`.3mf`) open on both sides.
- **The same tools.** Move, rotate, scale, cut, paint supports and seams, colour painting, text, SVG, measuring, assembly, variable layer height, sketch-based design, calibrations and more.
- **Made for touch.** Fingers, Apple Pencil, trackpad, mouse and keyboard all work, in landscape and portrait.
- **Drawn with Metal.** A preview with 8.8 million vertices runs at about 100 frames per second on an M5 iPad Pro.
- **Python plugins**, with the limits below.
- **Orca Cloud** sign-in and preset sync, if you want it.

## What doesn't work yet

- **Printing over the network is barely tested on real printers.** Moonraker (Klipper), OctoPrint, PrusaLink, Duet and the other hosts are built from OrcaSlicer's own code, but most were only tested against simulated printers. Reports are welcome.
- **NumPy for plugins** is not included.
- **3Dconnexion devices** and the **update check** are missing.

Some things can't work unless Apple or Bambu Lab changes something:

- **Bambu Lab cloud features.** There is no Bambu login, cloud printing, AMS sync or remote control. Bambu's network plug-in is closed source and does not exist for the iPad. Profiles for Bambu printers are included, and you can export the G-code.
- **Post-processing scripts, and plugins that install packages or start other programs.** iPadOS doesn't allow an app to do that.

## Install it

There is no App Store version and no ready-made download. You build the app on a Mac and install it on your own iPad. A free Apple account is enough, but Apple then makes you reinstall it every 7 days.

You need an iPad with iPadOS 26 or later, and a Mac with Xcode. Allow about an hour for the first build. **[Build instructions](../ipad/BUILDING.md)**

Why not the App Store? OrcaSlicer's license (AGPL-3.0) and Apple's store terms are widely seen as incompatible, and the code has many owners who would all have to agree to an exception.

## Privacy

The app has no ads, no analytics and no tracking. It contacts your printers, and Orca Cloud if you sign in. **[Privacy note](../ipad/PRIVACY.md)**

## Help out

- **Found a bug?** [Open an issue](https://github.com/JoeBobtx/OrcaSlicer-for-iPad/issues/new/choose). Check first whether the desktop program does the same: if it does, the bug belongs to [OrcaSlicer](https://github.com/OrcaSlicer/OrcaSlicer/issues).
- **Found a security problem?** Please [report it privately](https://github.com/JoeBobtx/OrcaSlicer-for-iPad/security/advisories/new). See the [security policy](SECURITY.md).
- **Want to change something?** Start with [CONTRIBUTING.md](CONTRIBUTING.md) and the [code overview](../ipad/Docs/ARCHITECTURE.md).

## Support the project

This port is a spare-time project, written with a lot of help from AI (Anthropic's Claude), which costs money to run. If the app is useful to you, a tip helps to pay for it:

<p align="center"><a href="https://buymeacoffee.com/joebob"><img src="../ipad/Docs/images/tip-button.svg" width="300" alt="Buy me a coffee"></a></p>

Tips are for the iPad port only. The slicer itself is the work of the OrcaSlicer team, who [take sponsors too](https://github.com/OrcaSlicer/OrcaSlicer#readme).

## Credits and license

OrcaSlicer for iPad is free software under the [GNU Affero General Public License, version 3](../LICENSE.txt). If you give the app to someone else, you must offer them its source code too.

It stands on the work of others:

- **[OrcaSlicer](https://github.com/OrcaSlicer/OrcaSlicer)** by SoftFever and its contributors, which grew out of Bambu Studio, PrusaSlicer, SuperSlicer and Slic3r. This repository is a fork of it: the branch `ipad` starts at the release v2.5.4, and nearly everything of ours is in the folder [`ipad/`](../ipad).
- **[orcaslicer-android](https://github.com/LucasCoraca/orcaslicer-android)** by Lucas Coraca, the Android port. Much of the C++ layer between the engine and the app comes from it.
- The libraries in **[THIRD_PARTY_NOTICES.md](../ipad/THIRD_PARTY_NOTICES.md)**.

"OrcaSlicer" and its logo belong to their owners. They are used here to say what this program is a port of, not to suggest that they endorse it. All other product names belong to their owners too.
