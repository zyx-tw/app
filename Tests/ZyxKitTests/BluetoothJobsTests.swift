import Foundation
import Testing
@testable import ZyxKit

private let until = 1_797_000_600.0
private let id = "6D98CE27-919E-43AC-A012-567C62F3ACC9"
private let band = "22222222-2222-4222-8222-222222222222"

private func job(_ json: String) throws -> BluetoothJob {
    try JSONDecoder().decode(BluetoothJob.self, from: Data(json.utf8))
}

@Test func bluetoothRoutesTakeNoMore() {
    #expect(RemoteRoute(method: "GET", path: "/bluetooth") == .bluetooth)
    #expect(RemoteRoute(method: "POST", path: "/bluetooth") == .bluetoothDone)
    #expect(RemoteRoute(method: "DELETE", path: "/bluetooth") == nil)
    #expect(RemoteRoute(method: "GET", path: "/bluetooth/1") == nil)
    let body = "POST /bluetooth HTTP/1.1\r\nContent-Length: \(BluetoothResults.limit)\r\n\r\n"
    #expect(RemoteRequest.total(of: Data(body.utf8)) != nil)
    let long = "POST /bluetooth HTTP/1.1\r\nContent-Length: \(BluetoothResults.limit + 1)\r\n\r\n"
    #expect(RemoteRequest.read(Data(long.utf8)) == .bad)
}

/// The jobs as `kilo-bluetooth` writes them (`json.dumps(..., sort_keys=True)`).
@Test func theJobsKiloBluetoothWritesAreValid() throws {
    #expect(try job(#"{"id": "\#(id)", "op": "scan", "seconds": 8, "until": \#(until)}"#).valid)
    #expect(try job(#"{"devices": ["\#(band)"], "id": "\#(id)", "op": "battery", "until": \#(until)}"#).valid)
}

@Test func eachBluetoothOpCarriesOnlyItsOwn() {
    let scan = BluetoothJob(id: id, op: .scan, until: until, seconds: 8)
    #expect(scan.valid)
    var bad = scan; bad.seconds = nil
    #expect(!bad.valid)
    bad = scan; bad.seconds = 21
    #expect(!bad.valid)
    bad = scan; bad.seconds = 1
    #expect(!bad.valid)
    bad = scan; bad.devices = [band]
    #expect(!bad.valid)
    let battery = BluetoothJob(id: id, op: .battery, until: until, devices: [band])
    #expect(battery.valid)
    bad = battery; bad.devices = [band, band]
    #expect(!bad.valid)
    bad = battery; bad.devices = []
    #expect(!bad.valid)
    bad = battery; bad.devices = ["AA:BB:CC:DD:EE:FF"]  // An id the phone made, never an address.
    #expect(!bad.valid)
    bad = battery; bad.devices = (0...BluetoothRadio.batteryMost).map { _ in UUID().uuidString }
    #expect(!bad.valid)
    bad = battery; bad.seconds = 8
    #expect(!bad.valid)
    bad = BluetoothJob(id: "not a uuid", op: .scan, until: until, seconds: 8)
    #expect(!bad.valid)
    bad = BluetoothJob(id: id, op: .scan, until: 12, seconds: 8)
    #expect(!bad.valid)
}

@Test func aBluetoothAnswerIsChecked() {
    let device = BluetoothDevice(id: band, name: "test: 手環", rssi: -52, battery: 64)
    #expect(BluetoothResults(done: [BluetoothDone(job: id, ok: true, devices: [device])]).valid)
    #expect(BluetoothResults(done: [BluetoothDone(job: id, ok: false, error: .off)]).valid)
    #expect(!BluetoothResults(done: []).valid)
    #expect(!BluetoothDone(job: id, ok: true, error: .off).valid)
    #expect(!BluetoothDone(job: id, ok: false).valid)
    var odd = device; odd.battery = 101
    #expect(!BluetoothDone(job: id, ok: true, devices: [odd]).valid)
    odd = device; odd.id = "AA:BB"
    #expect(!BluetoothDone(job: id, ok: true, devices: [odd]).valid)
    let many = (0...BluetoothRadio.most).map { _ in BluetoothDevice(id: UUID().uuidString) }
    #expect(!BluetoothDone(job: id, ok: true, devices: many).valid)
    let text = String(decoding: try! JSONEncoder().encode(BluetoothDone(job: id, ok: false, error: .noBattery)), as: UTF8.self)
    #expect(text.contains("\"no_battery\""))
}
