//
//  Acceleration3DView.swift
//  ArduinoGUI
//
//  Created by Ashwin Paudel on 2026-05-06.
//

import SwiftUI
import SceneKit

#if os(macOS)
import AppKit
typealias PlatformColor = NSColor
#else
import UIKit
typealias PlatformColor = UIColor
#endif

struct Acceleration3DView: View {
    let data: [AccelerometerData]
    let axisSelection: AccelerationAxisSelection

    var body: some View {
        AccelerationSceneView(data: data, axisSelection: axisSelection)
            .frame(height: 320)
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

#if os(macOS)
struct AccelerationSceneView: NSViewRepresentable {
    let data: [AccelerometerData]
    let axisSelection: AccelerationAxisSelection

    func makeNSView(context: Context) -> SCNView {
        makeSceneView()
    }

    func updateNSView(_ view: SCNView, context: Context) {
        updateScene(in: view, data: data, axisSelection: axisSelection)
    }
}
#else
struct AccelerationSceneView: UIViewRepresentable {
    let data: [AccelerometerData]
    let axisSelection: AccelerationAxisSelection

    func makeUIView(context: Context) -> SCNView {
        makeSceneView()
    }

    func updateUIView(_ view: SCNView, context: Context) {
        updateScene(in: view, data: data, axisSelection: axisSelection)
    }
}
#endif

private func makeSceneView() -> SCNView {
    let view = SCNView()
    let scene = SCNScene()
    view.scene = scene
    view.allowsCameraControl = true
    view.autoenablesDefaultLighting = true
    view.backgroundColor = .clear

    let cameraNode = SCNNode()
    cameraNode.name = "camera"
    cameraNode.camera = SCNCamera()
    cameraNode.camera?.fieldOfView = 45
    cameraNode.position = SCNVector3(4.5, 3.2, 6.0)
    cameraNode.look(at: SCNVector3Zero)
    scene.rootNode.addChildNode(cameraNode)
    view.pointOfView = cameraNode

    let lightNode = SCNNode()
    lightNode.name = "static"
    lightNode.light = SCNLight()
    lightNode.light?.type = .omni
    lightNode.light?.intensity = 650
    lightNode.position = SCNVector3(2.0, 4.0, 5.0)
    scene.rootNode.addChildNode(lightNode)

    addStaticAxes(to: scene)
    return view
}

private func updateScene(
    in view: SCNView,
    data: [AccelerometerData],
    axisSelection: AccelerationAxisSelection
) {
    guard let scene = view.scene else { return }

    scene.rootNode.childNodes
        .filter { $0.name == "dynamic" }
        .forEach { $0.removeFromParentNode() }

    let points = scenePoints(for: data, axisSelection: axisSelection)
    guard !points.isEmpty else { return }

    let color = color(for: axisSelection)
    let pathNode = polylineNode(points: points, color: color)
    pathNode.name = "dynamic"
    scene.rootNode.addChildNode(pathNode)

    if let latestPoint = points.last {
        let marker = SCNNode(geometry: SCNSphere(radius: 0.06))
        marker.name = "dynamic"
        marker.position = latestPoint
        marker.geometry?.firstMaterial = material(color)
        scene.rootNode.addChildNode(marker)
    }
}

private func addStaticAxes(to scene: SCNScene) {
    let axisLength: Float = 2.6
    let xAxis = lineNode(
        from: SCNVector3(-axisLength, 0, 0),
        to: SCNVector3(axisLength, 0, 0),
        color: .systemRed
    )
    let yAxis = lineNode(
        from: SCNVector3(0, -axisLength, 0),
        to: SCNVector3(0, axisLength, 0),
        color: .systemGreen
    )
    let zAxis = lineNode(
        from: SCNVector3(0, 0, -axisLength),
        to: SCNVector3(0, 0, axisLength),
        color: .systemBlue
    )

    [xAxis, yAxis, zAxis].forEach {
        $0.name = "static"
        scene.rootNode.addChildNode($0)
    }

    for step in -2...2 {
        let offset = Float(step)
        let xGrid = lineNode(
            from: SCNVector3(-axisLength, 0, offset),
            to: SCNVector3(axisLength, 0, offset),
            color: gridLineColor()
        )
        let zGrid = lineNode(
            from: SCNVector3(offset, 0, -axisLength),
            to: SCNVector3(offset, 0, axisLength),
            color: gridLineColor()
        )
        xGrid.name = "static"
        zGrid.name = "static"
        scene.rootNode.addChildNode(xGrid)
        scene.rootNode.addChildNode(zGrid)
    }
}

private func scenePoints(
    for data: [AccelerometerData],
    axisSelection: AccelerationAxisSelection
) -> [SCNVector3] {
    guard let firstTime = data.first?.time,
          let lastTime = data.last?.time else {
        return []
    }

    let duration = max(lastTime - firstTime, 1.0)
    let yOffset = axisSelection == .all ? -1.0 : 0.0

    return data.map { dataPoint in
        let normalizedTime = ((dataPoint.time - firstTime) / duration) * 5.2 - 2.6
        return SCNVector3(
            Float(normalizedTime),
            Float(value(for: dataPoint, axisSelection: axisSelection) + yOffset) * 1.2,
            0
        )
    }
}

private func value(
    for dataPoint: AccelerometerData,
    axisSelection: AccelerationAxisSelection
) -> Double {
    switch axisSelection {
    case .all:
        dataPoint.magnitude
    case .x:
        dataPoint.ax
    case .y:
        dataPoint.ay
    case .z:
        dataPoint.az
    }
}

private func color(for axisSelection: AccelerationAxisSelection) -> PlatformColor {
    switch axisSelection {
    case .all:
        .systemPurple
    case .x:
        .systemRed
    case .y:
        .systemGreen
    case .z:
        .systemBlue
    }
}

private func gridLineColor() -> PlatformColor {
    #if os(macOS)
    .separatorColor
    #else
    .separator
    #endif
}

private func polylineNode(points: [SCNVector3], color: PlatformColor) -> SCNNode {
    guard points.count > 1 else {
        return SCNNode()
    }

    var indices: [UInt32] = []
    for index in 0..<(points.count - 1) {
        indices.append(UInt32(index))
        indices.append(UInt32(index + 1))
    }

    let source = SCNGeometrySource(vertices: points)
    let element = SCNGeometryElement(indices: indices, primitiveType: .line)
    let geometry = SCNGeometry(sources: [source], elements: [element])
    geometry.firstMaterial = material(color)
    return SCNNode(geometry: geometry)
}

private func lineNode(from start: SCNVector3, to end: SCNVector3, color: PlatformColor) -> SCNNode {
    let source = SCNGeometrySource(vertices: [start, end])
    let element = SCNGeometryElement(indices: [UInt32(0), UInt32(1)], primitiveType: .line)
    let geometry = SCNGeometry(sources: [source], elements: [element])
    geometry.firstMaterial = material(color)
    return SCNNode(geometry: geometry)
}

private func material(_ color: PlatformColor) -> SCNMaterial {
    let material = SCNMaterial()
    material.diffuse.contents = color
    material.emission.contents = color.withAlphaComponent(0.25)
    material.isDoubleSided = true
    return material
}
