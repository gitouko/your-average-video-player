import SwiftUI

enum SheetRoute: String, Identifiable {
    case library, settings, presets, markers, recordings, export
    var id: String { rawValue }
}

struct RootView: View {
    @Environment(PlayerController.self) private var controller
    @Environment(\.horizontalSizeClass) private var hSize
    @Environment(\.verticalSizeClass) private var vSize
    @State private var sheet: SheetRoute?
    @State private var fullscreen = false

    var body: some View {
        Group {
            if controller.current == nil && controller.loadState != .opening {
                NavigationStack { LibraryView(embedded: true).toolbar { settingsButton } }
            } else if fullscreen || (hSize == .compact && vSize == .compact) {
                FullscreenPlayer(fullscreen: $fullscreen, sheet: $sheet)
            } else if hSize == .regular {
                RegularLayout(sheet: $sheet, fullscreen: $fullscreen)
            } else {
                CompactLayout(sheet: $sheet, fullscreen: $fullscreen)
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .tint(Theme.signal)
        .preferredColorScheme(controller.settings.theme.colorScheme)
        .overlay(alignment: .top) { BannerView() }
        .overlay { if controller.loadState == .opening { OpeningOverlay() } }
        .sheet(item: $sheet) { route in
            NavigationStack {
                switch route {
                case .library: LibraryView()
                case .settings: SettingsView()
                case .presets: PresetsView()
                case .markers: MarkersView()
                case .recordings: RecordingsView()
                case .export: ExportView()
                }
            }
            .environment(controller)
            .preferredColorScheme(controller.settings.theme.colorScheme)
            .tint(Theme.signal)
            // Settings opens at half height over a live player, so caption changes show on the
            // video as you make them (drag up for the full list).
            .presentationDetents(route == .settings ? [.medium, .large] : [.large])
            .presentationBackgroundInteraction(route == .settings ? .enabled(upThrough: .medium) : .automatic)
        }
    }

    private var settingsButton: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button { sheet = .settings } label: { Image(systemName: "gearshape") }.accessibilityLabel("Settings")
        }
    }
}

/// Title row with library access and the tools menu.
struct TopBar: View {
    @Environment(PlayerController.self) private var controller
    @Binding var sheet: SheetRoute?
    @Binding var fullscreen: Bool

    init(sheet: Binding<SheetRoute?>, fullscreen: Binding<Bool>) {
        _sheet = sheet
        _fullscreen = fullscreen
    }

    var body: some View {
        HStack(spacing: 8) {
            Button { sheet = .library } label: { Image(systemName: "rectangle.stack").frame(width: 36, height: 36) }
                .accessibilityLabel("Library")
            Text(controller.title)
                .font(.headline)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if controller.hasVideo {
                Button { fullscreen.toggle() } label: {
                    Image(systemName: fullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right").frame(width: 36, height: 36)
                }
                .accessibilityLabel(fullscreen ? "Exit full screen" : "Full screen")
            }
            ToolsMenu(sheet: $sheet)
        }
        .foregroundStyle(Theme.ink)
    }
}

struct ToolsMenu: View {
    @Environment(PlayerController.self) private var controller
    @Binding var sheet: SheetRoute?

    init(sheet: Binding<SheetRoute?>) { _sheet = sheet }

    var body: some View {
        Menu {
            Button { sheet = .presets } label: { Label("Presets", systemImage: "slider.horizontal.3") }
            Button { sheet = .markers } label: { Label("Markers", systemImage: "flag") }
            Button { sheet = .export } label: { Label("Export audio", systemImage: "square.and.arrow.up") }
            Button { sheet = .recordings } label: { Label("Recordings", systemImage: "record.circle") }
            Divider()
            Toggle(isOn: Binding(get: { controller.settings.showSpectrum }, set: { controller.settings.showSpectrum = $0 })) {
                Label("Spectrum and keyboard", systemImage: "pianokeys")
            }
            Button { sheet = .settings } label: { Label("Settings", systemImage: "gearshape") }
        } label: {
            Image(systemName: "ellipsis.circle").frame(width: 36, height: 36)
        }
        .accessibilityLabel("More")
    }
}

/// Time readout, decoding progress and state chips under the waveform.
struct StatusRow: View {
    @Environment(PlayerController.self) private var controller

    var body: some View {
        HStack(spacing: 8) {
            Text("\(Format.time(controller.position)) / \(Format.time(controller.duration))")
                .font(Theme.smallReadout)
                .foregroundStyle(Theme.ink)
                .accessibilityLabel("Position \(Format.time(controller.position)) of \(Format.time(controller.duration))")
            if controller.decodeProgress < 1 {
                ProgressView(value: controller.decodeProgress)
                    .frame(width: 60)
                    .accessibilityLabel("Preparing audio")
                Text(controller.starving ? "preparing audio…" : "\(Int(controller.decodeProgress * 100))%")
                    .font(.caption2).foregroundStyle(Theme.secondaryInk)
            }
            Spacer()
            if controller.loopEnabled { StateChip(text: "LOOP", color: Theme.signal) }
            if controller.captionStatus == .on && controller.captionProgress < 1 {
                StateChip(text: "CAPTIONS \(Int(controller.captionProgress * 100))%", color: Theme.secondaryInk)
                    .accessibilityLabel("Captions transcribed: \(Int(controller.captionProgress * 100)) percent")
            }
            if controller.captionStatus == .on && controller.settings.captionInaccuracy > 0 {
                StateChip(text: "MISHEAR \(Int((controller.settings.captionInaccuracy * 100).rounded()))%", color: Theme.marker)
            }
        }
    }
}

/// Controls stacked under the picture (iPhone portrait).
struct ControlStack: View {
    @Environment(PlayerController.self) private var controller

