# iPhone and Android parity

Khan Weather ships on iPhone (Swift, `App/`, `Shared/`, `Widget/`, `Packages/WeatherCore/`) and
Android (Kotlin, `android/`). Both apps should always offer the same features, text and defaults.
This file is the checklist that keeps them in step.

**When you change a feature on one platform, make the same change on the other in the same pull
request.** If that can't happen yet, add or update the row below and say what's left, so the gap
is written down. The `Parity` check on every pull request enforces this (see the end of this file).

Shared logic (the forecast blend, nowcast, heads-up rules, text) lives in `Packages/WeatherCore`
and its Kotlin twin `android/core`. Cases in `Packages/WeatherCore/parity-cases.json` run on both
(`ParityCasesTests.swift` and `ParityCasesTest.kt`); add a case there when a behaviour must match exactly.

## Features

| Feature | iPhone | Android | Status |
|---|---|---|---|
| Now card: temperature, feels like, condition, alert strip, details, report | `App/ContentView.swift` | `android/app/src/main/java/com/khanweather/app/MainScreen.kt` | Same |
| Now card: a "that's wrong" report gets a second look on the relay (radar, nearby stations, the models) and a line under "Sky from your report" says what it found; reports the relay doubts show only on the phone that made them | `Packages/WeatherCore/Sources/WeatherCore/ConditionReports.swift`, `Shared/WeatherViewModel.swift`, `App/ContentView.swift` | `android/core/src/main/kotlin/com/khanweather/core/ConditionReports.kt`, `android/app/src/main/java/com/khanweather/app/Reports.kt`, `android/app/src/main/java/com/khanweather/app/WeatherViewModel.kt`, `android/app/src/main/java/com/khanweather/app/MainScreen.kt` | Same wording from `ReportCheck.line` (parity case `reportCheckLine`); both ask the relay at 8 and 15 seconds |
| Next 2 hours, rain starting/stopping line | `App/TodayViews.swift` | `android/app/src/main/java/com/khanweather/app/MainScreen.kt` | Same |
| Next 2 hours: a grey Radar box reading "No reading" when the radar check and the relay both gave nothing for a spot the radar covers | `Shared/WeatherViewModel.swift`, `Packages/WeatherCore/Sources/WeatherCore/NowcastSources.swift` | `android/app/src/main/java/com/khanweather/app/WeatherViewModel.kt`, `android/core/src/main/kotlin/com/khanweather/core/NowcastSources.kt` | Same, from `radarGaveNoReading` and `markingRadarNoReading`; shown only once both answers are in or timed out |
| Next 2 hours: tap Models or Stations for each model's call and each rain gauge and station report | `App/TodayViews.swift` | `android/app/src/main/java/com/khanweather/app/MainScreen.kt` | Same lists from `nowcastModelList` and `nowcastStationList`; each model says how local it is (grid size) and how much the blend trusts it for rain and temperature, most trusted for rain first; both use a bottom sheet |
| Today and tonight, weekend, 14-day (each day's rain or snow amount under its chance; today's row counts only the rest of today, like the cards and hourly curve; days 11 to 14 dimmed and collapsed by default under a toggle, with no model comparison) | `App/TodayViews.swift`, `Packages/WeatherCore/Sources/WeatherCore/Models.swift` | `android/app/src/main/java/com/khanweather/app/MainScreen.kt`, `android/app/src/main/java/com/khanweather/app/WeekendScreen.kt`, `android/core/src/main/kotlin/com/khanweather/core/Models.kt` | Same, from `displayDaily` / `restOfToday` in core |
| Hourly curve: Temp, Rain, Snow, Wind and Gusts tabs (gusts with units) | `App/HourlyCurve.swift` | `android/app/src/main/java/com/khanweather/app/HourlyCurve.kt` | Same |
| Day and hour details | `App/DetailViews.swift` | `android/app/src/main/java/com/khanweather/app/DetailScreens.kt` | Same |
| Day page: morning, afternoon, evening and overnight for that day | `App/DetailViews.swift` | `android/app/src/main/java/com/khanweather/app/DetailScreens.kt` | Same parts from `dayParts(on:)` / `dayParts(day)` in core (`DayParts.swift`, `DayParts.kt`) |
| Month at a glance: this month and next on a calendar, each forecast day tinted warmer or colder than its 1991–2020 normal, later days showing the normal | `App/MonthCalendarView.swift` | `android/app/src/main/java/com/khanweather/app/MonthScreen.kt` | Same grid from `monthCalendar` in core (`MonthCalendar.swift`, `MonthCalendar.kt`), summary line checked by parity-cases.json `monthSummary` |
| Detail tiles open a page: the number and how it rates, the next 24 hours on a chart (last and next 12 for pressure, bars for rain, dashed gusts for wind), a few facts and the scale with now's row lit | `App/DetailPageSheet.swift`, `App/ContentView.swift` | `android/app/src/main/java/com/khanweather/app/DetailPage.kt`, `MainScreen.kt` | Same pages from `detailPage` and `DetailScale` in core (`DetailPages.swift`, `DetailPages.kt`), scales checked by parity-cases.json `detailScale`; both use a bottom sheet |
| Home card order, hide and reorder (default order) | `App/HomeLayout.swift` | `android/app/src/main/java/com/khanweather/app/HomeLayout.kt` | Same order; iPhone drags, Android drags (with arrow buttons) in a bottom sheet |
| Radar map: lightning, key, rings, stations, storm line | `App/RadarMapView.swift` | `android/app/src/main/java/com/khanweather/app/RadarScreen.kt` | Same |
| Outdoor wellbeing card: one-line verdict, air quality (AQHI or US AQI) and pollen, UV now, today's peak and when to wear sunscreen | `App/AirQualityView.swift`, `App/ContentView.swift` | `android/app/src/main/java/com/khanweather/app/AirQualityCard.kt`, `MainScreen.kt` | Same verdict from `OutdoorWellbeing` in core (`OutdoorWellbeing.swift`, `OutdoorWellbeing.kt`), checked by parity-cases.json `outdoorWellbeing`; shows with UV alone where there's no air quality |
| Model comparison and grid | `App/ModelComparisonView.swift`, `App/ModelGridView.swift`, `Packages/WeatherCore/Sources/WeatherCore/ModelComparison.swift` | `android/app/src/main/java/com/khanweather/app/ModelScreens.kt`, `android/core/src/main/kotlin/com/khanweather/core/AirQuality.kt` | Same: opens from the day page's Forecast confidence row (no separate row); today's rain, snow and icon count only the hours still to come (`restOfToday` in `ModelComparisonProvider`); models show before the other weather services arrive; answers kept for 30 minutes (`ModelDayCache` in core); fewer models tried only when one is refused; a failure shows its reason from `failureReason` and a Try again button |
| Learned corrections per place: diurnal bias, calm and clear nights, model weights by track record, weighted rain votes | `Packages/WeatherCore/Sources/WeatherCore/ModelBlend.swift`, `OpenMeteoProvider.swift` | `android/core/src/main/kotlin/com/khanweather/core/ModelBlend.kt`, `Learned.kt`, `OpenMeteoProvider.kt` | Same |
| Forecast accuracy tracking | `App/AccuracyTracker.swift` | `android/app/src/main/java/com/khanweather/app/AccuracyTracker.kt` | Same |
| "How we did yesterday" line under the daily list (the app's own day-ahead high/low against the record) and a Khan Weather row on Forecast accuracy | `Packages/WeatherCore/Sources/WeatherCore/Accuracy.swift`, `App/AccuracyTracker.swift`, `App/ContentView.swift` | `android/core/src/main/kotlin/com/khanweather/core/Accuracy.kt`, `android/app/src/main/java/com/khanweather/app/AccuracyTracker.kt`, `android/app/src/main/java/com/khanweather/app/MainScreen.kt` | Same wording from `checkLine` (parity case `howWeDid`); current location only |
| Day page "Likely range" (models' highs and lows around the shown ones) and snow as a range ("2–5 cm") on the daily rows and day page | `Packages/WeatherCore/Sources/WeatherCore/ModelBlend.swift`, `Models.swift`, `App/DetailViews.swift`, `App/ContentView.swift` | `android/core/src/main/kotlin/com/khanweather/core/ModelBlend.kt`, `Models.kt`, `android/app/src/main/java/com/khanweather/app/DetailScreens.kt`, `MainScreen.kt` | Same, from `likelySpread` and `likelySnow` (parity cases `likelySpread`, `likelySnow`) |
| Rain scorecard: each Next 2 hours call at the current location graded two hours later against own reports, then two or more home rain gauges; shown at the top of Forecast accuracy | `Packages/WeatherCore/Sources/WeatherCore/RainScorecard.swift`, `App/AccuracyTracker.swift`, `App/ContentView.swift` | `android/core/src/main/kotlin/com/khanweather/core/RainScorecard.kt`, `android/app/src/main/java/com/khanweather/app/AccuracyTracker.kt`, `android/app/src/main/java/com/khanweather/app/WeatherViewModel.kt` | Same rules and wording; iPhone notes a call on each refresh or report, Android on each redraw of the current-location forecast |
| Places: search, postal codes, rename, reorder, delete | `App/PlacesView.swift` | `android/app/src/main/java/com/khanweather/app/PlacesScreen.kt` | Same; iPhone uses Apple's geocoder, Android the phone's |
| Units welcome and presets | `App/UnitsWelcomeView.swift` | `android/app/src/main/java/com/khanweather/app/UnitsWelcome.kt` | Same |
| Settings: units, main screen, observations, display, reset, about | `App/SettingsView.swift` | `android/app/src/main/java/com/khanweather/app/SettingsScreen.kt` | Same |
| Settings: notification status (permission, background, location, test) | `App/SettingsView.swift` | `android/app/src/main/java/com/khanweather/app/SettingsScreen.kt` | Same idea; rows use each platform's own settings |
| Settings: quiet hours (10 PM – 7 AM, optional severe alert bypass) | `Packages/WeatherCore/Sources/WeatherCore/ThresholdAlerts.swift`, `App/SettingsView.swift`, `App/AlertNotifier.swift` | `android/core/src/main/kotlin/com/khanweather/core/ThresholdAlerts.kt`, `android/app/src/main/java/com/khanweather/app/SettingsScreen.kt`, `android/app/src/main/java/com/khanweather/app/Notifier.kt` | Same `QuietHours.isQuiet` logic and toggles |
| Now card: one-tap forecast share + subtle haptics on charts/toggles/reports | `App/ContentView.swift`, `App/HourlyCurve.swift` | `android/app/src/main/java/com/khanweather/app/MainScreen.kt`, `android/app/src/main/java/com/khanweather/app/HourlyCurve.kt` | Same summary text and haptic triggers |
| Severe weather alerts for location and saved places | `App/AlertNotifier.swift` | `android/app/src/main/java/com/khanweather/app/Notifier.kt` | Same |
| Rain or snow starting soon (only when models and radar back it, saying why), rain later in Next 2 hours planned 20 min ahead, plus spells planned 24 h ahead from where Next 2 hours ends | `App/AlertNotifier.swift` | `android/app/src/main/java/com/khanweather/app/Notifier.kt` | Same, from `rainStartBacking`, `RainHeadsUp.plannedSoon` and `nowcastReach`. The iPhone widget sends the same heads-ups |
| Storm heading your way | `App/AlertNotifier.swift` | `android/app/src/main/java/com/khanweather/app/Notifier.kt` | Same |
| Frost tonight (now, or planned for 2 PM) | `App/AlertNotifier.swift` | `android/app/src/main/java/com/khanweather/app/Notifier.kt` | Same |
| Freezing rain or drizzle within 18 h (held to 7 AM when found overnight) and snow tonight of 2 cm or more (planned for 6 PM), with its own settings switch | `App/AlertNotifier.swift` | `android/app/src/main/java/com/khanweather/app/Notifier.kt` | Same rules and text from `WinterHeadsUp` |
| Morning briefing at 7:30 AM | `App/AlertNotifier.swift` | `android/app/src/main/java/com/khanweather/app/Notifier.kt` | Same text from `MorningBriefing` (including day-over-day temperature diff when ≥ 3 °C) |
| Rain & storm frequency (1 h or 3 h cooldown) | `App/AlertNotifier.swift` | `android/app/src/main/java/com/khanweather/app/Prefs.kt` | Same |
| Custom threshold alerts (gust, dew point, AQHI) | `App/AlertNotifier.swift` | `android/app/src/main/java/com/khanweather/app/Notifier.kt` | Same rules from `ThresholdAlerts` |
| Rain countdown on the lock screen | `App/RainLiveActivity.swift` | `android/app/src/main/java/com/khanweather/app/Notifier.kt` | iPhone: Live Activity, with its own Apple Watch Smart Stack layout on iOS 18+ (`Widget/RainCountdownLiveActivity.swift`, no watch app needed). Android: ongoing notification with a running timer. Both from `RainCountdown` |
| Home screen widgets: small, medium, large | `Shared/WidgetViews.swift` | `android/app/src/main/java/com/khanweather/app/widget/Widgets.kt` | Same content. iPhone has one widget in three sizes; Android has three widgets. Android widgets draw the app's saved forecast; the iPhone widget fetches its own (no shared storage without a paid Apple ID) and takes the app's latest station reading through `NotificationShare` when its own is missing or older, so both show the same "now" |
| Large widget: "Models disagree today" line when today's models really diverge and there's no alert or Next 2 hours line | `Shared/WidgetViews.swift`, `Packages/WeatherCore/Sources/WeatherCore/ModelAgreement.swift` | `android/app/src/main/java/com/khanweather/app/widget/Widgets.kt`, `android/core/src/main/kotlin/com/khanweather/core/ModelAgreement.kt` | Same, from `ModelAgreement.widgetNote` |
| Widget settings | `Widget/KhanWeatherWidget.swift` | `android/app/src/main/java/com/khanweather/app/widget/Widgets.kt` | iPhone widgets have their own settings; Android widgets follow the app's |

| Home card layout on wide screens (iPad / Android tablet) | `App/ContentView.swift` | `android/app/src/main/java/com/khanweather/app/MainScreen.kt` | Two-column layout using `HomeCard.leftColumn` |
| Dry spell line (`Outlook.dryWindow`) in the Now card trend | `App/ContentView.swift` | `android/app/src/main/java/com/khanweather/app/MainScreen.kt` | Same |
| Best windows strip (Run/Bike, Walk, Patio) in Outdoor wellbeing + detail sheet | `App/TodayViews.swift` | `android/app/src/main/java/com/khanweather/app/MainScreen.kt` | Same scoring, windows, and detail breakdown from `ActivityWindows` |
| "Why this forecast changed" attribution card on Model Comparison | `App/ModelComparisonView.swift` | `android/app/src/main/java/com/khanweather/app/ModelScreens.kt` | Same bullets from `ForecastAttribution` |
| Quick compare (pinned saved place vs active location) | `App/ContentView.swift` | `android/app/src/main/java/com/khanweather/app/MainScreen.kt` | Same rules from `CommuteCompare` |
| Travel Weather tab (route, traffic, incidents, ETA-shifted forecast, hazard summary, departure arrival-time comparisons) | `App/TravelWeatherView.swift`, `Packages/WeatherCore/Sources/WeatherCore/TravelWeather.swift` | `android/app/src/main/java/com/khanweather/app/TravelScreen.kt`, `android/core/src/main/kotlin/com/khanweather/core/TravelWeather.kt` | Dedicated `Travel` tab on both platforms backed by relay `/v1/travel` (Google Routes + HERE Routing/Incidents + GeoNames town index) |
| Forecast confidence engine (score, temperature/precipitation agreement explanation) | `Packages/WeatherCore/Sources/WeatherCore/ModelAgreement.swift`, `App/DetailViews.swift` | `android/core/src/main/kotlin/com/khanweather/core/ModelAgreement.kt`, `android/app/src/main/java/com/khanweather/app/DetailScreens.kt` | Same `ModelAgreement.confidence` logic and UI rows |
| Model performance & historical accuracy dashboard (7, 30, 90 days; MAE, RMSE, bias, hit rate) | `Packages/WeatherCore/Sources/WeatherCore/Accuracy.swift`, `App/AccuracyTracker.swift` | `android/core/src/main/kotlin/com/khanweather/core/Accuracy.kt`, `android/app/src/main/java/com/khanweather/app/AccuracyTracker.kt` | Same 90-day log, metrics, and 7/30/90d selector |

## Only on one platform, on purpose

| What | Where | Why |
|---|---|---|
| Lock Screen widgets (inline, circular, rectangular) | `Shared/WidgetViews.swift` | Android phones have no lock screen widgets; the rain countdown notification covers the lock screen |
| "Update available" notification | `android/app/src/main/java/com/khanweather/app/Notifier.kt` | The APK is installed from GitHub; the iPhone build is installed another way |

## The Parity check

`.github/workflows/parity.yml` runs `.github/scripts/parity_check.py` on every pull request. It fails when:

- a pull request changes feature code on one platform only (more than 20 changed lines), and doesn't touch this file; or
- a path in the tables above no longer exists (a file was renamed or removed).

Small fixes under the line limit only get a warning. For a change that is genuinely one-platform
(a platform bug, build settings), put `[parity-skip]` in the pull request description, or add the
`parity-skip` label.
