# Third-party notices

OrcaSlicer for iPad is published under the [GNU Affero General Public License, version 3](../LICENSE.txt), like OrcaSlicer itself. This page names the other people's work in it. The full license texts are in the projects linked here; those of the libraries that OrcaSlicer carries along are in `deps/` and `deps_src/`.

## What the port is made from

| Project | License | What is used |
|---|---|---|
| [OrcaSlicer](https://github.com/OrcaSlicer/OrcaSlicer) v2.5.4, by SoftFever and contributors. It builds on [Bambu Studio](https://github.com/bambulab/BambuStudio), [PrusaSlicer](https://github.com/prusa3d/PrusaSlicer), [SuperSlicer](https://github.com/supermerill/SuperSlicer) and [Slic3r](https://github.com/slic3r/Slic3r) | AGPL-3.0 | The engine (libslic3r), the toolpath viewer's data part (libvgcode), the print-host clients, the rules in its interface code (compiled from the original files, some function by function), the printer profiles, texts, images and icons. The icons in `App/OrcaSlicerPad/Assets.xcassets/OrcaIcons` are OrcaSlicer's, some recoloured for dark mode |
| [orcaslicer-android](https://github.com/LucasCoraca/orcaslicer-android), by Lucas Coraca | AGPL-3.0 | The start of `Core/`: 117 source files in `src`, `shim` and `tools`, and `layout/layout_overrides.json`. Changes are marked `iOS:` or `ORCA_IOS`. Its license is kept as [`Core/LICENSE.orcaslicer-android`](Core/LICENSE.orcaslicer-android). `deps/deps-ios.cmake` follows its `deps-android.cmake`; two of the app's panels (texture displacement and the UV editor) and many touch patterns follow the Android app |
| [SolveSpace](https://solvespace.com)'s constraint solver, as extracted in [SolveSpaceLib](https://github.com/JacobStoren/SolveSpaceLib) | GPL-3.0 | Sketches |
| [CPython](https://www.python.org) 3.12, built by [BeeWare](https://github.com/beeware/Python-Apple-support) | PSF License 2.0; BeeWare's build scripts BSD-3-Clause | Plugins |
| [Pressure advance pattern](https://github.com/AndrewEllis93/Print-Tuning-Guide), by Andrew Ellis | GPL-3.0 | The calibration of the same name, as in OrcaSlicer |
| [wxWidgets](https://www.wxwidgets.org) | wxWindows Library Licence 3.1 | The list of key codes in `Core/shim/wx/defs.h`. wxWidgets itself isn't in the app |

GPL-3.0 code may be combined with AGPL-3.0 code (section 13 of both licenses).

## Libraries in the app

| Library | License |
|---|---|
| Assimp | BSD-3-Clause |
| Boost | BSL-1.0 |
| CGAL | GPL-3.0-or-later and LGPL-3.0-or-later |
| cereal | BSD-3-Clause |
| curl 8.24.0 | curl license |
| Draco | Apache-2.0 |
| Eigen | MPL-2.0 |
| expat | MIT |
| FreeType | FreeType License |
| GMP, MPFR | LGPL-3.0-or-later |
| libjpeg-turbo | IJG and BSD-3-Clause |
| libnoise | LGPL-2.1-or-later |
| libpng | libpng license |
| NLopt | LGPL-2.1-or-later and MIT |
| oneTBB | Apache-2.0 |
| Open CASCADE Technology | LGPL-2.1 with an exception |
| OpenCV | Apache-2.0 |
| OpenSSL 3.5.10 | Apache-2.0 |
| Qhull | Qhull license |
| pybind11 | BSD-3-Clause |
| bzip2, libFFI, mpdecimal, XZ (with Python) | bzip2 license, MIT, BSD-2-Clause, 0BSD |
| nlohmann/json | MIT |
| Dear ImGui, ImGuizmo | MIT |
| mdns, by Mattias Jansson | Public domain |
| cxmdns, from [CrealityPrint](https://github.com/CrealityOfficial/CrealityPrint) | AGPL-3.0 |
| admesh, AGG, Clipper2, earcut, fast_float, libigl, libnest2d, mcut, md4c, miniz, NanoSVG, qoi, semver and others | See their folders in `deps_src/` |

zlib and libiconv come from Apple's iOS SDK.

This software is based in part on the work of the Independent JPEG Group.

## Fonts

HarmonyOS Sans SC, © Huawei Device Co., Ltd., under the HarmonyOS Sans Fonts License Agreement. It and the other fonts are unchanged copies from OrcaSlicer's `resources/fonts`.

## Bambu Lab

The app contains no Bambu Lab network plug-in and no other closed-source code. Bambu Studio's open-source code reaches this project through OrcaSlicer.

## Names

"OrcaSlicer", "Bambu Lab", "Apple", "iPad" and all other product names belong to their owners. This project is not connected with any of them.
