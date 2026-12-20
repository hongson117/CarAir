# CarAir v1.0.0

Full CarPlay application bridge and split-screen multitasking tweak (`YouTube` + `Google Maps` and any iOS app) with an integrated 16:9 on-device CarPlay Desk Simulator for iOS 16 (`Dopamine-RootHide`).

## Features
- **Full CarBridge Replacement**: Whitelists any user-selected iOS application onto the CarPlay Home Screen (`CRCarPlayAppPolicyEvaluator`, `CRCarPlayAppDeclaration`, `DBApplicationInfo`, `DBIconModel`) and forces full touch `UIWindowScene` UI for template-restricted apps (`Google Maps`, messaging apps).
- **Live Dual-`FBScene` Split-Screen**: Hosts two live applications side-by-side (`UIScenePresentationManager` + `UIMutableApplicationSceneSettings` enhanced windowing) with continuous drag-to-resize divider, instant Left/Right swap (`⇄`), ratio presets (`40:60`, `50:50`, `60:40`, `70:30`), DPI content scaling (`75%`, `85%`, `100%`), and an inline on-screen app switcher (`⊞`).
- **CarPlay Dock Integration**: Injects a dedicated Split-Screen toggle button (`◫`) directly into `DBRootStatusBarViewController` above the CarPlay Home button.
- **Lock-Screen & Backlight Keep-Alive**: Keeps hosted scenes active (`bls_setBlanked:NO`, `bls_setLiveUpdating:YES`, `underLock:NO`) and bypasses CarPlay passcode lockout while the iPhone screen is off.
- **Audio Mixing & Ducking**: `CarAirClient.dylib` configures `AVAudioSession` (`MixWithOthers` + navigation voice `DuckOthers`) so turn-by-turn directions speak cleanly without pausing YouTube playback.
- **16:9 On-Device CarPlay Desk Simulator**: Test the exact CarPlay Dock, App Grid, and Split-Screen engine right on the iPhone screen before walking out to the vehicle, controlled via iOS Settings, floating quick button, or `/usr/bin/carairctl`.

## Build
Automatically compiled and packaged as an `iphoneos-arm64e` RootHide `.deb` via GitHub Actions (`macos-latest` + [`roothide/theos`](https://github.com/roothide/theos)):
```bash
make package FINALPACKAGE=1 THEOS_PACKAGE_SCHEME=roothide
```
