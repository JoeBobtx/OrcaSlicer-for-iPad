# Build and install OrcaSlicer for iPad

You build three layers: the libraries the engine needs, the engine with the C++ core, and the app. The first two take most of the time, and you repeat them only when their code changes.

## What you need

- A Mac with Apple silicon, 16 GB of memory and about 15 GB of free disk space besides Xcode.
- **Xcode 27** with the iOS 27 SDK and the Metal Toolchain (Xcode, Settings, Components).
- [Homebrew](https://brew.sh) with a few tools:

  ```bash
  brew install cmake ninja autoconf automake libtool
  ```

- An iPad with **iPadOS 26 or later**, or the iPad Simulator.
- An Apple account. A free one is enough (see [Install on your iPad](#install-on-your-ipad)).

Clone into a folder **without spaces in its path**. Two of the libraries can't be built otherwise.

```bash
git clone --depth 1 --branch ipad https://github.com/JoeBobtx/OrcaSlicer-for-iPad.git
```

All commands below run in the folder `ipad`:

```bash
cd OrcaSlicer-for-iPad/ipad
```

`sim` builds for the Simulator, `device` for the iPad. You need both once, because the app's package holds both. The times are from an M4 Mac with 16 GB of memory.

## 1. Get two downloads

The build downloads the other libraries by itself. These two are not part of OrcaSlicer's sources:

**SolveSpace's constraint solver**, for sketches (110 KB, GPL-3.0):

```bash
curl -L -o slvs.zip https://github.com/JacobStoren/SolveSpaceLib/archive/4d8704523e4bf212fadf5189f92484244f670fea.zip
```

```bash
echo "1c4bdde9c3c6ef20ea4b50b73601de56769f2eb131b36927d7c6489f102e6c30  slvs.zip" | shasum -a 256 -c && unzip -q slvs.zip -d Vendor && mv Vendor/SolveSpaceLib-4d8704523e4bf212fadf5189f92484244f670fea Vendor/SolveSpaceLib && rm slvs.zip
```

**Python 3.12 for iOS**, for plugins (34 MB, from [BeeWare](https://github.com/beeware/Python-Apple-support)):

```bash
curl -L -o python.tar.gz https://github.com/beeware/Python-Apple-support/releases/download/3.12-b15/Python-3.12-iOS-support.b15.tar.gz
```

```bash
mkdir -p DepsBuild/PythonIOS && echo "d501a2c298ad6b9f03b7352a98571b0cb3a54945f89cb49a3be00d1b891c36a8  python.tar.gz" | shasum -a 256 -c && tar -xzf python.tar.gz -C DepsBuild/PythonIOS && rm python.tar.gz
```

## 2. Build the libraries (about 12 minutes each)

```bash
Scripts/build-deps-ios.sh sim && Scripts/build-deps-ios.sh device
```

## 3. Build the engine (about 4 minutes each)

```bash
Scripts/build-libslic3r-ios.sh sim && Scripts/build-libslic3r-ios.sh device
```

Some files need 1 to 2 GB of memory each. If the Mac runs short, put `JOBS=3` before each command.

## 4. Build the core and pack it (a few minutes)

```bash
Scripts/build-orcacore.sh sim && Scripts/build-orcacore.sh device && Scripts/build-orcacore.sh package
```

This makes `DepsBuild/OrcaCore.xcframework` and `DepsBuild/OrcaCoreResources` (profiles, icons, fonts).

## 5. Build the app for the Simulator

```bash
Scripts/app-build.sh core
```

The app is then `build/app/xcode/Debug-iphonesimulator/OrcaSlicerPad.app`. `OrcaSlicerPad` is the project's internal name; on the iPad the app is called OrcaSlicer.

`Scripts/app-build.sh mock` builds a version with a stand-in engine. It needs none of the steps above and is enough for work on the interface.

## Install on your iPad

1. In Xcode, open Settings, Accounts and sign in with your Apple account.
2. Open `App/Config/Signing.xcconfig` and set your team id and a bundle id of your own, such as `com.yourname.orcaslicer`. Don't commit this change.
3. On the iPad, switch on Developer Mode (Settings, Privacy & Security). Connect the iPad and unlock it.
4. Run:

   ```bash
   Scripts/app-install-device.sh
   ```

5. The first time, trust yourself on the iPad: Settings, General, VPN & Device Management.

With a free Apple account the app stops opening after 7 days. Run step 4 again; your files and settings stay. With a paid developer account it lasts a year.

The app asks iPadOS for a higher memory limit, which big slices need. That works with a free account too.

## Tests

The core's tests run in the Simulator:

```bash
Scripts/build-orcacore.sh sim orcacore_tests && Scripts/run-core-tests.sh
```

`Scripts/run-core-tests.sh -only <part of a name>` runs a few of them. Some tests need files that are not in this repository, so they fail in a fresh clone: models in `build/testdata/models`, and OrcaSlicer presets of your own in `build/testdata/user`.

The app has a scripted run through its screens:

```bash
Scripts/app-run-flow.sh core
```

## When something fails

- **"no space-free path":** the folder's path has a space in it.
- **You need more detail:** most steps write a log to `DepsBuild/logs/`.
- **A build waits for another one:** only one runs at a time. If a build was killed, delete the folder `build/.build.lock`.
- **"No profiles for … were found":** the bundle id is taken. Choose another one in `Signing.xcconfig`.

## Versions this was built from

| Part | Version |
|---|---|
| OrcaSlicer | v2.5.4, commit `74449c731fb5ebcbb13dd950aa2016feef83a76c` |
| orcaslicer-android | commit `72e7014cc807d304c03fbab7697000eca21e8ac7` |
| SolveSpaceLib | commit `4d8704523e4bf212fadf5189f92484244f670fea` |
| Python-Apple-support | 3.12-b15 |
| curl, OpenSSL | 8.24.0 and 3.5.10, newer than OrcaSlicer's own for their security fixes |
