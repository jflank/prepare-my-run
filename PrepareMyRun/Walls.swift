import CoreLocation
import MapKit

/// Walls (the bay, a creek, rail lines, freeways, fenced land) learned during
/// one loop search from routes Apple Maps has already returned, so finding
/// them costs no extra requests.
///
/// Two signs that a waypoint is past a wall:
/// - **It couldn't be reached.** Apple Maps routes to the nearest point it can
///   walk to. If that's well short of the waypoint, the waypoint is in the
///   water (or behind a fence), and the wall runs through the point it reached,
///   square to the line between the two.
/// - **The way there went round.** If a leg from the start heads straight for
///   its waypoint, then turns aside and the leg ends up much longer than the
///   straight line, something blocked it where it turned (rail line, freeway,
///   creek with few bridges).
///
/// Each wall is kept as a short straight line. Later waypoints that would land
/// past one are put on it instead, then slid along it by the distance they
/// would have gone, so the loop follows the shore rather than trying to cross.
struct WallMap {
    struct Wall {
        /// A point on the walkable side of the wall, meters east/north of the start.
        let point: SIMD2<Double>
        /// Unit vector from `point` toward the blocked side.
        let outward: SIMD2<Double>
        /// True if found from a leg that went round it, so there's a way
        /// across somewhere (a bridge, a level crossing). False if found from a
        /// waypoint Apple Maps couldn't reach at all (water, fenced land).
        let crossable: Bool
        var along: SIMD2<Double> { SIMD2(-outward.y, outward.x) }
    }

    let start: CLLocationCoordinate2D
    private(set) var walls: [Wall] = []

    /// A waypoint this far from where Apple Maps could get to counts as unreachable.
    static let unreachableDistance = 300.0
    /// A leg from the start this many times longer than the straight line went round something.
    static let detourRatio = 2.5
    /// How far a learned wall is trusted to stay straight, each way along it.
    static let wallLength = 800.0
    /// Only walls the waypoint's line meets within this angle of square on are
    /// followed; at a glancing angle the straight-line guess is too rough.
    static let maxApproachAngle = 60.0
    /// A wall is followed only if it's at least this fraction of the way out
    /// to the waypoint. Nearer than that, a loop along it would stay too close
    /// to home: a wall that can be crossed is ignored (Apple Maps finds the
    /// way across), and one that can't blocks the direction.
    static let followMinimumFraction = 0.5
    /// Waypoints put on a wall go this far back on the walkable side.
    static let inset = 30.0
    static let maxWalls = 24

    init(start: CLLocationCoordinate2D) {
        self.start = start
        metersPerDegreeLat = 110_540
        metersPerDegreeLon = 111_320 * cos(start.latitude * .pi / 180)
    }

    // MARK: Learning

    /// Learns from a waypoint Apple Maps couldn't get all the way to.
    /// Returns true if a new wall was added.
    @discardableResult
    mutating func learn(waypoint: CLLocationCoordinate2D, reached: CLLocationCoordinate2D) -> Bool {
        let wanted = project(waypoint), got = project(reached)
        let gap = length(wanted - got)
        guard gap > Self.unreachableDistance else { return false }
        return add(Wall(point: got, outward: (wanted - got) / gap, crossable: false), why: String(format: "waypoint %.0f m out of reach", gap))
    }

    /// Learns from a leg between the start and a waypoint (either way round)
    /// that went well out of its way. Returns true if a new wall was added.
    @discardableResult
    mutating func learn(legFromStart route: MKRoute, toward waypoint: CLLocationCoordinate2D, reversed: Bool) -> Bool {
        let target = project(waypoint)
        let straight = length(target)
        guard straight > 300, route.distance > Self.detourRatio * straight else { return false }

        // Follow the route out from the start while it stays near the straight
        // line; the wall is where it had to turn away.
        var points = route.polyline.coordinates.map(project)
        if reversed { points.reverse() }
        let direction = target / straight
        let corridor = 100.0
        var farthest = 0.0
        for p in points {
            let ahead = dot(p, direction)
            let aside = abs(dot(p, SIMD2(-direction.y, direction.x)))
            guard aside < corridor, ahead < straight else { break }
            farthest = max(farthest, ahead)
        }
        // Only trust a clear "went straight at it, then had to go round".
        guard farthest > 250, farthest > 0.2 * straight, farthest < 0.9 * straight else { return false }
        return add(
            Wall(point: direction * farthest, outward: direction, crossable: true),
            why: String(format: "leg %.1f× the straight line", route.distance / straight)
        )
    }