    var body: some View {
        VStack(spacing: 10) {
            WaveformPanel()
                .frame(height: 118)
                .clipShape(RoundedRectangle(cornerRadius: Theme.corner))
            StatusRow()
            SpeedControl()
            PitchControl()
            TransportBar()
                .padding(.top, 2)
            if controller.settings.showSpectrum { SpectrumPanel() }
        }
    }
}

struct CompactLayout: View {
    @Environment(PlayerController.self) private var controller
    @Binding var sheet: SheetRoute?
    @Binding var fullscreen: Bool

    init(sheet: Binding<SheetRoute?>, fullscreen: Binding<Bool>) {
        _sheet = sheet
        _fullscreen = fullscreen
    }

    var body: some View {
        VStack(spacing: 8) {
            TopBar(sheet: $sheet, fullscreen: $fullscreen).padding(.horizontal, 12)
            VideoArea()
                .aspectRatio(aspect, contentMode: .fit)
                .frame(maxHeight: 300)
                .onTapGesture(count: 2) { if controller.hasVideo { fullscreen = true } }
            ScrollView {
                ControlStack().padding(.horizontal, 12).padding(.bottom, 12)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var aspect: CGFloat {
        let s = controller.videoSize
        return controller.hasVideo && s.width > 0 && s.height > 0 ? max(0.5, min(2.4, s.width / s.height)) : 16 / 9
    }
}

/// iPad: the picture gets the large area; controls sit in a column beside or below it.
struct RegularLayout: View {
    @Environment(PlayerController.self) private var controller
    @Binding var sheet: SheetRoute?
    @Binding var fullscreen: Bool

    init(sheet: Binding<SheetRoute?>, fullscreen: Binding<Bool>) {
        _sheet = sheet
        _fullscreen = fullscreen
    }

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            VStack(spacing: 10) {
                TopBar(sheet: $sheet, fullscreen: $fullscreen)
                if landscape {
                    HStack(alignment: .top, spacing: 16) {
                        VideoArea()
                            .clipShape(RoundedRectangle(cornerRadius: Theme.corner))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        ScrollView { wideControls }
                            .frame(width: min(440, geo.size.width * 0.38))
                    }
                } else {
                    VideoArea()
                        .clipShape(RoundedRectangle(cornerRadius: Theme.corner))
                        .frame(height: geo.size.height * 0.45)
                    ScrollView { wideControls }
                }
            }
            .padding(16)
        }
    }

    private var wideControls: some View {
        VStack(spacing: 12) {
            WaveformPanel()
                .frame(height: 170)
                .clipShape(RoundedRectangle(cornerRadius: Theme.corner))
            StatusRow()
            SpeedControl()
            PitchControl()
            TransportBar()
            SpectrumPanel() // always shown on iPad: there is room for it
        }
    }
}

/// Picture fills the screen; a tap shows a compact control overlay.
struct FullscreenPlayer: View {
    @Environment(PlayerController.self) private var controller
    @Binding var fullscreen: Bool
    @Binding var sheet: SheetRoute?
    @State private var controlsVisible = true

    init(fullscreen: Binding<Bool>, sheet: Binding<SheetRoute?>) {
        _fullscreen = fullscreen
        _sheet = sheet
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            VideoArea()
                .ignoresSafeArea()
                .onTapGesture { withAnimation(.easeOut(duration: 0.2)) { controlsVisible.toggle() } }
            if controlsVisible {
                VStack(spacing: 8) {
                    HStack {
                        TopBar(sheet: $sheet, fullscreen: $fullscreen)
                    }
                    Spacer()
                    VStack(spacing: 8) {
                        WaveformPanel()
                            .frame(height: 72)
                            .clipShape(RoundedRectangle(cornerRadius: Theme.corner))
                        HStack(spacing: 16) {
                            CompactReadout(label: "Speed", value: Format.speed(controller.speed),
                                           color: controller.isFrozen ? Theme.freeze : controller.speed < 0 ? Theme.reverse : Theme.ink)
                                .onTapGesture(count: 2) { controller.toggleFreeze() }
                            CompactReadout(label: "Pitch", value: Format.semitones(controller.pitch), color: Theme.ink)
                                .onTapGesture(count: 2) { controller.resetPitch() }
                            Spacer()
                            TransportBar(compact: true)
                        }
                    }
                    .padding(10)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .transition(.opacity)
            }
        }
        .statusBarHidden(!controlsVisible)
        .persistentSystemOverlays(controlsVisible ? .automatic : .hidden)
    }
}

struct CompactReadout: View {
    let label: String
    let value: String
    let color: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ControlLabel(label)
            Text(value).font(Theme.smallReadout.weight(.semibold)).foregroundStyle(color)
        }
        .accessibilityElement(children: .combine)
    }
}

struct BannerView: View {
    @Environment(PlayerController.self) private var controller

    var body: some View {
        if let banner = controller.banner {
            Text(banner.text)
                .font(.callout)
                .foregroundStyle(banner.kind == .error ? Color.white : Theme.ink)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(banner.kind == .error ? Theme.record : Theme.surface, in: RoundedRectangle(cornerRadius: 12))
                .shadow(color: .black.opacity(0.2), radius: 8, y: 2)
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .onTapGesture { controller.banner = nil }
                .transition(.move(edge: .top).combined(with: .opacity))
                .accessibilityAddTraits(.isStaticText)
        }
    }
}

struct OpeningOverlay: View {
    var body: some View {
        VStack(spacing: 10) {
            ProgressView()
            Text("Opening…").font(.callout).foregroundStyle(Theme.secondaryInk)
        }
        .padding(20)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
    }
}
