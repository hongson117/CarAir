# CarAir

CarPlay split-screen app bridge (`YouTube` + `Google Maps`) and on-device CarPlay desk simulator for iOS 16 (`Dopamine-RootHide`).

## Components
- `CarAirSB.dylib`: `SpringBoard` & `DashBoard` dual-`FBScene` split-screen host, CarPlay dock controls, lock-screen keep-alive, and on-device 16:9 CarPlay desk simulator.
- `CarAirClient.dylib`: Lightweight `UIKit` client hook for bridged apps (landscape viewport unlock, phone-scene preference, and `AVAudioSession` coexistence).
- `CarAirPrefs.bundle`: iOS Settings preference bundle (`PreferenceLoader`).

## Build
Built via GitHub Actions (`macos-latest`) using [`roothide/theos`](https://github.com/roothide/theos) with `THEOS_PACKAGE_SCHEME=roothide`.
