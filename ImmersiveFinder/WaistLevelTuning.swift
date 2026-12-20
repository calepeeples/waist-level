import Foundation

/// Edit these defaults in Xcode, then rebuild. Values are clamped at their consumers.
/// Geometry measured from Finder.usdz is deliberately kept in FinderScene/FoldRegions.
enum WaistLevelTuning {
    static func clamp(_ value: Double, _ range: ClosedRange<Double>) -> Double {
        value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : range.lowerBound
    }
    enum Motion {
        static let limitRadians = clamp(0.105, 0.001...0.5) // about 6 degrees; 0.001...0.5
        static let sensitivity = clamp(0.22, 0...2)
        static let smoothing = clamp(1.0, 0.01...1) // 1 = original immediate response
        static let updatesPerSecond = clamp(30, 1...60)
    }
    enum Lighting {
        static let sampleInterval = clamp(0.5, 0.1...10) // seconds
        static let smoothing = clamp(0.18, 0.01...1)
        static let brightnessMinimum = clamp(0.86, 0.1...1)
        static let brightnessMaximum = clamp(1.14, 1...3)
        static let warmthLimit = clamp(0.10, 0...1)
        static let ambientIntensity = clamp(650, 0...3000)
        static let keyIntensity = clamp(650, 0...3000)
        static let staleSeconds = clamp(2, 0.2...30)
        static let sampleGrid = Int(clamp(16, 2...64))
        static let brightnessResponse = clamp(0.3, 0...2)
        static let warmthResponse = clamp(0.25, 0...2)
    }
    enum Sheen {
        static let opacity = clamp(0.075, 0...0.2) // broad reflection peak alpha, 0...0.2
        static let width = clamp(1, 0.1...3) // relative gradient width; 1 is original
        static let motion = clamp(0.18, 0...0.4) // maximum texture-coordinate shift
        static let streakOpacity = clamp(0.055, 0...0.15) // narrow specular peak alpha
        static let edgeOpacity = clamp(0.10, 0...0.2) // simulated Fresnel rim peak alpha
        static let edgeWidth = clamp(0.16, 0.02...0.4) // fraction of image width at each edge
        static func offset(tilt: Double, reduceMotion: Bool) -> Double {
            guard !reduceMotion, tilt.isFinite else { return 0 }
            return clamp(tilt / Motion.limitRadians, -1...1) * motion
        }
    }
    enum Vignette {
        static let opacity = clamp(0.20, 0...0.6) // maximum darkening at corners; 0 disables
        static let start = clamp(0.5, 0...0.95) // clear central radius, normalized to corner
        static func alpha(radius: Double) -> Double {
            let t = clamp((radius - start) / (1 - start), 0...1)
            return opacity * t * t * (3 - 2 * t)
        }
    }
    enum Model {
        static let framingScale = clamp(1, 0.5...2) // larger zooms out
    }
    enum Materials {
        // Experimental Blender procedural bake. Set false and rebuild to use the untouched original USDZ.
        static let experimentalBakeEnabled = true
        static let experimentalBakeStrength = bakeStrength(1) // 0...1; affects only the baked maps
        static func bakeStrength(_ value: Double) -> Double { clamp(value, 0...1) }
        static func modelName(baked: Bool) -> String { baked ? "Finder" : "Finder-original-backup" }
        static func bakedMap(for node: String) -> String? {
            switch node {
            case "Cube_002": return "000_Camer_Base_normal"
            case "Cube_006": return "001_Finder_Metal_Rim_normal"
            case "Hood_tapered_walls_mesh_001": return "002_Recessed_hood_walls_normal"
            default: return nil
            }
        }
        enum Kind { case leather, steel, original }
        static func kind(for name: String) -> Kind {
            switch name {
            case "FabricLeatherCowhide001_2K": return .leather
            case "Poliigon_MetalSteelBrushed_7174_2K": return .steel
            default: return .original
            }
        }
        static let leatherUVScale = clamp(3.2, 0.1...20) // Blender mapping scale
        static let leatherNormalStrength = clamp(1, 0...2) // Blender normal map node: 1
        static let steelNormalStrength = clamp(0, 0...2) // image normal disconnected in source; optional approximation
        static let leatherRoughnessIntensity = clamp(1, 0...2)
        static let steelRoughnessIntensity = clamp(1, 0...2)
    }
    enum Preview {
        // EXIF orientation: 1 up, 2 up mirrored, 3 down, 4 down mirrored,
        // 5 left mirrored (original), 6 right, 7 right mirrored, 8 left.
        static let orientation = Int(clamp(5, 1...8))
        static let cropZoom = clamp(1, 1...4) // centered additional crop
        static let framesPerSecond = clamp(15, 1...30)
    }
    enum Shutter {
        static let hitSize = clamp(44, 44...120) // points, minimum accessible target
        // Offsets are screen points from the projected calibrated button center.
        static let offsetX = clamp(0, -100...100)
        static let offsetY = clamp(0, -100...100)
    }
}
