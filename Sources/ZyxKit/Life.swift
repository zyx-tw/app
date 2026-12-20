import Foundation

/// The person's last 7 days in one answer, for the Life page on the iPhone and the Mac and for Kilo (issues #356,
/// #401): where they went, as a trail, the places they stayed at, and a few numbers of today and the week. One shape
/// that every reader takes as it is, so the page and Kilo never add up the sources each in their own way.
/// `scripts/kilo-life --json` makes it on kilo from kilo-places, kilo-motion and kilo-health; kilod runs that for
/// `GET /life` and `{"life": true}` on the socket.
public struct LifeSummary: Codable, Sendable, Equatable {
    /// When it was made, seconds since 1970.
    public var at: Double
    /// The way between the places, oldest first.
    public var trail: [LifeLeg]
    /// Where the person stayed, the most hours first.
    public var places: [LifePlace]
    public var today: LifeToday
    /// The 7 days up to today, oldest first.
    public var week: [LifeDay]

    public init(at: Double, trail: [LifeLeg], places: [LifePlace], today: LifeToday, week: [LifeDay]) {
        self.at = at
        self.trail = trail
        self.places = places
        self.today = today
        self.week = week
    }
}

public struct LifePoint: Codable, Sendable, Equatable {
    public var lat: Double
    public var lon: Double

    public init(lat: Double, lon: Double) {
        self.lat = lat
        self.lon = lon
    }
}

/// One stretch of the way, in one way of moving.
public struct LifeLeg: Codable, Sendable, Equatable, Identifiable {
    public var start: Double
    public var end: Double
    /// `walk`, `run`, `cycle`, `ride` (a car, a bus, a train) or `unknown`.
    public var mode: String
    public var points: [LifePoint]

    public var id: Double { start }

    public init(start: Double, end: Double, mode: String, points: [LifePoint]) {
        self.start = start
        self.end = end
        self.mode = mode
        self.points = points
    }
}

public struct LifePlace: Codable, Sendable, Equatable, Identifiable {
    public var lat: Double
    public var lon: Double
    /// The name Kilo gave it (`kilo-places place add`), if any.
    public var name: String?
    /// Hours stayed there in the 7 days.
    public var hours: Double
    /// The pin the map shows for it, as trip.zyx.tw's places show (`kilo-places place add NAME --emoji`, else one by
    /// a word in its name). A place with none is not marked.
    public var emoji: String?

    public var id: String { "\(lat),\(lon)" }

    public init(lat: Double, lon: Double, name: String? = nil, hours: Double, emoji: String? = nil) {
        self.lat = lat
        self.lon = lon
        self.name = name
        self.hours = hours
        self.emoji = emoji
    }
}

/// Today so far. A number the phone never sent is nil, never 0.
public struct LifeToday: Codable, Sendable, Equatable {
    public var steps: Int?
    /// Minutes of exercise, as Health counts them.
    public var exercise: Int?
    /// Minutes asleep last night.
    public var sleep: Int?
    public var restingHeart: Int?
    /// Minutes on foot and on wheels.
    public var walk: Int?
    public var ride: Int?
    /// Places stayed at today.
    public var places: Int?

    public init(steps: Int? = nil, exercise: Int? = nil, sleep: Int? = nil, restingHeart: Int? = nil,
                walk: Int? = nil, ride: Int? = nil, places: Int? = nil) {
        self.steps = steps
        self.exercise = exercise
        self.sleep = sleep
        self.restingHeart = restingHeart
        self.walk = walk
        self.ride = ride
        self.places = places
    }
}

public struct LifeDay: Codable, Sendable, Equatable, Identifiable {
    /// The date in Asia/Taipei, `YYYY-MM-DD`.
    public var day: String
    public var steps: Int?
    public var sleep: Int?
    public var exercise: Int?
    public var restingHeart: Int?

    public var id: String { day }

    public init(day: String, steps: Int? = nil, sleep: Int? = nil, exercise: Int? = nil, restingHeart: Int? = nil) {
        self.day = day
        self.steps = steps
        self.sleep = sleep
        self.exercise = exercise
        self.restingHeart = restingHeart
    }
}

