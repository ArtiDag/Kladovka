import SwiftUI

/// Settings hierarchy shared by the four direct pages. Controls come from Controls.swift;
/// no extra scroll containers: the shell continues to own scrolling and focus.
enum SettingsDesign {
    static let pageInset: CGFloat = 20
    static let rowInset: CGFloat = 12
    static let controlColumnWidth: CGFloat = 192
    static let sectionGap: CGFloat = 18
    static let rowHeight: CGFloat = 36
    static let complexRowHeight: CGFloat = 40
    static let captionRowHeight: CGFloat = 52
    static let title = Font.system(size: TextSize.regular, weight: .semibold)
    static let body = Font.system(size: TextSize.regular)
    static let help = Font.system(size: TextSize.body)
    static let helpColor = Theme.tertiary
    /// Графит окна настроек (#161618) и подложка секций (#222225).
    static let windowNSColor = NSColor(srgbRed: 0x16 / 255, green: 0x16 / 255, blue: 0x18 / 255, alpha: 1)
    static let windowColor = Color(nsColor: windowNSColor)
    static let sectionColor = Color(red: 0x22 / 255, green: 0x22 / 255, blue: 0x25 / 255)
    static let textColor = Theme.text
    static let dividerColor = Theme.fill
    /// Слайдеры и выделения — серебряные, как всё приложение.
    static let accent = Theme.silver
}

struct SettingsDesignSection<Content: View>: View {
    let title: String
    let content: Content
    @Environment(\.colorScheme) private var colorScheme

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title; self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(SettingsDesign.title).foregroundStyle(SettingsDesign.textColor)
                .accessibilityAddTraits(.isHeader)
                .recordSettingsAlignment(.sectionTitle, id: title)
                .padding(.horizontal, SettingsDesign.rowInset)
            VStack(alignment: .leading, spacing: 0) { content }
                .padding(.horizontal, SettingsDesign.rowInset)
                .background(RoundedRectangle(cornerRadius: Radius.medium, style: .continuous)
                    .fill(SettingsDesign.sectionColor))
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .toggleStyle(SilverSwitch()).buttonStyle(GlassButtonStyle()).controlSize(.small)
        .tint(SettingsDesign.accent)
    }
}

struct SettingsDesignRow<Control: View>: View {
    let title: String
    let caption: String?
    let divider: Bool
    let complex: Bool
    let controlWidth: CGFloat?
    let control: Control

    init(_ title: String, caption: String? = nil, divider: Bool = true,
         complex: Bool = false, controlWidth: CGFloat? = SettingsDesign.controlColumnWidth,
         @ViewBuilder control: () -> Control) {
        self.title = title; self.caption = caption; self.divider = divider
        self.complex = complex; self.controlWidth = controlWidth; self.control = control()
    }
    var body: some View {
        SettingsDesignContentRow(divider: divider,
                                 minHeight: caption == nil ? (complex ? SettingsDesign.complexRowHeight : SettingsDesign.rowHeight) : SettingsDesign.captionRowHeight,
                                 controlWidth: controlWidth, alignmentID: title) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(SettingsDesign.body).foregroundStyle(.primary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    .recordSettingsAlignment(.rowTitle, id: title)
                if let caption {
                    Text(caption).font(SettingsDesign.help).foregroundStyle(SettingsDesign.helpColor)
                        .fixedSize(horizontal: false, vertical: true)
                        .recordSettingsAlignment(.caption, id: title)
                }
            }
        } control: { control }
    }
}

struct SettingsDesignContentRow<Label: View, Control: View>: View {
    let divider: Bool
    let minHeight: CGFloat
    let controlWidth: CGFloat?
    let alignmentID: String?
    let label: Label
    let control: Control

