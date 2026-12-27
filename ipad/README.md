# OrcaSlicer for iPad: the code

Everything that makes the iPad app, on top of the OrcaSlicer release in the folders around this one. The project's description is in [`.github/README.md`](../.github/README.md).

| Here | What it is |
|---|---|
| [BUILDING.md](BUILDING.md) | Build the app and install it on your iPad |
| [Docs/ARCHITECTURE.md](Docs/ARCHITECTURE.md) | How the parts fit together; start here to change something |
| [Docs/UI-ADAPTATION.md](Docs/UI-ADAPTATION.md), [TOUCH_UX_SPEC.md](TOUCH_UX_SPEC.md) | The rules for the interface and for touch |
| [Docs/contracts/](Docs/contracts/README.md) | The commands and events between the app and the core |
| [PRIVACY.md](PRIVACY.md) | What the app stores and which servers it contacts |
| [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) | Other people's code in here, and its licenses |
| `App/` | The app: Swift, UIKit and SwiftUI |
| `Core/` | The C++ core, its bridge to Swift, and the Metal renderer |
| `Scripts/` | Build, install and test scripts |
| `Vendor/OrcaSlicer` | A link to the top folder of this repository, where the engine is |
