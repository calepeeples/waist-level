import Foundation

/// Artistic cues from an auto-exposed, auto-white-balanced preview, not physical measurements.
struct EnvironmentLighting {
    struct Cue { let brightness: Double; let warmth: Double }
    private(set) var brightness = 1.0
    private(set) var warmth = 0.0
    mutating func reset() { brightness = 1; warmth = 0 }
    mutating func update(_ cue: Cue?) {
        guard let cue, cue.brightness.isFinite, cue.warmth.isFinite else { reset(); return }
        let b = min(WaistLevelTuning.Lighting.brightnessMaximum, max(WaistLevelTuning.Lighting.brightnessMinimum, cue.brightness))
        let w = min(WaistLevelTuning.Lighting.warmthLimit, max(-WaistLevelTuning.Lighting.warmthLimit, cue.warmth))
        brightness += (b - brightness) * WaistLevelTuning.Lighting.smoothing
        warmth += (w - warmth) * WaistLevelTuning.Lighting.smoothing
    }
}
