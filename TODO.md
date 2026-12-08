# To do

## Next up

- [x] **Distance picker.** Choose the loop distance instead of a fixed 3 miles.
- [x] **Retry failed directions at a nearby angle.** When a direction misses the distance or reach rule, try ±20° before giving up, so searches return more loops.
- [x] **Keep tracking when the phone is locked.** Background location (`allowsBackgroundLocationUpdates` / `CLBackgroundActivitySession`), plus a Live Activity on the lock screen showing miles done and left.
- [x] **Off-route warnings and spoken cues.** Buzz or speak when you're more than ~40 m off the loop; announce mile splits ("1 mile done, 2 to go").
- [x] **Save favorite loops.** Store a loop's route and details (SwiftData) and add a Saved list, so a good loop doesn't need another search.

## Later

- [x] **Elevation gain** for each loop (flat vs. hilly), via Open-Meteo, opt-in.
- [x] **Join the loop partway round.** Start counting progress from wherever you first match the route, not only near the start.
- [x] **Trim dead-end spurs (optional).** A setting, off by default, cuts out short out-and-back stubs.
- [x] **Log runs to Apple Health** as a workout with distance and route (HealthKit).

## Off-road ideas

MapKit walking directions already use park paths, but don't say which parts of a route are trail vs. road, can't be told to prefer trails, and miss many rural dirt trails.

- [ ] **Prefer parks and trails** (MapKit only, nothing leaves the phone). Search for nearby parks, nature reserves and hiking spots; aim waypoints into them instead of evenly around; rank loops by how much runs near or through park land. "Park" is a rough stand-in for "trail".
- [ ] **Running tracks and lap mode.** Find nearby tracks (MapKit search, or OpenStreetMap `leisure=track`) and offer e.g. "run 5K on the track", counting 400 m laps, with lap/mile voice cues, laps on the lock screen, and Health logging. GPS is poor at tight laps, so count laps by time and distance, with a tap to correct.
- [ ] **Real trail data from OpenStreetMap** (opt-in setting, off by default, like elevation: sends the area around the start to OpenStreetMap). The Overpass API knows footways, tracks, trails and surfaces: show "% on trails" and surface per loop, find trailheads and trail loops nearby, and aim waypoints onto real trails.
- [ ] **Trail out-and-back.** Pick a trail from the OpenStreetMap data and run out half the distance and back. Good for trails, where loops often don't exist; existing tracking already handles out-and-backs.
- [ ] **Trail routing** (biggest step). Route along trails with an OpenStreetMap-based router (OpenRouteService or GraphHopper, which need an API key and have usage limits, or self-hosted) instead of nudging Apple's walking directions. Only if the ideas above aren't enough.

Suggested order: parks and trails, then tracks, then OpenStreetMap trail data.

## Run review and conditions

- [ ] **Review Saturday's muddy trail run (do by hand, no app change needed).** On the iPhone: Health app → profile picture (top right) → **Export All Health Data** → AirDrop `export.zip` to the Mac. Unzip it; each workout's GPS track is a GPX file in `apple_health_export/workout-routes/` (named by date and time, e.g. `route_2026-12-05_8.12am.gpx`), and the workouts themselves are in `export.xml`. Then ask Claude to find the Saturday run and show where pace dropped to a walk on the steep, muddy trail down, and how steep that stretch was, to check the 10% "steep when wet" cutoff against it.
- [ ] **Review past runs.** Read running workouts and their routes back from Apple Health (needs Health *read* permission; today the app only writes). Show a run on the map colored by pace, flag stretches where you slowed to a walk, and show distance, time and climb. Works for runs from any app or the Watch, not only ones tracked here.
- [x] **Weather and trail conditions** (via Open-Meteo, on by default, can be turned off in Settings). A badge under the start bar shows the sky, temperature and humidity; tap it for feels-like, wind, chance of rain in the next 3 hours, and rain over the last 2–3 days. When it's raining or snowing, or enough rain has fallen recently to leave trails muddy, steep parts of each loop (10%+ grade) are drawn red.
- [ ] **Tell trail from pavement in wet weather.** Today a steep paved street gets marked red just like a steep dirt trail. With the OpenStreetMap trail data (see Off-road ideas), mark only unpaved steep parts, or color mud risk separately from steepness. Could also offer to prefer paved loops when it's wet.
- [ ] **Mark a stretch as bad.** After a run, tap a part of the route to note "muddy", "too steep" or "closed", and steer future loops away from it (or warn when a loop uses it).

## Drawing routes by hand

- [ ] **Choose waypoints with your finger.** Tap the map to drop, drag or delete waypoints; the app routes between them with walking directions and closes the loop back to the start, showing the running distance as you go.
- [ ] **Draw a path with your finger.** Trace a rough route on the map; the app snaps it to walkable paths (sample the stroke into waypoints, then route between them) and shows the distance. Useful for trails Apple's directions don't know about, where the drawn line itself could be kept as the route.
