import CoreBluetooth
import Foundation
import os
import UIKit

/// Bluetooth around this iPhone, for Kilo (`kilo-bluetooth` on kilo, `BluetoothJob` on the wire). The app takes kilod's
/// queue when it comes to the front and when kilod's silent push comes while it is in front, does each job with Core
/// Bluetooth, and answers. There is no screen.
///
/// Apple: an app without a Core Bluetooth background mode "is unable to perform Bluetooth-related tasks" in the
/// background, and with the `bluetooth-central` mode it may scan there only for named services. So the app has no such
/// mode and does these jobs only while it is on screen: a push in the background leaves the queue alone, and a job
/// whose scan the app left in the middle is not answered, so the next time in front does it whole.
///
/// The app makes its `CBCentralManager`, which is what shows the system's question, only once Kilo has queued a job and
/// only in front. A scan connects to nothing. `battery` connects to each device Kilo names, reads the Battery Service
/// (`180F`, level `2A19`) and disconnects. Classic Bluetooth (most headphones and cars) is not seen by Core Bluetooth.
/// Nothing here logs a device's name.
@MainActor
final class BluetoothScan: NSObject {
    static let shared = BluetoothScan()

    private nonisolated static let log = Logger(subsystem: "tw.zyx.app", category: "bluetooth")
    private static let batteryService = CBUUID(string: "180F")
    private static let batteryLevel = CBUUID(string: "2A19")
    /// The services `retrieveConnectedPeripherals` is asked for (it takes no empty list): battery, device information,
    /// keyboards and mice (HID), heart rate and fitness machines.
    private static let connectedServices = ["180F", "180A", "1812", "180D", "1826"].map { CBUUID(string: $0) }
    /// How long one device of `battery` may take, from connecting to the level.
    private static let batteryWait: Duration = .seconds(10)

    private var central: CBCentralManager?
    private var running = false
    /// What a scan heard, by the device's id.
    private var heard: [UUID: BluetoothDevice] = [:]
    /// The devices seen, kept so `battery` can connect to one a scan found.
    private var seen: [UUID: CBPeripheral] = [:]
    private var stateWaiters: [CheckedContinuation<Void, Never>] = []
    /// The one device `battery` reads now, and who waits for its level.
    private var reading: (peripheral: CBPeripheral, done: CheckedContinuation<Result<Int, Failed>, Never>)?

    private struct Failed: Error { let reason: BluetoothFailure }

    private static var available: Bool { !RemoteAPI.sample && RemoteAPI.pusher != nil }
    private static var inFront: Bool { UIApplication.shared.applicationState == .active }

    /// Takes the queue and answers each job it could do whole. Nothing happens unless the app is on screen.
    func take(front: Bool) async {
        guard Self.available, front || Self.inFront, let api = RemoteAPI.pusher, !running else { return }
        running = true
        defer { running = false }
        guard let queue = try? await api.bluetooth(), !queue.jobs.isEmpty else { return }
        let ready = await radio()
        var done: [BluetoothDone] = []
        for job in queue.jobs {
            if !job.valid {
                done.append(BluetoothDone(job: job.id, ok: false, error: .invalid))
            } else if let ready {
                done.append(BluetoothDone(job: job.id, ok: false, error: ready))
            } else {
                let answer = await run(job)
                // Left for the background in the middle: the radio went quiet, so the answer may be short. Not
                // answered: the job is handed again next time in front, until its `until`.
                guard Self.inFront else { break }
                done.append(answer)
            }
        }
        guard !done.isEmpty else { return }
        Self.log.info("bluetooth: \(done.filter(\.ok).count) done, \(done.filter { !$0.ok }.count) not")
        do {
            try await api.bluetoothDone(BluetoothResults(done: done))
        } catch {
            // kilod hands the jobs again: a scan listens again, a battery reads again.
            Self.log.error("bluetooth: kilod did not take the answers: \(error.localizedDescription)")
        }
    }

    /// Nil when the radio is on and allowed, else why not. Makes the manager (and so the system's question) here.
    private func radio() async -> BluetoothFailure? {
        switch CBManager.authorization {
        case .denied, .restricted: return .notAllowed
        default: break
        }
        if central == nil {
            // No alert of the system's own when Bluetooth is off: the answer says so instead.
            central = CBCentralManager(delegate: self, queue: nil, options: [CBCentralManagerOptionShowPowerAlertKey: false])
        }
        // The state is unknown until the delegate hears it, and stays so while the person answers the question.
        for _ in 0..<120 where central?.state == .unknown || central?.state == .resetting {
            await withCheckedContinuation { stateWaiters.append($0) }
        }
        switch central?.state {
        case .poweredOn: return nil
        case .poweredOff: return .off
        case .unauthorized: return .notAllowed
        default: return .unavailable
        }
    }

    // MARK: - Jobs

    private func run(_ job: BluetoothJob) async -> BluetoothDone {
        switch job.op {
        case .scan: return await scan(job)
        case .battery: return await battery(job)
        }
    }

    private func scan(_ job: BluetoothJob) async -> BluetoothDone {
        guard let central else { return BluetoothDone(job: job.id, ok: false, error: .unavailable) }
        heard = [:]
        // Every advertisement, so the strongest signal of each device is kept.
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        try? await Task.sleep(for: .seconds(job.seconds ?? 8))
        central.stopScan()
        for service in Self.connectedServices {
            for peripheral in central.retrieveConnectedPeripherals(withServices: [service]) {
                seen[peripheral.identifier] = peripheral
                var device = heard[peripheral.identifier] ?? BluetoothDevice(id: peripheral.identifier.uuidString)
                device.name = device.name ?? peripheral.name.map(Self.clip)
                device.connected = true
                var services = device.services ?? []
                if !services.contains(service.uuidString) { services.append(service.uuidString) }
                device.services = services
                heard[peripheral.identifier] = device
            }
        }
        let devices = heard.values.sorted { ($0.rssi ?? -999, $0.id) > ($1.rssi ?? -999, $1.id) }
        heard = [:]
        return BluetoothDone(job: job.id, ok: true, devices: Array(devices.prefix(BluetoothRadio.most)))
    }

