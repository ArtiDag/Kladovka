import AppKit
import PDFKit
import CoreText
import ImageIO
import UniformTypeIdentifiers

final class PDFConversionTests {
    private var folder: URL!
    func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func jpeg(_ name: String) throws -> URL {
        let ctx = try requireValue(CGContext(data: nil, width: 120, height: 80, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
        let url = folder.appendingPathComponent(name + ".jpg")
        let dest = try requireValue(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try requireValue(ctx.makeImage()), nil)
        expectTrue(CGImageDestinationFinalize(dest))
        return url
    }
    private func pdf(_ name: String, widths: [CGFloat]) throws -> URL {
        let url = folder.appendingPathComponent(name + ".pdf")
        let ctx = try requireValue(CGContext(url as CFURL, mediaBox: nil, nil))
        for width in widths {
            ctx.beginPDFPage([kCGPDFContextMediaBox as String: NSData(bytes: [CGRect(x: 0, y: 0, width: width, height: 200)], length: MemoryLayout<CGRect>.size)] as CFDictionary)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return url
    }
    func testJPEGToPDF() async throws {
        let src = try jpeg("photo")
        let before = try Data(contentsOf: src)
        let out = try await Converter.perform("to.pdf", src) { _ in }
        expectEqual(try requireValue(PDFDocument(url: out)).pageCount, 1)
        expectEqual(PDFDocument(url: out)?.page(at: 0)?.bounds(for: .mediaBox).size, CGSize(width: 595, height: 842))
        expectEqual(try Data(contentsOf: src), before)
        let second = try await Converter.perform("to.pdf", src) { _ in }
        expectDifferent(out, second)
    }
    func testMergePDFsPreservesPagesAndOrder() throws {
        let a = try pdf("a", widths: [100, 110]), b = try pdf("b", widths: [150])
        let out = try Converter.performMulti("multi.pdf.keep", [b, a])
        let doc = try requireValue(PDFDocument(url: out))
        expectEqual(doc.pageCount, 3)
        expectEqual((0..<3).compactMap { doc.page(at: $0)?.bounds(for: .mediaBox).width }, [150, 100, 110])
    }
    func testMixedImagesAndPDF() throws {
        let a = try jpeg("a"), b = try pdf("b", widths: [200, 210])
        let out = try Converter.performMulti("multi.pdf.keep", [a, b, a])
        expectEqual(try requireValue(PDFDocument(url: out)).pageCount, 4)
    }
    @MainActor func testPDFCompression() async throws {
        let src = folder.appendingPathComponent("scan.pdf")
        let image = try requireValue(CGContext(data: nil, width: 1800, height: 1200, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let pixels = try requireValue(image.data).assumingMemoryBound(to: UInt8.self)
        var random: UInt32 = 12345
        for i in 0..<(image.bytesPerRow * 1200) {
            random = random &* 1664525 &+ 1013904223
            pixels[i] = UInt8(truncatingIfNeeded: random >> 24)
        }
        let ctx = try requireValue(CGContext(src as CFURL, mediaBox: nil, nil))
        ctx.beginPDFPage(nil)
        ctx.draw(try requireValue(image.makeImage()), in: CGRect(x: 0, y: 0, width: 612, height: 500))
        ctx.textPosition = CGPoint(x: 30, y: 600)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Searchable PDF text",
            attributes: [.font: NSFont.systemFont(ofSize: 16)]))
        CTLineDraw(line, ctx)
        ctx.endPDFPage(); ctx.closePDF()
        let before = try Data(contentsOf: src)
        var sizes: [UInt64] = []
        for level in PDFCompressionLevel.allCases {
            let out = try await Converter.perform("pdf.compress", src, pdfLevel: level) { _ in }
            let result = try requireValue(PDFDocument(url: out))
            expectEqual(result.pageCount, 1)
            expectTrue((result.string ?? "").contains("Searchable PDF text"))
            expectEqual(result.page(at: 0)?.bounds(for: .mediaBox),
                        PDFDocument(url: src)?.page(at: 0)?.bounds(for: .mediaBox))
            sizes.append(try Converter.fileBytes(out))
        }
        expectEqual(sizes.count, 3)
        expectTrue(sizes[2] < sizes[1] && sizes[1] < sizes[0] && sizes[0] < before.count)
        expectEqual(try Data(contentsOf: src), before)
        print("Scan bytes: original \(before.count), gentle/balanced/strong \(sizes)")

        // A valid but minimal vector-only PDF can be smaller than a PDFKit rewrite.
        let small = folder.appendingPathComponent("compact.pdf")
        var minimal = "%PDF-1.4\n"
        var offsets: [Int] = []
        for (i, body) in [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] /Contents 4 0 R >>",
            "<< /Length 14 >>\nstream\n0 0 50 50 re f\nendstream"
        ].enumerated() {
            offsets.append(minimal.utf8.count)
            minimal += "\(i + 1) 0 obj\n\(body)\nendobj\n"
        }
        let xref = minimal.utf8.count
        minimal += "xref\n0 5\n0000000000 65535 f \n"
        for offset in offsets { minimal += String(format: "%010d 00000 n \n", offset) }
        minimal += "trailer\n<< /Size 5 /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        let compactBytes = Data(minimal.utf8)
        try compactBytes.write(to: small)
        expectEqual(PDFDocument(url: small)?.pageCount, 1)
        let quick = Catalog.quick(.pdf, count: 1, urls: [small], blocked: [])
        expectEqual(quick.filter { $0.id.hasPrefix("pdf.compress") }.map(\.id), ["pdf.compress"])
        let action = try requireValue(quick.first { $0.id == "pdf.compress" })
        let filesBefore = try Set(FileManager.default.contentsOfDirectory(atPath: folder.path))
        let service = ConverterService()
        var unchanged = 0
        var succeeded = false
        var error: String?
        service.onNoPDFReduction = { unchanged = $0 }
        service.onDone = { _, _, _ in succeeded = true }
        service.onFail = { _, message in error = message }
        var chooserRequests: [[URL]] = []
        service.onChoosePDFCompression = { chooserRequests.append($0) }
        service.run(action, [small])
        expectEqual(chooserRequests, [[small]])
        expectEqual(service.running, 0)
        service.run(action, [small], pdfLevel: .strong)
        for _ in 0..<500 where service.running > 0 { try await Task.sleep(nanoseconds: 10_000_000) }
        expectEqual(service.running, 0)
        expectEqual(unchanged, 1)
        expectTrue(!succeeded && error == nil)
        expectEqual(try Data(contentsOf: small), compactBytes)
        expectEqual(try Set(FileManager.default.contentsOfDirectory(atPath: folder.path)), filesBefore)
        service.run(action, [small])
        expectEqual(chooserRequests, [[small], [small]])
        print("Compact PDF unchanged: \(compactBytes.count) bytes, no duplicate")
    }
    func testInvalidInputsThrow() throws {
        expectError(try Converter.performMulti("multi.pdf", []))
        let bad = folder.appendingPathComponent("bad.jpg")
        try Data("broken".utf8).write(to: bad)
        expectError(try Converter.performMulti("multi.pdf.keep", [try jpeg("good"), bad]))
        let badPDF = folder.appendingPathComponent("bad.pdf")
        try Data("broken".utf8).write(to: badPDF)
        expectError(try Converter.performMulti("multi.pdf.keep", [badPDF]))
    }
}

private struct CheckFailure: Error { let message: String }
private func requireValue<T>(_ value: T?) throws -> T {
    guard let value else { throw CheckFailure(message: "Unexpected nil") }
    return value
}
private func expectTrue(_ value: Bool, line: UInt = #line) { precondition(value, "Check failed at line \(line)") }
private func expectEqual<T: Equatable>(_ a: T, _ b: T) { precondition(a == b, "Values differ") }
private func expectDifferent<T: Equatable>(_ a: T, _ b: T) { precondition(a != b) }
private func expectError<T>(_ body: @autoclosure () throws -> T) {
    do { _ = try body() } catch { return }
    preconditionFailure("Expected conversion error")
}
@main struct PDFChecks {
    @MainActor static func main() async throws {
        let legacy = LegacyFeatureChecks()
        legacy.testLettersRu()
        legacy.testFilesRu()
        legacy.testCyclesRu()
        legacy.testClock()
        legacy.testCompactDuration()
        legacy.testDecodeQEncoding()
        legacy.testDecodeBase64()
        legacy.testDecodeUnknownStays()
        legacy.testDisplayName()
        legacy.testHeaderBlockParse()
        legacy.testParseTableSimple()
        legacy.testParseTableQuoted()
        legacy.testOrderedLikeFinder()
        legacy.testFinalURL()
        print("PASS: 14 legacy checks: mail headers, table parsing, time formatting, ordering and downloads")

        let tests = PDFConversionTests()
        try tests.setUpWithError()
        defer { try? tests.tearDownWithError() }
        try await tests.testJPEGToPDF()
        print("PASS: JPEG to PDF, original preserved, unique output")
        try tests.testMergePDFsPreservesPagesAndOrder()
        print("PASS: merge PDFs, page dimensions and order")
        try tests.testMixedImagesAndPDF()
        print("PASS: mixed images and PDFs")
        try await tests.testPDFCompression()
        print("PASS: PDF compression, searchable text, page geometry, original preserved, no duplicate, single drop action")
        try tests.testInvalidInputsThrow()
        print("PASS: empty and corrupt inputs report errors")
    }
}


/// Чистые функции приложения: склонения, разбор почтовых заголовков, таблиц, форматирование.
@MainActor
final class LegacyFeatureChecks {

    // MARK: Склонения

    func testLettersRu() {
        expectEqual(AppModel.lettersRu(1), "новое письмо")
        expectEqual(AppModel.lettersRu(3), "новых письма")
        expectEqual(AppModel.lettersRu(5), "новых писем")
        expectEqual(AppModel.lettersRu(11), "новых писем")
        expectEqual(AppModel.lettersRu(21), "новое письмо")
        expectEqual(AppModel.lettersRu(23), "новых письма")
        expectEqual(AppModel.lettersRu(111), "новых писем")
    }

    func testFilesRu() {
        expectEqual(Cleanup.filesRu(1), "файл")
        expectEqual(Cleanup.filesRu(2), "файла")
        expectEqual(Cleanup.filesRu(5), "файлов")
        expectEqual(Cleanup.filesRu(12), "файлов")
        expectEqual(Cleanup.filesRu(22), "файла")
    }

    func testCyclesRu() {
        expectEqual(MonitorView.cyclesRu(1), "цикл")
        expectEqual(MonitorView.cyclesRu(3), "цикла")
        expectEqual(MonitorView.cyclesRu(11), "циклов")
        expectEqual(MonitorView.cyclesRu(101), "цикл")
    }

    // MARK: Время

    func testClock() {
        expectEqual(Fmt.clock(0), "0:00")
        expectEqual(Fmt.clock(65), "1:05")
        expectEqual(Fmt.clock(3599), "59:59")
        expectEqual(Fmt.clock(3600), "1:00:00")
        expectEqual(Fmt.clock(3661), "1:01:01")
        expectEqual(Fmt.clock(.nan), "0:00")     // не-число не должно падать
        expectEqual(Fmt.clock(-5), "0:00")
    }

    func testCompactDuration() {
        Lang.modeForTests = "ru"
        expectEqual(Fmt.compactDuration(45), "0 мин")
        expectEqual(Fmt.compactDuration(300), "5 мин")
        expectEqual(Fmt.compactDuration(3900), "1 ч 5 мин")
        expectEqual(Fmt.compactDuration(180_000), "2 д 2 ч")
        Lang.modeForTests = nil
    }

    // MARK: Заголовки писем

    func testDecodeQEncoding() {
        expectEqual(MailHeaders.decodeWords("=?utf-8?Q?=D0=98=D0=B2=D0=B0=D0=BD?="), "Иван")
        expectEqual(MailHeaders.decodeWords("=?utf-8?Q?=D0=9F=D1=80=D0=B8=D0=B2=D0=B5=D1=82_?= =?utf-8?Q?=D0=BC=D0=B8=D1=80?="), "Привет мир")
    }

    func testDecodeBase64() {
        expectEqual(MailHeaders.decodeWords("=?UTF-8?B?0J/RgNC40LLQtdGC?="), "Привет")
        // хвостовой «=» иногда отрезан — дополняем сами
        expectEqual(MailHeaders.decodeWords("=?utf-8?B?0J/RgNC40LLQtdGCIQ?="), "Привет!")
    }

    func testDecodeUnknownStays() {
        expectEqual(MailHeaders.decodeWords("=?koi8-r?B?8NLJ18XU?="), "Привет")   // koi8-r
        expectEqual(MailHeaders.decodeWords("plain text"), "plain text")
    }

    func testDisplayName() {
        expectEqual(MailHeaders.displayName("\"Иван Петров\" <ivan@x.ru>"), "Иван Петров")
        expectEqual(MailHeaders.displayName("<ivan@x.ru>"), "ivan@x.ru")
        expectEqual(MailHeaders.displayName("ivan@x.ru"), "ivan@x.ru")
    }

    func testHeaderBlockParse() {
        let block = "From: =?utf-8?Q?=D0=98=D0=B2=D0=B0=D0=BD?= <ivan@x.ru>\r\nSubject: =?utf-8?B?0J/RgNC40LLQtdGC?=\r\n\tпродолжение\r\nDate: today"
        let r = MailHeaders.parse(block)
        expectEqual(r.from, "Иван")
        expectEqual(r.subject, "Привет продолжение")
    }

    // MARK: Таблицы

    func testParseTableSimple() {
        expectEqual(Converter.parseTable("a,b\n1,2", delimiter: ","), [["a", "b"], ["1", "2"]])
    }

    func testParseTableQuoted() {
        expectEqual(Converter.parseTable("\"a,b\",c", delimiter: ","), [["a,b", "c"]])
        expectEqual(Converter.parseTable("\"he said \"\"hi\"\"\",x", delimiter: ","), [["he said \"hi\"", "x"]])
        expectEqual(Converter.parseTable("\"line1\nline2\",z", delimiter: ","), [["line1\nline2", "z"]])
    }

    // MARK: Прочее

    func testOrderedLikeFinder() {
        let a = URL(fileURLWithPath: "/x/10.jpg"), b = URL(fileURLWithPath: "/x/2.jpg")
        expectEqual(Converter.ordered("multi.pdf", [a, b]).map(\.lastPathComponent), ["2.jpg", "10.jpg"])
        // порядок пользователя в окне сборки не трогаем
        expectEqual(Converter.ordered("multi.pdf.keep", [a, b]).map(\.lastPathComponent), ["10.jpg", "2.jpg"])
    }

    func testFinalURL() {
        expectEqual(DownloadsMonitor.finalURL(URL(fileURLWithPath: "/d/f.zip.crdownload")).lastPathComponent, "f.zip")
        expectEqual(DownloadsMonitor.finalURL(URL(fileURLWithPath: "/d/f.pdf.download")).lastPathComponent, "f.pdf")
        expectEqual(DownloadsMonitor.finalURL(URL(fileURLWithPath: "/d/f.part")).lastPathComponent, "f")
        expectEqual(DownloadsMonitor.finalURL(URL(fileURLWithPath: "/d/f.zip")).lastPathComponent, "f.zip")
    }
}
