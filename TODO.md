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
- [ ] **Log runs to Apple Health** as a workout with distance and route (HealthKit).
