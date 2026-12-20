import SwiftUI
import SceneKit
import CoreMotion

/// The USDZ and camera image share one rotating coordinate system.
struct FinderSceneView: UIViewRepresentable {
    let camera: CameraModel?
    let enabled: Bool
    let reduceMotion: Bool
    let mockTilt: Bool
    let capture: () -> Void
    func makeUIView(context: Context) -> Finder3DView {
        Finder3DView(camera: camera, mockTilt: mockTilt, capture: capture)
    }
    func updateUIView(_ view: Finder3DView, context: Context) {
        view.shutter.isEnabled = enabled
        view.setMotionEnabled(!reduceMotion && camera != nil && enabled, reduceMotion: reduceMotion)
    }
    static func dismantleUIView(_ view: Finder3DView, coordinator: ()) { view.stop() }
}

final class Finder3DView: UIView {
    private let sceneView = SCNView()
    private let scene = SCNScene()
    private let rig = SCNNode()
    private let motion = CMMotionManager()
    private let material = SCNMaterial()
    private let highlightMaterial = SCNMaterial()
    private let ambientLight = SCNLight()
    private let keyLight = SCNLight()
    private var lighting = EnvironmentLighting()
    private var lastLightingCueTime: CFTimeInterval?
    private var initialGravity: CMAcceleration?
    private var ticker: CADisplayLink?
    private var capture: () -> Void
    let shutter = UIButton(type: .custom)
    private weak var cameraModel: CameraModel?
    private let shutterPoint = SCNNode()

