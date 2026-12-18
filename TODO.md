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

## Finding loops

- [ ] ~~**Learn walls from routes already fetched.**~~ *(Tried and dropped, Dec 17 2026. Treated waypoints Apple Maps couldn't reach, and legs from the start that went far round something, as straight walls to follow or avoid. With fixed directions: San Mateo shore 4 mi, 4 loops either way, 29–33 requests vs 33; Belmont 3 mi, 6 loops either way, 63 vs 62. Apple already fails fast on waypoints in the water, and rail lines and creeks don't detour routes enough to notice. Not worth ~200 lines of guessing.)*
- [ ] **Walls from OpenStreetMap.** One Overpass query for coastline, water, rivers, railways and freeways, plus bridges, tunnels and level crossings, cached per tile. Tells where walls are before any routing, including rail lines and creeks that routes only hint at. Opt-in, like trail data.
- [ ] **Snap waypoints to the water's edge.** Near the bay, a lake or a reservoir, a waypoint can land in the water or just past it. Apple Maps then routes to the nearest reachable point, often by a long detour, or the direction fails and gets retried at ±20°. Instead, when a waypoint falls in water or within ~100 m of it, move it to the closest point on the shore, ideally a shoreline path. A waterfront loop is usually a good run anyway. Notes:
  - **Finding the water:** MapKit has no water polygons. Options are OpenStreetMap (`natural=water`, `natural=coastline`, `waterway=riverbank`) through the existing trail-data download, which means opt-in only, or a cheap MapKit check: reverse-geocode the waypoint and treat an `inlandWater`/`ocean` result as "in water", then step back toward the start until it isn't.
  - **Where to snap:** the nearest point on the shoreline, nudged ~20 m inland, or better, the nearest point on a footway or path that runs along the shore (the OpenStreetMap trail data already has these).
  - **Distance:** snapping shortens that side of the triangle, so the usual grow-and-retry rescaling should move the other waypoint out to make up the distance.

## Off-road ideas

MapKit walking directions already use park paths, but don't say which parts of a route are trail vs. road, can't be told to prefer trails, and miss many rural dirt trails.

