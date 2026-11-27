import CoreWLAN
import Foundation
import Network

protocol WiFiRadio {
    var interfaceName: String? { get }
    func powerOn() -> Bool
    func interfaceMode() -> CWInterfaceMode
    func ssid() -> String?
    func rssiValue() -> Int
    func noiseMeasurement() -> Int
    func transmitRate() -> Double
    func security() -> CWSecurity
    func wlanChannel() -> CWChannel?
}

extension CWInterface: WiFiRadio {}

/// A point-in-time radio measurement and the independently observed system route.
struct WiFiReadings: Sendable {
    enum State: Sendable { case unavailable, poweredOff, disconnected, sharing, connected }

    let date: Date
    let path: String
    let state: State
    var networkName: String?
    var interfaceName: String?
    var signalDBm: Int?
    var noiseDBm: Int?
    var channel: Int?
    var band: String?
    var channelWidthMHz: Int?
    var transmitMbps: Double?
    var security: String?

    var signalToNoiseDB: Int? {
        guard let signalDBm, let noiseDBm else { return nil }
        return signalDBm - noiseDBm
    }

    static func samples() -> AsyncStream<WiFiReadings> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let monitor = NWPathMonitor()
            let queue = DispatchQueue(label: "daddyrad.wifi", qos: .utility)
            let refresh = DispatchSource.makeTimerSource(queue: queue)
            // Wait for the first path evaluation before reading the radio. Subsequent
            // path changes update immediately, even between five-second measurements.
            monitor.pathUpdateHandler = { path in
                continuation.yield(read(path))
                refresh.schedule(deadline: .now() + 5, repeating: 5, leeway: .milliseconds(300))
            }
            refresh.setEventHandler { continuation.yield(read(monitor.currentPath)) }
            refresh.resume()
            continuation.onTermination = { _ in
                queue.async {
                    monitor.pathUpdateHandler = nil
                    refresh.setEventHandler(handler: nil)
                    monitor.cancel()
                    refresh.cancel()
                }
            }
            monitor.start(queue: queue)
        }
    }

    private static func read(_ path: NWPath) -> WiFiReadings {
        read(route: routeDescription(path), radio: CWWiFiClient.shared().interface())
    }

    static func read(route: String, radio: WiFiRadio?) -> WiFiReadings {
        guard let radio else {
            return WiFiReadings(date: .now, path: route, state: .unavailable)
        }
        let state: State
        if !radio.powerOn() { state = .poweredOff }
        else {
            switch radio.interfaceMode() {
            case .station, .IBSS: state = .connected
            case .hostAP: state = .sharing
            case .none: state = .disconnected
            @unknown default: state = .unavailable
            }
        }
        var reading = WiFiReadings(date: .now, path: route, state: state, interfaceName: radio.interfaceName)
        guard state == .connected else { return reading }
        // SSID can be withheld independently of the association and signal data.
        reading.security = securityDescription(radio.security())
        reading.networkName = radio.ssid().flatMap { $0.isEmpty ? nil : $0 }
        let signal = radio.rssiValue(), noise = radio.noiseMeasurement(), rate = radio.transmitRate()
        reading.signalDBm = signal < 0 ? signal : nil
        reading.noiseDBm = noise < 0 ? noise : nil
        reading.transmitMbps = rate.isFinite && rate > 0 ? rate : nil
        if let channel = radio.wlanChannel(), channel.channelNumber > 0 {
            reading.channel = channel.channelNumber
            switch channel.channelBand {
            case .band2GHz: reading.band = "2.4 GHz"
            case .band5GHz: reading.band = "5 GHz"
            case .band6GHz: reading.band = "6 GHz"
            default: break
            }
            switch channel.channelWidth {
            case .width20MHz: reading.channelWidthMHz = 20
            case .width40MHz: reading.channelWidthMHz = 40
            case .width80MHz: reading.channelWidthMHz = 80
            case .width160MHz: reading.channelWidthMHz = 160
            default: break
            }
        }
        return reading
    }

    private static func securityDescription(_ security: CWSecurity) -> String? {
        switch security {
        case .none: "Open"
        case .WEP: "WEP"
        case .dynamicWEP: "Dynamic WEP"
        case .wpaPersonal: "WPA Personal"
        case .wpaPersonalMixed: "WPA/WPA2 Personal"
        case .wpa2Personal: "WPA2 Personal"
        case .wpa3Personal: "WPA3 Personal"
        case .personal: "Personal"
        case .wpaEnterprise: "WPA Enterprise"
        case .wpaEnterpriseMixed: "WPA/WPA2 Enterprise"
        case .wpa2Enterprise: "WPA2 Enterprise"
        case .wpa3Enterprise: "WPA3 Enterprise"
        case .enterprise: "Enterprise"
        case .wpa3Transition: "WPA2/WPA3 Personal"
        case .OWE: "Enhanced Open"
        case .oweTransition: "Enhanced Open transition"
        default: nil
        }
    }

    private static func routeDescription(_ path: NWPath) -> String {
        switch path.status {
        case .unsatisfied: return "Offline"
        case .requiresConnection: return "Connection required"
        case .satisfied:
            let types: [(NWInterface.InterfaceType, String)] = [
                (.wiredEthernet, "Ethernet"), (.wifi, "Wi-Fi"), (.cellular, "Cellular"),
                (.loopback, "Loopback"), (.other, "Other interface")
            ]
            let active = types.filter { path.usesInterfaceType($0.0) }.map(\.1)
            return active.isEmpty ? "Available" : active.joined(separator: " + ")
        @unknown default: return "Unavailable"
        }
    }
}