public extension LifeSummary {
    /// Made-up days in a made-up life in Copenhagen, for the simulator, CI's pictures and the Mac's sample: no
    /// place or number here is the person's.
    static func sample(now: Double = Date().timeIntervalSince1970) -> LifeSummary {
        let home = LifePoint(lat: 55.6795, lon: 12.5428)
        let lab = LifePoint(lat: 55.7023, lon: 12.5611)
        let cafe = LifePoint(lat: 55.6913, lon: 12.5581)
        let gym = LifePoint(lat: 55.6744, lon: 12.5641)
        let park = LifePoint(lat: 55.6853, lon: 12.5731)
        let harbour = LifePoint(lat: 55.6711, lon: 12.5853)
        // A way between 2 points that bends like streets do: a few corners, then a little wobble.
        func way(_ a: LifePoint, _ b: LifePoint, seed: Int) -> [LifePoint] {
            var out: [LifePoint] = []
            let corners = 4
            for i in 0...corners * 6 {
                let t = Double(i) / Double(corners * 6)
                // Along the streets: first more north-south, then more east-west.
                let k = Double(i / 6) / Double(corners)
                let lat = a.lat + (b.lat - a.lat) * min(1, t * 1.4)
                let lon = a.lon + (b.lon - a.lon) * max(0, min(1, (t - 0.25) * 1.4))
                let wobble = sin(Double(seed * 7 + i) * 1.7) * 0.0004 * (1 - abs(0.5 - k))
                out.append(LifePoint(lat: lat + wobble, lon: lon - wobble * 0.6))
            }
            out[out.count - 1] = b
            return out
        }
        let day = 86400.0
        let today0 = floor((now + 8 * 3600) / day) * day - 8 * 3600
        var trail: [LifeLeg] = []
        for back in stride(from: 6, through: 0, by: -1) {
            let d = today0 - Double(back) * day
            let weekend = back == 1 || back == 2
            let plan: [(LifePoint, LifePoint, String, Double)] = weekend
                ? [(home, park, "walk", 10.0), (park, harbour, "cycle", 13.5), (harbour, home, "ride", 17.0)]
                : [(home, lab, "cycle", 9.0), (lab, cafe, "walk", 12.5), (cafe, lab, "walk", 13.3),
                   (lab, back % 2 == 0 ? gym : home, "ride", 19.0), (gym, home, "walk", 20.5)]
            for (i, leg) in plan.enumerated() where !(back % 2 == 1 && i == 4) {
                let start = d + leg.3 * 3600
                if start > now { continue }
                trail.append(LifeLeg(start: start, end: start + 20 * 60, mode: leg.2, points: way(leg.0, leg.1, seed: back * 10 + i)))
            }
        }
        let places = [
            LifePlace(lat: home.lat, lon: home.lon, name: "家", hours: 96, emoji: "🏠"),
            LifePlace(lat: lab.lat, lon: lab.lon, name: "實驗室", hours: 41, emoji: "🔬"),
            LifePlace(lat: cafe.lat, lon: cafe.lon, name: "咖啡店", hours: 6, emoji: "☕"),
            LifePlace(lat: gym.lat, lon: gym.lon, name: "健身房", hours: 4, emoji: "🏋️"),
            LifePlace(lat: park.lat, lon: park.lon, hours: 3),
            LifePlace(lat: harbour.lat, lon: harbour.lon, hours: 2),
        ]
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone(identifier: "Asia/Taipei")
        let steps = [8412, 11290, 6120, 14833, 9741, 7208, 6534]
        let sleep = [412, 388, 455, 501, 432, 367, 434]
        let exercise = [24, 41, 12, 63, 35, 18, 22]
        let rest = [58, 57, 60, 56, 57, 59, 58]
        let week = (0..<7).map { i in
            LifeDay(day: f.string(from: Date(timeIntervalSince1970: today0 - Double(6 - i) * day + 3600)),
                    steps: steps[i], sleep: sleep[i], exercise: exercise[i], restingHeart: rest[i])
        }
        return LifeSummary(at: now, trail: trail, places: places,
                           today: LifeToday(steps: 6534, exercise: 22, sleep: 434, restingHeart: 58, walk: 48, ride: 35, places: 4),
                           week: week)
    }
}
