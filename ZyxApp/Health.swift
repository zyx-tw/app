import Foundation
import HealthKit
import os

/// Reads Apple Health, never writes, and hands it to kilod so Kilo can answer from it: every number in
/// `HealthHourKind` (steps, heart rate, energy, weight and the rest), sleep, workouts and mindful sessions. The app
/// asks the person only once Kilo has used them (`GET /health` says `wanted`), and only in front, where the system's
/// sheet can show; a kind added later is asked for the same way, at the next coming to the front.
///
/// Once asked, an observer query per kind is set up at every launch, and Health wakes the app in the background when
/// a kind has news (hourly for the numbers, at once for samples). Each wake reads from where the last upload ended,
/// by an anchor kept only after kilod took the upload, and always ends the observer's call: Health stops waking an
/// app that leaves 3 calls open. While the iPhone is locked Health cannot be read; the anchor stays and the next wake
/// reads again. An app the person swiped away is not woken until it is opened.
///
/// Numbers go as hour statistics, which Health takes from the iPhone and the Watch without counting twice; each wake
/// sends again every hour from the oldest sample that came. Stand hours, which Health keeps as one sample an hour,
/// go as such hours. Sleep, workouts and mindful sessions go as samples, with the ones Health deleted since.
actor Health {
    static let shared = Health()

    private let store = HKHealthStore()
    private static let log = Logger(subsystem: "tw.zyx.app", category: "health")
    /// How far back the first read goes.
    private static let backfill: TimeInterval = 30 * 86400
    /// A wake's work stops here and goes on at the next: the system gives a background wake little time.
    private static let budget: TimeInterval = 20
    private var observing = false
    private var running: Set<Kind> = []

    enum Kind: Hashable, Sendable {
        case hour(HealthHourKind), sample(HealthSampleKind)

        static let all: [Kind] = HealthHourKind.allCases.map(Kind.hour) + [.sample(.sleep), .sample(.workout), .sample(.mindful)]

        /// The name its anchor is kept by.
        var name: String {
            switch self {
            case .hour(let kind): kind.rawValue
            case .sample(let kind): kind.rawValue
            }
        }

        var type: HKSampleType {
            switch self {
            case .hour(.stand): HKCategoryType(.appleStandHour)
            case .hour(let kind): HKQuantityType(Self.quantity(kind).type)
            case .sample(.sleep): HKCategoryType(.sleepAnalysis)
            case .sample(.workout): HKWorkoutType.workoutType()
            case .sample(.mindful): HKCategoryType(.mindfulSession)
            }
        }

        var frequency: HKUpdateFrequency {
            if case .hour = self { .hourly } else { .immediate }
        }

        /// Health's type for a number other than stand hours, the unit it is read in, and what turns that into the unit kilod keeps.
        static func quantity(_ kind: HealthHourKind) -> (type: HKQuantityTypeIdentifier, unit: HKUnit, times: Double) {
            let perMinute = HKUnit.count().unitDivided(by: .minute())
            switch kind {
            case .stand: preconditionFailure("Health keeps stand hours as a category")
            case .steps: return (.stepCount, .count(), 1)
            case .heart: return (.heartRate, perMinute, 1)
            case .weight: return (.bodyMass, .gramUnit(with: .kilo), 1)
            case .bodyFat: return (.bodyFatPercentage, .percent(), 100)
            case .bmi: return (.bodyMassIndex, .count(), 1)
            case .height: return (.height, .meterUnit(with: .centi), 1)
            case .restingHeart: return (.restingHeartRate, perMinute, 1)
            case .hrv: return (.heartRateVariabilitySDNN, .secondUnit(with: .milli), 1)
            case .walkingHeart: return (.walkingHeartRateAverage, perMinute, 1)
            case .activeEnergy: return (.activeEnergyBurned, .kilocalorie(), 1)
            case .basalEnergy: return (.basalEnergyBurned, .kilocalorie(), 1)
            case .exercise: return (.appleExerciseTime, .minute(), 1)
            case .distance: return (.distanceWalkingRunning, .meter(), 1)
            case .flights: return (.flightsClimbed, .count(), 1)
            case .vo2max: return (.vo2Max, HKUnit(from: "ml/kg*min"), 1)
            case .spo2: return (.oxygenSaturation, .percent(), 100)
            case .respiratory: return (.respiratoryRate, perMinute, 1)
            case .wristTemp: return (.appleSleepingWristTemperature, .degreeCelsius(), 1)
            }
        }
    }

    private static let reads: Set<HKObjectType> = Set(Kind.all.map(\.type))

    /// A device with Health and a kilod to hand it to; never the sample, whose screenshot a sheet would cover.
    private static var available: Bool { HKHealthStore.isHealthDataAvailable() && !RemoteAPI.sample && RemoteAPI.pusher != nil }

    /// At every launch, in front or woken by Health: the observers again, once the person was asked.
    func launch() async {
        guard Self.available, await asked() else { return }
        observe()
    }

    /// The app came to the front: ask the person once Kilo wants Health, and read what is new.
    func foreground() async {
        guard Self.available, let api = RemoteAPI.pusher else { return }
        if await !asked() {
            guard (try? await api.healthState().wanted) == true else { return }
            do {
                try await store.requestAuthorization(toShare: [], read: Self.reads)
            } catch {
                Self.log.error("health: not asked: \(error.localizedDescription)")
                return
            }
        }
        observe()
        for kind in Kind.all { await sync(kind) }
    }

    /// Whether the system's sheet was shown already. Whether reading was allowed stays the person's secret:
    /// a kind they turned off reads as empty.
    private func asked() async -> Bool {
        (try? await store.statusForAuthorizationRequest(toShare: [], read: Self.reads)) == .unnecessary
    }

    private func observe() {
        guard !observing else { return }
        observing = true
        for kind in Kind.all {
            let query = HKObserverQuery(sampleType: kind.type, predicate: nil) { _, done, error in
                nonisolated(unsafe) let done = done
                guard error == nil else { return done() }
                Task {
                    await Health.shared.sync(kind)
                    done()
                }
            }
            store.execute(query)
            store.enableBackgroundDelivery(for: kind.type, frequency: kind.frequency) { _, error in
                if let error { Self.log.error("health: no background delivery of \(kind.name): \(error.localizedDescription)") }
            }
        }
    }

    /// Reads one kind from its anchor and hands it to kilod; one read of a kind at a time.
    func sync(_ kind: Kind) async {
        guard Self.available, let api = RemoteAPI.pusher, !running.contains(kind) else { return }
        running.insert(kind)
        defer { running.remove(kind) }
        let deadline = Date().addingTimeInterval(Self.budget)
        do {
            switch kind {
            case .hour(let hour): try await hours(hour, of: kind, api: api)
            case .sample: try await samples(kind, api: api, until: deadline)
            }
        } catch {
            // Locked, offline or refused: the anchor stays, and the next wake reads it again.
            Self.log.error("health: \(kind.name) not synced: \(error.localizedDescription)")
        }
    }

    private func predicate(_ kind: Kind) -> HKSamplePredicate<HKSample> {
        .sample(type: kind.type, predicate: HKQuery.predicateForSamples(withStart: Date().addingTimeInterval(-Self.backfill), end: nil))
    }

    /// A number: the hours from the oldest sample new since the anchor, each as Health's statistic.
    private func hours(_ hour: HealthHourKind, of kind: Kind, api: RemoteAPI) async throws {
        let news = try await HKAnchoredObjectQueryDescriptor(predicates: [predicate(kind)], anchor: anchor(kind)).result(for: store)
        guard let oldest = news.addedSamples.map(\.startDate).min() else { return keep(news.newAnchor, kind) }
        let calendar = Calendar.current
        let hours: [HealthHour]
        if hour == .stand {
            // Health keeps a stand hour as a sample of that hour, stood or idle.
            hours = news.addedSamples.compactMap { $0 as? HKCategorySample }.map { sample in
                let start = calendar.dateInterval(of: .hour, for: sample.startDate)?.start ?? sample.startDate
                let stood = sample.value == HKCategoryValueAppleStandHour.stood.rawValue
                return HealthHour(kind: .stand, start: start.timeIntervalSince1970, sum: stood ? 1 : 0)
            }
        } else {
            let from = calendar.dateInterval(of: .hour, for: oldest)?.start ?? oldest
            let (type, unit, times) = Kind.quantity(hour)
            let collection = try await HKStatisticsCollectionQueryDescriptor(
                predicate: .quantitySample(type: HKQuantityType(type), predicate: HKQuery.predicateForSamples(withStart: from, end: nil)),
                options: hour.summed ? .cumulativeSum : [.discreteMin, .discreteAverage, .discreteMax],
                anchorDate: calendar.startOfDay(for: from), intervalComponents: DateComponents(hour: 1)).result(for: store)
            hours = collection.statistics().compactMap { statistic in
                let start = statistic.startDate.timeIntervalSince1970
                func value(_ quantity: HKQuantity?) -> Double? { quantity.map { $0.doubleValue(for: unit) * times } }
                if hour.summed {
                    guard let sum = value(statistic.sumQuantity()) else { return nil }
                    return HealthHour(kind: hour, start: start, sum: sum)
                }
                guard let avg = value(statistic.averageQuantity()) else { return nil }
                return HealthHour(kind: hour, start: start, min: value(statistic.minimumQuantity()), avg: avg,
                                  max: value(statistic.maximumQuantity()))
            }
        }
        // One odd value would have kilod refuse its page, and the anchor would never move on.
        let fit = hours.filter(\.valid)
        for page in stride(from: 0, to: fit.count, by: HealthUpload.most) {
            try await api.health(HealthUpload(hours: Array(fit[page..<min(fit.count, page + HealthUpload.most)])))
        }
        keep(news.newAnchor, kind)
    }

    /// Sleep, workouts or mindful sessions: a page of samples at a time, each page's anchor kept once kilod took it.
    private func samples(_ kind: Kind, api: RemoteAPI, until deadline: Date) async throws {
        while Date() < deadline {
            let page = try await HKAnchoredObjectQueryDescriptor(predicates: [predicate(kind)], anchor: anchor(kind),
                                                                 limit: HealthUpload.most / 2).result(for: store)
            let samples = page.addedSamples.compactMap(Self.sample).filter(\.valid)
            let deleted = page.deletedObjects.map(\.uuid.uuidString)
            for part in stride(from: 0, to: max(1, deleted.count), by: HealthUpload.most / 2) {
                let gone = Array(deleted[min(part, deleted.count)..<min(deleted.count, part + HealthUpload.most / 2)])
                let upload = HealthUpload(samples: part == 0 ? samples : [], deleted: gone)
                if upload.count > 0 { try await api.health(upload) }
            }
            keep(page.newAnchor, kind)
            if page.addedSamples.count + page.deletedObjects.count < HealthUpload.most / 2 { return }
        }
    }

    private static func sample(_ sample: HKSample) -> HealthSample? {
        let source = String(sample.sourceRevision.source.bundleIdentifier.filter { $0.isASCII && !$0.isWhitespace }.prefix(200))
        let id = sample.uuid.uuidString
        let start = sample.startDate.timeIntervalSince1970, end = sample.endDate.timeIntervalSince1970
        if let workout = sample as? HKWorkout {
            func sum(_ type: HKQuantityTypeIdentifier, _ unit: HKUnit) -> Double? {
                workout.statistics(for: HKQuantityType(type))?.sumQuantity()?.doubleValue(for: unit)
            }
            let distance = sum(.distanceWalkingRunning, .meter()) ?? sum(.distanceCycling, .meter()) ?? sum(.distanceSwimming, .meter())
            return HealthSample(kind: .workout, id: id, start: start, end: end, value: String(workout.workoutActivityType.rawValue),
                                source: source, energy: sum(.activeEnergyBurned, .kilocalorie()), distance: distance)
        }
        guard let category = sample as? HKCategorySample else { return nil }
        if category.categoryType == HKCategoryType(.mindfulSession) {
            return HealthSample(kind: .mindful, id: id, start: start, end: end, value: "session", source: source)
        }
        guard let stage = HKCategoryValueSleepAnalysis(rawValue: category.value)
        else { return nil }
        let value: String
        switch stage {
        case .inBed: value = "inBed"
        case .awake: value = "awake"
        case .asleepCore: value = "core"
        case .asleepDeep: value = "deep"
        case .asleepREM: value = "rem"
        case .asleepUnspecified: value = "asleep"
        @unknown default: return nil
        }
        return HealthSample(kind: .sleep, id: id, start: start, end: end, value: value, source: source)
    }

    private func anchor(_ kind: Kind) -> HKQueryAnchor? {
        UserDefaults.standard.data(forKey: "health.anchor.\(kind.name)")
            .flatMap { try? NSKeyedUnarchiver.unarchivedObject(ofClass: HKQueryAnchor.self, from: $0) }
    }

    private func keep(_ anchor: HKQueryAnchor, _ kind: Kind) {
        guard let data = try? NSKeyedArchiver.archivedData(withRootObject: anchor, requiringSecureCoding: true) else { return }
        UserDefaults.standard.set(data, forKey: "health.anchor.\(kind.name)")
    }
}