    private func battery(_ job: BluetoothJob) async -> BluetoothDone {
        guard let central else { return BluetoothDone(job: job.id, ok: false, error: .unavailable) }
        var devices: [BluetoothDevice] = []
        for id in job.devices ?? [] {
            guard let uuid = UUID(uuidString: id),
                  let peripheral = central.retrievePeripherals(withIdentifiers: [uuid]).first ?? seen[uuid] else {
                devices.append(BluetoothDevice(id: id, error: .notFound))
                continue
            }
            seen[uuid] = peripheral
            var device = BluetoothDevice(id: id, name: peripheral.name.map(Self.clip),
                                         connected: peripheral.state == .connected ? true : nil)
            switch await level(of: peripheral) {
            case .success(let level): device.battery = level
            case .failure(let failed): device.error = failed.reason
            }
            devices.append(device)
            guard Self.inFront else { break }
        }
        return BluetoothDone(job: job.id, ok: true, devices: devices)
    }

    /// Connects, reads the battery level and disconnects, within `batteryWait`.
    private func level(of peripheral: CBPeripheral) async -> Result<Int, Failed> {
        guard let central else { return .failure(Failed(reason: .unavailable)) }
        let timer = Task {
            try await Task.sleep(for: Self.batteryWait)
            self.finish(peripheral, .failure(Failed(reason: .timeout)))
        }
        defer { timer.cancel() }
        return await withCheckedContinuation { done in
            reading = (peripheral, done)
            peripheral.delegate = self
            // Connecting does not time out by itself: the timer above ends it.
            central.connect(peripheral)
        }
    }

    /// Hands the level, or why there is none, to whoever waits for this device, once, and lets the connection go.
    private func finish(_ peripheral: CBPeripheral, _ result: Result<Int, Failed>) {
        guard let current = reading, current.peripheral.identifier == peripheral.identifier else { return }
        reading = nil
        central?.cancelPeripheralConnection(peripheral)
        current.done.resume(returning: result)
    }

    // MARK: - Reading what was heard

    private func hear(_ peripheral: CBPeripheral, _ advertisement: [String: Any], rssi: Int) {
        seen[peripheral.identifier] = peripheral
        var device = heard[peripheral.identifier] ?? BluetoothDevice(id: peripheral.identifier.uuidString)
        // 127 is Core Bluetooth's word for no reading.
        if rssi != 127, rssi < 20 { device.rssi = max(device.rssi ?? rssi, rssi) }
        if let name = advertisement[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name {
            device.name = Self.clip(name)
        }
        if let connectable = advertisement[CBAdvertisementDataIsConnectable] as? NSNumber {
            device.connectable = connectable.boolValue
        }
        var services = Set(device.services ?? [])
        for key in [CBAdvertisementDataServiceUUIDsKey, CBAdvertisementDataOverflowServiceUUIDsKey] {
            for uuid in advertisement[key] as? [CBUUID] ?? [] { services.insert(uuid.uuidString) }
        }
        let data = advertisement[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data] ?? [:]
        for uuid in data.keys { services.insert(uuid.uuidString) }
        if !services.isEmpty { device.services = Array(services.sorted().prefix(64)) }
        // A level some devices put in their advertisement, under the Battery Service.
        if let level = data[Self.batteryService]?.first, level <= 100 { device.battery = Int(level) }
        if let maker = advertisement[CBAdvertisementDataManufacturerDataKey] as? Data, maker.count >= 2 {
            device.maker = Int(maker[maker.startIndex]) | Int(maker[maker.startIndex + 1]) << 8
        }
        heard[peripheral.identifier] = device
    }

    private nonisolated static func clip(_ name: String) -> String { String(name.prefix(248)) }
}

// The manager runs on the main queue (`queue: nil`), so every call below comes on the main thread.
extension BluetoothScan: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            let waiting = stateWaiters
            stateWaiters = []
            waiting.forEach { $0.resume() }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        nonisolated(unsafe) let advertisement = advertisementData
        MainActor.assumeIsolated { hear(peripheral, advertisement, rssi: RSSI.intValue) }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated { peripheral.discoverServices([Self.batteryService]) }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated { finish(peripheral, .failure(Failed(reason: .refused))) }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                                    error: Error?) {
        MainActor.assumeIsolated { finish(peripheral, .failure(Failed(reason: .refused))) }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            guard error == nil else { return finish(peripheral, .failure(Failed(reason: .refused))) }
            guard let service = peripheral.services?.first(where: { $0.uuid == Self.batteryService }) else {
                return finish(peripheral, .failure(Failed(reason: .noBattery)))
            }
            peripheral.discoverCharacteristics([Self.batteryLevel], for: service)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
                                error: Error?) {
        MainActor.assumeIsolated {
            guard error == nil else { return finish(peripheral, .failure(Failed(reason: .refused))) }
            guard let level = service.characteristics?.first(where: { $0.uuid == Self.batteryLevel }) else {
                return finish(peripheral, .failure(Failed(reason: .noBattery)))
            }
            peripheral.readValue(for: level)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
                                error: Error?) {
        MainActor.assumeIsolated {
            guard characteristic.uuid == Self.batteryLevel else { return }
            guard error == nil, let byte = characteristic.value?.first, byte <= 100 else {
                return finish(peripheral, .failure(Failed(reason: .refused)))
            }
            finish(peripheral, .success(Int(byte)))
        }
    }
}