    init(camera: CameraModel?, mockTilt: Bool, capture: @escaping () -> Void) {
        self.cameraModel = camera; self.capture = capture
        super.init(frame: .zero)
        backgroundColor = .clear
        sceneView.backgroundColor = .clear
        sceneView.scene = scene
        sceneView.isPlaying = true
        sceneView.antialiasingMode = .multisampling4X
        addSubview(sceneView)
        scene.rootNode.addChildNode(rig)
        let baked = WaistLevelTuning.Materials.experimentalBakeEnabled
        let modelName = WaistLevelTuning.Materials.modelName(baked: baked)
        if let url = Bundle.main.url(forResource: modelName, withExtension: "usdz", subdirectory: "FinderAssets"),
           let imported = try? SCNScene(url: url), let root = imported.rootNode.childNode(withName: "root", recursively: false) {
            root.removeFromParentNode(); rig.addChildNode(root)
            if baked { root.childNode(withName: "Focusing_screen", recursively: true)?.removeFromParentNode() }
            root.enumerateChildNodes { node, _ in
                guard let sourceGeometry = node.geometry, let geometry = sourceGeometry.copy() as? SCNGeometry else { return }
                node.geometry = geometry
                geometry.materials = geometry.materials.map { $0.copy() as! SCNMaterial }
                for material in geometry.materials {
                    // Keep imported UVMap channels; the baked normal below uses BakeUV channel 0.
                    // The USD height maps use a different scale and displace the
                    // meshes across the preview and shutter; keep geometry fixed.
                    material.displacement.intensity = 0
                    material.isDoubleSided = false
                    switch WaistLevelTuning.Materials.kind(for: material.name ?? "") {
                    case .leather:
                        // USD exports gloss as roughness without Blender's invert node.
                        if let url = Bundle.main.url(forResource: "LeatherRoughness", withExtension: "png", subdirectory: "FinderAssets/MaterialTextures") {
                            material.roughness.contents = url
                        }
                        material.roughness.intensity = WaistLevelTuning.Materials.leatherRoughnessIntensity
                        material.normal.intensity = WaistLevelTuning.Materials.leatherNormalStrength
                        let scale = Float(WaistLevelTuning.Materials.leatherUVScale)
                        for property in [material.diffuse, material.metalness, material.roughness, material.normal] {
                            property.contentsTransform = SCNMatrix4MakeScale(scale, scale, 1)
                            property.wrapS = .repeat; property.wrapT = .repeat
                        }
                    case .steel:
                        // Optional approximation: the source steel normal image is
                        // disconnected; Blender instead uses procedural bump.
                        if let url = Bundle.main.url(forResource: "SteelNormal", withExtension: "png", subdirectory: "FinderAssets/MaterialTextures") {
                            material.normal.contents = url
                            material.normal.intensity = WaistLevelTuning.Materials.steelNormalStrength
                        }
                        material.roughness.intensity = WaistLevelTuning.Materials.steelRoughnessIntensity
                    case .original: break
                    }
                    if baked, let name = node.name, let map = WaistLevelTuning.Materials.bakedMap(for: name),
                       let url = Bundle.main.url(forResource: map, withExtension: "png", subdirectory: "FinderAssets/MaterialTextures") {
                        material.normal.contents = url
                        material.normal.mappingChannel = 0
                        material.normal.contentsTransform = SCNMatrix4Identity
                        material.normal.wrapS = .clamp; material.normal.wrapT = .clamp
                        material.normal.intensity = WaistLevelTuning.Materials.experimentalBakeStrength
                    }
                }
            }
            // Opening measured in the USD's Z-up coordinates. Slightly above base, beneath hood walls.
            let screen = SCNPlane(width: 2.6901431, height: 2.15)
            material.lightingModel = .constant
            material.isDoubleSided = true
            material.diffuse.contents = Self.mockImage(isMock: camera == nil)
            screen.materials = [material]
            let plane = SCNNode(geometry: screen)
            plane.position = SCNVector3(-0.44063925, 0, 0.151)
            root.addChildNode(plane)
            // A translucent painted sheen, not an environmental reflection.
            let highlight = SCNPlane(width: 2.6901431, height: 2.15)
            highlightMaterial.lightingModel = .constant
            highlightMaterial.isDoubleSided = true
            highlightMaterial.diffuse.contents = Self.highlightImage()
            highlightMaterial.writesToDepthBuffer = false
            highlight.materials = [highlightMaterial]
            let sheen = SCNNode(geometry: highlight)
            sheen.position = SCNVector3(-0.44063925, 0, 0.153)
            sheen.renderingOrder = 2
            root.addChildNode(sheen)
            // A separate stationary edge tint suggests grazing-angle reflectance;
            // it is painted, not a physically computed Fresnel term.
            let rim = SCNPlane(width: 2.6901431, height: 2.15)
            let rimMaterial = SCNMaterial()
            rimMaterial.lightingModel = .constant
            rimMaterial.isDoubleSided = true
            rimMaterial.diffuse.contents = Self.edgeImage()
            rimMaterial.writesToDepthBuffer = false
            rim.materials = [rimMaterial]
            let rimNode = SCNNode(geometry: rim)
            rimNode.position = SCNVector3(-0.44063925, 0, 0.154)
            rimNode.renderingOrder = 3
            root.addChildNode(rimNode)
            // Viewfinder-only darkening shares the opening and model motion; no UIKit hit target.
            let vignette = SCNPlane(width: 2.6901431, height: 2.15)
            let vignetteMaterial = SCNMaterial()
            vignetteMaterial.lightingModel = .constant
            vignetteMaterial.isDoubleSided = true
            vignetteMaterial.diffuse.contents = Self.vignetteImage()
            vignetteMaterial.writesToDepthBuffer = false
            vignette.materials = [vignetteMaterial]
            let vignetteNode = SCNNode(geometry: vignette)
            vignetteNode.position = SCNVector3(-0.44063925, 0, 0.155)
            vignetteNode.renderingOrder = 4
            root.addChildNode(vignetteNode)
            shutterPoint.position = SCNVector3(2.118597, -1.123732, 0.081)
            root.addChildNode(shutterPoint)
        }
        let cameraNode = SCNNode(); cameraNode.camera = SCNCamera()
        cameraNode.camera?.usesOrthographicProjection = true
        // SceneKit orthographicScale is vertical half-height for this frame.
        cameraNode.camera?.orthographicScale = 5.15 / (1878.0 / 1335.0) / 2 * WaistLevelTuning.Model.framingScale
        cameraNode.position = SCNVector3(0, 0, 10)
        scene.rootNode.addChildNode(cameraNode); sceneView.pointOfView = cameraNode
        let ambient = SCNNode(); ambient.light = ambientLight; ambientLight.type = .ambient
        scene.rootNode.addChildNode(ambient)
        let light = SCNNode(); light.light = keyLight; keyLight.type = .directional
        light.eulerAngles = SCNVector3(-0.4, -0.45, 0)
        scene.rootNode.addChildNode(light)
        applyLighting(nil)
        shutter.accessibilityLabel = "Take photo"
        shutter.addTarget(self, action: #selector(takePhoto), for: .touchUpInside)
        addSubview(shutter)
        if mockTilt { rig.eulerAngles = SCNVector3(0.11, -0.14, 0) }
        camera?.frameHandler = { [weak self] image in self?.material.diffuse.contents = image }
        camera?.lightingHandler = { [weak self] cue in self?.applyLighting(cue) }
        #if DEBUG
        if camera == nil && ProcessInfo.processInfo.arguments.contains("--mock-light") {
            for _ in 0..<20 { applyLighting(.init(brightness: 1.14, warmth: 0.10)) }
        }
        #endif
        ticker = CADisplayLink(target: self, selector: #selector(updateShutter))
        ticker?.add(to: .main, forMode: .common)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layoutSubviews() { super.layoutSubviews(); sceneView.frame = bounds; updateShutter() }
    @objc private func takePhoto() { capture() }
    @objc private func updateShutter() {
        if let last = lastLightingCueTime, CACurrentMediaTime() - last > WaistLevelTuning.Lighting.staleSeconds {
            applyLighting(nil)
        }
        let p = sceneView.projectPoint(shutterPoint.presentation.worldPosition)
        let size = WaistLevelTuning.Shutter.hitSize
        shutter.frame = CGRect(x: Double(p.x) + WaistLevelTuning.Shutter.offsetX - size / 2, y: Double(p.y) + WaistLevelTuning.Shutter.offsetY - size / 2, width: size, height: size)
    }
    func setMotionEnabled(_ enabled: Bool, reduceMotion: Bool) {
        guard enabled else {
            if motion.isDeviceMotionActive { motion.stopDeviceMotionUpdates(); initialGravity = nil; rig.eulerAngles = SCNVector3Zero }
            updateReflection(reduceMotion: reduceMotion)
            return
        }
        guard !motion.isDeviceMotionActive, motion.isDeviceMotionAvailable else { return }
        motion.deviceMotionUpdateInterval = 1.0 / WaistLevelTuning.Motion.updatesPerSecond
        motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let self, let g = data?.gravity else { return }
            guard let base = self.initialGravity else { self.initialGravity = g; return }
            let limit = WaistLevelTuning.Motion.limitRadians
            let clamp: (Double) -> Float = { Float(WaistLevelTuning.clamp($0 * WaistLevelTuning.Motion.sensitivity, -limit...limit)) }
            let alpha = Float(WaistLevelTuning.Motion.smoothing)
            let current = self.rig.eulerAngles
            self.rig.eulerAngles = SCNVector3(current.x + (clamp(g.y - base.y) - current.x) * alpha, current.y + (clamp(base.x - g.x) - current.y) * alpha, 0)
            self.updateReflection(reduceMotion: false)
        }
    }
    private func updateReflection(reduceMotion: Bool) {
        let shift = WaistLevelTuning.Sheen.offset(tilt: Double(rig.eulerAngles.y), reduceMotion: reduceMotion)
        highlightMaterial.diffuse.contentsTransform = SCNMatrix4MakeTranslation(Float(shift), 0, 0)
    }
    func stop() { motion.stopDeviceMotionUpdates(); ticker?.invalidate(); ticker = nil; cameraModel?.frameHandler = nil; cameraModel?.lightingHandler = nil }
    private func applyLighting(_ cue: EnvironmentLighting.Cue?) {
        lastLightingCueTime = cue == nil || cameraModel == nil ? nil : CACurrentMediaTime()
        lighting.update(cue)
        ambientLight.intensity = WaistLevelTuning.Lighting.ambientIntensity * lighting.brightness
        keyLight.intensity = WaistLevelTuning.Lighting.keyIntensity * lighting.brightness
        let w = lighting.warmth
        keyLight.color = UIColor(red: 1, green: 1 - abs(w) * 0.3, blue: 1 - max(0, w), alpha: 1)
        if w < 0 { keyLight.color = UIColor(red: 1 + w, green: 1 - abs(w) * 0.3, blue: 1, alpha: 1) }
    }
    private static func highlightImage() -> UIImage {
        let size = CGSize(width: 256, height: 256)
        return UIGraphicsImageRenderer(size: size).image { context in
            let colors = [UIColor.clear.cgColor, UIColor.white.withAlphaComponent(WaistLevelTuning.Sheen.opacity).cgColor, UIColor.clear.cgColor] as CFArray
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.5, 1])!
            context.cgContext.drawLinearGradient(gradient, start: CGPoint(x: 125 - 115 * WaistLevelTuning.Sheen.width, y: 128 - 128 * WaistLevelTuning.Sheen.width), end: CGPoint(x: 125 + 115 * WaistLevelTuning.Sheen.width, y: 128 + 128 * WaistLevelTuning.Sheen.width), options: [])
            let streakColors = [UIColor.clear.cgColor, UIColor.white.withAlphaComponent(WaistLevelTuning.Sheen.streakOpacity).cgColor, UIColor.clear.cgColor] as CFArray
            let streak = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: streakColors, locations: [0, 0.5, 1])!
            context.cgContext.drawLinearGradient(streak, start: CGPoint(x: 50, y: 0), end: CGPoint(x: 104, y: 100), options: [])
        }
    }
    private static func edgeImage() -> UIImage {
        let size = CGSize(width: 256, height: 256)
        return UIGraphicsImageRenderer(size: size).image { context in
            let edge = UIColor.white.withAlphaComponent(WaistLevelTuning.Sheen.edgeOpacity).cgColor
            let clear = UIColor.clear.cgColor
            let width = CGFloat(WaistLevelTuning.Sheen.edgeWidth)
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [edge, clear, clear, edge] as CFArray, locations: [0, width, 1 - width, 1])!
            context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: 0), options: [])
        }
    }
    private static func vignetteImage() -> UIImage {
        let size = CGSize(width: 540, height: 432)
        return UIGraphicsImageRenderer(size: size).image { context in
            let count = 33
            let locations = (0..<count).map { CGFloat($0) / CGFloat(count - 1) }
            let colors = locations.map { UIColor.black.withAlphaComponent(WaistLevelTuning.Vignette.alpha(radius: Double($0))).cgColor } as CFArray
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: locations)!
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = hypot(center.x, center.y)
            context.cgContext.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [.drawsAfterEndLocation])
        }
    }
    private static func mockImage(isMock: Bool) -> UIImage {
        let size = CGSize(width: 540, height: 432)
        return UIGraphicsImageRenderer(size: size).image { c in
            UIColor(red: 0.13, green: 0.23, blue: 0.28, alpha: 1).setFill(); c.fill(CGRect(origin: .zero, size: size))
            if isMock {
                UIColor.systemOrange.setFill(); c.fill(CGRect(x: 0, y: 0, width: 150, height: 130))
                UIColor.systemTeal.setFill(); c.fill(CGRect(x: 370, y: 285, width: 170, height: 147))
            }
            let text = isMock ? "MOCK • NO CAMERA\nTOP LEFT ↖" : "CAMERA UNAVAILABLE"
            text.draw(at: CGPoint(x: 175, y: 175), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 23), .foregroundColor: UIColor.white])
        }
    }
}
