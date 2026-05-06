//
//  SimpleUDPClient.swift
//  ArduinoGUI
//
//  Created by Ashwin Paudel on 2026-05-06.
//

import Foundation
#if canImport(Darwin)
import Darwin
#endif

actor SimpleUDPClient {
    private var socketFD: Int32?
    private var boundPort: UInt16?
    private var receiveTask: Task<Void, Never>?

    private let messages: AsyncStream<String>
    private let continuation: AsyncStream<String>.Continuation

    init() {
        let (stream, continuation) = AsyncStream.makeStream(of: String.self)
        self.messages = stream
        self.continuation = continuation
    }

    func messageStream() -> AsyncStream<String> {
        messages
    }

    func startServer(on port: String) async throws {
        let targetPort = try portNumber(from: port)

        if socketFD != nil, boundPort == targetPort {
            return
        }

        stopListener()

        let socketFD = try Self.makeSocket(boundTo: targetPort)
        self.socketFD = socketFD
        self.boundPort = targetPort

        let continuation = continuation
        receiveTask = Task.detached(priority: .userInitiated) {
            Self.receiveLoop(socketFD: socketFD, continuation: continuation)
        }
    }

    func sendMessage(host: String, port: String, message: String) async throws {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty else {
            throw UDPClientError.invalidHost
        }

        let targetPort = try portNumber(from: port)

        guard let data = message.data(using: .utf8) else {
            throw UDPClientError.invalidMessage
        }

        if let socketFD {
            try Self.send(data, to: trimmedHost, port: targetPort, socketFD: socketFD)
        } else {
            let socketFD = try Self.makeSocket()
            defer { Darwin.close(socketFD) }
            try Self.send(data, to: trimmedHost, port: targetPort, socketFD: socketFD)
        }
    }

    func discoverArduino(on port: String, timeoutSeconds: Double = 5.0) async throws -> [String] {
        let targetPort = try portNumber(from: port)

        return try await Task.detached(priority: .userInitiated) {
            try Self.receiveDiscoveryAnnouncements(
                on: targetPort,
                timeoutSeconds: timeoutSeconds
            )
        }.value
    }

    func stop() {
        stopListener()
        continuation.finish()
    }

    func stopServer() {
        stopListener()
    }

    private func stopListener() {
        receiveTask?.cancel()
        receiveTask = nil

        if let socketFD {
            Darwin.close(socketFD)
        }

        socketFD = nil
        boundPort = nil
    }

    private func portNumber(from port: String) throws -> UInt16 {
        let trimmedPort = port.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let portNumber = UInt16(trimmedPort), portNumber > 0 else {
            throw UDPClientError.invalidPort(port)
        }

        return portNumber
    }

    private static func makeSocket(boundTo port: UInt16? = nil) throws -> Int32 {
#if canImport(Darwin)
        let socketFD = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard socketFD >= 0 else {
            throw UDPClientError.socketFailed("Could not open UDP socket: \(lastSocketError()).")
        }

        do {
            try configure(socketFD)

            if let port {
                try bind(socketFD, to: port)
            }

            return socketFD
        } catch {
            Darwin.close(socketFD)
            throw error
        }
#else
        throw UDPClientError.socketFailed("UDP sockets are not available on this platform.")
#endif
    }

    private static func configure(_ socketFD: Int32) throws {
#if canImport(Darwin)
        var enabled: Int32 = 1

        guard Darwin.setsockopt(
            socketFD,
            SOL_SOCKET,
            SO_REUSEADDR,
            &enabled,
            socklen_t(MemoryLayout<Int32>.size)
        ) == 0 else {
            throw UDPClientError.socketFailed("Could not reuse UDP address: \(lastSocketError()).")
        }

        #if os(macOS) || os(iOS) || os(tvOS) || os(watchOS)
        _ = Darwin.setsockopt(
            socketFD,
            SOL_SOCKET,
            SO_REUSEPORT,
            &enabled,
            socklen_t(MemoryLayout<Int32>.size)
        )
        #endif

        guard Darwin.setsockopt(
            socketFD,
            SOL_SOCKET,
            SO_BROADCAST,
            &enabled,
            socklen_t(MemoryLayout<Int32>.size)
        ) == 0 else {
            throw UDPClientError.broadcastFailed("Could not enable UDP broadcast: \(lastSocketError()).")
        }
#endif
    }

    private static func bind(_ socketFD: Int32, to port: UInt16) throws {
#if canImport(Darwin)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian
        address.sin_addr = in_addr(s_addr: INADDR_ANY.bigEndian)

        let didBind = withUnsafePointer(to: &address) { addressPointer in
            addressPointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockAddr in
                Darwin.bind(
                    socketFD,
                    sockAddr,
                    socklen_t(MemoryLayout<sockaddr_in>.size)
                )
            }
        }

        guard didBind == 0 else {
            throw UDPClientError.socketFailed("Could not listen on UDP \(port): \(lastSocketError()).")
        }
#endif
    }

    private static func send(_ data: Data, to host: String, port: UInt16, socketFD: Int32) throws {
#if canImport(Darwin)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian

        guard Darwin.inet_pton(AF_INET, host, &address.sin_addr) == 1 else {
            throw UDPClientError.invalidHost
        }

        let sentBytes: ssize_t = data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else {
                return -1
            }

            return withUnsafePointer(to: &address) { addressPointer in
                addressPointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockAddr in
                    Darwin.sendto(
                        socketFD,
                        baseAddress,
                        rawBuffer.count,
                        0,
                        sockAddr,
                        socklen_t(MemoryLayout<sockaddr_in>.size)
                    )
                }
            }
        }

        guard sentBytes == data.count else {
            throw UDPClientError.socketFailed("UDP send failed: \(lastSocketError()).")
        }
