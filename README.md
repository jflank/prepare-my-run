# Prepare My Run

An iPhone app that finds running loops of a chosen distance (1 to 10 miles, including 5K and 10K) that start and end where you are, or at an address you choose.

Pick a distance, tap **Find loops**, and the app draws several candidate routes on the map, each heading out in a different direction. Tap a route to highlight it and see how far it gets from the start, how much of it retraces itself, and (with **Show elevation gain** on in Settings) how much it climbs. Tap the bookmark to save a loop you like; the bookmark at the top lists your saved loops, so you can run one again without a new search (swipe to rename or delete). Tap **Start run** to follow it: the map tracks you and turns with your heading, and shows miles done and miles left. You don't have to begin at the start: join the loop anywhere and it counts a full lap from there, finishing where you joined. Tracking keeps going when you lock the phone or switch apps; iOS shows the blue location indicator while a run is on, and miles done and left appear on the lock screen and in the Dynamic Island as a Live Activity. A voice calls out each mile ("1 mile done, 2 to go"), and if you stray more than 50 m from the loop the phone buzzes and says "Off route" until you're back on it. Tap the speaker button to mute the voice; the off-route buzz stays on. A weather badge under the start bar shows the sky, temperature and humidity at the start (tap it for wind, chance of rain, and rain over the last few days). When it's raining or snowing, or recent rain has probably left trails muddy, the steep parts of each loop (10% grade or more, up or down) are drawn red, and each loop's chip shows how much of it is steep. When you end the run it's saved to Apple Health as an outdoor running workout with its distance and route (turn this off in Settings).

More ways to run:

- **Turn directions while you learn a loop.** Each turn is spoken about 200 ft before it and shown in the run panel and on the lock screen. Directions are on for unsaved loops and the first two runs of a saved loop, then go quiet (with a **Keep directions** option). The diamond button in the run panel turns them on or off for the current run.
- **Head back.** The U-turn button in the run panel (or **Map a way back** on the off-route banner) maps the shortest way back to the start and, once you accept, swaps it in for the rest of the loop.
- **Skipped dead ends.** Run past a short dead end the loop goes up and back, and it's dropped from the loop and its length taken off the total.
- **Parks.** With **Prefer parks** on (the default), some loops are aimed at nearby parks, and loops are listed by how much runs through one.
- **Trail data** (off by default; uses OpenStreetMap). Aims loops at trails, shows each loop's trail share and surface, marks only steep *dirt* red when it's wet, and adds **Out & back**: pick a named trail and run out along it and back.
- **Track.** Find a running track nearby and run laps: lap and mile cues, laps on the lock screen, and ±1 lap buttons to fix the count.
- **Draw.** Tap waypoints (drag to move, tap to remove), or trace a path with your finger, snapped to paths or kept as drawn.
- **Past runs.** The clock button lists running workouts from Apple Health (any app or the Watch); open one to see it colored by pace, with where you walked and how much you climbed.
- **Mark a stretch.** Tap a selected loop or a past run's route to mark the stretch as muddy, too steep or closed. Loops through closed stretches are skipped; others are flagged.

## Requirements

- macOS with **Xcode** (built with Xcode 27) and an iOS simulator runtime
  - If no simulator is installed: `xcodebuild -downloadPlatform iOS`
- **iOS 18** or later (iPhone, portrait)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen), only if you add, remove, or rename source files: `brew install xcodegen`

No API keys are needed. Maps, search, and walking directions all come from Apple's MapKit. Elevation gain is optional (off by default) and comes from the free [Open-Meteo elevation API](https://open-meteo.com/en/docs/elevation-api); turning it on in Settings sends points along each loop to Open-Meteo. Weather comes from the free [Open-Meteo forecast API](https://open-meteo.com/en/docs): the start, rounded to about 1 km, is sent for it, and when it's wet, points along each loop are sent to find the steep parts. Turn **Weather and trail conditions** off in Settings to stop both.

To test the wet-weather display on a dry day, launch a debug build with `-pretendWet`.

## Getting started

```sh
git clone https://github.com/jflank/prepare-my-run.git
cd prepare-my-run
open PrepareMyRun.xcodeproj
```

In Xcode, pick an iPhone simulator from the device menu and press **⌘R**.

To choose where the simulator thinks you are, use the Simulator menu **Features → Location → Custom Location…**, or run:

```sh
xcrun simctl location booted set <latitude>,<longitude>
```

### Running on your own iPhone

Select your phone as the run destination, then under **Signing & Capabilities** choose your team. A free Apple ID works, but the install expires after 7 days. The paid Apple Developer Program removes that limit and adds TestFlight.

## Project layout

