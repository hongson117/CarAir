# CarAir (`com.carair.tweak`) — v1.1.0

Full CarPlay App Bridge + Dual-App Split-Screen Multitasking + **Waze Mod Floating Speed/Limit Bubble** + **Multi-Process Diagnostic Logger** + 16:9 On-Device Desk Simulator for iOS 15–16 (`Dopamine-RootHide` `arm64` / `arm64e`).

## Key Features
- **Full CarPlay App Bridge (CarBridge replacement):** Whitelists any iOS or TrollStore app onto the CarPlay Home Screen via `CarKit` (`CRCarPlayAppDeclaration`, `CRCarPlayAppPolicyEvaluator`) and `DashBoard.framework` (`DBApplicationInfo`, `DBIconModel`, `DBDashboard`), bypassing `CPTemplate` restrictions so navigation & video apps render full touch UI.
- **Live Split-Screen Multitasking (`YouTube + Waze Mod`):** Runs two live interactive `FBScene` applications side-by-side (`40:60`, `50:50`, `60:40`, `70:30`, drag-to-resize, 1-tap `⇄` Swap, inline app switcher) using `FBApplicationUpdateScenesTransaction`.
- **Waze Mod (`com.waze.iphone` v5.23.0) Full Compatibility & Floating Bubble (`CAWazeBubbleView`):**
  - Displays live speed (`km/h`), red-ring traffic speed-limit sign (`50`, `60`, `80`...), next turn arrow + distance, and camera/traffic alerts floating over CarPlay Home, Full-Screen YouTube, and Split-Screen.
  - Supports **Horizontal** and **Vertical (CarPlay Dock)** layouts (double-tap to morph, drag with magnetic edge/Dock snap, single-tap to focus/split Waze).
  - Keeps `Waze Mod` running and speaking Vietnamese voice alerts (`Mẫn Nhi`) in background with `AVAudioSession` audio mixing/ducking over YouTube.
  - Triple-source telemetry: safe ABI-verified chained hooks after `WazeMod.framework`, localhost `HLP/1` WebSocket receiver (`127.0.0.1:49722/hlp`), and `SpringBoard` GPS speed fallback.
- **Multi-Process Diagnostic Logging (`CarAir.log`):** Localhost UDP bridge (`127.0.0.1:49721`) aggregates structured logs (`[BOOT]`, `[CARPLAY]`, `[SCENE]`, `[SPLIT]`, `[WAZE]`, `[BUBBLE]`, `[AUDIO]`, `[MEM]`, `[CRASH]`) from `SpringBoard` and sandboxed client apps into a single filterable & shareable viewer in `Settings -> CarAir`.
- **3D Brand Identity & 16:9 On-Device Desk Simulator:** Test your entire CarPlay Split-Screen + Waze Bubble layout right on the iPhone before walking out to the car.
