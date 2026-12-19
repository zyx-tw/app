import Foundation
import HomeKit
import os
import UIKit

/// The person's home accessories, for Kilo (`kilo-home` on kilo, `HomeKitJob` on the wire). The app takes kilod's queue
/// when it comes to the front and when kilod's silent push comes while it is in front, does each job with HomeKit, and
/// answers. There is no screen.
///
/// Apple's documentation names no background use, and HomeKit refuses an app in the background with `HMError` 80
/// ("Missing entitlement for API"): so, as with Bluetooth, a push in the background leaves the queue alone, and the
/// next time in front does the jobs.
///
/// Making the `HMHomeManager` is what shows the system's question (Apple: "the first time your app uses the HomeKit
/// framework, typically, when you create a HMHomeManager instance"), so the app makes it only once Kilo has queued a
/// job, and only in front. Nothing here logs a home's, a room's or an accessory's name.
@MainActor
final class HomeBox: NSObject {
    static let shared = HomeBox()

    private nonisolated static let log = Logger(subsystem: "tw.zyx.app", category: "homekit")
    /// How long HomeKit may take to load the homes (and the person to answer the question), and one accessory to
    /// answer a read or a write.
    private static let loadWait: Duration = .seconds(60)
    private static let answerWait: Duration = .seconds(8)

    private var manager: HMHomeManager?
    private var loaded = false
    private var loadWaiters: [CheckedContinuation<Void, Never>] = []
    private var running = false

    private static var available: Bool { !RemoteAPI.sample && RemoteAPI.pusher != nil }
    private static var inFront: Bool { UIApplication.shared.applicationState == .active }

    /// Takes the queue and answers each job it could do whole. Nothing happens unless the app is on screen.
    func take(front: Bool) async {
        guard Self.available, front || Self.inFront, let api = RemoteAPI.pusher, !running else { return }
        running = true
        defer { running = false }
        guard let queue = try? await api.homeKit(), !queue.jobs.isEmpty else { return }
        let ready = await load()
        var done: [HomeKitDone] = []
        for job in queue.jobs {
            if !job.valid {
                done.append(HomeKitDone(job: job.id, ok: false, error: .invalid))
            } else if let ready {
                done.append(HomeKitDone(job: job.id, ok: false, error: ready))
            } else {
                let answer = await run(job)
                // Left for the background in the middle: HomeKit stopped answering. Not answered: the job is handed
                // again next time in front, until its `until`.
                guard Self.inFront else { break }
                done.append(answer)
            }
        }
        guard !done.isEmpty else { return }
        Self.log.info("homekit: \(done.filter(\.ok).count) done, \(done.filter { !$0.ok }.count) not")
        do {
            try await api.homeKitDone(HomeKitResults(done: done))
        } catch {
            // kilod hands the jobs again: a list reads again; a write or a scene within its 2 minutes.
            Self.log.error("homekit: kilod did not take the answers: \(error.localizedDescription)")
        }
    }

    /// Nil once HomeKit has loaded the homes and the person allowed it, else why not. Makes the manager here.
    private func load() async -> HomeKitFailure? {
        if manager == nil {
            let made = HMHomeManager()
            made.delegate = self
            manager = made
        }
        if !loaded {
            let timer = Task {
                try await Task.sleep(for: Self.loadWait)
                self.loadedNow()
            }
            await withCheckedContinuation { loadWaiters.append($0) }
            timer.cancel()
        }
        guard let manager else { return .invalid }
        let status = manager.authorizationStatus
        if status.contains(.determined), !status.contains(.authorized) { return .notAllowed }
        if status.contains(.restricted) { return .notAllowed }
        return loaded ? nil : .timeout
    }

    private func loadedNow() {
        let waiting = loadWaiters
        loadWaiters = []
        waiting.forEach { $0.resume() }
    }

    // MARK: - Jobs

    private func run(_ job: HomeKitJob) async -> HomeKitDone {
        switch job.op {
        case .list: return await list(job)
        case .set: return await set(job)
        case .scene: return await scene(job)
        }
    }

    private var homes: [HMHome] { manager?.homes ?? [] }

