import Foundation
import CoreLocation

/// A path, track or footway from OpenStreetMap.
struct TrailWay: Sendable {
    let id: Int
    let name: String?
    /// OpenStreetMap `highway` value: path, track, footway, bridleway…
    let kind: String
    let surface: String?
    let coordinates: [CLLocationCoordinate2D]

    static let unpavedSurfaces: Set<String> = [
        "unpaved", "dirt", "ground", "earth", "gravel", "fine_gravel", "compacted", "grass",
        "mud", "sand", "woodchips", "pebblestone", "rock", "grass_paver",
    ]

    /// Dirt, gravel and the like. Paths, tracks and bridleways with no
    /// surface given are usually dirt, so they count too.
    var isUnpaved: Bool {
        if let surface { return Self.unpavedSurfaces.contains(surface) }
        return ["path", "track", "bridleway"].contains(kind)
    }

    /// A trail rather than a paved walkway beside a road.
    var isTrail: Bool { isUnpaved || ["path", "track", "bridleway"].contains(kind) }
}

/// Trails and paths around a start, from OpenStreetMap.
struct TrailArea: Sendable {
    let center: CLLocationCoordinate2D
    let radius: CLLocationDistance
    let ways: [TrailWay]
}

/// How much of a loop is on trails, from OpenStreetMap data.
struct TrailInfo {
    /// Fraction (0–1) of the loop on trails.
    let trailFraction: Double
    /// Stretches (distance along the loop, meters) on unpaved ground.
    let unpavedRanges: [ClosedRange<Double>]
    /// Most common surface on the trail parts ("dirt", "gravel"), if known.
    let mainSurface: String?
}

/// Looks up footpaths, tracks and trails from OpenStreetMap's Overpass API
/// (https://wiki.openstreetmap.org/wiki/Overpass_API). Only used with the
/// "Trail data" setting on, since it sends the area around the start off the phone.
/// Runs Overpass API queries, trying public mirrors if the main server is
/// busy or refuses.
enum Overpass {
    static let endpoints = [
        URL(string: "https://overpass-api.de/api/interpreter")!,
        URL(string: "https://overpass.private.coffee/api/interpreter")!,
        URL(string: "https://maps.mail.ru/osm/tools/overpass/api/interpreter")!,
    ]

    static func query(_ query: String) async throws -> Data {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+")
        let body = ("data=" + (query.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")).data(using: .utf8)
        var lastError: Error = TrailService.TrailError.badResponse(0)
        for endpoint in endpoints {
            var request = URLRequest(url: endpoint, timeoutInterval: 30)
            request.httpMethod = "POST"
            request.setValue("PrepareMyRun/0.1 (iOS running loop app)", forHTTPHeaderField: "User-Agent")
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                    lastError = TrailService.TrailError.badResponse(http.statusCode)
                    #if DEBUG
                    print("[overpass] \(endpoint.host() ?? "") answered \(http.statusCode)")
                    #endif
                    continue
                }
                // Overpass reports some failures (bans, database errors) as
                // 200 with an HTML or error body: only JSON with results counts.
                guard data.first == UInt8(ascii: "{"),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      json["elements"] != nil else {
                    lastError = TrailService.TrailError.badResponse(200)
                    #if DEBUG
                    print("[overpass] \(endpoint.host() ?? "") sent an error: \(String(decoding: data.prefix(160), as: UTF8.self))")
                    #endif
                    continue
                }
                return data
            } catch {
                lastError = error
                #if DEBUG
                print("[overpass] \(endpoint.host() ?? "") failed: \(error.localizedDescription)")
                #endif
            }
        }
        throw lastError
    }
}

enum TrailService {
    /// A route point this close to a path counts as on it.
    static let matchDistance = 12.0
    /// Route sampling spacing for measuring trail share.
    static let sampleSpacing = 20.0

