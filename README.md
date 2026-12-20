# CarAir (`com.carair.tweak`) — v2.0.0

Full **Multi-Process Wired & Wireless CarPlay** App Bridge (`com.apple.CarPlayApp` + `SpringBoard` External `UIRootSceneWindow`) + Dual-App Split-Screen Multitasking (`YouTube + Waze Mod`) + **Waze Mod Floating Speed/Limit Bubble** + **USB PC CarPlay Head-Unit Emulator** + **Multi-Process Diagnostic Logger** for iOS 15–16 (`Dopamine-RootHide` `arm64e`, `Dopamine 2 / palera1n Rootless` `arm64`, and `Rootful` `arm`).

- **Sileo / Zebra / Cydia APT Repo:** `https://carair.hongson1812.workers.dev/`

## Key Features
- **Full Wired & Wireless CarPlay App Bridge (CarBridge replacement):**
  - Whitelists any iOS or TrollStore app onto the CarPlay Home Screen via `CarKit` (`CRCarPlayAppDeclaration`, `CRCarPlayAppPolicyEvaluator`) and `DashBoard.framework` (`DBEnvironmentConfiguration`, `DBApplicationInfo`, `DBIconModel`, `DBDashboard`), bypassing `CPTemplate` restrictions so navigation & video apps render full touch UI.
  - **Wireless CarPlay (AirPlay 2 / Carlinkit / Ottocast / OEM Wi-Fi) Hardening:**
    - Blocks `AVPlayer` AirPlay 2 external-playback hijacking and `UIScreen.isCaptured` / secondary screen lockouts so YouTube, Safari, IPTV, and Waze Mod render live inline video & maps over Wireless CarPlay instead of showing `"AirPlay Connected"`.
    - Keeps hosted scenes bound to `UIUserInterfaceIdiomPhone` while `UIScenePresentationManager` hardware-composites `IOSurface` frames onto the Wireless CarPlay stream, and blocks `DBDashboard` background `CPTemplate` hijacking on Waze Mod.
    - Prevents `SBMainDisplaySceneManager` (`SBSuspendedUnderLockManager`) from suspending hosted apps when the iPhone is unplugged on battery with screen locked in your pocket.
    - Includes a **60s Wireless Wi-Fi Drop Grace Window & 90s Auto-Resume** + `>= 375x460pt` 2D logical viewport clamping for compact (`800x480`, `1280x720@2x`) and ultrawide (`1280x480`) wireless head-units.
- **Live Split-Screen Multitasking (`YouTube + Waze Mod`):** Runs two live interactive `FBScene` applications side-by-side (`40:60`, `50:50`, `60:40`, `70:30`, drag-to-resize, 1-tap `⇄` Swap, inline app switcher) using `FBApplicationUpdateScenesTransaction`.
- **Waze Mod (`com.waze.iphone` v5.23.0) Full Compatibility & Floating Bubble (`CAWazeBubbleView`):**
  - Displays live speed (`km/h`), red-ring traffic speed-limit sign (`50`, `60`, `80`...), next turn arrow + distance, and camera/traffic alerts floating over CarPlay Home, Full-Screen YouTube, and Split-Screen.
  - Supports **Horizontal** and **Vertical (CarPlay Dock)** layouts (double-tap to morph, drag with magnetic edge/Dock snap, single-tap to focus/split Waze).
  - Keeps `Waze Mod` running and speaking Vietnamese voice alerts (`Mẫn Nhi`) in background with `AVAudioSession` audio mixing/ducking over YouTube.
  - Triple-source telemetry over `lo0` loopback (`127.0.0.1`, 100% immune to Wireless CarPlay non-Internet Wi-Fi AP routing): safe ABI-verified chained hooks after `WazeMod.framework`, localhost `HLP/1` WebSocket receiver (`127.0.0.1:49722/hlp`), and `SpringBoard` GPS speed fallback.
- **Multi-Process Diagnostic Logging (`CarAir.log`):** Localhost UDP bridge (`127.0.0.1:49721`) aggregates structured logs (`[BOOT]`, `[CARPLAY]`, `[SCENE]`, `[SPLIT]`, `[WAZE]`, `[BUBBLE]`, `[AUDIO]`, `[MEM]`, `[CRASH]`) from `SpringBoard` and sandboxed client apps into a single filterable & shareable viewer in `Settings -> CarAir`.
- **3D Brand Identity & 16:9 / Wireless Viewport Desk Simulator:** Test both full 16:9 and compact `1280x720@2x` (`640x360pt`) Wireless CarPlay layouts right on the iPhone before walking out to the car.