    private func list(_ job: HomeKitJob) async -> HomeKitDone {
        var out: [HomeKitHome] = []
        for home in homes.prefix(HomeKitLimits.homes) {
            let accessories = Array(home.accessories.prefix(HomeKitLimits.accessories))
            // Asks each accessory that answers for its values now; `value` alone is HomeKit's copy from the last time.
            await read(accessories.filter(\.isReachable).flatMap { $0.services.filter(\.isUserInteractive) }
                .flatMap(\.characteristics).filter { $0.properties.contains(HMCharacteristicPropertyReadable) })
            out.append(HomeKitHome(
                id: home.uniqueIdentifier.uuidString, name: Self.clip(home.name), primary: home.isPrimary,
                rooms: home.rooms.map { Self.clip($0.name) },
                accessories: accessories.map(Self.accessory),
                scenes: home.actionSets.filter { $0.actionSetType != HMActionSetTypeTriggerOwned }
                    .prefix(HomeKitLimits.scenes).map(Self.scene)))
        }
        return HomeKitDone(job: job.id, ok: true, homes: out)
    }

    private func set(_ job: HomeKitJob) async -> HomeKitDone {
        guard let accessory = find(accessory: job.accessory),
              let characteristic = accessory.services.flatMap(\.characteristics)
                  .first(where: { $0.uniqueIdentifier.uuidString == job.characteristic }),
              let value = job.value
        else { return HomeKitDone(job: job.id, ok: false, error: .notFound) }
        let trait = Self.trait(characteristic)
        guard trait.writable else { return HomeKitDone(job: job.id, ok: false, error: .notWritable) }
        guard let fitted = trait.fit(value) else { return HomeKitDone(job: job.id, ok: false, error: .badValue) }
        guard accessory.isReachable else { return HomeKitDone(job: job.id, ok: false, error: .unreachable) }
        if let failed = await answer({ characteristic.writeValue(Self.object(fitted), completionHandler: $0) }) {
            return HomeKitDone(job: job.id, ok: false, error: failed)
        }
        var back: HomeKitValue?
        if characteristic.properties.contains(HMCharacteristicPropertyReadable),
           await answer({ characteristic.readValue(completionHandler: $0) }) == nil {
            back = Self.value(characteristic.value)
        }
        return HomeKitDone(job: job.id, ok: true, value: back)
    }

    private func scene(_ job: HomeKitJob) async -> HomeKitDone {
        for home in homes {
            if let set = home.actionSets.first(where: { $0.uniqueIdentifier.uuidString == job.scene }) {
                if let failed = await answer({ home.executeActionSet(set, completionHandler: $0) }) {
                    return HomeKitDone(job: job.id, ok: false, error: failed)
                }
                return HomeKitDone(job: job.id, ok: true)
            }
        }
        return HomeKitDone(job: job.id, ok: false, error: .notFound)
    }

    private func find(accessory id: String?) -> HMAccessory? {
        homes.lazy.flatMap(\.accessories).first { $0.uniqueIdentifier.uuidString == id }
    }

    /// Runs one HomeKit call that answers through a completion handler, within `answerWait`: nil when it worked.
    private func answer(_ call: (@escaping @Sendable (Error?) -> Void) -> Void) async -> HomeKitFailure? {
        let once = Once()
        return await withCheckedContinuation { (done: CheckedContinuation<HomeKitFailure?, Never>) in
            let timer = Task { @MainActor in
                try? await Task.sleep(for: Self.answerWait)
                if once.claim() { done.resume(returning: .timeout) }
            }
            call { error in
                let failure = error.map(Self.failure)
                Task { @MainActor in
                    timer.cancel()
                    if once.claim() { done.resume(returning: failure) }
                }
            }
        }
    }