    enum TrailError: LocalizedError {
        case badResponse(Int)
        var errorDescription: String? {
            switch self {
            case .badResponse(let code): code == 200
                ? "OpenStreetMap's servers sent an error instead of trail data. Try again later."
                : "OpenStreetMap didn't answer (error \(code)). Try again in a minute."
            }
        }
    }

    private struct Response: Decodable {
        struct Element: Decodable {
            struct Point: Decodable { let lat: Double; let lon: Double }
            let id: Int
            let tags: [String: String]?
            let geometry: [Point]?
        }
        let elements: [Element]
    }

    /// The last area fetched, reused while a new search fits inside it.
    @MainActor private static var cache: TrailArea?

    /// Paths, tracks, footways (not sidewalks) and bridleways within `radius`.
    @MainActor
    static func area(around center: CLLocationCoordinate2D, radius: CLLocationDistance) async throws -> TrailArea {
        if let cache {
            let d = CLLocation(latitude: center.latitude, longitude: center.longitude)
                .distance(from: CLLocation(latitude: cache.center.latitude, longitude: cache.center.longitude))
            // Reuse it if the new area is (nearly) inside it: a start a few
            // meters off shouldn't mean another download.
            if d + radius <= cache.radius * 1.1 { return cache }
        }
        let r = Int(min(radius, 10_000))
        let query = """
        [out:json][timeout:25];
        way["highway"~"^(path|track|footway|bridleway|steps|pedestrian|cycleway)$"]["footway"!~"sidewalk|crossing"]["access"!~"private|no"](around:\(r),\(center.latitude),\(center.longitude));
        out geom;
        """
        let data = try await Overpass.query(query)
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        let ways = decoded.elements.compactMap { e -> TrailWay? in
            guard let g = e.geometry, g.count > 1, let kind = e.tags?["highway"] else { return nil }
            return TrailWay(id: e.id, name: e.tags?["name"], kind: kind, surface: e.tags?["surface"],
                            coordinates: g.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) })
        }
        let area = TrailArea(center: center, radius: Double(r), ways: ways)
        cache = area
        #if DEBUG
        print("[trails] \(ways.count) paths from OpenStreetMap, \(ways.filter(\.isTrail).count) trails")
        #endif
        return area
    }

    /// Trail share and unpaved stretches of a route.
    static func info(for coordinates: [CLLocationCoordinate2D], in area: TrailArea) -> TrailInfo {
        let index = SegmentIndex(area: area)
        let cumulative = RouteGeometry.cumulativeDistances(coordinates)
        guard let total = cumulative.last, total > 0 else {
            return TrailInfo(trailFraction: 0, unpavedRanges: [], mainSurface: nil)
        }
        var trailSamples = 0, samples = 0
        var ranges: [ClosedRange<Double>] = []
        var surfaces: [String: Int] = [:]
        for along in stride(from: 0, through: total, by: sampleSpacing) {
            samples += 1
            let p = RouteGeometry.point(coordinates, cumulative: cumulative, at: along)
            guard let way = index.nearestWay(to: p, within: matchDistance) else { continue }
            if way.isTrail {
                trailSamples += 1
                surfaces[way.surface ?? "dirt", default: 0] += 1
            }
            if way.isUnpaved {
                let r = max(0, along - sampleSpacing / 2)...min(total, along + sampleSpacing / 2)
                if let last = ranges.last, last.upperBound >= r.lowerBound {
                    ranges[ranges.count - 1] = last.lowerBound...r.upperBound
                } else {
                    ranges.append(r)
                }
            }
        }
        return TrailInfo(
            trailFraction: Double(trailSamples) / Double(max(samples, 1)),
            unpavedRanges: ranges,
            mainSurface: surfaces.max { $0.value < $1.value }?.key.replacingOccurrences(of: "_", with: " ")
        )
    }

    /// Up to `count` bearings from `start` toward where the most trail is,
    /// counting trail within `range` meters of the start, in 30° sectors.
    static func bearings(in area: TrailArea, from start: CLLocationCoordinate2D,
                         distance range: ClosedRange<CLLocationDistance>, count: Int) -> [Double] {
        let origin = CLLocation(latitude: start.latitude, longitude: start.longitude)
        var sectors = [Double](repeating: 0, count: 12)
        for way in area.ways where way.isTrail {
            for (a, b) in zip(way.coordinates, way.coordinates.dropFirst()) {
                let la = CLLocation(latitude: a.latitude, longitude: a.longitude)
                let d = origin.distance(from: la)
                guard range.contains(d) else { continue }
                let sector = Int(ParkFinder.bearing(from: start, to: a) / 30) % 12
                sectors[sector] += la.distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
            }
        }
        var chosen: [Double] = []
        for (sector, length) in sectors.enumerated().sorted(by: { $0.element > $1.element }) where length >= 300 {
            let b = Double(sector) * 30 + 15
            guard chosen.allSatisfy({ ParkFinder.angleBetween($0, b) >= 40 }) else { continue }
            chosen.append(b)
            if chosen.count == count { break }
        }
        return chosen
    }

    /// Ranges in `a` that also lie in `b` (both sorted).
    static func intersect(_ a: [ClosedRange<Double>], _ b: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        a.flatMap { x in
            b.compactMap { y in
                let lo = max(x.lowerBound, y.lowerBound), hi = min(x.upperBound, y.upperBound)
                return hi > lo ? lo...hi : nil
            }
        }
    }
}