#else
        throw UDPClientError.socketFailed("UDP sockets are not available on this platform.")
#endif
    }

    private static func receiveLoop(
        socketFD: Int32,
        continuation: AsyncStream<String>.Continuation
    ) {
#if canImport(Darwin)
        while !Task.isCancelled {
            guard let message = receiveMessage(socketFD: socketFD) else {
                break
            }
            if message.isEmpty {
                continue
            }

            continuation.yield(message)
        }
#endif
    }

    private static func receiveDiscoveryAnnouncements(
        on port: UInt16,
        timeoutSeconds: Double
    ) throws -> [String] {
#if canImport(Darwin)
        let socketFD = try makeSocket(boundTo: port)
        defer { Darwin.close(socketFD) }

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        var responses: [String] = []

        while Date() < deadline {
            var readSet = fd_set()
            fdZero(&readSet)
            fdSet(socketFD, set: &readSet)

            let remainingSeconds = max(0.0, deadline.timeIntervalSinceNow)
            var timeout = timeval(
                tv_sec: Int(remainingSeconds),
                tv_usec: __darwin_suseconds_t((remainingSeconds.truncatingRemainder(dividingBy: 1.0)) * 1_000_000)
            )

            let ready = Darwin.select(socketFD + 1, &readSet, nil, nil, &timeout)
            if ready < 0 {
                throw UDPClientError.socketFailed("Discovery receive failed: \(lastSocketError()).")
            }
            if ready == 0 {
                break
            }

            guard let message = receiveMessage(socketFD: socketFD) else {
                break
            }
            if message.isEmpty {
                continue
            }

            responses.append(message)
            if message.lowercased().hasPrefix("arduino:") {
                return responses
            }
        }

        return responses
#else
        throw UDPClientError.socketFailed("UDP sockets are not available on this platform.")
#endif
    }

    private static func receiveMessage(socketFD: Int32) -> String? {
#if canImport(Darwin)
        var buffer = [UInt8](repeating: 0, count: 1024)
        let receivedBytes = Darwin.recv(socketFD, &buffer, buffer.count - 1, 0)

        guard receivedBytes > 0 else {
            if receivedBytes < 0, errno == EINTR {
                return ""
            }
            return nil
        }

        let message = String(
            decoding: buffer.prefix(receivedBytes),
            as: UTF8.self
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        return message.isEmpty ? nil : message
#else
        return nil
#endif
    }

    private static func fdZero(_ set: inout fd_set) {
        _ = withUnsafeMutableBytes(of: &set) { bytes in
            bytes.initializeMemory(as: UInt8.self, repeating: 0)
        }
    }

    private static func fdSet(_ fd: Int32, set: inout fd_set) {
        let bitsPerInt = Int32.bitWidth
        let intOffset = Int(fd) / bitsPerInt
        let bitOffset = Int(fd) % bitsPerInt

        withUnsafeMutablePointer(to: &set) { pointer in
            pointer.withMemoryRebound(to: Int32.self, capacity: MemoryLayout<fd_set>.size / MemoryLayout<Int32>.size) { intPointer in
                intPointer[intOffset] |= Int32(bitPattern: UInt32(1) << UInt32(bitOffset))
            }
        }
    }

    private static func lastSocketError() -> String {
#if canImport(Darwin)
        String(cString: Darwin.strerror(errno))
#else
        "Unknown socket error"
#endif
    }

    enum UDPClientError: LocalizedError {
        case invalidHost
        case invalidMessage
        case invalidPort(String)
        case broadcastFailed(String)
        case socketFailed(String)

        var errorDescription: String? {
            switch self {
            case .invalidHost:
                "Host must be an IPv4 address."
            case .invalidMessage:
                "Message could not be encoded as UTF-8."
            case .invalidPort(let port):
                "'\(port)' is not a valid UDP port."
            case .broadcastFailed(let reason):
                "Broadcast failed: \(reason)"
            case .socketFailed(let reason):
                reason
            }
        }
    }
}