    /// Reads many characteristics at once, all within `answerWait`; one that does not answer keeps no value.
    /// All reads go out together and one wait ends when the last answers or `answerWait` passes, on the main actor.
    private func read(_ characteristics: [HMCharacteristic]) async {
        guard !characteristics.isEmpty else { return }
        let once = Once()
        let left = Left(characteristics.count)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let timer = Task { @MainActor in
                try? await Task.sleep(for: Self.answerWait)
                if once.claim() { done.resume() }
            }
            for characteristic in characteristics {
                characteristic.readValue { _ in
                    Task { @MainActor in
                        if left.done(), once.claim() {
                            timer.cancel()
                            done.resume()
                        }
                    }
                }
            }
        }
    }

    // MARK: - What HomeKit holds, on the wire

    private static func accessory(_ accessory: HMAccessory) -> HomeKitAccessory {
        let services = accessory.services.filter(\.isUserInteractive).prefix(HomeKitLimits.services).map { service in
            HomeKitService(
                name: clip(service.name), kind: HomeKitKinds.service(service.serviceType),
                traits: service.characteristics.filter { HomeKitKinds.shown($0.characteristicType) }
                    .prefix(HomeKitLimits.traits).map { characteristic in
                        var trait = Self.trait(characteristic)
                        if !accessory.isReachable { trait.value = nil }
                        return trait
                    })
        }
        return HomeKitAccessory(
            id: accessory.uniqueIdentifier.uuidString, name: clip(accessory.name), room: accessory.room.map { clip($0.name) },
            reachable: accessory.isReachable, category: accessory.category.localizedDescription, services: Array(services))
    }

    private static func trait(_ characteristic: HMCharacteristic) -> HomeKitTrait {
        let metadata = characteristic.metadata
        let readable = characteristic.properties.contains(HMCharacteristicPropertyReadable)
        return HomeKitTrait(
            id: characteristic.uniqueIdentifier.uuidString, kind: HomeKitKinds.trait(characteristic.characteristicType),
            name: clip(characteristic.localizedDescription), value: readable ? value(characteristic.value) : nil,
            writable: characteristic.properties.contains(HMCharacteristicPropertyWritable),
            format: metadata?.format, min: metadata?.minimumValue?.doubleValue, max: metadata?.maximumValue?.doubleValue,
            step: metadata?.stepValue?.doubleValue, unit: metadata?.units.map(unit))
    }

    private static func scene(_ set: HMActionSet) -> HomeKitScene {
        let kinds = [HMActionSetTypeWakeUp: "wake_up", HMActionSetTypeSleep: "sleep",
                     HMActionSetTypeHomeDeparture: "home_departure", HMActionSetTypeHomeArrival: "home_arrival"]
        return HomeKitScene(id: set.uniqueIdentifier.uuidString, name: clip(set.name),
                            kind: kinds[set.actionSetType] ?? "user")
    }

    private static func unit(_ units: String) -> String {
        [HMCharacteristicMetadataUnitsCelsius: "celsius", HMCharacteristicMetadataUnitsFahrenheit: "fahrenheit",
         HMCharacteristicMetadataUnitsPercentage: "percentage", HMCharacteristicMetadataUnitsArcDegree: "arcdegrees",
         HMCharacteristicMetadataUnitsSeconds: "seconds", HMCharacteristicMetadataUnitsLux: "lux"][units] ?? units
    }

    /// HomeKit gives booleans and numbers as `NSNumber`, so a boolean is told by the number's own type.
    private nonisolated static func value(_ any: Any?) -> HomeKitValue? {
        switch any {
        case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID(): return .bool(number.boolValue)
        case let number as NSNumber: return .number(number.doubleValue)
        case let text as String: return .text(String(text.prefix(HomeKitLimits.text)))
        default: return nil
        }
    }

    private nonisolated static func object(_ value: HomeKitValue) -> Any {
        switch value {
        case .bool(let flag): return NSNumber(value: flag)
        case .number(let number) where number == number.rounded(): return NSNumber(value: Int(number))
        case .number(let number): return NSNumber(value: number)
        case .text(let text): return text
        }
    }

    private nonisolated static func failure(_ error: Error) -> HomeKitFailure {
        guard let error = error as? HMError else { return .refused }
        switch error.code {
        case .homeAccessNotAuthorized: return .notAllowed
        case .operationTimedOut: return .timeout
        case .communicationFailure: return .unreachable
        case .readOnlyCharacteristic: return .notWritable
        case .valueLowerThanMinimum, .valueHigherThanMaximum, .invalidParameter: return .badValue
        default: return .refused
        }
    }

    private nonisolated static func clip(_ name: String) -> String { String(name.prefix(HomeKitLimits.text)) }
}

/// Lets exactly one of a timer and a completion handler finish a call.
@MainActor
private final class Once {
    private var taken = false
    func claim() -> Bool {
        defer { taken = true }
        return !taken
    }
}

/// Counts the reads still out.
@MainActor
private final class Left {
    private var count: Int
    init(_ count: Int) { self.count = count }
    /// One more answered: true when it was the last.
    func done() -> Bool {
        count -= 1
        return count == 0
    }
}

// HomeKit calls its delegates on the main queue of the app that made the manager on it.
extension HomeBox: @preconcurrency HMHomeManagerDelegate {
    func homeManagerDidUpdateHomes(_ manager: HMHomeManager) {
        loaded = true
        loadedNow()
    }

    func homeManager(_ manager: HMHomeManager, didUpdate status: HMHomeManagerAuthorizationStatus) {
        // Refused: the homes never load, so whoever waits hears it now.
        if status.contains(.determined), !status.contains(.authorized) { loadedNow() }
    }
}