    init(divider: Bool = true, minHeight: CGFloat = SettingsDesign.captionRowHeight,
         controlWidth: CGFloat? = SettingsDesign.controlColumnWidth, alignmentID: String? = nil,
         @ViewBuilder label: () -> Label, @ViewBuilder control: () -> Control) {
        self.divider = divider; self.minHeight = minHeight; self.controlWidth = controlWidth
        self.alignmentID = alignmentID; self.label = label(); self.control = control()
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                label.padding(.vertical, 8)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                control
                    .fixedSize(horizontal: true, vertical: false)
                    .recordSettingsAlignment(.control, id: alignmentID ?? "custom")
                    .frame(width: controlWidth, alignment: .trailing)
                    .recordSettingsAlignment(.controlColumn, id: alignmentID ?? "custom")
            }
            .frame(minHeight: minHeight)
            if divider { Rectangle().fill(SettingsDesign.dividerColor).frame(height: 1) }
        }
    }
}

struct SettingsDesignDisclosure<Content: View>: View {
    let title: String
    let status: String?
    let divider: Bool
    let content: Content
    @StateObject private var expanded = Box(false)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    init(_ title: String, status: String? = nil, divider: Bool = true, @ViewBuilder content: () -> Content) {
        self.title = title; self.status = status; self.divider = divider; self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { expanded.value.toggle() }
            } label: {
                HStack(spacing: 16) {
                    Text(title).font(SettingsDesign.body).foregroundStyle(.primary)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        .recordSettingsAlignment(.disclosureTitle, id: title)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 10) {
                        if let status {
                            Text(status).font(SettingsDesign.help).foregroundStyle(SettingsDesign.helpColor)
                                .lineLimit(1).truncationMode(.middle)
                        }
                        Image(systemName: "chevron.right").font(.system(size: TextSize.mini, weight: .semibold))
                            .rotationEffect(.degrees(expanded.value ? 90 : 0))
                            .frame(width: 10)
                    }
                    .frame(width: SettingsDesign.controlColumnWidth, alignment: .trailing)
                    .recordSettingsAlignment(.controlColumn, id: title)
                }
                .frame(minHeight: SettingsDesign.rowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(status.map { title + ", " + $0 } ?? title)
            .accessibilityValue(expanded.value ? tr("Развёрнуто", "Expanded") : tr("Свёрнуто", "Collapsed"))
            .accessibilityHint(expanded.value ? tr("Свернуть подробности", "Hide details") : tr("Показать подробности", "Show details"))
            if expanded.value {
                VStack(alignment: .leading, spacing: 8) { content }
                    .font(SettingsDesign.help).foregroundStyle(SettingsDesign.helpColor)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 5).padding(.bottom, 10)
            }
            if divider { Rectangle().fill(SettingsDesign.dividerColor).frame(height: 1) }
        }
    }
}

enum SettingsAlignmentRole: String { case sectionTitle, rowTitle, caption, controlColumn, control, disclosureTitle }

struct SettingsAlignmentSample: Equatable {
    let id: String
    let role: SettingsAlignmentRole
    let frame: CGRect
}

struct SettingsAlignmentPreferenceKey: PreferenceKey {
    static let defaultValue: [SettingsAlignmentSample] = []
    static func reduce(value: inout [SettingsAlignmentSample], nextValue: () -> [SettingsAlignmentSample]) {
        value.append(contentsOf: nextValue())
    }
}

private struct SettingsAlignmentCaptureKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var captureSettingsAlignment: Bool {
        get { self[SettingsAlignmentCaptureKey.self] }
        set { self[SettingsAlignmentCaptureKey.self] = newValue }
    }
}

private struct SettingsAlignmentRecorder: ViewModifier {
    let role: SettingsAlignmentRole
    let id: String
    @Environment(\.captureSettingsAlignment) private var enabled
    func body(content: Content) -> some View {
        content.background {
            if enabled {
                GeometryReader { geometry in
                    Color.clear.preference(key: SettingsAlignmentPreferenceKey.self,
                                           value: [SettingsAlignmentSample(id: id, role: role, frame: geometry.frame(in: .global))])
                }
                .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }
}

extension View {
    func recordSettingsAlignment(_ role: SettingsAlignmentRole, id: String) -> some View {
        modifier(SettingsAlignmentRecorder(role: role, id: id))
    }
}