- [x] **Prefer parks and trails** *(Done: "Prefer parks" setting, on by default; aims up to 3 of 6 directions at parks and lists loops by park share.)* (MapKit only, nothing leaves the phone). Search for nearby parks, nature reserves and hiking spots; aim waypoints into them instead of evenly around; rank loops by how much runs near or through park land. "Park" is a rough stand-in for "trail".
- [x] **Running tracks and lap mode.** *(Done: Apple Maps search, plus OpenStreetMap with trail data on; unnamed tracks are named after the school or park they're in. Laps counted from GPS distance, with ±1 lap buttons that also recalibrate.)* Find nearby tracks (MapKit search, or OpenStreetMap `leisure=track`) and offer e.g. "run 5K on the track", counting 400 m laps, with lap/mile voice cues, laps on the lock screen, and Health logging. GPS is poor at tight laps, so count laps by time and distance, with a tap to correct.
- [x] **Real trail data from OpenStreetMap** (opt-in setting, off by default, like elevation: sends the area around the start to OpenStreetMap). The Overpass API knows footways, tracks, trails and surfaces: show "% on trails" and surface per loop, find trailheads and trail loops nearby, and aim waypoints onto real trails.
- [x] **Trail out-and-back.** Pick a trail from the OpenStreetMap data and run out half the distance and back. Good for trails, where loops often don't exist; existing tracking already handles out-and-backs.
- [ ] **Trail routing** (biggest step). *(Not started on purpose: needs an OpenRouteService/GraphHopper API key or a self-hosted router. Try the trail data, out-and-back and drawn paths first.)* Route along trails with an OpenStreetMap-based router (OpenRouteService or GraphHopper, which need an API key and have usage limits, or self-hosted) instead of nudging Apple's walking directions. Only if the ideas above aren't enough.

Suggested order: parks and trails, then tracks, then OpenStreetMap trail data.

## Run review and conditions

- [x] **Review Saturday's muddy trail run** (Dec 5, by hand from a Health export). The muddy trail down from the 660 ft high point ran mostly at −11% to −15% grade and took about 25 min/mi with six short stops, slower than the climb up the street (~19 min/mi). Every slow, muddy stretch was steeper than 10%, so the 10% "steep when wet" cutoff would have flagged them. The street climb also passed 10% in four places and would show red too, which is why telling trail from pavement matters.
- [x] **Review past runs.** Read running workouts and their routes back from Apple Health (needs Health *read* permission; today the app only writes). Show a run on the map colored by pace, flag stretches where you slowed to a walk, and show distance, time and climb. Works for runs from any app or the Watch, not only ones tracked here.
- [x] **Weather and trail conditions** (via Open-Meteo, on by default, can be turned off in Settings). A badge under the start bar shows the sky, temperature and humidity; tap it for feels-like, wind, chance of rain in the next 3 hours, and rain over the last 2–3 days. When it's raining or snowing, or enough rain has fallen recently to leave trails muddy, steep parts of each loop (10%+ grade) are drawn red.
- [x] **Tell trail from pavement in wet weather.** *(Done: with trail data on, only steep unpaved parts are red; steep pavement is listed separately; when wet, least slippery loops are listed first.)* Today a steep paved street gets marked red just like a steep dirt trail. With the OpenStreetMap trail data (see Off-road ideas), mark only unpaved steep parts, or color mud risk separately from steepness. Could also offer to prefer paved loops when it's wet.
- [x] **Mark a stretch as bad.** *(Done: closed stretches are avoided; muddy and too-steep ones are flagged.)* After a run, tap a part of the route to note "muddy", "too steep" or "closed", and steer future loops away from it (or warn when a loop uses it).

## Drawing routes by hand

- [x] **Choose waypoints with your finger.** Tap the map to drop, drag or delete waypoints; the app routes between them with walking directions and closes the loop back to the start, showing the running distance as you go.
- [x] **Draw a path with your finger.** *(Done: "Snap to paths" on by default; off keeps the drawn line.)* Trace a rough route on the map; the app snaps it to walkable paths (sample the stroke into waypoints, then route between them) and shows the distance. Useful for trails Apple's directions don't know about, where the drawn line itself could be kept as the route.

## During a run

- [x] **Change the loop mid-run ("Head back").** *(Done: shortest way back, offered from the run panel and the off-route banner.)* A button in the run panel maps a new route from where you are back to the start with walking directions, and swaps it in for the rest of the loop. Miles done carry over; miles left, voice cues, the lock-screen Live Activity and the Health workout follow the new route. Show the new distance before confirming. Options to consider: shortest way back (cutting a run short, or getting off a muddy trail), or a way back that still makes up the planned distance. Could also be offered when you've been off route for a while ("Map a way back from here?").
- [x] **Forgive skipped cul-de-sacs.** If a loop goes up a short dead end and straight back, and you run past the entrance instead, keep tracking without fuss. Today a short skip makes progress jump ahead (up to 400 m), so the skipped distance counts as done and the run ends short of the planned miles. A longer skip leaves progress stuck until you rejoin. Instead, spot the out-and-back you passed (the same check the "Remove dead ends" setting uses), drop it from the loop, and take its length off the total, so miles done, miles left and mile cues stay honest. Don't warn about being off route for it. Maybe say "Skipped a dead end, 0.1 mi less" once.
- [x] **Turn-by-turn directions while you learn a loop.** *(Done: Apple turn steps are kept with loops and saved loops; a guess from the line's shape is used when there are none. A run counts when it got 80% of the way round.)* On the first two runs of a loop, speak each turn a little before it ("In 100 feet, turn left onto Ralston Avenue") and show it in the run panel and the Live Activity. From the third run on, stay quiet apart from mile splits and off-route warnings. When the second run ends, say and show once: "You've run this loop twice. Turn directions are off for it from now on." Notes:
  - **Where turns come from:** the app keeps only each loop's line of coordinates and throws away Apple's turn steps (`MKRoute.steps`). Either keep the steps with the loop and saved loop, or work out turns from the line itself (a sharp change of direction where streets meet), which also works for loops after dead ends are trimmed. Street names need the steps, or a reverse-geocode per turn.
  - **Counting runs:** only saved loops have a lasting identity, so add a run count to `SavedLoop`. A loop that was never saved is new each time, so it always gets directions. Either count a run only when the loop was mostly finished, or offer to save the loop after a first run so its count can start.
  - **Always on, or not:** don't add a global "always give directions" setting. Instead, put a **Keep directions** button on the end-of-second-run notice, which keeps them on for that loop only, and a directions button in the run panel next to the speaker that turns them back on for the current run (e.g. coming back to a loop after months away). That covers the cases with no new Settings row.
