import Foundation
import HealthKit
import os

/// The metadata keys a meal of Kilo's carries in Apple Health, on the food entry and on each of its nutrients.
enum Meals {
    /// Kilo's id for the meal.
    static let idKey = "ZyxMeal"
    /// The job's version: a correction is a higher one.
    static let versionKey = "ZyxMealVersion"
}

/// Writes the meals Kilo queued on kilod (`MealJob`) into Apple Health, each as one food entry: a food correlation
/// named by `HKMetadataKeyFoodType`, holding a quantity sample per nutrient, all at the time it was eaten.
///
/// Every object carries a sync identifier from Kilo's id and the job's version as its sync version, so Health keeps
/// one copy however often a job is written: the same version again is ignored, a higher one replaces it. A
/// correction or a remove then deletes what an older version left (a nutrient the new one no longer has). Health
/// takes a save while the iPhone is locked and merges it at the next unlock, but cannot delete then: such a job gets
/// no answer and is taken again at the next wake. Health lets an app delete only what it saved itself.
extension Health {
    private static let mealLog = Logger(subsystem: "tw.zyx.app", category: "meals")

    /// Takes kilod's queue and answers each job done. Runs when the app comes to the front, on kilod's silent push,
    /// and when Health wakes it for new dietary energy; one at a time.
    func meals() async {
        guard Self.available, let api = RemoteAPI.pusher, !writing, await asked() else { return }
        writing = true
        defer { writing = false }
        guard let queue = try? await api.meals(), !queue.jobs.isEmpty else { return }
        var done: [MealDone] = []
        for job in queue.jobs where job.valid {
            do {
                try await write(job)
                done.append(MealDone(id: job.id, version: job.version, written: true))
            } catch let error as HKError where error.code == .errorDatabaseInaccessible {
                // Locked: left for the next wake.
                continue
            } catch {
                let why = error.localizedDescription.split(whereSeparator: \.isNewline).joined(separator: " ")
                done.append(MealDone(id: job.id, version: job.version, written: false, error: String(why.prefix(200))))
            }
        }
        // Counts alone: what was eaten stays out of the log.
        Self.mealLog.info("meals: \(done.filter(\.written).count) written, \(done.filter { !$0.written }.count) refused, \(queue.jobs.count - done.count) left")
        guard !done.isEmpty else { return }
        do {
            try await api.mealsDone(MealResults(done: done))
        } catch {
            // kilod hands the jobs again; writing them again changes nothing.
            Self.mealLog.error("meals: kilod did not take the answers: \(error.localizedDescription)")
        }
        await sync(.sample(.food))
    }

    private func write(_ job: MealJob) async throws {
        if !job.remove, let name = job.name, let eaten = job.time, let nutrients = job.nutrients {
            let time = Date(timeIntervalSince1970: eaten)
            let common: [String: Any] = [HKMetadataKeyFoodType: name, Meals.idKey: job.id, Meals.versionKey: job.version,
                                         HKMetadataKeySyncVersion: job.version]
            var parts: Set<HKSample> = []
            for (key, amount) in nutrients {
                guard let nutrient = MealNutrient(rawValue: key) else { continue }
                let (type, unit) = Self.nutrient(nutrient)
                parts.insert(HKQuantitySample(type: type, quantity: HKQuantity(unit: unit, doubleValue: amount), start: time, end: time,
                                              metadata: common.merging([HKMetadataKeySyncIdentifier: "kilo.meal.\(job.id).\(key)"]) { $1 }))
            }
            let entry = HKCorrelation(type: HKCorrelationType(.food), start: time, end: time, objects: parts,
                                      metadata: common.merging([HKMetadataKeySyncIdentifier: "kilo.meal.\(job.id)"]) { $1 })
            try await store.save(entry)
        }
        // What older versions left, or all of the meal for a remove.
        guard job.remove || job.version > 1 else { return }
        var match = [HKQuery.predicateForObjects(withMetadataKey: Meals.idKey, allowedValues: [job.id])]
        if !job.remove {
            match.append(HKQuery.predicateForObjects(withMetadataKey: Meals.versionKey, allowedValues: Array(1..<job.version)))
        }
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: match)
        for type in [HKCorrelationType(.food)] + Self.shares.sorted(by: { $0.identifier < $1.identifier }) as [HKObjectType] {
            try await delete(type, predicate)
        }
    }

    private func delete(_ type: HKObjectType, _ predicate: NSPredicate) async throws {
        try await withCheckedThrowingContinuation { (going: CheckedContinuation<Void, Error>) in
            store.deleteObjects(of: type, predicate: predicate) { _, _, error in
                if let error { going.resume(throwing: error) } else { going.resume() }
            }
        }
    }
}
