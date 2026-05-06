//
//  ArduinoAccelerometerViewModel.swift
//  ArduinoGUI
//
//  Created by Ashwin Paudel on 2026-05-06.
//

import Foundation
import Observation

@MainActor
@Observable
final class ArduinoAccelerometerViewModel {
    @ObservationIgnored
    private let client = SimpleUDPClient()

    var chartData: [AccelerometerData] = []
    var isServerRunning = false
    var statusMessage = "Ready"
    var errorMessage: String?
    var discoveredHost: String?
    var discoveredPort: String?
    var isDiscovering = false
    private var totalPacketsReceived = 0
    private var hasReceivedTelemetry = false
    private var currentSubscriptionHost = ""
    private var firstSubscribeSentAt: Date?
    private var subscriptionPort = "12345"

    var chartSamples: [AccelerationAxisSample] {
        chartData.flatMap(\.axisSamples)
    }

    @ObservationIgnored
    private var listenTask: Task<Void, Never>?
    @ObservationIgnored
    private var subscriptionTask: Task<Void, Never>?

    init() {
        listenTask = Task { [weak self, client] in
            let messages = await client.messageStream()

            for await message in messages {
                guard let self else { break }
                self.update(with: message)
            }
        }
    }

    func startServer(on port: String, subscribeHost host: String) async {
        errorMessage = nil
        statusMessage = "Starting server..."
        hasReceivedTelemetry = false
        let targetHost = resolveHost(from: host)
        let targetPort = effectivePort(from: port)
        currentSubscriptionHost = targetHost
        firstSubscribeSentAt = Date()
        subscriptionPort = targetPort

        do {
            try await client.startServer(on: targetPort)
            isServerRunning = true
            if isBroadcastHost(targetHost) {
                subscriptionTask?.cancel()
                subscriptionTask = nil
                statusMessage = "Listening on UDP port \(targetPort), waiting for Arduino IP..."
            } else {
                startSubscription(host: targetHost, port: targetPort)
                statusMessage = "Listening on UDP port \(targetPort), subscribing to \(targetHost)..."
            }
        } catch {
            isServerRunning = false
            errorMessage = error.localizedDescription
            statusMessage = "Server stopped"
        }
    }

    func stopServer() {
        subscriptionTask?.cancel()
        subscriptionTask = nil
        Task {
            await client.stopServer()
        }
        isServerRunning = false
        statusMessage = "Server stopped"
    }

    func sendMessage(host: String, port: String, message: String) async {
        errorMessage = nil
        statusMessage = "Sending..."
        let effectiveHost = resolveHost(from: host)

        do {
            try await client.sendMessage(host: effectiveHost, port: port, message: message)
            statusMessage = "Message sent to \(effectiveHost)"
        } catch {
            errorMessage = error.localizedDescription
            statusMessage = "Send failed"
        }
    }

    func resolveHost(from manualHost: String) -> String {
        let trimmed = manualHost.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && trimmed != "255.255.255.255" {
            return trimmed
        }
        if let discoveredHost, !discoveredHost.isEmpty {
            return discoveredHost
        }
        return trimmed.isEmpty ? "255.255.255.255" : trimmed
    }

    func discoverArduino(on port: String) async {
        errorMessage = nil
        if isServerRunning {
            statusMessage = "Server is already listening for Arduino announcements..."
            return
        }

        isDiscovering = true
        let targetPort = effectivePort(from: port)
        statusMessage = "Listening for Arduino on UDP \(targetPort)..."
        defer { isDiscovering = false }

        do {
            let responses = try await client.discoverArduino(on: targetPort)
            let discoveries = responses.compactMap {
                ArduinoPacketParser.parseDiscovery(string: $0)
            }

            if let discovery = discoveries.first {
                applyDiscovery(discovery)
            } else {
                statusMessage = "Discovery timed out"
                errorMessage = "No Arduino discovery response on UDP \(targetPort). Make sure the Arduino and iPhone are on the same Wi-Fi."
            }
        } catch {
            errorMessage = "Discovery failed: \(error.localizedDescription)"
            statusMessage = "Discovery failed"
        }
    }

