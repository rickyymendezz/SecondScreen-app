import SwiftUI

enum Palette {
    static let background = color(0x122732), card = color(0x1D3A48), cardUnderPointer = color(0x274B5C)
    static let text = color(0xF4F1E6), quietText = color(0xA9BCC4)
    static let chosen = color(0xFFA54A), chosenText = color(0x1B1F22)
    static let problem = color(0xFF7A66), waiting = color(0x6B808A), connected = color(0xFFA54A)

    private static func color(_ hex: UInt32) -> Color {
        Color(.sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

struct SettingsView: View {
    @ObservedObject var model: AppModel
    let live: LiveStatus

    var body: some View {
        VStack(alignment: .leading, spacing: 21) {
            StatusHeader(model: model, live: live)
                .frame(height: 88, alignment: .top)

            ChoiceGroup(title: "On the iPad", choices: [
                Choice(value: DisplayMode.mirror, label: "Mirror"),
                Choice(value: .extend, label: "Extend"),
            ], selection: $model.settings.display, height: 104) { ScreensDrawing(mode: $0) }

            ChoiceGroup(title: "Frame rate (pictures a second)", choices: [
                Choice(value: 60, label: "60"), Choice(value: 30, label: "30"),
            ], selection: $model.settings.frameRate)

            ChoiceGroup(title: "Picture", choices: [
                Choice(value: StreamSettings.Quality.sharp, label: "Sharpest"),
                Choice(value: .fast, label: "Smoothest"),
            ], selection: $model.settings.quality)

            VStack(alignment: .leading, spacing: 8) {
                ChoiceGroup(title: "Touch", choices: [
                    Choice(value: StreamSettings.Touch.live, label: "Live"),
                    Choice(value: .scroll, label: "Scroll"),
                    Choice(value: .off, label: "Off"),
                ], selection: $model.settings.touchChoice)
                Text(touchExplanation)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.quietText)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 6)
        .frame(width: SettingsWindow.size.width, height: SettingsWindow.size.height, alignment: .top)
        .background(Palette.background)
    }

    private var touchExplanation: String {
        switch model.settings.touchChoice {
        case .live: return "For buttons and faders: the mouse button follows your finger."
        case .scroll: return "For pages and documents: tap to click, move to scroll."
        case .off: return "Touching the iPad does nothing on the Mac."
        }
    }
}

// MARK: Status

private struct StatusHeader: View {
    @ObservedObject var model: AppModel
    @ObservedObject var live: LiveStatus

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Circle()
                .fill(dot)
                .frame(width: 10, height: 10)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(model.statusText)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .accessibilityAddTraits(.isHeader)
                ForEach(lines, id: \.self) { line in
                    Text(line)
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(Palette.quietText)
                        .lineLimit(1)
                }
                if let action {
                    ActionButton(title: action.title, run: action.run).padding(.top, 5)
                }
            }
        }
    }

    private var dot: Color {
        if model.problem != nil || model.needsCaptureAccess || model.needsTouchAccess
            || model.hostState == .serviceUnavailable { return Palette.problem }
        return model.isStreaming ? Palette.connected : Palette.waiting
    }

    /// At most two, so that the choices below stay where they are.
    private var lines: [String] {
        if model.needsCaptureAccess { return ["Allow Screen Recording, then reopen SecondScreen."] }
        var lines: [String] = []
        if model.isStreaming, let reading = live.reading {
            lines.append("\(reading.width) x \(reading.height), HEVC")
            // This text is part of a mirrored picture, so its own change must not count as movement.
            lines.append(reading.pictures > 2 ? "\(reading.pictures) pictures a second right now." : "Nothing is moving.")
        } else if model.problem == nil {
            switch model.hostState {
            case .noDevice: lines.append("Connect the iPad with its cable.")
            case .waitingForApp: lines.append("The cable is connected.")
            case .off: lines.append("Nothing is sent until you connect again.")
            case .serviceUnavailable, .connected: break
            }
        }
        var warning: String?
        if model.needsTouchAccess {
            warning = "Touch is off until you allow Accessibility."
        } else if model.isExtendUnavailable {
            warning = "Extend is not available on this Mac, so the screen is mirrored."
        }
        if let warning { lines = lines.prefix(1) + [warning] }
        return lines
    }

    private var action: (title: String, run: () -> Void)? {
        if model.needsCaptureAccess { return ("Open Screen Recording Settings…", model.requestCaptureAccess) }
        if model.needsTouchAccess { return ("Open Accessibility Settings…", model.requestTouchAccess) }
        if !model.isOn { return ("Connect", { model.isOn = true }) }
        return nil
    }
}