| File | What it does |
|---|---|
| `project.yml` | XcodeGen definition: targets, build settings, Info.plist keys (including the location-permission text and the background location mode) |
| `PrepareMyRun/Info.plist`, `PrepareMyRunWidgets/Info.plist`, `PrepareMyRun/PrepareMyRun.entitlements` | Generated by XcodeGen from `project.yml`; edit `project.yml` instead |
| `PrepareMyRun/PrepareMyRunApp.swift` | App entry point |
| `PrepareMyRun/ContentView.swift` | Main screen: map, start bar, loop chips, Find button |
| `PrepareMyRun/StartPickerView.swift` | Sheet for choosing the start: current location or a searched address |
| `PrepareMyRun/SavedLoop.swift` | Saved loops, stored on the phone with SwiftData |
| `PrepareMyRun/SavedLoopsView.swift` | Sheet listing saved loops: open, rename, delete |
| `PrepareMyRun/AddressSearch.swift` | Type-ahead address and place suggestions, plus lookup of the chosen one |
| `PrepareMyRun/LoopFinder.swift` | Builds the loops (see below) |
| `PrepareMyRun/Walls.swift` | Walls (water, rail lines, freeways) learned during a search from the routes already fetched |
| `PrepareMyRun/DeadEndRemover.swift` | Optionally cuts dead-end spurs (up a street and straight back) out of a route |
| `PrepareMyRun/SettingsView.swift` | Settings sheet (gear button) |
| `PrepareMyRun/ElevationService.swift` | Looks up elevation along a loop from Open-Meteo, for its climb and its steep parts |
| `PrepareMyRun/WeatherService.swift` | Looks up the weather and recent rain at the start from Open-Meteo, and decides whether the ground is dry, wet or snowy |
| `PrepareMyRun/WeatherBadge.swift` | The weather badge over the map |
| `PrepareMyRun/RouteGeometry.swift` | Distances along a route, and cutting out a piece of it (used to draw the steep parts) |
| `PrepareMyRun/HealthLogger.swift` | Saves finished runs to Apple Health (workout, distance, route) |
| `PrepareMyRun/RouteAnalysis.swift` | Measures each loop's reach and how much it retraces itself |
| `PrepareMyRun/RunTracker.swift` | During a run, matches your location to the loop and tracks miles done/left |
| `PrepareMyRun/RunVoice.swift` | Spoken cues and vibration during a run, including with the phone locked |
| `PrepareMyRun/RunLiveActivity.swift` | Starts, updates and ends the run's Live Activity |
| `Shared/RunActivityAttributes.swift` | The Live Activity's data, shared by the app and the widget extension |
| `PrepareMyRun/Turns.swift` | Turns for spoken directions: from Apple Maps' steps, or guessed from a line's shape |
| `PrepareMyRun/WalkingDirections.swift` | One-off walking routes (way back, drawn routes, approach to a trail) |
| `PrepareMyRun/ParkFinder.swift` | Parks near the start (Apple Maps), bearings toward them, and a loop's park share |
| `PrepareMyRun/TrailService.swift` | OpenStreetMap paths and trails (Overpass API, with mirrors): trail share, surfaces, unpaved parts |
| `PrepareMyRun/TrailOutAndBack.swift` | Named trails nearby and out-and-back runs along them |
| `PrepareMyRun/LapMode.swift` | Track search, lap counting and the track run panel |
| `PrepareMyRun/RouteDrawing.swift` | Drawing a route by hand: waypoints or a traced path |
| `PrepareMyRun/RunHistory.swift` | Past runs from Apple Health, colored by pace |
| `PrepareMyRun/BadStretches.swift` | Stretches marked muddy, too steep or closed (SwiftData), and the map for marking them |
| `PrepareMyRunWidgets/` | Widget extension that draws the Live Activity (lock screen and Dynamic Island) |

`PrepareMyRun.xcodeproj` is generated from `project.yml` but committed, so you can open the project without XcodeGen. **After adding, removing, or renaming a source file, run `xcodegen generate`** and commit the updated project too.

## How loops are found

1. **Pick directions.** The app spreads six directions evenly around the start, beginning at a random angle so that **Find different loops** gives a new set each time.
2. **Place waypoints.** For each direction, two waypoints go the same distance out, 30° apart. That makes a long, narrow triangle with its point at the start, so the run goes out, crosses over, and comes back. A narrow shape gets much farther from home than a fat one for the same distance.
3. **Route it.** Apple Maps walking directions are requested for each leg: start → A → B → start.
4. **Tune the distance.** Streets are longer than straight lines, so the first try usually misses. The app measures how much longer the real route is (the *detour factor*), rescales the triangle, and tries again, up to 3 times. It carries what it learned over to the next direction.
5. **Filter.** A loop is kept only if it is
   - within ±5% of the target distance, and
   - gets at least 25% of the target distance away from the start (0.75 mi for a 3-mile run), so it isn't just circling near home.

   Retracing is reported but never counted against a loop. An out-and-back to a good destination is fine.
6. **Dead ends (optional).** With **Remove dead ends** on in Settings, stretches where a route runs up a street and turns straight back (20–400 m each way) are cut out before measuring, and step 4 re-tunes the loop to make up the distance. Off by default, since running to the end of a street and back can be nice.
7. **Retry nearby.** If a direction produces no usable loop, the app tries 20° to one side, then the other, and keeps the first that passes. A slightly different angle often gets around the water, park or dead end that broke it.
8. **Walls.** The routes already fetched show where walls are, at no extra cost: a waypoint Apple Maps couldn't get to (it routes to the nearest point it can reach, so the waypoint is in the water or behind a fence), or a leg from the start that heads straight for its waypoint, then has to go well over twice the straight-line distance round. Each wall is kept as a short straight line for the rest of the search. A later waypoint past one is moved onto it, then slid along it for the distance it would have gone, so the loop follows the shore instead of trying to cross. If a wall that can't be crossed is less than halfway out, that direction is skipped without asking Apple Maps, and the ±20° retries turn away from it.