/// A grid of path segments in flat meters, for finding the path nearest a point.
struct SegmentIndex {
    static let cellSize = 50.0
    private let origin: CLLocationCoordinate2D
    private let lonScale: Double
    private static let latScale = 110_540.0
    private var cells: [SIMD2<Int>: [(a: SIMD2<Double>, b: SIMD2<Double>, way: Int)]] = [:]
    private let ways: [TrailWay]

    init(area: TrailArea) {
        origin = area.center
        lonScale = 111_320.0 * cos(origin.latitude * .pi / 180)
        ways = area.ways
        for (w, way) in area.ways.enumerated() {
            let pts = way.coordinates.map(project)
            for (a, b) in zip(pts, pts.dropFirst()) {
                let lo = cell(SIMD2(min(a.x, b.x), min(a.y, b.y))), hi = cell(SIMD2(max(a.x, b.x), max(a.y, b.y)))
                guard hi.x - lo.x < 40, hi.y - lo.y < 40 else { continue }
                for x in lo.x...hi.x { for y in lo.y...hi.y { cells[SIMD2(x, y), default: []].append((a, b, w)) } }
            }
        }
    }

    func project(_ c: CLLocationCoordinate2D) -> SIMD2<Double> {
        SIMD2((c.longitude - origin.longitude) * lonScale, (c.latitude - origin.latitude) * Self.latScale)
    }

    private func cell(_ p: SIMD2<Double>) -> SIMD2<Int> {
        SIMD2(Int((p.x / Self.cellSize).rounded(.down)), Int((p.y / Self.cellSize).rounded(.down)))
    }

    func nearestWay(to c: CLLocationCoordinate2D, within maxDistance: Double) -> TrailWay? {
        let p = project(c)
        let center = cell(p)
        var best: (Double, Int)?
        for dx in -1...1 { for dy in -1...1 {
            for s in cells[center &+ SIMD2(dx, dy)] ?? [] {
                let ab = s.b - s.a
                let len2 = (ab * ab).sum()
                let t = len2 > 0 ? min(max(((p - s.a) * ab).sum() / len2, 0), 1) : 0
                let d = p - (s.a + ab * t)
                let dist = (d * d).sum().squareRoot()
                if dist <= maxDistance, best == nil || dist < best!.0 { best = (dist, s.way) }
            }
        } }
        return best.map { ways[$0.1] }
    }
}