private struct ActionButton: View {
    let title: String
    let run: () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        Button(title, action: run)
            .buttonStyle(CardStyle(isChosen: false, isFocused: isFocused, height: 26, fontSize: 12))
            .fixedSize()
            .keyboardFocusable($isFocused, equals: true, press: run)
    }
}

// MARK: Choices

private struct Choice<Value: Hashable>: Identifiable {
    let value: Value
    let label: String
    var id: Value { value }
}

private struct ChoiceGroup<Value: Hashable, Drawing: View>: View {
    let title: String
    let choices: [Choice<Value>]
    @Binding var selection: Value
    var height: CGFloat = 34
    @ViewBuilder let drawing: (Value) -> Drawing
    @FocusState private var focus: Value?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Palette.quietText)
                .accessibilityHidden(true)
            HStack(spacing: 10) {
                ForEach(choices) { choice in
                    let isChosen = choice.value == selection
                    Button { selection = choice.value } label: {
                        VStack(spacing: 8) {
                            drawing(choice.value)
                            Text(choice.label)
                        }
                    }
                    .buttonStyle(CardStyle(isChosen: isChosen, isFocused: focus == choice.value, height: height))
                    .keyboardFocusable($focus, equals: choice.value) { selection = choice.value }
                    .onMoveCommand { move($0, from: choice.value) }
                    .accessibilityLabel(choice.label)
                    .accessibilityAddTraits(isChosen ? .isSelected : [])
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(title)
        }
    }

    /// The arrow keys only move between the choices. Space chooses.
    private func move(_ direction: MoveCommandDirection, from value: Value) {
        guard let index = choices.firstIndex(where: { $0.value == value }) else { return }
        let step = direction == .left || direction == .up ? -1 : 1
        let next = index + step
        if choices.indices.contains(next) { focus = choices[next].value }
    }
}

extension ChoiceGroup where Drawing == EmptyView {
    init(title: String, choices: [Choice<Value>], selection: Binding<Value>) {
        self.init(title: title, choices: choices, selection: selection) { _ in EmptyView() }
    }
}

private extension View {
    /// Reachable with Tab even if "Keyboard navigation" is off in System Settings, unlike a plain button.
    func keyboardFocusable<Value: Hashable>(_ focus: FocusState<Value>.Binding, equals value: Value, press: @escaping () -> Void) -> some View {
        focusable(interactions: .edit)
            .focused(focus, equals: value)
            .focusEffectDisabled()
            .onKeyPress(keys: [.space, .return], phases: .down) { _ in
                press()
                return .handled
            }
    }
}

private struct CardStyle: ButtonStyle {
    let isChosen: Bool
    let isFocused: Bool
    let height: CGFloat
    var fontSize: CGFloat = 13
    @State private var isUnderPointer = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        configuration.label
            .font(.system(size: fontSize, weight: isChosen ? .semibold : .regular))
            .foregroundStyle(isChosen ? Palette.chosenText : Palette.text)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(shape.fill(isChosen ? Palette.chosen : isUnderPointer ? Palette.cardUnderPointer : Palette.card))
            .overlay { if isFocused { shape.inset(by: -3).stroke(Palette.text, lineWidth: 2) } }
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(shape)
            .onHover { isUnderPointer = $0 }
    }
}

/// The Mac and the iPad, with the same window on both or a different one on each.
private struct ScreensDrawing: View {
    let mode: DisplayMode

    var body: some View {
        // Takes the color of the card's text.
        Canvas { context, size in
            let mac = CGRect(x: 1, y: 1, width: 50, height: 34), pad = CGRect(x: size.width - 37, y: 9, width: 36, height: 26)
            for screen in [mac, pad] {
                context.stroke(Path(roundedRect: screen, cornerRadius: 4), with: .foreground, lineWidth: 2)
            }
            switch mode {
            case .mirror:
                context.fill(Path(roundedRect: CGRect(x: 10, y: 9, width: 24, height: 16), cornerRadius: 2), with: .foreground)
                context.fill(Path(roundedRect: CGRect(x: pad.minX + 7, y: 15, width: 17, height: 12), cornerRadius: 2), with: .foreground)
            case .extend:
                context.fill(Path(roundedRect: CGRect(x: 9, y: 9, width: 16, height: 16), cornerRadius: 2), with: .foreground)
                context.fill(Path(roundedRect: CGRect(x: pad.minX + 13, y: 15, width: 16, height: 13), cornerRadius: 2), with: .foreground)
            }
        }
        .frame(width: 98, height: 36)
        .accessibilityHidden(true)
    }
}