### Tuning knobs (`LoopFinder.swift`)

| Setting | Default | Effect |
|---|---|---|
| `tolerance` | `0.05` | How close to the target distance a loop must be |
| `minimumReachFraction` | `0.25` | How far from the start a loop must get, as a fraction of the distance |
| `apexAngle` | `30°` | Width of the triangle. Smaller means closer to an out-and-back |
| `directionCount` | `6` | Directions tried per search |
| `maxAttemptsPerDirection` | `3` | Re-routing attempts to hit the distance |
| `retryAngleOffsets` | `[20, -20]` | Angles tried off a direction that failed |

### Apple Maps rate limits

MapKit allows roughly 50 direction requests per minute, and one search usually uses about 18–60 (more when many directions need retries). The app spaces requests about 0.7 s apart. If Apple Maps throttles it anyway, the app shows a "waiting" message and retries after 10, 20, and then 30 seconds. A full search typically takes about a minute.

## Debugging

Debug builds accept launch arguments, so a search can run without tapping:

| Argument | Effect |
|---|---|
| `-startAddress "<place>"` | Look up the place and use it as the start |
| `-showElevation YES` | Turn on elevation gain lookups (saved as the setting) |
| `-removeDeadEnds YES` | Turn on dead-end removal (saved as the setting) |
| `-targetMiles <n>` | Search for loops of this distance (also saved as the picker's choice) |
| `-autoFind` | Start a loop search as soon as the app opens |
| `-autoSave` | With `-autoFind`: save the first loop found |
| `-openSaved` | Load the most recently saved loop |
| `-showSaved` | Open the Saved Loops list |
| `-autoRun` | With `-autoFind`: start a run on the first loop and print its points as `[run] points lat,lon …` |
| `-pretendWet` | Treat the ground as wet, to see steep parts marked |
| `-useTrailData YES` | Turn on OpenStreetMap trail data (saved as the setting) |
| `-showTracks` | Look for tracks and open the track list (prints `[tracks] …`) |
| `-showTrails` | Look for named trails and open the out-and-back list (prints `[trails] named: …`) |
| `-autoOutAndBack` | Build an out-and-back on the nearest named trail (needs trail data on) |
| `-showHistory` | Open the past runs list |
| `-noWalls` | Don't learn or follow walls, to compare searches |
| `-fixedHeadings` | Always start the directions at north, so searches can be compared |
| `-drawDemo` | Draw a route through two waypoints near the start (prints `[draw] …`) |

Each candidate loop is also printed to the console with its distance, reach, repeat percentage, and whether it was kept:

```
[loop] NW 2.93 mi  reach 1.06 mi (35% of target)  repeated 4%  ok
[loop] S 2.26 mi  REJECTED: missed the distance
[loop] retrying at +20°
[wall] learned at 37.59131,-122.31842 facing 352° (waypoint 533 m out of reach)
[wall] waypoint at -15° blocked by a wall 1389 m out
[loop] search used 27 route requests, learned 2 wall(s)
```

From the command line:

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodebuild -project PrepareMyRun.xcodeproj -scheme PrepareMyRun \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' -derivedDataPath build build
xcrun simctl install booted build/Build/Products/Debug-iphonesimulator/PrepareMyRun.app
xcrun simctl launch --console-pty booted com.jflank.PrepareMyRun -startAddress "Prospect Park, Brooklyn" -autoFind
```

## Known limitations and ideas

- Near water or other barriers, some directions still fail even after retries, so a search there may find only a few loops.
- A waypoint that lands at the end of a street can add a short dead-end spur, unless **Remove dead ends** is on.
- Turn directions for loops saved before turn steps were kept, and for a way back, are guessed from the line's shape, so they say only "Turn left" or "Turn right".
- Head back takes the shortest way; there's no option yet to make up the planned distance.
- Lap counting relies on GPS distance, which is rough on a tight track; use the ±1 lap buttons.
- Trail data depends on public Overpass servers, which can be slow, busy or refuse some networks. Trail routing (following trails Apple Maps doesn't know) isn't built: it needs a routing service with an API key.
- Elevation gain is an estimate from ~90 m-resolution terrain data, sampled every 50 m and smoothed. Open-Meteo limits how many points can be looked up per minute, so on long loops some gains can take a minute to appear.
- If you join a loop partway round, you're expected to run it in its usual direction. Running it backward isn't tracked.

To test a run in the simulator, launch with `-autoFind -autoRun`, then replay the printed points as movement (in zsh, `${=PTS}` splits them into separate arguments):

```sh
PTS=$(grep '\[run\] points' run.log | sed 's/.*points //' | tr -d '\r')
xcrun simctl location booted start --speed=40 --distance=10 ${=PTS}
```