    private mutating func add(_ wall: Wall, why: String) -> Bool {
        // The start has to be on the walkable side, or the guess is wrong.
        guard dot(wall.point, wall.outward) > Self.inset + 20 else { return false }
        // Skip one we already know about.
        if walls.contains(where: { length($0.point - wall.point) < 200 && dot($0.outward, wall.outward) > 0.8 }) {
            return false
        }
        if walls.count >= Self.maxWalls { walls.removeFirst() }
        walls.append(wall)
        #if DEBUG
        let c = unproject(wall.point)
        let facing = (atan2(wall.outward.x, wall.outward.y) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
        print(String(format: "[wall] learned at %.5f,%.5f facing %.0f° (%@)", c.latitude, c.longitude, facing, why))
        #endif
        return true
    }

    // MARK: Placing waypoints

    /// Where to put a waypoint `distance` meters from the start along `bearing`,
    /// for a loop aimed at `heading`. If a known wall is in the way, the
    /// waypoint goes on the wall and then along it, away from the loop's
    /// middle, for the distance it would otherwise have gone past the wall.
    /// Nil if a wall that can't be crossed is too close to follow: no loop
    /// that way is worth asking Apple Maps for.
    func place(bearing: Double, distance: Double, heading: Double) -> CLLocationCoordinate2D? {
        let ray = unit(bearing)
        // The nearest wall this ray hits before reaching `distance`.
        var hit: (wall: Wall, at: Double)?
        for wall in walls {
            let facing = dot(ray, wall.outward)
            guard facing > cos(Self.maxApproachAngle * .pi / 180) else { continue }
            let at = (dot(wall.point, wall.outward) - Self.inset) / facing
            guard at > (wall.crossable ? Self.followMinimumFraction * distance : 0), at < distance,
                  abs(dot(ray * at - wall.point, wall.along)) < Self.wallLength,
                  at < (hit?.at ?? .infinity) else { continue }
            hit = (wall, at)
        }
        let unchanged = LoopFinder.offset(start, bearing: bearing, distance: distance)
        guard let (wall, at) = hit else { return unchanged }
        guard at >= Self.followMinimumFraction * distance else {
            #if DEBUG
            print(String(format: "[wall] waypoint at %.0f° blocked by a wall %.0f m out", bearing, at))
            #endif
            return nil
        }

        let onWall = ray * at
        // Slide away from the loop's middle, so the two waypoints spread apart.
        let outwardFromMiddle = ray - unit(heading)
        let slide = dot(wall.along, outwardFromMiddle) >= 0 ? wall.along : -wall.along
        let slid = onWall + slide * (distance - at)
        // Sliding into another wall (a corner): give up on a wall that can't
        // be crossed; otherwise leave the waypoint and let Apple Maps find a
        // way across.
        guard !isBlocked(slid) else { return wall.crossable ? unchanged : nil }
        #if DEBUG
        print(String(format: "[wall] waypoint at %.0f° moved onto a wall %.0f m out, slid %.0f m along it",
                     bearing, at, distance - at))
        #endif
        return unproject(slid)
    }

    /// Whether a point (meters from the start) is past a known wall.
    private func isBlocked(_ p: SIMD2<Double>) -> Bool {
        walls.contains { wall in
            dot(p - wall.point, wall.outward) > -Self.inset + 1
                && abs(dot(p - wall.point, wall.along)) < Self.wallLength
        }
    }

    // MARK: Flat projection around the start (fine over a few miles)

    private let metersPerDegreeLat: Double
    private let metersPerDegreeLon: Double

    private func project(_ c: CLLocationCoordinate2D) -> SIMD2<Double> {
        SIMD2((c.longitude - start.longitude) * metersPerDegreeLon,
              (c.latitude - start.latitude) * metersPerDegreeLat)
    }

    private func unproject(_ p: SIMD2<Double>) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: start.latitude + p.y / metersPerDegreeLat,
                               longitude: start.longitude + p.x / metersPerDegreeLon)
    }
}

private func dot(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { (a * b).sum() }
private func length(_ a: SIMD2<Double>) -> Double { dot(a, a).squareRoot() }
/// Unit vector for a compass bearing, east/north.
private func unit(_ bearing: Double) -> SIMD2<Double> {
    let theta = bearing * .pi / 180
    return SIMD2(sin(theta), cos(theta))
}
