# OrcaSlicer for iPad

**OrcaSlicer, running natively on the iPad.** Import a model, arrange the plate, change any setting, slice on the iPad itself, check the toolpaths and send the G-code to your printer. No computer and no slicing server involved.

> [!IMPORTANT]
> This is an **unofficial** port by JoeBob and Claude. It is not made, checked or supported by the OrcaSlicer team or by OrcaSlicer Pte Ltd. Please report problems with the iPad app [here](https://github.com/JoeBobtx/OrcaSlicer-for-iPad/issues), not to them. The original program is at [OrcaSlicer/OrcaSlicer](https://github.com/OrcaSlicer/OrcaSlicer).

<p align="center"><a href="https://buymeacoffee.com/joebob"><img src="../ipad/Docs/images/tip-button.svg" width="220" alt="Buy me a coffee"></a></p>
<p align="center"><sub>Tips go to JoeBob for the iPad port, not to the OrcaSlicer team.</sub></p>

![A sliced 3DBenchy in the Preview tab on an iPad](../ipad/Docs/images/preview.jpg)

## Contents

- [What it does](#what-it-does)
- [iPad features](#ipad-features)
- [What doesn't work yet](#what-doesnt-work-yet)
- [Known issues](#known-issues)
- [Install it](#install-it)
- [Privacy](#privacy)
- [Help out](#help-out)
- [Support the project](#support-the-project)
- [Credits and license](#credits-and-license)

## What it does

- **The same engine.** It slices with OrcaSlicer 2.5.4's own code. In our comparison with the desktop program, 21 test models came out equal in layers, filament and seams.
- **The same settings and profiles.** All of OrcaSlicer's printer, filament and process profiles are included, with the same settings pages, rules and wording. An object, a part or a height range can have its own process settings, and you can change several at once. Projects (`.3mf`) open on both sides.
- **The same tools.** Move, rotate, scale, cut, paint supports and seams, colour painting, text, SVG, measuring, assembly, variable layer height, sketch-based design, calibrations and more.
- **Made for the iPad.** You can use your fingers, an Apple Pencil, a keyboard, a mouse or a trackpad. See [iPad features](#ipad-features).
- **Drawn with Metal.** A preview with 8.8 million vertices runs at about 100 frames per second on an M4 iPad Pro.
- **Python plugins**, with the limits below.
- **Orca Cloud** sign-in and preset sync, if you want it.

## iPad features

- **Touch.** One finger turns the view, two fingers move and zoom it, and a long press opens a model's menu. Small buttons react to a finger-sized area around them. Swiping three fingers left or right undoes or redoes.¹
- **Apple Pencil.** Paint supports, seams and colours, or sketch, with the Pencil while a finger moves the view. Your resting palm does nothing. In the paint tools, a double tap switches to the eraser and back. Squeezing a Pencil Pro opens a menu at its tip.
- **Keyboard.** OrcaSlicer's keyboard shortcuts work, and you can change them.¹ The desktop program's menus are in the iPad's menu bar.
- **Mouse and trackpad.** Drag with the right button to move the view, and right-click for menus. Scroll or pinch to zoom, and point at a button to see what it does.¹ The controls get more compact while you use a pointer.¹
- **Portrait, landscape and window sizes.¹** The layout follows the size of the window. In portrait, a tool's panel moves below the model. Drag the sidebar's edge in Prepare to make it wider or narrower.
- **Files.** Open models and projects from the Files app, or drop them on the window.¹ Your projects can be kept in a folder you choose, such as one in iCloud Drive. If iPadOS closes the app while you use another one, your project comes back the next time you open it, unsaved changes included.
- **Speed.** The 3D view draws at up to 120 frames per second, and iPadOS can run the app in Game Mode.
- **More than one window.** File > New Window opens another window on the same project, so one can show Prepare and the other Preview. Each keeps its own view, but [a few things are shared](#known-issues).
- **External monitor.** On an iPad that can extend its desktop to a monitor, you can move the app's window there and it adapts to that screen. This works on a real monitor. There is no special second-screen view yet, such as a Preview that opens on the monitor by itself.

¹ Passed our tests in the iPad Simulator, but nobody has confirmed it on a real iPad yet.

## What doesn't work yet

- **Printing over the network is barely tested on real printers.** Moonraker (Klipper), OctoPrint, PrusaLink, Duet and the other hosts are built from OrcaSlicer's own code, but most were only tested against simulated printers. Reports are welcome.
- **NumPy for plugins** is not included.
- **3Dconnexion devices** and the **update check** are missing.

Some things can't work unless Apple or Bambu Lab changes something:

- **Bambu Lab cloud features.** There is no Bambu login, cloud printing, AMS sync or remote control. Bambu's network plug-in is closed source and does not exist for the iPad. Profiles for Bambu printers are included, and you can export the G-code.
- **Post-processing scripts, and plugins that install packages or start other programs.** iPadOS doesn't allow an app to do that.

## Known issues

*As of December 30, 2026.* Most of the app was checked by automated runs in the iPad Simulator, and by one person on one iPad. Please look here before you [report a problem](https://github.com/JoeBobtx/OrcaSlicer-for-iPad/issues/new/choose).

**Not tested enough yet**

- **Real prints.** The app hasn't been through a full test with real prints. Look at the preview before you print, and stay with the printer for the first layers.
- **Other iPads.** The only real iPad it has run on is an 11-inch iPad Pro with an M4 chip. An iPad with less memory may not manage big models.
- **Reading the loaded filaments from the printer** was only tested with simulated printers.
- **Orca Cloud.** Signing in works. Syncing both ways was only tested against a simulated server. The app starts with "Download only", which writes nothing to your account. If you turn that off, try it with one test preset first.
- **Keyboard shortcuts, zooming with a mouse or trackpad, plugins and Change Folder** work in the Simulator, but nobody has confirmed them on a real iPad. The same goes for the other [iPad features](#ipad-features) marked ¹.
- **Some marks in Preview.** Seams, retractions and wipes show in our tests. Filament changes, color changes, pauses and custom G-code are drawn the same way, but no test print had any of them yet.
- **The build instructions.** Every step has been used, but not yet all in a row from a fresh download. If one fails, please tell us which.

**Limits you will notice**

- **Two windows share a few things.** With two windows open, the Assembly view, the Design tab, and the plate and layer sliders in Preview are the same in both.
- **Settings under Process > Objects.** With nothing selected, you don't get the plate's settings there as on the desktop; use the plate's own settings button. For printers with two nozzles, the button that copies an object's values from one nozzle to the other is missing.
- **Layer height in a process profile.** Unlike the desktop, the app doesn't warn you when the value is outside your printer's limits. For an object's own layer height it does.
- **Slicing and uploading pause when you leave the app or the iPad locks.** Keep the app on the screen during a long slice.
- **"Browse" for a printer on your network will probably find nothing.** iPadOS allows that search only with a permission from Apple that free accounts can't get. Type the printer's address instead.
- **The app is in English only.** The desktop program's translations are not included yet.
- **With a free Apple account, the app stops opening after 7 days.** Install it again from the Mac; your files and settings stay.

**Your private details**

- **Printer passwords and API keys** are stored with your printer presets, as on the desktop, and not in the Keychain. They can be in the iPad's backups and in presets you export.
- **Don't pass on the app you built.** It contains folder names from your Mac, often with your user name in them. Share the link to this page instead.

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

Tips go to JoeBob, for the iPad port only, and not to the OrcaSlicer team. The slicer itself is that team's work, and they [take sponsors too](https://github.com/OrcaSlicer/OrcaSlicer#readme).

## Credits and license

OrcaSlicer for iPad is free software under the [GNU Affero General Public License, version 3](../LICENSE.txt). If you give the app to someone else, you must offer them its source code too.

It stands on the work of others:

- **[OrcaSlicer](https://github.com/OrcaSlicer/OrcaSlicer)** by SoftFever and its contributors, which grew out of Bambu Studio, PrusaSlicer, SuperSlicer and Slic3r. This repository is a fork of it: the branch `ipad` starts at the release v2.5.4, and nearly everything of ours is in the folder [`ipad/`](../ipad).
- **[orcaslicer-android](https://github.com/LucasCoraca/orcaslicer-android)** by Lucas Coraca, the Android port. Much of the C++ layer between the engine and the app comes from it.
- The libraries in **[THIRD_PARTY_NOTICES.md](../ipad/THIRD_PARTY_NOTICES.md)**.

The iPad port itself is made by JoeBob ([JoeBobtx](https://github.com/JoeBobtx)) and Claude, an AI model made by Anthropic, working together as a team. JoeBob leads the project and tests it on a real iPad, and Claude writes the port's new code. It is not an Anthropic project.

"OrcaSlicer" and its logo belong to their owners. They are used here to say what this program is a port of, not to suggest that they endorse it. All other product names belong to their owners too.
