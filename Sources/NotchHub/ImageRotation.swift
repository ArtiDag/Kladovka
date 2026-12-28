import ImageIO
import SwiftUI

enum ImageRotation: Int, CaseIterable, Sendable {
    case left = -1
    case halfTurn = 2
    case right = 1

    static let actionID = "img.rotate"
    static var action: ConvertAction { ConvertAction(id: actionID, title: tr("Повернуть", "Rotate"), symbol: "rotate.right") }

    var label: String {
        switch self {
        case .left: return tr("Влево 90°", "Left 90°")
        case .halfTurn: return "180°"
        case .right: return tr("Вправо 90°", "Right 90°")
        }
    }
}

@MainActor
struct ImageRotationView: View {
    let files: [URL]
    let close: () -> Void
    let save: (ImageRotation) -> Void
    @StateObject private var rotation = Box<ImageRotation?>(nil)
    @StateObject private var thumbnail = Box<CGImage?>(nil)
    @StateObject private var loading = Box(true)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.system(size: TextSize.regular, weight: .medium)).lineLimit(1).truncationMode(.middle)
            ZStack {
                RoundedRectangle(cornerRadius: Radius.medium).fill(.black.opacity(0.4))
                if let image = thumbnail.value {
                    let preview = rotation.value.flatMap { Converter.rotated(image, by: $0) } ?? image
                    Image(decorative: preview, scale: 1).resizable().scaledToFit().padding(8)
                } else if loading.value {
                    ProgressView().controlSize(.small)
                } else {
                    Text(tr("Не удалось открыть изображение", "Couldn't open the image")).foregroundStyle(.secondary)
                }
            }
            .frame(height: 217)
            GlassTabs(title: tr("Угол поворота", "Rotation angle"), selection: $rotation.value,
                      options: ImageRotation.allCases.map { (value: Optional($0), name: $0.label) })
                .frame(maxWidth: .infinity).disabled(thumbnail.value == nil)

            HStack {
                Spacer()
                Button(tr("Отмена", "Cancel"), action: close).buttonStyle(GlassButtonStyle()).keyboardShortcut(.cancelAction)
                Button(files.count == 1 ? tr("Сохранить копию", "Save a Copy") : tr("Сохранить копии", "Save Copies")) {
                    if let angle = rotation.value { save(angle) }
                }
                .buttonStyle(SilverButtonStyle()).keyboardShortcut(.defaultAction)
                .disabled(rotation.value == nil || thumbnail.value == nil)
            }
        }
        .padding(18)
        .frame(width: 460, height: 350)
        .task {
            guard let first = files.first else { loading.value = false; return }
            let image = await Task.detached(priority: .userInitiated) {
                guard let source = CGImageSourceCreateWithURL(first as CFURL, nil) else { return nil as CGImage? }
                let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                               kCGImageSourceCreateThumbnailWithTransform: true,
                                               kCGImageSourceThumbnailMaxPixelSize: 860]
                return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            }.value
            if !Task.isCancelled {
                thumbnail.value = image
                loading.value = false
            }
        }
    }

    private var title: String {
        let name = files.first?.lastPathComponent ?? ""
        let extra = files.count - 1
        return extra > 0 ? tr("\(name) и ещё \(extra)", "\(name) and \(extra) more") : name
    }
}
