import SwiftUI

/// A tape-measure strip that slides under a fixed centre needle. Dragging the strip changes
/// the value continuously; it is the primary way to adjust speed and pitch.
struct ValueRuler: View {
    let value: Double
    let range: ClosedRange<Double>
    let pointsPerUnit: Double
    let minorStep: Double
    let majorStep: Double
    let tint: Color
    let label: (Double) -> String
    let onChange: (Double) -> Void

    @State private var dragStart: Double?

    var body: some View {
        Canvas { context, size in
            let mid = size.width / 2
            let visible = Double(size.width) / pointsPerUnit
            var t = ((value - visible / 2) / minorStep).rounded(.down) * minorStep
            while t <= value + visible / 2 {
                if range.contains(t) {
                    let x = mid + CGFloat((t - value) * pointsPerUnit)
                    let major = abs((t / majorStep).rounded() * majorStep - t) < minorStep / 2
                    let h: CGFloat = major ? size.height * 0.45 : size.height * 0.22
                    context.fill(Path(CGRect(x: x - 0.5, y: size.height - h, width: 1, height: h)),
                                 with: .color(major ? Theme.ink.opacity(0.7) : Theme.secondaryInk.opacity(0.6)))
                    if major {
                        context.draw(Text(label(t)).font(.system(size: 9, design: .monospaced)).foregroundStyle(Theme.secondaryInk),
                                     at: CGPoint(x: x, y: size.height * 0.28))
                    }
                }
                t += minorStep
            }
            context.fill(Path(CGRect(x: mid - 1, y: 0, width: 2, height: size.height)), with: .color(tint))
        }
        .frame(height: 34)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 2)
                .onChanged { g in
                    let start = dragStart ?? value
                    if dragStart == nil { dragStart = value }
                    onChange((start - Double(g.translation.width) / pointsPerUnit).clamped(to: range))
                }
                .onEnded { _ in dragStart = nil }
        )
        .accessibilityHidden(true)
    }
}