    private func update(with data: String) {
        let trimmed = data.trimmingCharacters(in: .whitespacesAndNewlines)

        if ArduinoPacketParser.isAckMessage(trimmed) {
            errorMessage = nil
            if !hasReceivedTelemetry {
                statusMessage = "Subscription acknowledged, waiting for telemetry..."
            }
            return
        }

        if ArduinoPacketParser.isSubscribeControlMessage(trimmed) {
            // Ignore peer control traffic (e.g., other app instances broadcasting).
            return
        }

        if let discovery = ArduinoPacketParser.parseDiscovery(string: trimmed) {
            applyDiscovery(discovery)
            return
        }

        guard let parsedData = ArduinoPacketParser.parse(string: trimmed) else {
            // Keep running even if occasional noise/control packets are received.
            statusMessage = "Ignored non-telemetry packet"
            return
        }

        chartData.append(parsedData)
        hasReceivedTelemetry = true
        errorMessage = nil
        totalPacketsReceived += 1
        if chartData.count > 300 {
            chartData.removeFirst(chartData.count - 300)
        }
        statusMessage = "Received \(totalPacketsReceived) packet\(totalPacketsReceived == 1 ? "" : "s")"
    }

    private func startSubscription(host: String, port: String) {
        subscriptionTask?.cancel()
        subscriptionTask = Task { [weak self, client] in
            while !Task.isCancelled {
                let effectiveHost = host
                let effectivePort = port

                do {
                    try await self?.sendSubscriptionHandshake(with: client, host: effectiveHost, port: effectivePort)
                    self?.markLikelyBroadcastIssueIfNeeded()
                } catch {
                    self?.markSubscriptionError(error)
                }

                do {
                    let intervalSeconds: Double = (self?.hasReceivedTelemetry ?? false) ? 15 : 3
                    try await Task.sleep(for: .seconds(intervalSeconds))
                } catch {
                    break
                }
            }
        }
    }

    private func markSubscribedIfNeeded(host: String) {
        currentSubscriptionHost = host
        errorMessage = nil
        if !hasReceivedTelemetry {
            statusMessage = "Subscribed to Arduino at \(host)"
        }
    }

    private func applyDiscovery(_ discovery: ArduinoDiscoveryInfo) {
        discoveredHost = discovery.ip
        discoveredPort = discovery.port
        errorMessage = nil

        if isServerRunning &&
           (currentSubscriptionHost != discovery.ip || !hasReceivedTelemetry) {
            let targetPort = effectivePort(from: subscriptionPort)
            statusMessage = "Discovered Arduino at \(discovery.ip):\(discovery.port), subscribing..."
            startSubscription(host: discovery.ip, port: targetPort)
        } else if !hasReceivedTelemetry {
            statusMessage = "Discovered Arduino at \(discovery.ip):\(discovery.port)"
        }
    }

    private func markLikelyBroadcastIssueIfNeeded() {
        guard !hasReceivedTelemetry else { return }
        guard currentSubscriptionHost == "255.255.255.255" else { return }
        guard let firstSubscribeSentAt else { return }
        guard Date().timeIntervalSince(firstSubscribeSentAt) >= 8 else { return }

        errorMessage = "No telemetry yet. On iPhone, broadcast to 255.255.255.255 can fail. If discovery does not auto-fill Host, enter the Arduino IP directly."
    }

    private func markBroadcastIssue(_ error: Error) {
        // Non-fatal: many iOS Wi-Fi environments restrict UDP broadcast.
        if let clientError = error as? SimpleUDPClient.UDPClientError,
           case .broadcastFailed = clientError {
            if let discoveredHost, !discoveredHost.isEmpty {
                statusMessage = "Broadcast unavailable on this iPhone network. Using discovered Arduino at \(discoveredHost)."
            } else {
                errorMessage = "Broadcast is blocked on this network. Waiting for Arduino announcements..."
            }
            return
        }
        errorMessage = "Discovery warning: \(error.localizedDescription)"
    }

    private func markSubscriptionError(_ error: Error) {
        errorMessage = "Could not subscribe to Arduino: \(error.localizedDescription)"
    }

    private func sendSubscriptionHandshake(
        with client: SimpleUDPClient,
        host: String,
        port: String
    ) async throws {
        try await client.sendMessage(
            host: host,
            port: port,
            message: "subscribe:\(port)"
        )
        try await client.sendMessage(
            host: host,
            port: port,
            message: "listen:\(port)"
        )
        markSubscribedIfNeeded(host: host)
    }

    private func effectivePort(from manualPort: String) -> String {
        let trimmed = manualPort.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        if let discoveredPort, !discoveredPort.isEmpty {
            return discoveredPort
        }
        return "12345"
    }

    private func isBroadcastHost(_ host: String) -> Bool {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == "255.255.255.255"
    }
}
