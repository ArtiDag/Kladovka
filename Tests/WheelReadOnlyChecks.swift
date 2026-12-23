import AppKit
import SwiftUI

/// Positive regression gate plus fixtures rendered by the production view.
/// Generated files are isolated; no AppModel, live accounts, or external apps.
@main struct WheelReadOnlyChecks {
    @MainActor static func main() async throws {
        setbuf(stdout, nil)
        Lang.modeForTests = "ru"
        if Bundle.main.bundleIdentifier == "app.notchhub.WheelCheck" || CommandLine.arguments.contains("--interactive") {
            try await WheelNativePreview.run()
            return
        }
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let output = root.appendingPathComponent("build/wheel-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let scratch = CommandLine.arguments.dropFirst().first.map { URL(fileURLWithPath: $0) }
            ?? output.appendingPathComponent("scratch-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        print("Wheel regression gate: unmodified production geometry, model, catalog, and view.")
        let passed = try await WheelRegressionChecks.run(root: scratch.appendingPathComponent("checks")) { print("PASS: " + $0) }
        let fixtures = try WheelFixtureSet.make(in: scratch.appendingPathComponent("previews"))
        func render(_ model: WheelModel, name: String) throws {
            let size = model.presentationSize
            let renderer = ImageRenderer(content: WheelView(model: model).background(Color(white: 0.07)))
            renderer.scale = 2
            guard let image = renderer.cgImage,
                  let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]),
                  image.width == Int(size.width * 2), image.height == Int(size.height * 2) else {
                throw WheelCheckFailure(message: "Production wheel preview has the wrong rendered extent")
            }
            try png.write(to: output.appendingPathComponent(name + ".png"))
            print("PREVIEW: \(name) · \(Int(size.width))×\(Int(size.height)) · \(model.actions.map(\.id))")
        }
        let image = try await WheelRegressionChecks.settledModel([fixtures.image])
        image.updateHover(.center)
        image.updateHover(.sector(0))
        try render(image, name: "wheel-image-formats")
        image.cancel()
        let single = try await WheelRegressionChecks.settledModel([fixtures.subtitle])
        try render(single, name: "wheel-one-neutral")
        single.updateHover(.center)
        try render(single, name: "wheel-one-sector")
        single.cancel()
        let secondPDF = fixtures.pdf.deletingLastPathComponent().appendingPathComponent("scan-2.pdf")
        try FileManager.default.copyItem(at: fixtures.pdf, to: secondPDF)
        let two = try await WheelRegressionChecks.settledModel([fixtures.pdf, secondPDF])
        two.updateHover(.center)
        try render(two, name: "wheel-two-sectors")
        two.cancel()
        let blocked = Converter.blockedActions([fixtures.pdf])
        let formats = try await WheelRegressionChecks.settledModel([fixtures.pdf], blocked: blocked)
        formats.updateHover(.center)
        if let text = formats.actions.firstIndex(where: { $0.id == "pdf.txt" }) { formats.updateHover(.sector(text)) }
        try render(formats, name: "wheel-pdf-blocked")
        formats.cancel()
        let tools = try await WheelRegressionChecks.settledModel([fixtures.pdf], mode: .tools, blocked: blocked)
        tools.updateHover(.center)
        if let split = tools.actions.firstIndex(where: { $0.id == "pdf.split" }) { tools.updateHover(.sector(split)) }
        try render(tools, name: "wheel-pdf-tools")
        tools.cancel()
        let actions = try await WheelRegressionChecks.settledModel([fixtures.image], mode: .actions)
        actions.updateHover(.center)
        try render(actions, name: "wheel-actions")
        actions.cancel()
        print("RESULT: \(passed) regression assertions passed; production previews rendered.")
        print("Native modifier-drag integration is a separate interactive check; this gate does not claim it.")
    }
}