/// Speed: ruler, readout (double-tap toggles freeze), fine steps, reverse.
struct SpeedControl: View {
    @Environment(PlayerController.self) private var controller
    @State private var entering = false
    @State private var entry = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                ControlLabel("Speed")
                Spacer()
                if controller.isFrozen { StateChip(text: "FROZEN", color: Theme.freeze) }
                if controller.speed < 0 { StateChip(text: "REVERSE", color: Theme.reverse) }
            }
            HStack(spacing: 8) {
                Text(Format.speed(controller.speed))
                    .font(Theme.readout)
                    .foregroundStyle(controller.isFrozen ? Theme.freeze : controller.speed < 0 ? Theme.reverse : Theme.ink)
                    .frame(minWidth: 86, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { controller.toggleFreeze() }
                    .contextMenu {
                        ForEach([0.25, 0.5, 0.75, 1, 1.5, 2, 4, -1, -2], id: \.self) { v in
                            Button(Format.speed(v)) { controller.setSpeed(v) }
                        }
                        Button("Exact value…") { entry = String(format: "%.2f", controller.speed); entering = true }
                    }
                ValueRuler(value: controller.speed, range: -10...10, pointsPerUnit: 160, minorStep: 0.05, majorStep: 0.5, tint: Theme.signal,
                           label: { String(format: "%g", $0) }, onChange: { controller.setSpeed($0) })
                StepButton(symbol: "minus") { controller.setSpeed(controller.speed - 0.05) }
                StepButton(symbol: "plus") { controller.setSpeed(controller.speed + 0.05) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Speed")
        .accessibilityValue(controller.isFrozen ? "Frozen" : Format.speed(controller.speed))
        .accessibilityHint("Swipe up or down to adjust. Use the actions to freeze, reverse or reset.")
        .accessibilityAdjustableAction { direction in
            controller.setSpeed(controller.speed + (direction == .increment ? 0.05 : -0.05))
        }
        .accessibilityAction(named: "Freeze") { controller.toggleFreeze() }
        .accessibilityAction(named: "Reverse") { controller.toggleReverse() }
        .accessibilityAction(named: "Reset to 1×") { controller.resetSpeed() }
        .alert("Speed", isPresented: $entering) {
            TextField("-10 to 10", text: $entry).keyboardType(.numbersAndPunctuation)
            Button("Set") { if let v = Double(entry.replacingOccurrences(of: ",", with: ".")) { controller.setSpeed(v) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Negative speeds play in reverse; 0 freezes.") }
    }
}

/// Pitch: ruler, readout (double-tap resets), semitone steps, Varispeed switch.
struct PitchControl: View {
    @Environment(PlayerController.self) private var controller
    @State private var entering = false
    @State private var entry = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                ControlLabel("Pitch")
                Spacer()
                if controller.pitchMode == .varispeed {
                    Text("heard \(Format.semitones(controller.effectiveSemitones))")
                        .font(Theme.smallReadout)
                        .foregroundStyle(Theme.secondaryInk)
                }
                Button {
                    controller.setPitchMode(controller.pitchMode == .varispeed ? .independent : .varispeed)
                } label: {
                    Text("VARISPEED")
                        .font(Theme.label)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .foregroundStyle(controller.pitchMode == .varispeed ? Color.black : Theme.secondaryInk)
                        .background(controller.pitchMode == .varispeed ? Theme.signal : Theme.raised, in: Capsule())
                }
                .accessibilityLabel("Varispeed")
                .accessibilityValue(controller.pitchMode == .varispeed ? "On" : "Off")
                .accessibilityHint("When on, pitch follows speed like a tape machine.")
            }
            HStack(spacing: 8) {
                Text(Format.semitones(controller.pitch))
                    .font(Theme.readout)
                    .foregroundStyle(controller.pitch == 0 ? Theme.ink : Theme.signal)
                    .frame(minWidth: 86, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { controller.resetPitch() }
                    .contextMenu {
                        ForEach([-12.0, -7, -5, 0, 5, 7, 12], id: \.self) { v in
                            Button(Format.semitones(v)) { controller.setPitch(v) }
                        }
                        Button("Exact value…") { entry = String(format: "%.2f", controller.pitch); entering = true }
                    }
                ValueRuler(value: controller.pitch, range: -36...36, pointsPerUnit: 24, minorStep: 1, majorStep: 12, tint: Theme.signal,
                           label: { Format.semitones($0).replacingOccurrences(of: " st", with: "") }, onChange: { controller.setPitch($0) })
                StepButton(symbol: "minus") { controller.setPitch((controller.pitch - 1).rounded()) }
                StepButton(symbol: "plus") { controller.setPitch((controller.pitch + 1).rounded()) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pitch")
        .accessibilityValue(Format.semitones(controller.pitch))
        .accessibilityAdjustableAction { direction in
            controller.setPitch((controller.pitch + (direction == .increment ? 1 : -1)).rounded())
        }
        .accessibilityAction(named: "Reset pitch") { controller.resetPitch() }
        .accessibilityAction(named: "Toggle Varispeed") { controller.setPitchMode(controller.pitchMode == .varispeed ? .independent : .varispeed) }
        .alert("Pitch in semitones", isPresented: $entering) {
            TextField("-36 to 36", text: $entry).keyboardType(.numbersAndPunctuation)
            Button("Set") { if let v = Double(entry.replacingOccurrences(of: ",", with: ".")) { controller.setPitch(v) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Two decimals are cents, e.g. 0.25 is 25 cents.") }
    }
}

struct StepButton: View {
    let symbol: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .bold))
                .frame(width: 30, height: 34)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.ink)
        .buttonRepeatBehavior(.enabled)
    }
}

struct StateChip: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text)
            .font(Theme.label)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .foregroundStyle(Color.black)
            .background(color, in: Capsule())
    }
}

/// Transport: loop points, markers, play, freeze, reverse and recording.
struct TransportBar: View {
    @Environment(PlayerController.self) private var controller
    var compact = false

    init(compact: Bool = false) { self.compact = compact }

    var body: some View {
        HStack(spacing: compact ? 6 : 10) {
            Menu {
                Button("Set loop start here") { controller.setLoopStartHere() }
                Button("Set loop end here") { controller.setLoopEndHere() }
                if controller.loopStart != nil && controller.loopEnd != nil {
                    Button(controller.loopEnabled ? "Turn loop off" : "Turn loop on") { controller.toggleLoop() }
                }
                Button("Clear loop", role: .destructive) { controller.clearLoop() }
            } label: {
                TransportIcon(symbol: "repeat", active: controller.loopEnabled, tint: Theme.signal)
            } primaryAction: {
                loopPrimaryAction()
            }
            .accessibilityLabel(loopAccessibilityLabel)

            TransportButton(symbol: "backward.end", label: "Previous marker") { controller.jumpToPreviousMarker() }
            TransportButton(symbol: "arrow.uturn.backward", label: "Reverse", active: controller.speed < 0, tint: Theme.reverse) { controller.toggleReverse() }

            Button { controller.togglePlay() } label: {
                Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 24, weight: .semibold))
                    .frame(width: 58, height: 58)
                    .foregroundStyle(Color.black)
                    .background(Theme.signal, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(controller.isPlaying ? "Pause" : "Play")
            .keyboardShortcut(.space, modifiers: [])

            TransportButton(symbol: "snowflake", label: "Freeze", active: controller.isFrozen, tint: Theme.freeze) { controller.toggleFreeze() }
            TransportButton(symbol: "forward.end", label: "Next marker") { controller.jumpToNextMarker() }
            RecordButton()
        }
        .disabled(controller.loadState != .ready)
    }

    /// Tap: sets A, then B, then toggles the loop.
    private func loopPrimaryAction() {
        if controller.loopStart == nil {
            controller.setLoop(start: controller.clock.position, end: nil)
        } else if controller.loopEnd == nil {
            controller.setLoopEndHere()
        } else {
            controller.toggleLoop()
        }
    }

    private var loopAccessibilityLabel: String {
        if controller.loopStart == nil { return "Set loop start" }
        if controller.loopEnd == nil { return "Set loop end" }
        return controller.loopEnabled ? "Loop on" : "Loop off"
    }
}

struct TransportIcon: View {
    let symbol: String
    var active = false
    var tint: Color = Theme.signal
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 17, weight: .semibold))
            .frame(width: Theme.minimumTouch, height: Theme.minimumTouch)
            .foregroundStyle(active ? Color.black : Theme.ink)
            .background(active ? tint : Theme.raised, in: RoundedRectangle(cornerRadius: Theme.corner))
    }
}

