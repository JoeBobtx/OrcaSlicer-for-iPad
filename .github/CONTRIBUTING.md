# Contributing to OrcaSlicer for iPad

Thank you for looking into it. This is a small spare-time project, so answers can take a while.

## Where a change belongs

- **How the slicer works** (G-code, supports, profiles, a setting's meaning): please offer it to [OrcaSlicer](https://github.com/OrcaSlicer/OrcaSlicer). The iPad app gets it with the next release.
- **The iPad app** (touch, layout, drawing, files, printer connections on the iPad): here, in the folder `ipad/`.

The code outside `ipad/` and `.github/` stays as close to the official release as possible. The few commits there only make it build for iPadOS.

## Before you start

- For anything larger than a fix, open an issue first, so that we don't both work on it.
- Read the [code overview](../ipad/Docs/ARCHITECTURE.md) and the [build instructions](../ipad/BUILDING.md).
- The aim is to match the desktop program. When in doubt, do what OrcaSlicer does, with the same words. [UI-ADAPTATION.md](../ipad/Docs/UI-ADAPTATION.md) and [TOUCH_UX_SPEC.md](../ipad/TOUCH_UX_SPEC.md) describe where touch needs something else.

## Pull requests

- Send them to the branch `ipad`, one topic each.
- Say how you tested the change, and add a test where one fits: `ipad/Core/Tests` for the C++ part, `ipad/App/OrcaSlicerPad/Testing` for the app.
- Add a screenshot when something on the screen changes.
- Don't commit your Apple team id, bundle id, printer addresses, keys or presets.
- If you copy code from elsewhere, name the source and its license, and add it to `ipad/THIRD_PARTY_NOTICES.md`. The license must fit AGPL-3.0.
- Help from AI tools is fine. You are responsible for what you send, so please understand and test it.

By sending a pull request you agree that your change is published under the project's license, AGPL-3.0.
