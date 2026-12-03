# Prepare My Run

An iPhone app that finds running loops of a chosen distance (1 to 10 miles, including 5K and 10K) that start and end where you are, or at an address you choose.

Pick a distance, tap **Find loops**, and the app draws several candidate routes on the map, each heading out in a different direction. Tap a route to highlight it and see how far it gets from the start and how much of it retraces itself. Tap **Start run** to follow it: the map tracks you and turns with your heading, and shows miles done and miles left.

## Requirements

- macOS with **Xcode** (built with Xcode 27) and an iOS simulator runtime
  - If no simulator is installed: `xcodebuild -downloadPlatform iOS`
- **iOS 18** or later (iPhone, portrait)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen), only if you add, remove, or rename source files: `brew install xcodegen`

No API keys are needed. Maps, search, and walking directions all come from Apple's MapKit.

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
| `project.yml` | XcodeGen definition: targets, build settings, Info.plist keys (including the location-permission text) |
| `PrepareMyRun/PrepareMyRunApp.swift` | App entry point |
| `PrepareMyRun/ContentView.swift` | Main screen: map, start bar, loop chips, Find button |
| `PrepareMyRun/StartPickerView.swift` | Sheet for choosing the start: current location or a searched address |
| `PrepareMyRun/AddressSearch.swift` | Type-ahead address and place suggestions, plus lookup of the chosen one |
| `PrepareMyRun/LoopFinder.swift` | Builds the loops (see below) |
| `PrepareMyRun/RouteAnalysis.swift` | Measures each loop's reach and how much it retraces itself |
| `PrepareMyRun/RunTracker.swift` | During a run, matches your location to the loop and tracks miles done/left |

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
6. **Retry nearby.** If a direction produces no usable loop, the app tries 20° to one side, then the other, and keeps the first that passes. A slightly different angle often gets around the water, park or dead end that broke it.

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
| `-targetMiles <n>` | Search for loops of this distance (also saved as the picker's choice) |
| `-autoFind` | Start a loop search as soon as the app opens |
| `-autoRun` | With `-autoFind`: start a run on the first loop and print its points as `[run] points lat,lon …` |

Each candidate loop is also printed to the console with its distance, reach, repeat percentage, and whether it was kept:

```
[loop] NW 2.93 mi  reach 1.06 mi (35% of target)  repeated 4%  ok
[loop] S 2.26 mi  REJECTED: missed the distance
[loop] retrying at +20°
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
- A waypoint that lands at the end of a street can add a short dead-end spur.
- Not yet shown: elevation gain, saved favorites, turn-by-turn directions, off-route warnings.
- Run tracking only works with the app open. The screen stays on during a run, but locking the phone stops location updates.
- Progress only counts once you reach the loop near its start. Joining it partway round won't register.

To test a run in the simulator, launch with `-autoFind -autoRun`, then replay the printed points as movement (in zsh, `${=PTS}` splits them into separate arguments):

```sh
PTS=$(grep '\[run\] points' run.log | sed 's/.*points //' | tr -d '\r')
xcrun simctl location booted start --speed=40 --distance=10 ${=PTS}
```
