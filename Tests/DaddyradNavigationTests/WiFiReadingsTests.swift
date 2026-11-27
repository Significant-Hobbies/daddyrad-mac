import CoreWLAN
import XCTest
@testable import daddyrad

final class WiFiReadingsTests: XCTestCase {
    private struct Radio: WiFiRadio {
        let interfaceName: String? = "en1"
        var mode = CWInterfaceMode.station
        var power = true
        var signal = -60
        var noise = -93
        var rate = 390.0
        func powerOn() -> Bool { power }
        func interfaceMode() -> CWInterfaceMode { mode }
        func ssid() -> String? { nil }
        func rssiValue() -> Int { signal }
        func noiseMeasurement() -> Int { noise }
        func transmitRate() -> Double { rate }
        func security() -> CWSecurity { .wpa2Personal }
        func wlanChannel() -> CWChannel? { nil }
    }

    func testRestrictedNameKeepsRadioAndRouteIndependent() {
        let reading = WiFiReadings.read(route: "Ethernet", radio: Radio())
        XCTAssertEqual(reading.state, .connected)
        XCTAssertNil(reading.networkName)
        XCTAssertEqual(reading.path, "Ethernet")
        XCTAssertEqual(reading.signalToNoiseDB, 33)
        XCTAssertEqual(reading.transmitMbps, 390)
        XCTAssertEqual(reading.security, "WPA2 Personal")
    }

    func testCoreWLANUnavailableSentinelsStayMissing() {
        let reading = WiFiReadings.read(route: "Wi-Fi", radio: Radio(signal: 0, noise: 0, rate: 0))
        XCTAssertNil(reading.signalDBm)
        XCTAssertNil(reading.noiseDBm)
        XCTAssertNil(reading.signalToNoiseDB)
        XCTAssertNil(reading.transmitMbps)
    }

    func testUnavailableOrInactiveRadioDoesNotCarryStaleLinkMeasurements() {
        let cases: [(Radio?, WiFiReadings.State)] = [
            (nil, .unavailable), (Radio(power: false), .poweredOff),
            (Radio(mode: .none), .disconnected), (Radio(mode: .hostAP), .sharing)
        ]
        for (radio, state) in cases {
            let reading = WiFiReadings.read(route: "Ethernet", radio: radio)
            XCTAssertEqual(reading.state, state)
            XCTAssertEqual(reading.path, "Ethernet")
            XCTAssertNil(reading.signalDBm)
            XCTAssertNil(reading.transmitMbps)
        }
    }
}
