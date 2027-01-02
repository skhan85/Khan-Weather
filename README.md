# Khan Weather

A personal weather app for **iPhone, iPad, and Android**, built on free and open meteorological data sources with multi-model blending, hyperlocal observations, live radar, and self-hosted per-place learning.

There is no Apple Watch app: free-Apple-ID sideloading tools (Impactor, Sideloadly) can't install watchOS apps, so it was removed in favour of a simpler install. It is in the git history if a paid developer account is ever used. The rain countdown still reaches the watch: on iOS 18 and watchOS 11 the iPhone's Live Activity shows in the watch's Smart Stack, with a layout made for the watch.

- **Forecasts & blending:** [Open-Meteo](https://open-meteo.com) regional multi-model weighted blend (`Packages/WeatherCore/blend-regions.json`) with live anchor re-weighting, short-range weights, elevation/diurnal bias correction, and optional relay supplements (DWD MOSMIX, Google Weather, per-place learned corrections).
- **Observations:** Environment and Climate Change Canada (SWOB-realtime + partner stations), US National Weather Service, Bright Sky / DWD, NOAA METARs (up to 80 km IDW neighbour correction), national regional stations via the relay, and vetted Netatmo / CWOP / Weather Underground PWS stations.
- **Radar & nowcasting:** Environment Canada GeoMet 1 km radar & extrapolation (North America), Bright Sky / DWD radar (Germany), MET Norway (Nordics), RainViewer (global), plus upwind `StormWatch` detection.
- **Alerts:** Environment Canada, US National Weather Service, and Bright Sky / DWD.
- **Air quality & pollen:** Environment Canada AQHI + Open-Meteo (Copernicus CAMS) US AQI, pollutants, and European pollen.

## Repository layout

| Folder | What it is |
| --- | --- |
| `Packages/WeatherCore` | Swift package with shared models, providers, blending, alerts, radar, and unit tests (`NowCheck` CLI for hourly live checks) |
| `App` | iPhone and iPad app (SwiftUI) |
| `Widget` | iOS Home Screen and Lock Screen widgets |
| `TV` | Apple TV app: one big-screen dashboard (SwiftUI) reusing `Shared` and `WeatherCore`; `TV/tools/make_tv_icons.py` makes its layered icon |
| `Shared` | Location and `WeatherViewModel` code shared by the iOS app and widget |
| `android/core` | Kotlin multi-model core library + unit tests (generating `BlendRegionTable.kt` from `blend-regions.json`) |
| `android/app` | Jetpack Compose Android app + Glance widgets; `TvActivity` is the Android TV / Google TV dashboard in the same APK |
| `tools` | Model/region/precip/sky/neighbour verification scripts, forecast loggers, and `tools/learn/` per-place learner |
| `project.yml` | [XcodeGen](https://github.com/yonaskolb/XcodeGen) spec; `.xcodeproj` is generated, not committed |

## Getting the builds (no Mac / local Android SDK needed)

Every push to `main` and every pull request builds both platforms via GitHub Actions:
- **iOS (`.ipa`):** [**Releases**](https://github.com/skhan85/Khan-Weather/releases/latest) (install with Sideloadly or Impactor; free Apple IDs expire after 7 days).
- **Android (`.apk`):** [**android-latest**](https://github.com/skhan85/Khan-Weather/releases/tag/android-latest) release. The same APK installs on Android TV / Google TV and shows there as a TV dashboard.
- **Apple TV (`.ipa`):** [**tvos-latest**](https://github.com/skhan85/Khan-Weather/releases/tag/tvos-latest) release (install with atvloadly).

## Building locally

**iOS (Mac):**
```sh
brew install xcodegen
xcodegen generate
open KhanWeather.xcodeproj
swift test --package-path Packages/WeatherCore
```

**Android:**
```sh
cd android
./gradlew :core:test :app:assembleDebug
```

**Learner tests (Python):**
```sh
python3 tools/learn/test_learner.py
python3 tools/learn/test_reports.py
```

## Data attribution

Weather data by [Open-Meteo.com](https://open-meteo.com), licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). Free for non-commercial use. Official observations and alerts from Environment and Climate Change Canada, US National Weather Service, NOAA Aviation Weather Center, and DWD (via Bright Sky).