struct TransportButton: View {
    let symbol: String
    let label: String
    var active = false
    var tint: Color = Theme.signal
    let action: () -> Void
    var body: some View {
        Button(action: action) { TransportIcon(symbol: symbol, active: active, tint: tint) }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// Tap: record audio + picture (or audio only without video). Long-press: choose.
struct RecordButton: View {
    @Environment(PlayerController.self) private var controller

    var body: some View {
        Group {
            if controller.recording.isActive || controller.recording == .finishing {
                Button { controller.stopRecording() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "stop.fill")
                        Text(Format.time(controller.recordingElapsed, tenths: false)).font(Theme.smallReadout)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: Theme.minimumTouch)
                    .foregroundStyle(Color.white)
                    .background(Theme.record, in: RoundedRectangle(cornerRadius: Theme.corner))
                }
                .buttonStyle(.plain)
                .disabled(controller.recording == .finishing)
                .accessibilityLabel("Stop recording")
            } else {
                Menu {
                    Button { controller.startRecording(video: true) } label: { Label("Record video and sound", systemImage: "video") }
                        .disabled(!controller.canRecordVideo)
                    Button { controller.startRecording(video: false) } label: { Label("Record sound only", systemImage: "waveform") }
                } label: {
                    Image(systemName: "record.circle")
                        .font(.system(size: 19, weight: .semibold))
                        .frame(width: Theme.minimumTouch, height: Theme.minimumTouch)
                        .foregroundStyle(Theme.record)
                        .background(Theme.raised, in: RoundedRectangle(cornerRadius: Theme.corner))
                } primaryAction: {
                    controller.startRecording(video: controller.canRecordVideo)
                }
                .accessibilityLabel("Record")
                .accessibilityHint("Records what you see and hear. Touch and hold for options.")
            }
        }
    }
}
