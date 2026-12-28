import SwiftUI

/// Кнопка, список, поле клавиш, вкладки и выключатель — одна семья: одна высота, одна форма, одно серебристое стекло.
/// Системные рисуют себя сами, каждая по-своему, и рядом друг с другом выбиваются из ряда.
enum ControlMetrics {
    static let height: CGFloat = 24
    static let smallHeight: CGFloat = 22
}

/// Подложка: стекло с тонким серебряным краем, как у выбранного сектора колеса. Залито серебром — включено или главное.
struct SilverGlass: View {
    var filled = false
    var lit = false
    var faint = false

    var body: some View {
        if filled {
            Capsule().fill(LinearGradient(colors: [Color(red: 0.95, green: 0.96, blue: 0.98), Color(red: 0.78, green: 0.80, blue: 0.84)], startPoint: .top, endPoint: .bottom))
                .opacity(lit ? 0.86 : 1)
        } else {
            Capsule().fill(Theme.silver.opacity(faint ? 0.06 : lit ? 0.22 : 0.12))
                .overlay(Capsule().strokeBorder(LinearGradient(colors: [Theme.silver.opacity(faint ? 0.20 : 0.42), Theme.silver.opacity(faint ? 0.08 : 0.14)],
                                                               startPoint: .top, endPoint: .bottom), lineWidth: 1))
        }
    }
}

/// Обычная кнопка: стекло и светлая надпись.
struct GlassButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { GlassButtonBody(configuration: configuration, primary: false) }
}

/// Главная кнопка окна: залита серебром. Системная красит себя в цвет выделения macOS, обычно синий.
struct SilverButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { GlassButtonBody(configuration: configuration, primary: true) }
}

/// Подтверждение того, что убирает файлы.
struct DangerButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: TextSize.body, weight: .medium)).lineLimit(1).foregroundStyle(.white)
            .padding(.horizontal, 12).frame(minHeight: ControlMetrics.height)
            .background(Capsule().fill(Theme.red.opacity(configuration.isPressed ? 0.8 : 1))).contentShape(Capsule())
    }
}

private struct GlassButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let primary: Bool
    @StateObject private var hover = Box(false)
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let filled = primary && enabled
        configuration.label
            .font(.system(size: TextSize.body, weight: .medium)).lineLimit(1)
            .foregroundStyle(!enabled ? Theme.disabled : filled ? Theme.onSilver : Theme.text)
            .padding(.horizontal, 12).frame(minHeight: ControlMetrics.height)
            .background(SilverGlass(filled: filled, lit: configuration.isPressed || (hover.value && enabled)))
            .contentShape(Capsule())
            .onHover { hover.value = $0 }
    }
}

/// Выбор из списка в том же виде, что и кнопка.
struct GlassPicker<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(value: Value, name: String)]
    @StateObject private var hover = Box(false)
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let current = options.first { $0.value == selection }?.name ?? ""
        Menu {
            Picker(title, selection: $selection) { ForEach(options, id: \.value) { Text($0.name).tag($0.value) } }
                .pickerStyle(.inline).labelsHidden()
        } label: {
            // Подложка нарисована в самой надписи: свой стиль кнопки меню macOS не принимает и рисует серую системную.
            HStack(spacing: 7) {
                Text(current).font(.system(size: TextSize.body, weight: .medium))
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).opacity(0.7)
            }
            .lineLimit(1).foregroundStyle(enabled ? Theme.text : Theme.disabled)
            .padding(.leading, 12).padding(.trailing, 10).frame(height: ControlMetrics.height)
            .background(SilverGlass(lit: hover.value && enabled)).contentShape(Capsule())
            .onHover { hover.value = $0 }
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel(title).accessibilityValue(current)
    }
}

/// Разделы окна: выбранный залит серебром.
struct GlassTabs<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(value: Value, name: String)]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.value) { option in
                let on = option.value == selection
                Button { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { selection = option.value } } label: {
                    Text(option.name).font(.system(size: TextSize.body, weight: on ? .semibold : .medium)).lineLimit(1)
                        .foregroundStyle(on ? Theme.onSilver : Theme.secondary)
                        .padding(.horizontal, 16).frame(height: ControlMetrics.height)
                        .background { if on { SilverGlass(filled: true) } }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3).background(SilverGlass(faint: true))
        .accessibilityElement(children: .contain).accessibilityLabel(title)
    }
}

