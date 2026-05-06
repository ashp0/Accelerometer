//
//  PacketParser.swift
//  ArduinoGUI
//
//  Created by Ashwin Paudel on 2026-05-06.
//

import Foundation

struct AccelerometerData: Identifiable {
    let id = UUID()
    let time: Double
    let ax: Double
    let ay: Double
    let az: Double

    var magnitude: Double {
        sqrt(ax * ax + ay * ay + az * az)
    }

    var axisSamples: [AccelerationAxisSample] {
        [
            .init(packetID: id, time: time, axis: "All", value: magnitude),
            .init(packetID: id, time: time, axis: "X", value: ax),
            .init(packetID: id, time: time, axis: "Y", value: ay),
            .init(packetID: id, time: time, axis: "Z", value: az)
        ]
    }
}

struct AccelerationAxisSample: Identifiable {
    let id: String
    let time: Double
    let axis: String
    let value: Double

    init(packetID: UUID, time: Double, axis: String, value: Double) {
        self.id = "\(packetID)-\(axis)"
        self.time = time
        self.axis = axis
        self.value = value
    }
}

struct ArduinoDiscoveryInfo {
    let ip: String
    let port: String
}

enum ArduinoPacketParser {
    static func isAckMessage(_ string: String) -> Bool {
        string
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .hasPrefix("acknowledged")
    }

    static func isSubscribeControlMessage(_ string: String) -> Bool {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed == "listen" ||
               trimmed == "subscribe" ||
               trimmed.hasPrefix("listen:") ||
               trimmed.hasPrefix("subscribe:")
    }

    static func isControlMessage(_ string: String) -> Bool {
        isSubscribeControlMessage(string) || isAckMessage(string)
    }

    static func parse(string: String) -> AccelerometerData? {
        let arguments = string.split(separator: ",")
        var time: Double?
        var ax: Double?
        var ay: Double?
        var az: Double?
        for argument in arguments {
            let parts = argument.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let key = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let value = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            switch key {
            case "t", "time":
                time = Double(value)
            case "ax":
                ax = Double(value)
            case "ay":
                ay = Double(value)
            case "az":
                az = Double(value)
            default:
                break
            }
        }
        guard let time, let ax, let ay, let az else {
            return nil
        }
        return .init(time: time, ax: ax, ay: ay, az: az)
    }

    static func parseDiscovery(string: String) -> ArduinoDiscoveryInfo? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("arduino:") else { return nil }

        let arguments = trimmed.split(separator: ",")
        var ip: String?
        var port: String?

        for argument in arguments {
            let parts = argument.split(separator: ":", maxSplits: 2)
            guard parts.count >= 2 else { continue }
            let key = parts[parts.count - 2].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = parts[parts.count - 1].trimmingCharacters(in: .whitespacesAndNewlines)
            switch key {
            case "ip":
                ip = value
            case "port":
                port = value
            default:
                break
            }
        }

        guard let ip, !ip.isEmpty else { return nil }
        return ArduinoDiscoveryInfo(ip: ip, port: port ?? "12345")
    }
}
