import Foundation
import Testing
@testable import ZyxKit

private let id = "6F1C2A4B-1E2D-4C3B-9A8F-0123456789AB"
private let noon = 1_797_049_800.0
// Made-up: open sea east of Taiwan.
private let visit = Visit(id: id, arrival: noon, departure: noon + 3600, lat: 23.0, lon: 123.0, accuracy: 35)

@Test func visitRoutesTakeNoPath() {
    #expect(RemoteRoute(method: "POST", path: "/visits") == .visits)
    #expect(RemoteRoute(method: "GET", path: "/visits") == .visitState)
    #expect(RemoteRoute(method: "DELETE", path: "/visits") == nil)
    #expect(RemoteRoute(method: "GET", path: "/visits/today") == nil)
}

@Test func aVisitOfTheSystemsShapeIsValid() {
    #expect(VisitUpload(visits: [visit]).valid)
    var arriving = visit; arriving.departure = nil
    #expect(VisitUpload(visits: [arriving]).valid)
    var leaving = visit; leaving.arrival = nil
    #expect(VisitUpload(visits: [leaving]).valid)
    var neither = visit; neither.arrival = nil; neither.departure = nil
    #expect(!VisitUpload(visits: [neither]).valid)
    var backwards = visit; backwards.departure = noon - 1
    #expect(!VisitUpload(visits: [backwards]).valid)
    var off = visit; off.lat = 91
    #expect(!VisitUpload(visits: [off]).valid)
    var unknown = visit; unknown.accuracy = -1
    #expect(!VisitUpload(visits: [unknown]).valid)
    var named = visit; named.id = "../visits.jsonl"
    #expect(!VisitUpload(visits: [named]).valid)
    #expect(!VisitUpload(visits: []).valid)
    #expect(!VisitUpload(visits: Array(repeating: visit, count: VisitUpload.most + 1)).valid)
}

@Test func aFullVisitPageFitsARequest() throws {
    let long = Visit(id: id, arrival: noon + 0.123456789, departure: noon + 3600.123456789, lat: -23.123456789012345,
                     lon: -123.123456789012345, accuracy: 12345.678901234)
    #expect(try JSONEncoder().encode(VisitUpload(visits: Array(repeating: long, count: VisitUpload.most))).count < RemoteRequest.limit)
}

private let point = LocationPoint(at: noon + 600, lat: 23.004, lon: 123.004, accuracy: 65)

@Test func pointsTakeTheirOwnRoute() {
    #expect(RemoteRoute(method: "POST", path: "/visits/points") == .points)
    #expect(RemoteRoute(method: "GET", path: "/visits/points") == nil)
}

@Test func aPointOfTheSystemsShapeIsValid() {
    #expect(PointUpload(points: [point]).valid)
    var early = point; early.at = 0
    #expect(!PointUpload(points: [early]).valid)
    var off = point; off.lon = 181
    #expect(!PointUpload(points: [off]).valid)
    var unknown = point; unknown.accuracy = -1
    #expect(!PointUpload(points: [unknown]).valid)
    #expect(!PointUpload(points: []).valid)
    #expect(!PointUpload(points: Array(repeating: point, count: PointUpload.most + 1)).valid)
}

@Test func aFullPointPageFitsARequest() throws {
    let long = LocationPoint(at: noon + 0.123456789, lat: -23.123456789012345, lon: -123.123456789012345,
                             accuracy: 12345.678901234)
    #expect(try JSONEncoder().encode(PointUpload(points: Array(repeating: long, count: PointUpload.most))).count < RemoteRequest.limit)
}