/// Выключатель: включён — зелёный, как «всё в порядке» в мониторе, выключен — стекло.
/// Название всегда стоит рядом в строке, поэтому сам выключатель его не рисует, только сообщает VoiceOver.
struct SilverSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View { SilverSwitchBody(configuration: configuration) }
}

private struct SilverSwitchBody: View {
    let configuration: ToggleStyle.Configuration
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let on = configuration.isOn
        Button { configuration.isOn.toggle() } label: {
            SilverGlass()
                .overlay(Capsule().fill(LinearGradient(colors: Theme.switchOn, startPoint: .top, endPoint: .bottom)).opacity(on ? 1 : 0))
                .overlay(alignment: on ? .trailing : .leading) {
                    Circle().fill(on ? Color.white.opacity(0.95) : Theme.silver.opacity(0.62)).frame(width: 16, height: 16).padding(3)
                }
                .frame(width: 40, height: ControlMetrics.smallHeight)
                .contentShape(Capsule())
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: on)
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.45)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

/// Ползунок с тем же серебром, что у кнопок.
struct GlassSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    static let knob: CGFloat = 16

    var body: some View {
        GeometryReader { geometry in
            let travel = max(geometry.size.width - Self.knob, 1), span = range.upperBound - range.lowerBound
            let x = travel * CGFloat(min(max((value - range.lowerBound) / span, 0), 1))
            ZStack(alignment: .leading) {
                SilverGlass(faint: true).frame(height: 6)
                SilverGlass(filled: true).frame(width: x + Self.knob / 2, height: 6)
                Circle().fill(LinearGradient(colors: [.white, Theme.silver], startPoint: .top, endPoint: .bottom))
                    .frame(width: Self.knob, height: Self.knob).shadow(color: .black.opacity(0.45), radius: 2, y: 1).offset(x: x)
            }
            .frame(maxHeight: .infinity).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value = range.lowerBound + span * Double(min(max(($0.location.x - Self.knob / 2) / travel, 0), 1)) })
        }
        .frame(height: ControlMetrics.smallHeight)
        .accessibilityRepresentation { Slider(value: $value, in: range) { Text(title) } }
    }
}

/// Поле ввода того же вида; в фокусе край светлее.
private struct GlassField: ViewModifier {
    @FocusState private var focused: Bool
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.medium, style: .continuous)
        content.textFieldStyle(.plain).font(.system(size: TextSize.regular)).focused($focused)
            .padding(.horizontal, 10).frame(height: 28)
            .background(shape.fill(.black.opacity(0.22)))
            .overlay(shape.strokeBorder(Theme.silver.opacity(focused ? 0.7 : 0.22), lineWidth: 1))
    }
}

/// Дата и время в таком же поле. Системное рисует свою серую рамку, поэтому берём его без неё.
struct GlassDateField: View {
    let title: String
    @Binding var date: Date
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.medium, style: .continuous)
        PlainDatePicker(title: title, date: $date).fixedSize()
            .padding(.horizontal, 10).frame(height: 28)
            .background(shape.fill(.black.opacity(0.22)))
            .overlay(shape.strokeBorder(Theme.silver.opacity(0.22), lineWidth: 1))
    }
}

private struct PlainDatePicker: NSViewRepresentable {
    let title: String
    @Binding var date: Date

    @MainActor final class Coordinator: NSObject {
        var parent: PlainDatePicker
        init(_ parent: PlainDatePicker) { self.parent = parent }
        @objc func changed(_ sender: NSDatePicker) { parent.date = sender.dateValue }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSDatePicker {
        let p = NSDatePicker()
        p.datePickerStyle = .textField; p.datePickerElements = [.yearMonthDay, .hourMinute]
        p.isBordered = false; p.isBezeled = false; p.drawsBackground = false; p.focusRingType = .none
        p.font = .monospacedDigitSystemFont(ofSize: TextSize.regular, weight: .regular); p.textColor = .white
        p.target = context.coordinator; p.action = #selector(Coordinator.changed(_:))
        p.setAccessibilityLabel(title)
        return p
    }
    func updateNSView(_ p: NSDatePicker, context: Context) {
        context.coordinator.parent = self
        p.locale = Lang.locale
        if p.dateValue != date { p.dateValue = date }
    }
}

extension View {
    func glassField() -> some View { modifier(GlassField()) }
}
