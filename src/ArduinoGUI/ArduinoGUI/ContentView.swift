//
//  ContentView.swift
//  ArduinoGUI
//
//  Created by Ashwin Paudel on 2026-05-06.
//

import SwiftUI
import Charts

enum AccelerationDisplayMode: String, CaseIterable, Identifiable {
    case graph = "Graph"
    case threeD = "3D"

    var id: String { rawValue }
}

enum AccelerationAxisSelection: String, CaseIterable, Identifiable {
    case all = "All"
    case x = "X"
    case y = "Y"
    case z = "Z"

    var id: String { rawValue }

    var yAxisLabel: String {
        switch self {
        case .all:
            "Resultant (g)"
        case .x, .y, .z:
            "Acceleration (g)"
        }
    }

    var chartDomain: ClosedRange<Double> {
        switch self {
        case .all:
            0.0...3.0
        case .x, .y, .z:
            -2.0...2.0
        }
    }

    var foregroundStyleScale: KeyValuePairs<String, Color> {
        switch self {
        case .all:
            ["All": .purple]
        case .x:
            ["X": .red]
        case .y:
            ["Y": .green]
        case .z:
            ["Z": .blue]
        }
    }
}

struct ContentView: View {
    @State private var host = "255.255.255.255"
    @State private var port = "12345"
    @State private var message = "listen:12345"
    @State private var viewModel = ArduinoAccelerometerViewModel()
    @State private var displayMode: AccelerationDisplayMode = .graph
    @State private var axisSelection: AccelerationAxisSelection = .all

    var body: some View {
        Form {
            Section("Connection") {
                TextField("Arduino IP or Broadcast", text: $host)
                    .textContentType(.URL)

                if let discoveredHost = viewModel.discoveredHost {
                    Text("Discovered Arduino: \(discoveredHost):\(viewModel.discoveredPort ?? port)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                TextField("Port", text: $port)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif

                TextField("Message", text: $message)
            }

            Section {
                HStack {
                    Button(viewModel.isDiscovering ? "Discovering..." : "Discover IP") {
                        Task {
                            let resolvedPort = port.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? (viewModel.discoveredPort ?? "12345")
                                : port
                            await viewModel.discoverArduino(on: resolvedPort)
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(viewModel.isDiscovering)

                    Button("Send Data") {
                        Task {
                            await viewModel.sendMessage(
                                host: viewModel.resolveHost(from: host),
                                port: port,
                                message: message
                            )
                        }
                    }
                    .buttonStyle(.borderedProminent)

                    Button(viewModel.isServerRunning ? "Resubscribe" : "Start Server") {
                        Task {
                            let resolvedHost = viewModel.resolveHost(from: host)
                            let resolvedPort = port.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? (viewModel.discoveredPort ?? "12345")
                                : port
                            await viewModel.startServer(on: resolvedPort, subscribeHost: resolvedHost)
                        }
                    }
                    .buttonStyle(.borderedProminent)

                    if viewModel.isServerRunning {
                        Button("Stop Server", role: .destructive) {
                            viewModel.stopServer()
                        }
                    }
                }
            }

            Section("Status") {
                Text(viewModel.statusMessage)

                if let errorMessage = viewModel.errorMessage {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                }
            }

            Section("Acceleration") {
                VStack(alignment: .leading, spacing: 12) {
                    Picker("View", selection: $displayMode) {
                        ForEach(AccelerationDisplayMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    Picker("Axis", selection: $axisSelection) {
                        ForEach(AccelerationAxisSelection.allCases) { axis in
                            Text(axis.rawValue).tag(axis)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    switch displayMode {
                    case .graph:
                        accelerationChart
                    case .threeD:
                        Acceleration3DView(
                            data: viewModel.chartData,
                            axisSelection: axisSelection
                        )
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: viewModel.discoveredHost) { _, newHost in
            guard let newHost else { return }
            host = newHost
        }
        .onChange(of: viewModel.discoveredPort) { _, newPort in
            guard let newPort else { return }
            port = newPort
            message = "listen:\(newPort)"
        }
    }

    @ViewBuilder
    private var accelerationChart: some View {
        Chart {
            switch axisSelection {
            case .all:
                ForEach(viewModel.chartData) { dataPoint in
                    LineMark(
                        x: .value("Time", dataPoint.time),
                        y: .value("Resultant", dataPoint.magnitude),
                        series: .value("Axis", "All")
                    )
                    .foregroundStyle(by: .value("Axis", "All"))
                }
            case .x:
                ForEach(viewModel.chartData) { dataPoint in
                    LineMark(
                        x: .value("Time", dataPoint.time),
                        y: .value("Acceleration", dataPoint.ax),
                        series: .value("Axis", "X")
                    )
                    .foregroundStyle(by: .value("Axis", "X"))
                }
            case .y:
                ForEach(viewModel.chartData) { dataPoint in
                    LineMark(
                        x: .value("Time", dataPoint.time),
                        y: .value("Acceleration", dataPoint.ay),
                        series: .value("Axis", "Y")
                    )
                    .foregroundStyle(by: .value("Axis", "Y"))
                }
            case .z:
                ForEach(viewModel.chartData) { dataPoint in
                    LineMark(
                        x: .value("Time", dataPoint.time),
                        y: .value("Acceleration", dataPoint.az),
                        series: .value("Axis", "Z")
                    )
                    .foregroundStyle(by: .value("Axis", "Z"))
                }
            }
        }
        .chartForegroundStyleScale(axisSelection.foregroundStyleScale)
        .chartXScale(domain: chartTimeDomain)
        .chartXAxisLabel("Time (s)")
        .chartYAxisLabel(axisSelection.yAxisLabel)
        .chartYScale(domain: axisSelection.chartDomain)
        .frame(height: 300)
    }

    private var chartTimeDomain: ClosedRange<Double> {
        guard let firstTime = viewModel.chartData.first?.time,
              let lastTime = viewModel.chartData.last?.time else {
            return 0.0...10.0
        }

        guard firstTime < lastTime else {
            return max(0.0, lastTime - 1.0)...(lastTime + 1.0)
        }

        return firstTime...lastTime
    }
}

#Preview {
    ContentView()
}
