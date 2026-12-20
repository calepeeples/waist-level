import SwiftUI

@main struct ImmersiveFinderApp: App {
    @StateObject private var camera = CameraModel()
    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--mock") { FinderMock() }
            else { FinderScreen(camera: camera) }
            #else
            FinderScreen(camera: camera)
            #endif
        }
    }
}

struct FinderScreen: View {
    @ObservedObject var camera: CameraModel
    @Environment(\.scenePhase) private var phase
    var body: some View {
        GeometryReader { geometry in
            if #available(iOS 27.1, *),
               let division = geometry.reservedRegions(kind: .division, layoutDirectionBehavior: .fixed).first,
               let sides = FoldRegions.split(bounds: CGRect(origin: .zero, size: geometry.size), division: division.frame) {
                // Previous demo defaults to the second region; which half faces upward requires hardware validation.
                ZStack(alignment: .topLeading) {
                    FinderComposition(camera: camera, ready: camera.ready, busy: camera.busy, message: camera.message, capture: camera.capture)
                    .frame(width: sides.1.width, height: sides.1.height)
                        .clipped().position(x: sides.1.midX, y: sides.1.midY)
                }
                .onAppear { camera.setAllowed(phase == .active) }
                .onDisappear { camera.setAllowed(false) }
                .onChange(of: phase) { _, value in camera.setAllowed(value == .active) }
            } else {
                VStack(spacing: 16) {
                    Image(systemName: "iphone").font(.largeTitle)
                    Text("Open and fold your phone").font(.title2.bold())
                    Text("The finder appears on the inner display when a supported fold is detected.")
                        .multilineTextAlignment(.center).foregroundStyle(.secondary)
                }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.background(Color(white: 0.035)).ignoresSafeArea().preferredColorScheme(.dark)
    }
}

struct FinderComposition: View {
    let camera: CameraModel?
    let ready: Bool
    let busy: Bool
    let message: String
    let capture: () -> Void
    var mockTilt = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        GeometryReader { geo in
            if let layout = FinderLayout(size: geo.size) {
                ZStack(alignment: .topLeading) {
                    FinderSceneView(camera: camera, enabled: ready && !busy, reduceMotion: reduceMotion, mockTilt: mockTilt, capture: capture)
                        .frame(width: layout.model.width, height: layout.model.height)
                        .position(x: layout.model.midX, y: layout.model.midY)
                    if !message.isEmpty {
                        Text(message).font(.caption).multilineTextAlignment(.center)
                            .padding(6).background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 5))
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
            } else {
                Text("Not enough room for the finder").font(.caption).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

struct FinderMock: View {
    var body: some View {
        VStack(spacing: 0) {
            Color(white: 0.035)
            FinderComposition(camera: nil, ready: true, busy: false, message: ProcessInfo.processInfo.arguments.contains("--mock-light") ? "MOCK LIGHT CUE" : "", capture: {}, mockTilt: ProcessInfo.processInfo.arguments.contains("--tilt"))
                .background(Color(white: 0.035))
        }.ignoresSafeArea().preferredColorScheme(.dark)
    }
}
#Preview("Folded · 3D mock") { FinderMock() }
