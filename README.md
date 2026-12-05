# Yuri-Reader

A manga/anime reader app built on
[Mangayomi](https://github.com/mangayomi-forked/mangayomi-forked-legacy), a
long-lived fork of the upstream app kept at the layout from before its later
module reorganisation, with [MALSync](https://github.com/MALSync/MALSync)-based
tracking.

## Features

- Read manga, webtoons, comics, and novels; watch anime
- Tracker support:
  - MAL-Sync: MyAnimeList, AniList, SIMKL, Trakt, Kitsu
- [Flatpak](.package/README.md)

## Requirements

| Platform | Needs |
|---|---|
| All | Flutter stable, and Rust through **rustup** (the plugin builder invokes `rustup`, a distro cargo is not enough) |
| Linux | `clang cmake ninja-build pkg-config`, `libgtk-3-dev`, `libwebkit2gtk-4.1-dev`, `libsoup-3.0-dev`, `libsecret-1-dev`, `libepoxy-dev`, `libmpv-dev`, `patchelf` |
| Windows | Visual Studio 2022 with "Desktop development with C++", Git for Windows (PowerShell entry needs its bash) |
| macOS | Xcode with command line tools, CocoaPods |
| Android | Android SDK 36 and JDK 17, a device or emulator; the same on any host |
| Sidecar | Node 20 or newer, only when rebuilding the tracker bridge with `npm run build:binary` |

## Quick Start

```bash
git clone --recursive https://github.com/MenaHere/Yuri-Reader.git
cd Yuri-Reader
./entry.sh run                 # build the tree and run, with hot reload
./entry.sh build linux --debug # a debug bundle
./entry.sh build apk           # an Android APK
```

Windows PowerShell uses the same arguments through the wrapper:

```powershell
.\entry.ps1 run
.\entry.ps1 build windows --release
```

`entry.sh` takes any Flutter command and passes the rest of the line through unchanged
(`pub get`, `analyze`, `test`, `build`, `run`, `drive`, ...). It prepares the app tree
under `.build/app` first, and only when the overlay or the upstream pin changed, so
repeated `run` and `build` calls stay incremental. Release builds come from CI;
`build` follows Flutter's own default, so pass `--debug` for a debug bundle.

## License

You may distribute the whole app in [GPL-v3](LICENSE-GPL-3.0), or only the (dart/flutter)[./dart/] part in [Apache-2.0](LICENSE-APACHE) License.
