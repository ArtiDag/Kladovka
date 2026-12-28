import AppKit
import AVFoundation
import ImageIO
import PDFKit
import Quartz
import UniformTypeIdentifiers
import Vision

// MARK: - Типы файлов и действия

enum FileKind: Equatable {
    case image, pdf, video, audio, document, archive, subtitle, table, other

    static func of(_ url: URL) -> FileKind {
        var dir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &dir), dir.boolValue { return .other }
        let ext = url.pathExtension.lowercased()
        if ["docx", "doc", "rtf", "txt", "md", "markdown", "odt", "html", "htm"].contains(ext) { return .document }
        if ["zip", "tar", "gz", "tgz"].contains(ext) { return .archive }
        if ["srt", "vtt"].contains(ext) { return .subtitle }
        if ["csv", "tsv"].contains(ext) { return .table }
        guard let t = UTType(filenameExtension: ext) else { return .other }
        if t.conforms(to: .pdf) { return .pdf }
        if t.conforms(to: .image) { return .image }
        if t.conforms(to: .movie) { return .video }
        if t.conforms(to: .audio) { return .audio }
        return .other
    }

    /// Общий тип для нескольких файлов: все одного вида — он, иначе «разное».
    static func of(_ urls: [URL]) -> FileKind {
        let kinds = Set(urls.map { of($0) })
        return kinds.count == 1 ? kinds.first! : .other
    }
}

enum ConvertMode: Hashable { case formats, tools, actions }

struct ConvertAction: Identifiable, Equatable {
    let id: String
    let title: String
    let symbol: String
    var needsFFmpeg = false
    var needsMacOS14 = false
    var needsSpeech = false   // распознавание речи: macOS 26
    var encoder: String?   // нужный кодировщик ffmpeg: бывает, что ffmpeg собран без него

    var available: Bool {
        (!needsFFmpeg || (Converter.ffmpeg != nil && encoder.map { Converter.readyEncoders.contains($0) } ?? true))
            && (!needsSpeech || SpeechText.isSupported)
            && (!needsMacOS14 || ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 14, minorVersion: 0, patchVersion: 0)))
    }

    /// Почему недоступно или что стоит знать заранее — подпись под названием.
    var hint: String? {
        if needsFFmpeg && Converter.ffmpeg == nil { return "ffmpeg" }
        if needsFFmpeg && !available { return tr("нет в ffmpeg", "not in ffmpeg") }
        if !available { return needsSpeech ? "macOS 26" : "macOS 14" }
        if id == "vid.gif" { return tr("до \(Int(Converter.gifSeconds)) с", "up to \(Int(Converter.gifSeconds)) s") }
        return nil
    }
}

/// Что можно сделать с файлами: форматы, инструменты, действия (клавиши — WheelShortcuts).
enum Catalog {
    private static func a(_ id: String, _ title: String, _ symbol: String, ff: Bool = false, os14: Bool = false, enc: String? = nil) -> ConvertAction {
        ConvertAction(id: id, title: title, symbol: symbol, needsFFmpeg: ff || enc != nil, needsMacOS14: os14, encoder: enc)
    }

    private static func speech(_ id: String) -> ConvertAction {
        ConvertAction(id: id, title: tr("В текст", "To text"), symbol: "text.bubble", needsSpeech: true)
    }

    static func actions(_ kind: FileKind, count: Int, mode: ConvertMode) -> [ConvertAction] {
        // несколько картинок или PDF: к обычным форматам добавляем «Один PDF» в двух порядках
        // несколько PDF: в колесе один пункт «PDF» — порядок и раскладку задаём уже в чёлке
        if mode == .formats, count > 1, kind == .pdf {
            return multi(count)
        }
        // несколько картинок: пакетные форматы и один пункт «PDF» (тоже в чёлке)
        if mode == .formats, count > 1, kind == .image {
            return actions(kind, count: 1, mode: .formats).filter { $0.id != "to.pdf" } + multi(count)
        }
        switch mode {
        case .actions:
            return [a("act.airdrop", "AirDrop", "airplayaudio"),
                    a("act.path", tr("Путь", "Path"), "doc.on.clipboard"),
                    a("act.terminal", tr("Терминал", "Terminal"), "terminal"),
                    a("act.reveal", "Finder", "folder"),
                    a("zip", "ZIP", "doc.zipper")]
        case .formats:
            switch kind {
            case .image:
                return [a("to.jpg", "JPG", "photo"), a("to.png", "PNG", "photo"), a("to.heic", "HEIC", "photo"), a("to.bmp", "BMP", "photo"),
                        a("to.webp", "WEBP", "photo", enc: "libwebp"), a("to.pdf", "PDF", "doc.richtext"), a("to.avif", "AVIF", "photo"),
                        a("to.tiff", "TIFF", "photo"), a("to.gif", "GIF", "photo")]
            case .pdf:
                return [a("pdf.png", "PNG", "photo"), a("pdf.jpg", "JPG", "photo"), a("pdf.txt", "TXT", "doc.plaintext"),
                        a("pdf.docx", "DOCX", "doc.text"), a("pdf.rtf", "RTF", "doc.text"), a("pdf.html", "HTML", "chevron.left.forwardslash.chevron.right")]
            case .video:
                return [a("vid.mp4", "MP4", "film"), a("vid.mov", "MOV", "film"), a("vid.gif", "GIF", "photo.stack"),
                        a("vid.mp3", "MP3", "music.note", enc: "libmp3lame"), a("vid.m4a", "M4A", "music.note"), a("vid.mkv", "MKV", "film", ff: true),
                        a("vid.webm", "WEBM", "film", enc: "libvpx-vp9"), a("vid.avi", "AVI", "film", ff: true)]
            case .audio:
                return [a("aud.mp3", "MP3", "music.note", enc: "libmp3lame"), a("aud.m4a", "M4A", "music.note"), a("aud.wav", "WAV", "waveform"),
                        a("aud.flac", "FLAC", "waveform"), a("aud.aiff", "AIFF", "waveform"), a("aud.ogg", "OGG", "music.note", ff: true),
                        a("aud.opus", "OPUS", "music.note", enc: "libopus")]
            case .document:
                return [a("doc.pdf", "PDF", "doc.richtext"), a("doc.docx", "DOCX", "doc.text"), a("doc.txt", "TXT", "doc.plaintext"),
                        a("doc.rtf", "RTF", "doc.text"), a("doc.html", "HTML", "chevron.left.forwardslash.chevron.right"),
                        a("doc.odt", "ODT", "doc.text"), a("doc.md", "MD", "number"), a("doc.epub", "EPUB", "book")]
            case .subtitle:
                return [a("sub.srt", "SRT", "captions.bubble"), a("sub.vtt", "VTT", "captions.bubble")]
            case .table:
                return [a("tab.csv", "CSV", "tablecells"), a("tab.tsv", "TSV", "tablecells")]
            case .archive:
                return [a("unzip", tr("Распаковать", "Unzip"), "archivebox")]
            case .other:
                return count > 1 ? multi(count) + [a("arc.tar", "TAR", "archivebox")]
                                 : [a("zip", "ZIP", "doc.zipper"), a("arc.tar", "TAR", "archivebox"), a("arc.gz", "GZIP", "archivebox")]
            }
        case .tools:
            var list: [ConvertAction]
            switch kind {
            case .image:
                list = [a("img.compress", tr("Сжать", "Compress"), "arrow.down.right.and.arrow.up.left"),
                        a("img.half", tr("Уменьшить ½", "Resize ½"), "arrow.down.left.and.arrow.up.right"),
                        a("img.nobg", tr("Без фона", "No background"), "person.crop.rectangle", os14: true),
                        a("img.ocr", tr("Текст", "Text"), "text.viewfinder"),
                        a("img.strip", tr("Без метаданных", "No metadata"), "eye.slash"),
                        ImageRotation.action]
            case .pdf:
                list = [a("pdf.compress", tr("Сжать PDF", "Compress PDF"), "arrow.down.right.and.arrow.up.left"),
                        a("pdf.images", tr("В картинки", "To images"), "photo.on.rectangle"),
                        a("pdf.split", tr("Разбить", "Split"), "rectangle.split.3x1")]
            case .video:
                list = [a("vid.720", tr("Сжать 720p", "Compress 720p"), "arrow.down.right.and.arrow.up.left"),
                        a("vid.1080", tr("Сжать 1080p", "Compress 1080p"), "arrow.down.right.and.arrow.up.left"),
                        a("vid.mute", tr("Без звука", "Mute"), "speaker.slash"),
                        speech("vid.text")]
                if count == 1 { list = [VideoTrim.action, VideoTrim.frameAction] + list }
            case .audio:
                list = [a("aud.compress", tr("Сжать", "Compress"), "arrow.down.right.and.arrow.up.left"), speech("aud.text")]
            default:
                list = []
            }
            return list + (count > 1 ? multi(count) : [a("zip", "ZIP", "doc.zipper")])
        }
    }

    private static func multi(_ count: Int) -> [ConvertAction] {
        [a("multi.pdf", "PDF", "doc.on.doc"), a("zip", "ZIP", "doc.zipper")]
    }

    /// Без перевода в тот же формат: JPG-файлу не предлагаем «JPG».
    /// Оставляет только то, что реально сработает: доступные (есть нужный кодировщик и macOS),
    /// не заблокированные по содержимому файла и без перевода в тот же формат.
    static func filtered(_ list: [ConvertAction], for urls: [URL], blocked: Set<String> = []) -> [ConvertAction] {
        guard !urls.isEmpty else { return [] }
        let alias = ["jpeg": "jpg", "htm": "html", "aif": "aiff", "markdown": "md", "tif": "tiff"]
        let exts = Set(urls.map { e in let x = e.pathExtension.lowercased(); return alias[x] ?? x })
        // «в тот же формат» не предлагаем и для новых видов (sub.srt → SRT и т.п.)
        let same: (ConvertAction) -> Bool = { a in
            guard exts.count == 1, let ext = exts.first else { return false }
            let parts = a.id.split(separator: ".")
            return parts.count == 2 && ["to", "vid", "aud", "doc", "sub", "tab"].contains(parts[0]) && parts[1] == ext
        }
        return list.filter { action in
            action.available && !blocked.contains(action.id) && !same(action)
                && (VideoTrim.Tool(actionID: action.id).map { urls.count == 1 && $0.supports(urls[0]) } ?? true)
                && (!action.id.hasPrefix("multi.pdf") || Converter.canCombinePDF(urls))
                && (action.id != "arc.gz" || !urls.contains(where: Converter.isDirectory))
        }
    }

    /// Stable choices for a drag gesture. Usage history still belongs to the
    /// complete catalog, but must not move a radial target under the pointer.
    /// Full format lists remain available from the shelf's context menus.
    static func wheelActions(for urls: [URL], mode: ConvertMode, blocked: Set<String> = []) -> [ConvertAction] {
        wheelPages(for: urls, mode: mode, blocked: blocked).first ?? []
    }

    static let moreID = "wheel.more"

    /// Every page of a long list has the same number of sectors, and «Ещё» keeps
    /// its slot, so turning a page never moves the sector under the pointer.
    static func wheelPages(for urls: [URL], mode: ConvertMode, blocked: Set<String> = []) -> [[ConvertAction]] {
        let all = wheelCatalog(for: urls, mode: mode, blocked: blocked)
        let limit = WheelGeometry.maxSectors
        guard !all.isEmpty else { return [] }
        guard all.count > limit else { return [all] }
        let room = limit - 1
        let pages = (all.count + room - 1) / room
        return (0..<pages).map { page in
            let start = min(page * room, all.count - room)
            let last = page == pages - 1
            return Array(all[start..<(start + room)])
                + [a(moreID, last ? tr("Назад", "Back") : tr("Ещё", "More"), last ? "arrow.uturn.backward" : "ellipsis")]
        }
    }

    private static func wheelCatalog(for urls: [URL], mode: ConvertMode, blocked: Set<String>) -> [ConvertAction] {
        guard !urls.isEmpty else { return [] }
        let kind = FileKind.of(urls)
        var source = actions(kind, count: urls.count, mode: mode)
        // Сжатие — самое частое действие с PDF, поэтому оно есть и в первом колесе.
        if mode == .formats, kind == .pdf {
            source = actions(kind, count: urls.count, mode: .tools).filter { $0.id == "pdf.compress" } + source
        }
        var all = filtered(source, for: urls, blocked: blocked)
        // ZIP есть и в «Действиях»: не занимаем им место, если из-за него нужна вторая страница.
        if mode == .tools, all.count > WheelGeometry.maxSectors { all.removeAll { $0.id == "zip" } }
        let preferred: [String]
        switch (mode, kind) {
        case (.formats, .image):
            preferred = ["to.jpg", "to.png", urls.count > 1 ? "multi.pdf" : "to.pdf", "to.heic", "to.webp", "to.tiff", "to.gif", "to.avif", "to.bmp", "zip"]
        case (.formats, .video):
            preferred = ["vid.mp4", "vid.mov", "vid.gif", "vid.mp3", "vid.m4a", "vid.webm", "vid.mkv", "vid.avi"]
        case (.formats, .audio):
            preferred = ["aud.mp3", "aud.m4a", "aud.wav", "aud.flac", "aud.aiff", "aud.opus", "aud.ogg"]
        case (.formats, .document):
            preferred = ["doc.pdf", "doc.docx", "doc.txt", "doc.rtf", "doc.md", "doc.html", "doc.odt", "doc.epub"]
        case (.formats, .pdf):
            preferred = ["pdf.compress", "multi.pdf", "pdf.jpg", "pdf.png", "pdf.txt", "pdf.docx", "pdf.html", "pdf.rtf", "zip"]
        case (.tools, .pdf):
            preferred = ["pdf.compress", "pdf.images", "pdf.split", "multi.pdf", "zip"]
        default:
            preferred = []
        }
        let first = preferred.compactMap { id in all.first { $0.id == id } }
        return first + all.filter { action in !first.contains(where: { $0.id == action.id }) }
    }

    /// Самые частые действия для зон в чёлке.
    static func quick(_ kind: FileKind, count: Int, urls: [URL], blocked: Set<String>) -> [ConvertAction] {
        let all = filtered(actions(kind, count: count, mode: .formats) + actions(kind, count: count, mode: .tools), for: urls, blocked: blocked)
        let preferred: [String]
        switch kind {
        case .image: preferred = ["img.compress", "to.jpg", "to.png", count > 1 ? "multi.pdf" : "to.pdf", "img.nobg"]
        case .video: preferred = [VideoTrim.actionID, "vid.720", "vid.text", "vid.mp4", "vid.gif", "vid.m4a", "vid.mp3"]
        case .audio: preferred = ["aud.text", "aud.mp3", "aud.m4a", "aud.compress", "aud.wav"]
        case .pdf: preferred = ["pdf.compress", count > 1 ? "multi.pdf" : "pdf.images"]
        case .document: preferred = ["doc.pdf", "doc.docx", "doc.txt", "doc.md"]
        case .archive: preferred = ["unzip"]
        case .subtitle: preferred = ["sub.srt", "sub.vtt"]
        case .table: preferred = ["tab.csv", "tab.tsv"]
        case .other: preferred = ["zip", "multi.pdf"]
        }
        return preferred.compactMap { id in all.first { $0.id == id } }
    }

    // MARK: Что выбирают чаще — то ближе к верху колеса

    static let usageKey = "converterUsage"

    static func noteUse(_ id: String) {
        var u = UserDefaults.standard.dictionary(forKey: usageKey) as? [String: Int] ?? [:]
        u[id, default: 0] += 1
        UserDefaults.standard.set(u, forKey: usageKey)
    }

    static func sortedByUse(_ list: [ConvertAction]) -> [ConvertAction] {
        let u = UserDefaults.standard.dictionary(forKey: usageKey) as? [String: Int] ?? [:]
        return list.enumerated().sorted { l, r in
            let a = u[l.element.id] ?? 0, b = u[r.element.id] ?? 0
            return a != b ? a > b : l.offset < r.offset
        }.map(\.element)
    }
}

// MARK: - Движок

struct ConvertError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }

    private static var noSpace: String { tr("на диске не хватает места", "not enough disk space") }
    private static var noAccess: String { tr("нет доступа к файлу или папке", "no access to the file or folder") }
    static var damaged: String { tr("файл повреждён или сохранён в необычном формате", "the file is damaged or in an unusual format") }

    /// Ошибка macOS человеку ни о чём не говорит: на экран — простая причина, в журнал — как есть.
    static func readable(_ error: Error) -> ConvertError {
        if let known = error as? ConvertError { return known }
        let e = error as NSError
        guard [NSCocoaErrorDomain, NSPOSIXErrorDomain, NSOSStatusErrorDomain, AVFoundationErrorDomain, "CoreMediaErrorDomain"].contains(e.domain) else {
            return ConvertError(error.localizedDescription)
        }
        Log.write("Конвертер: \(e.domain) \(e.code) — \(e.localizedDescription)")
        let causes = [e] + [e.userInfo[NSUnderlyingErrorKey] as? NSError].compactMap { $0 }
        func has(_ domain: String, _ codes: Int...) -> Bool { causes.contains { $0.domain == domain && codes.contains($0.code) } }
        if has(NSCocoaErrorDomain, NSFileWriteOutOfSpaceError) || has(NSPOSIXErrorDomain, Int(ENOSPC)) || has(AVFoundationErrorDomain, AVError.Code.diskFull.rawValue) { return ConvertError(noSpace) }
        if has(NSCocoaErrorDomain, NSFileReadNoPermissionError, NSFileWriteNoPermissionError, NSFileWriteVolumeReadOnlyError) || has(NSPOSIXErrorDomain, Int(EACCES), Int(EPERM), Int(EROFS)) { return ConvertError(noAccess) }
        if has(NSCocoaErrorDomain, NSFileReadNoSuchFileError, NSFileNoSuchFileError) || has(NSPOSIXErrorDomain, Int(ENOENT)) { return ConvertError(tr("файл уже переместили или удалили", "the file was moved or deleted")) }
        if has(AVFoundationErrorDomain, AVError.Code.contentIsProtected.rawValue) { return ConvertError(tr("файл защищён от копирования", "the file is copy-protected")) }
        return ConvertError(damaged)
    }

    /// То же для ditto, tar, afconvert и ffmpeg: они всегда отвечают по-английски.
    static func tool(_ log: String, else fallback: String = damaged) -> ConvertError {
        Log.write("Конвертер: \(log.trimmed.suffix(400))")
        let text = log.lowercased()
        if text.contains("no space left") { return ConvertError(noSpace) }
        if ["permission denied", "operation not permitted", "read-only file system"].contains(where: text.contains) { return ConvertError(noAccess) }
        if text.contains("encryption key") || text.contains("passphrase") { return ConvertError(tr("архив защищён паролем", "the archive is password-protected")) }
        return ConvertError(fallback)
    }
}

enum PDFCompressionLevel: String, CaseIterable, Identifiable, Sendable {
    case gentle, balanced, strong

    var id: Self { self }
    var title: String {
        switch self {
        case .gentle: return tr("Мягкое", "Gentle")
        case .balanced: return tr("Среднее", "Balanced")
        case .strong: return tr("Сильное", "Strong")
        }
    }
    var detail: String {
        switch self {
        case .gentle: return tr("Больше деталей", "More detail")
        case .balanced: return tr("Размер и качество", "Size and quality")
        case .strong: return tr("Меньше файл", "Smaller file")
        }
    }
    var settings: (dpi: Int, quality: Double) {
        switch self {
        case .gentle: return (200, 0.85)
        case .balanced: return (144, 0.65)
        case .strong: return (72, 0.35)
        }
    }
}

/// Всё на встроенных средствах macOS (ImageIO, AVFoundation, PDFKit, Vision, afconvert, ditto).
/// ffmpeg — только для форматов, которых в macOS нет (MP3, MKV, WebM, AVI, OGG, Opus, WebP), и только если он установлен.
/// Оригинал не меняется: результат кладётся рядом с ним.
enum Converter {
    static let ffmpeg: String? = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }

    /// Кодировщики, если их уже узнали (в фоне при запуске). Для интерфейса: не ждёт и ничего не запускает.
    /// Пока список не готов, форматы с особым кодировщиком просто не показываются.
    nonisolated(unsafe) private(set) static var readyEncoders: Set<String> = []

    /// Узнать кодировщики — один раз и только не на главном потоке.
    static func loadEncoders() {
        let e = ffEncoders
        DispatchQueue.main.async { readyEncoders = e }
    }

    /// Какие кодировщики есть в установленном ffmpeg (сборки бывают без WebP, Vorbis и т.п.).
    static let ffEncoders: Set<String> = {
        guard let ffmpeg else { return [] }
        let (_, out) = Shell.run(ffmpeg, ["-hide_banner", "-encoders"], mergeStderr: false)
        return Set(out.split(separator: "\n").compactMap { line in
            let f = line.split(separator: " ")
            return f.count >= 2 && f[0].count == 6 ? String(f[1]) : nil
        })
    }()

    /// Один файл → один результат (или папка с несколькими).
    static func perform(_ id: String, _ src: URL, pdfLevel: PDFCompressionLevel = .balanced,
                        videoEdit: VideoTrim.Edit? = nil, rotation: ImageRotation? = nil,
                        progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        try Task.checkCancellation()
        switch id {
        // картинки
        case "to.jpg": return try image(src, to: .jpeg, ext: "jpg")
        case "to.png": return try image(src, to: .png, ext: "png")
        case "to.heic": return try image(src, to: .heic, ext: "heic")
        case "to.avif": return try image(src, to: UTType("public.avif") ?? .heic, ext: "avif")
        case "to.tiff": return try image(src, to: .tiff, ext: "tiff")
        case "to.gif": return try image(src, to: .gif, ext: "gif")
        case "to.pdf": return try combinePDF([src])
        case "to.webp": return try await webp(src)
        case "to.bmp": return try image(src, to: UTType("com.microsoft.bmp") ?? .bmp, ext: "bmp")
        case "sub.srt": return try subtitle(src, toVTT: false)
        case "sub.vtt": return try subtitle(src, toVTT: true)
        case "tab.csv": return try table(src, delimiter: ",", ext: "csv")
        case "tab.tsv": return try table(src, delimiter: "\t", ext: "tsv")
        case "doc.epub": return try await epub(src)
        case "arc.tar": return try tarArchive([src])
        case "arc.gz": return try gzipFile(src)
        case "img.compress": return try compressImage(src)
        case "img.half": return try image(src, to: sameFormat(src).type, ext: sameFormat(src).ext, maxPixel: { max($0, $1) / 2 }, suffix: "½")
        case "img.strip": return try image(src, to: sameFormat(src).type, ext: sameFormat(src).ext, maxPixel: { max($0, $1) }, suffix: tr("без метаданных", "no metadata"))
        case ImageRotation.actionID:
            guard let rotation else { throw ConvertError(tr("Сначала выбери угол поворота", "Select a rotation angle first")) }
            return try image(src, to: sameFormat(src).type, ext: sameFormat(src).ext, rotation: rotation,
                             suffix: tr("повёрнуто", "rotated"))
        case "img.nobg":
            guard #available(macOS 14.0, *) else { throw ConvertError(tr("нужна macOS 14", "needs macOS 14")) }
            return try removeBackground(src)
        case "img.ocr": return try recognizeText(src)
        case "aud.text", "vid.text":
            guard #available(macOS 26, *) else { throw ConvertError(tr("нужна macOS 26", "needs macOS 26")) }
            return try saveText(try await SpeechText.transcribe(src, progress: progress), for: src)
        // PDF
        case "pdf.png", "pdf.images": return try pdfToImages(src, type: .png, ext: "png")
        case "pdf.jpg": return try pdfToImages(src, type: .jpeg, ext: "jpg")
        case "pdf.txt": return try pdfToDocument(src, ext: "txt", type: .plain)
        case "pdf.docx": return try pdfToDocument(src, ext: "docx", type: .officeOpenXML)
        case "pdf.rtf": return try pdfToDocument(src, ext: "rtf", type: .rtf)
        case "pdf.html": return try pdfToDocument(src, ext: "html", type: .html)
        case "pdf.split": return try splitPDF(src)
        case "pdf.compress":
            return try compressPDF(src, level: pdfLevel)
        // видео
        case VideoTrim.actionID:
            guard case .trim(let range) = videoEdit, VideoTrim.supports(src) else { throw VideoTrim.unavailable }
            let type: AVFileType = src.pathExtension.lowercased() == "mov" ? .mov : .mp4
            return try await export(src, preset: AVAssetExportPresetHighestQuality, type: type,
                                    ext: src.pathExtension.lowercased(), suffix: tr("обрезано", "trimmed"),
                                    trim: range, progress: progress)
        case "vid.mp4": return try await remux(src, type: .mp4, ext: "mp4", progress: progress)
        case "vid.mov": return try await remux(src, type: .mov, ext: "mov", progress: progress)
        case "vid.m4a": return try await export(src, preset: AVAssetExportPresetAppleM4A, type: .m4a, ext: "m4a", progress: progress)
        case "vid.720": return try await export(src, preset: AVAssetExportPreset1280x720, type: .mp4, ext: "mp4", suffix: "720p", progress: progress)
        case "vid.1080": return try await export(src, preset: AVAssetExportPreset1920x1080, type: .mp4, ext: "mp4", suffix: "1080p", progress: progress)
        case "vid.mute": return try await export(src, preset: AVAssetExportPresetPassthrough, type: .mov, ext: src.pathExtension.lowercased() == "mp4" ? "mp4" : "mov",
                                                 suffix: tr("без звука", "muted"), mute: true, progress: progress)
        case "vid.gif": return try await videoToGIF(src, progress: progress)
        case VideoTrim.frameActionID:
            guard case .frame(let time) = videoEdit else {
                throw ConvertError(tr("Сначала выбери кадр", "Select a frame first"))
            }
            return try await videoFrame(src, at: time)
        case "vid.mp3", "aud.mp3": return try await ff(src, ext: "mp3", ["-vn", "-c:a", "libmp3lame", "-q:a", "2"])
        case "vid.mkv": return try await ff(src, ext: "mkv", ["-c", "copy"])
        case "vid.webm": return try await ff(src, ext: "webm", ["-c:v", "libvpx-vp9", "-b:v", "0", "-crf", "33", "-row-mt", "1", "-c:a", "libopus"])
        case "vid.avi": return try await ff(src, ext: "avi", ["-c:v", "mpeg4", "-q:v", "3", "-c:a", "libmp3lame"])
        // аудио
        case "aud.m4a": return try await afconvert(src, ext: "m4a", ["-f", "m4af", "-d", "aac", "-s", "3", "-q", "127"])
        case "aud.wav": return try await afconvert(src, ext: "wav", ["-f", "WAVE", "-d", "LEI16"])
        case "aud.aiff": return try await afconvert(src, ext: "aiff", ["-f", "AIFF", "-d", "BEI16"])
        case "aud.flac": return try await afconvert(src, ext: "flac", ["-f", "flac", "-d", "flac"])
        case "aud.compress": return try smaller(await afconvert(src, ext: "m4a", ["-f", "m4af", "-d", "aac", "-s", "3", "-q", "50"], suffix: tr("сжато", "compressed")), than: src)
        case "aud.ogg":
            // libvorbis есть не в каждой сборке — тогда встроенный кодировщик (он только стерео)
            return try await ff(src, ext: "ogg", ffEncoders.contains("libvorbis") ? ["-vn", "-c:a", "libvorbis", "-q:a", "5"]
                                                                            : ["-vn", "-c:a", "vorbis", "-strict", "-2", "-ac", "2"])
        case "aud.opus": return try await ff(src, ext: "opus", ["-vn", "-c:a", "libopus", "-b:a", "128k"])
        // документы
        case "doc.pdf": return try await documentToPDF(src)
        case "doc.docx": return try await document(src, ext: "docx", type: .officeOpenXML)
        case "doc.txt": return try await document(src, ext: "txt", type: .plain)
        case "doc.rtf": return try await document(src, ext: "rtf", type: .rtf)
        case "doc.html": return try await document(src, ext: "html", type: .html)
        case "doc.odt": return try await document(src, ext: "odt", type: .openDocument)
        case "doc.md": return try await documentToMarkdown(src)
        // архивы
        case "zip": return try zip([src])
        case "unzip": return try extract(src)
        default: throw ConvertError(tr("это действие для таких файлов не подходит", "not available for this file"))
        }
    }

    /// Несколько файлов → один результат.
    static func performMulti(_ id: String, _ urls: [URL]) throws -> URL {
        switch id {
        case "zip": return try zip(urls)
        case "arc.tar": return try tarArchive(urls)
        case "multi.pdf", "multi.pdf.keep": return try combinePDF(ordered(id, urls))
        default: throw ConvertError(tr("это действие для нескольких файлов не подходит", "not available for several files"))
        }
    }

    /// Порядок файлов: по имени, как в Finder (2 раньше 10). «multi.pdf.keep» — порядок, который
    /// пользователь задал сам в окне сборки PDF, его не трогаем.
    static func ordered(_ id: String, _ urls: [URL]) -> [URL] {
        if id == "multi.pdf.keep" { return urls }
        return urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    static func isMulti(_ id: String) -> Bool { id.hasPrefix("multi.pdf") }

    static func isDirectory(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
    }

    /// Eligibility for the composer, including a mixed batch of images and PDFs.
    /// A single eligible file is also valid for the engine's existing copy-to-PDF path.
    static func canCombinePDF(_ urls: [URL]) -> Bool {
        !urls.isEmpty && urls.allSatisfy { url in
            url.isFileURL && !isDirectory(url) && [.image, .pdf].contains(FileKind.of(url))
        }
    }

    /// Content-sensitive preflight for the chosen wheel action. This can open a
    /// PDF or recognize an image, so callers run it away from the main thread.
    static func requiresContentValidation(actionID id: String, urls: [URL]) -> Bool {
        if id.hasPrefix("multi.pdf") { return true }
        guard urls.count == 1, let file = urls.first else { return false }
        switch FileKind.of(file) {
        case .pdf: return id.hasPrefix("pdf.")
        case .image: return id == "img.ocr" || id == "img.nobg"
        default: return false
        }
    }

    static func acceptsContent(actionID id: String, urls: [URL]) -> Bool {
        guard !urls.isEmpty, urls.allSatisfy({ $0.isFileURL && FileManager.default.fileExists(atPath: $0.path) }) else { return false }
        if id.hasPrefix("multi.pdf") {
            guard canCombinePDF(urls) else { return false }
            return urls.filter { FileKind.of($0) == .pdf }.allSatisfy { !blockedActions([$0]).contains("multi.pdf") }
        }
        if id == "arc.gz", urls.contains(where: isDirectory) { return false }
        if id.hasPrefix("pdf.") {
            return urls.allSatisfy { FileKind.of($0) == .pdf && !blockedActions([$0]).contains(id) }
        }
        if id == "img.ocr" || id == "img.nobg" {
            return urls.allSatisfy { FileKind.of($0) == .image && !blockedActions([$0]).contains(id) }
        }
        return true
    }

    /// Действия, которые для этого файла заведомо не сработают: в файле нет нужного.
    /// Например, «Разбить» — только если страниц больше одной, «в текст» — только если в PDF есть текст.
    /// Вызывать не на главном потоке: открывает файл и при необходимости распознаёт картинку.
    static func blockedActions(_ urls: [URL]) -> Set<String> {
        guard let first = urls.first, urls.count == 1 else { return [] }
        var blocked = Set<String>()
        switch FileKind.of(first) {
        case .pdf:
            guard let doc = PDFDocument(url: first), !doc.isLocked else {
                return ["pdf.png", "pdf.jpg", "pdf.images", "pdf.txt", "pdf.docx", "pdf.rtf", "pdf.html", "pdf.split", "multi.pdf"]
            }
            if doc.pageCount < 2 { blocked.insert("pdf.split") }
            if (doc.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                blocked.formUnion(["pdf.txt", "pdf.docx", "pdf.rtf", "pdf.html"])
            }
        case .image:
            if recognizedText(first).isEmpty { blocked.insert("img.ocr") }
            if !hasForeground(first) { blocked.insert("img.nobg") }
        default:
            break
        }
        return blocked
    }

    private static func recognizedText(_ src: URL) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.recognitionLanguages = ["ru-RU", "en-US"]
        guard (try? VNImageRequestHandler(url: src).perform([request])) != nil else { return "" }
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    }

    private static func hasForeground(_ src: URL) -> Bool {
        guard #available(macOS 14.0, *) else { return false }
        let handler = VNImageRequestHandler(url: src)
        let request = VNGenerateForegroundInstanceMaskRequest()
        guard (try? handler.perform([request])) != nil else { return false }
        return !(request.results?.first?.allInstances.isEmpty ?? true)
    }

    // MARK: Куда сохранять

    /// Рядом с оригиналом; если туда нельзя писать — в «Загрузки». Имя не затирает существующие файлы.
    static func output(for src: URL, ext: String, suffix: String? = nil, directory: Bool = false) -> URL {
        let fm = FileManager.default
        var dir = src.deletingLastPathComponent()
        if !fm.isWritableFile(atPath: dir.path) { dir = fm.urls(for: .downloadsDirectory, in: .userDomainMask)[0] }
        let base = src.deletingPathExtension().lastPathComponent + (suffix.map { " (\($0))" } ?? "")
        func make(_ name: String) -> URL {
            directory ? dir.appendingPathComponent(name, isDirectory: true) : dir.appendingPathComponent(name).appendingPathExtension(ext)
        }
        var url = make(base)
        var n = 2
        while fm.fileExists(atPath: url.path) || (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil
                || url.standardizedFileURL == src.standardizedFileURL {
            url = make("\(base) \(n)")
            n += 1
        }
        return url
    }

    // MARK: Картинки

    private static let writableTypes = Set(CGImageDestinationCopyTypeIdentifiers() as? [String] ?? [])

    /// Тот же формат, если macOS умеет его записывать; иначе (SVG, WebP) — PNG.
    private static func sameFormat(_ src: URL) -> (type: UTType, ext: String) {
        guard let type = UTType(filenameExtension: src.pathExtension.lowercased()), writableTypes.contains(type.identifier) else { return (.png, "png") }
        return (type, src.pathExtension)
    }

    /// SVG в ImageIO не открывается: рисуем его в чёткую картинку и работаем с ней.
    private static func imageSource(_ src: URL) -> CGImageSource? {
        guard UTType(filenameExtension: src.pathExtension.lowercased()) == .svg else { return CGImageSourceCreateWithURL(src as CFURL, nil) }
        guard let image = NSImage(contentsOf: src), image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = max(1, 2048 / max(image.size.width, image.size.height))
        let width = Int((image.size.width * scale).rounded()), height = Int((image.size.height * scale).rounded())
        guard width > 0, height > 0, max(width, height) <= 16_384,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        let data = NSMutableData()
        guard let drawn = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, drawn, nil)
        return CGImageDestinationFinalize(destination) ? CGImageSourceCreateWithData(data, nil) : nil
    }

    /// «Сжать» не должно оставлять рядом файл больше исходного.
    private static func smaller(_ out: URL, than src: URL) throws -> URL {
        guard try fileBytes(out) >= fileBytes(src) else { return out }
        try? FileManager.default.removeItem(at: out)
        throw ConvertError(tr("файл уже хорошо сжат, меньше не стал", "the file is already well compressed"))
    }

    /// Конвертация через ImageIO. Без изменения пикселей метаданные и ориентация переносятся как есть;
    /// при уменьшении, повороте или «без метаданных» картинка перерисовывается с учётом ориентации.
    static func image(_ src: URL, to type: UTType, ext: String, quality: Double = 0.9,
                      maxPixel: ((Int, Int) -> Int)? = nil, rotation: ImageRotation? = nil, suffix: String? = nil) throws -> URL {
        guard let source = imageSource(src) else { throw ConvertError(tr("не открывается картинка", "can't open the image")) }
        if type == .gif, isAnimatedGIF(source) {
            return try animatedGIF(source, src: src, ext: ext, maxPixel: maxPixel, rotation: rotation, suffix: suffix)
        }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let w = props[kCGImagePropertyPixelWidth] as? Int ?? 0, h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        let alpha = props[kCGImagePropertyHasAlpha] as? Bool ?? false
        var limit = maxPixel?(w, h)
        if type == UTType("com.microsoft.ico") { limit = min(limit ?? 256, 256) }
        // JPEG без прозрачности: прозрачный фон станет белым, а не чёрным
        let flatten = alpha && type == .jpeg

        let staging = try rotation.map { _ in try StagedMediaOutput(source: src, ext: ext, suffix: suffix) }
        defer { staging?.cleanUp() }
        let out = staging?.file ?? output(for: src, ext: ext, suffix: suffix)
        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, type.identifier as CFString, 1, nil) else {
            throw ConvertError(tr("формат \(ext.uppercased()) не поддерживается", "\(ext.uppercased()) isn't supported"))
        }
        let opts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        if limit == nil, rotation == nil, !flatten {
            CGImageDestinationAddImageFromSource(dest, source, 0, opts as CFDictionary)
        } else {
            let thumb: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                          kCGImageSourceCreateThumbnailWithTransform: true,
                                          kCGImageSourceShouldCacheImmediately: true,
                                          kCGImageSourceThumbnailMaxPixelSize: max(limit ?? max(w, h), 1)]
            guard var img = CGImageSourceCreateThumbnailAtIndex(source, 0, thumb as CFDictionary) else { throw ConvertError(tr("не читается картинка", "can't read the image")) }
            if let rotation {
                guard let result = rotated(img, by: rotation) else {
                    throw ConvertError(tr("Не удалось повернуть изображение", "Couldn't rotate the image"))
                }
                img = result
            }
            if flatten, let f = onWhite(img) { img = f }
            CGImageDestinationAddImage(dest, img, opts as CFDictionary)
        }
        guard CGImageDestinationFinalize(dest) else {
            try? FileManager.default.removeItem(at: out)
            throw ConvertError(tr("не получилось сохранить \(ext.uppercased())", "couldn't save \(ext.uppercased())"))
        }
        if let staging { return try staging.commit() }
        return out
    }

    private static func isAnimatedGIF(_ source: CGImageSource) -> Bool {
        CGImageSourceGetType(source) == UTType.gif.identifier as CFString && CGImageSourceGetCount(source) > 1
    }

    /// Анимированный GIF: обрабатываем каждый кадр, сохраняя длительности и число повторов.
    private static func animatedGIF(_ source: CGImageSource, src: URL, ext: String, maxPixel: ((Int, Int) -> Int)?,
                                    rotation: ImageRotation?, suffix: String?) throws -> URL {
        let count = CGImageSourceGetCount(source)
        let failed = ConvertError(tr("не получилось сохранить GIF", "couldn't save the GIF"))
        let staging = try StagedMediaOutput(source: src, ext: ext, suffix: suffix)
        defer { staging.cleanUp() }
        guard let dest = CGImageDestinationCreateWithURL(staging.file as CFURL, UTType.gif.identifier as CFString, count, nil) else { throw failed }
        func gif(_ properties: CFDictionary?) -> [CFString: Any] {
            (properties as? [CFString: Any])?[kCGImagePropertyGIFDictionary] as? [CFString: Any] ?? [:]
        }
        // Нет числа повторов — GIF проигрывается один раз; так и оставляем.
        if let loops = gif(CGImageSourceCopyProperties(source, nil))[kCGImagePropertyGIFLoopCount] {
            CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: loops]] as CFDictionary)
        }
        for i in 0..<count {
            try Task.checkCancellation()
            try autoreleasepool {
                guard var frame = CGImageSourceCreateImageAtIndex(source, i, [kCGImageSourceShouldCache: false] as CFDictionary) else {
                    throw ConvertError(tr("не читается картинка", "can't read the image"))
                }
                if let limit = maxPixel?(frame.width, frame.height), limit < max(frame.width, frame.height) {
                    guard let small = scaled(frame, maxPixel: limit) else { throw failed }
                    frame = small
                }
                if let rotation {
                    guard let turned = rotated(frame, by: rotation) else { throw failed }
                    frame = turned
                }
                let timing = gif(CGImageSourceCopyPropertiesAtIndex(source, i, nil))
                let delay = (timing[kCGImagePropertyGIFUnclampedDelayTime] ?? timing[kCGImagePropertyGIFDelayTime]) as? Double ?? 0.1
                CGImageDestinationAddImage(dest, frame, [kCGImagePropertyGIFDictionary: [
                    kCGImagePropertyGIFDelayTime: delay, kCGImagePropertyGIFUnclampedDelayTime: delay]] as CFDictionary)
            }
        }
        guard CGImageDestinationFinalize(dest) else { throw failed }
        return try staging.commit()
    }

    private static func scaled(_ img: CGImage, maxPixel: Int) -> CGImage? {
        let k = Double(max(maxPixel, 1)) / Double(max(img.width, img.height))
        let width = max(Int((Double(img.width) * k).rounded()), 1), height = max(Int((Double(img.height) * k).rounded()), 1)
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    /// Сжатие: JPEG (или HEIC, если есть прозрачность или JPEG не стал меньше) 70 %, не больше 2560 px по длинной стороне.
    private static func compressImage(_ src: URL) throws -> URL {
        if let source = imageSource(src), isAnimatedGIF(source) {
            // Качества у GIF нет, вес даёт размер кадра: на четверть меньше и не больше 800 px.
            return try smaller(animatedGIF(source, src: src, ext: src.pathExtension, maxPixel: { min(max($0, $1) * 3 / 4, 800) },
                                           rotation: nil, suffix: tr("сжато", "compressed")), than: src)
        }
        let alpha = (imageSource(src)
            .flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }?[kCGImagePropertyHasAlpha] as? Bool) ?? false
        func compressed(_ type: UTType, _ ext: String) throws -> URL {
            try smaller(image(src, to: type, ext: ext, quality: 0.7, maxPixel: { min(max($0, $1), 2560) },
                              suffix: tr("сжато", "compressed")), than: src)
        }
        // Фото с iPhone уже в HEIC: JPEG из него обычно больше, тогда остаёмся в HEIC.
        if !alpha, let jpeg = try? compressed(.jpeg, "jpg") { return jpeg }
        return try compressed(.heic, "heic")
    }

    static func rotated(_ img: CGImage, by rotation: ImageRotation) -> CGImage? {
        let w = img.width, h = img.height
        let width = rotation == .halfTurn ? w : h
        let height = rotation == .halfTurn ? h : w
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: CGFloat(width) / 2, y: CGFloat(height) / 2)
        ctx.rotate(by: -CGFloat(rotation.rawValue) * .pi / 2)
        ctx.draw(img, in: CGRect(x: -CGFloat(w) / 2, y: -CGFloat(h) / 2, width: CGFloat(w), height: CGFloat(h)))
        return ctx.makeImage()
    }

    private static func onWhite(_ img: CGImage) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let r = CGRect(x: 0, y: 0, width: img.width, height: img.height)
        ctx.setFillColor(.white)
        ctx.fill(r)
        ctx.draw(img, in: r)
        return ctx.makeImage()
    }

    /// WebP macOS только читает — пишем через ffmpeg (из PNG, чтобы ffmpeg не спотыкался о HEIC).
    private static func webp(_ src: URL) async throws -> URL {
        guard ffmpeg != nil else { throw ConvertError(tr("для WebP нужен ffmpeg", "WebP needs ffmpeg")) }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("NotchHub-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let png = try image(try copy(src, into: tmp), to: .png, ext: "png")
        let staging = try StagedMediaOutput(source: src, ext: "webp")
        defer { staging.cleanUp() }
        try await runFF(png, staging.file, ["-c:v", "libwebp", "-quality", "85"])
        return try staging.commit()
    }

    private static func copy(_ src: URL, into dir: URL) throws -> URL {
        let u = dir.appendingPathComponent(src.lastPathComponent)
        try FileManager.default.copyItem(at: src, to: u)
        return u
    }

    @available(macOS 14.0, *)
    private static func removeBackground(_ src: URL) throws -> URL {
        let handler = VNImageRequestHandler(url: src)
        let request = VNGenerateForegroundInstanceMaskRequest()
        try handler.perform([request])
        guard let obs = request.results?.first, !obs.allInstances.isEmpty else {
            throw ConvertError(tr("на фото не нашлось главного объекта", "no subject found"))
        }
        let buffer = try obs.generateMaskedImage(ofInstances: obs.allInstances, from: handler, croppedToInstancesExtent: false)
        let out = output(for: src, ext: "png", suffix: tr("без фона", "no background"))
        try CIContext().writePNGRepresentation(of: CIImage(cvPixelBuffer: buffer), to: out, format: .RGBA8,
                                               colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        return out
    }

    /// Текст с картинки (русский и английский) — в .txt рядом и в буфер обмена.
    private static func recognizeText(_ src: URL) throws -> URL {
        try saveText(try recognizedText(in: src), for: src)
    }

    /// Текст — рядом с файлом и в буфер обмена.
    private static func saveText(_ text: String, for src: URL) throws -> URL {
        let out = output(for: src, ext: "txt")
        try text.write(to: out, atomically: true, encoding: .utf8)
        DispatchQueue.main.async {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        return out
    }

    static func recognizedText(in src: URL, languages: [String] = []) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        let known = languages.isEmpty ? [] : (try? request.supportedRecognitionLanguages()) ?? []
        let asked = languages.compactMap { code in known.first { $0 == code || $0.hasPrefix(code + "-") } }.filter { !["ru-RU", "en-US"].contains($0) }
        request.recognitionLanguages = asked + ["ru-RU", "en-US"]
        request.usesLanguageCorrection = true
        try VNImageRequestHandler(url: src).perform([request])
        let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        guard !text.isEmpty else { throw ConvertError(tr("текст на картинке не найден", "no text found")) }
        return text
    }

    // MARK: PDF

    private static func openPDF(_ src: URL) throws -> PDFDocument {
        guard let doc = PDFDocument(url: src) else { throw ConvertError(tr("не открывается PDF", "can't open the PDF")) }
        guard !doc.isLocked else { throw ConvertError(tr("PDF защищён паролем", "the PDF is password-protected")) }
        return doc
    }

    enum PDFCompressionOutcome: Error {
        case noReduction
    }

    static func fileBytes(_ url: URL) throws -> UInt64 {
        guard let bytes = (try FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber else {
            throw ConvertError(tr("не удалось узнать размер файла", "couldn't read the file size"))
        }
        return bytes.uint64Value
    }

    /// Recompress embedded images while retaining the original PDF pages.
    /// Publish a new file only after verifying it is smaller and still readable.
    static func compressPDF(_ src: URL, level: PDFCompressionLevel) throws -> URL {
        let doc = try openPDF(src)
        guard doc.pageCount > 0 else { throw ConvertError(tr("в PDF нет страниц", "the PDF has no pages")) }

        // Rewriting a signed or interactive form can invalidate its signature or
        // lose form data even when the pages still look the same.
        if doc.isEncrypted {
            throw ConvertError(tr("PDF защищён паролем", "the PDF is password-protected"))
        }
        if let catalog = doc.documentRef?.catalog {
            var form: CGPDFDictionaryRef?
            var permissions: CGPDFDictionaryRef?
            var fields: CGPDFArrayRef?
            let hasFormFields = CGPDFDictionaryGetDictionary(catalog, "AcroForm", &form)
                && form.map { CGPDFDictionaryGetArray($0, "Fields", &fields) } == true
                && fields.map { CGPDFArrayGetCount($0) > 0 } == true
            if hasFormFields || CGPDFDictionaryGetDictionary(catalog, "Perms", &permissions) {
                throw ConvertError(tr("PDF с формой или подписью нельзя безопасно сжать", "a PDF with a form or signature cannot be safely compressed"))
            }
        }

        let originalBytes = try fileBytes(src)
        let suffix = tr("сжатый", "compressed")
        let directory = output(for: src, ext: "pdf", suffix: suffix).deletingLastPathComponent()
        let staged = directory.appendingPathComponent(".kladovka-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: staged) }

        let structured = PDFImageOptimizer.bundledTool.map {
            (try? PDFImageOptimizer.write(src, to: staged, level: level, tool: $0)) == true
        } ?? false
        if !structured {
            if FileManager.default.fileExists(atPath: staged.path) { try FileManager.default.removeItem(at: staged) }
            let (dpi, quality) = level.settings
            let filterOptions: [String: Any] = [
                "Name": "Kladovka PDF compression", "FilterType": 1,
                "Domains": ["Applications": true],
                "FilterData": ["ColorSettings": ["ImageSettings": [
                    "Compression Quality": quality, "ImageCompression": "ImageJPEGCompress",
                    "ImageScaleSettings": ["ImageResolution": dpi, "ImageScaleInterpolate": true,
                                           "ImageSizeMax": dpi * 20, "ImageSizeMin": 0]
                ]]]
            ]
            guard let filter = QuartzFilter(properties: filterOptions),
                  doc.write(to: staged, withOptions: [PDFDocumentWriteOption(rawValue: "QuartzFilter"): filter]) else {
                throw ConvertError(tr("не получилось записать PDF", "couldn't write the PDF"))
            }

            // Preview's image export options can work on files skipped by
            // QuartzFilter. Require a noticeable saving before choosing them.
            if #available(macOS 13.4, *), level != .gentle, try fileBytes(staged) >= originalBytes {
                try FileManager.default.removeItem(at: staged)
                guard let alternate = PDFDocument(url: src),
                      alternate.write(to: staged, withOptions: [.saveImagesAsJPEGOption: true,
                                                               .optimizeImagesForScreenOption: true]) else {
                    throw PDFCompressionOutcome.noReduction
                }
                let fallbackBytes = try fileBytes(staged)
                guard fallbackBytes < originalBytes,
                      originalBytes - fallbackBytes >= max(1_024, originalBytes / 200) else {
                    throw PDFCompressionOutcome.noReduction
                }
            }
        }
        guard try fileBytes(staged) < originalBytes else {
            throw PDFCompressionOutcome.noReduction
        }
        guard let check = PDFDocument(url: staged), check.pageCount == doc.pageCount else {
            throw ConvertError(tr("не удалось проверить сжатый PDF", "couldn't verify the compressed PDF"))
        }
        for index in 0..<doc.pageCount {
            guard let original = doc.page(at: index), let compressed = check.page(at: index),
                  original.bounds(for: .mediaBox) == compressed.bounds(for: .mediaBox),
                  original.bounds(for: .cropBox) == compressed.bounds(for: .cropBox),
                  original.rotation == compressed.rotation,
                  (original.string ?? "") == (compressed.string ?? ""),
                  original.annotations.count == compressed.annotations.count else {
                throw ConvertError(tr("при сжатии изменилось содержимое PDF", "compression changed the PDF content"))
            }
        }
        let out = output(for: src, ext: "pdf", suffix: suffix)
        try FileManager.default.moveItem(at: staged, to: out)
        return out
    }

    /// Страница → картинка в 2× разрешении. Одна страница — один файл, несколько — папка.
    private static func pdfToImages(_ src: URL, type: UTType, ext: String) throws -> URL {
        let doc = try openPDF(src)
        func render(_ page: PDFPage, to url: URL) throws {
            let box = page.bounds(for: .mediaBox)
            let img = page.thumbnail(of: CGSize(width: box.width * 2, height: box.height * 2), for: .mediaBox)
            guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil),
                  let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
                throw ConvertError(tr("не получилось нарисовать страницу", "couldn't render the page"))
            }
            CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { throw ConvertError(tr("не получилось сохранить", "couldn't save")) }
        }
        if doc.pageCount == 1, let p = doc.page(at: 0) {
            let out = output(for: src, ext: ext)
            try render(p, to: out)
            return out
        }
        let folder = output(for: src, ext: "", suffix: tr("страницы", "pages"), directory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for i in 0..<doc.pageCount {
            guard let p = doc.page(at: i) else { continue }
            try render(p, to: folder.appendingPathComponent(String(format: "%03d", i + 1)).appendingPathExtension(ext))
        }
        return folder
    }

    /// Текст PDF со шрифтами и абзацами, но без вёрстки страниц.
    private static func pdfToDocument(_ src: URL, ext: String, type: NSAttributedString.DocumentType) throws -> URL {
        let doc = try openPDF(src)
        guard let text = doc.selectionForEntireDocument?.attributedString, text.length > 0,
              !text.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ConvertError(tr("в PDF нет текста — похоже, это скан. Попробуй «Текст» на картинке страницы.", "the PDF has no text — probably a scan"))
        }
        let out = output(for: src, ext: ext)
        try write(text, type: type, to: out)
        return out
    }

    private static func splitPDF(_ src: URL) throws -> URL {
        let doc = try openPDF(src)
        guard doc.pageCount > 1 else { throw ConvertError(tr("в PDF одна страница", "the PDF has one page")) }
        let folder = output(for: src, ext: "", suffix: tr("страницы", "pages"), directory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let base = src.deletingPathExtension().lastPathComponent
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i)?.copy() as? PDFPage else { continue }
            let one = PDFDocument()
            one.insert(page, at: 0)
            guard one.write(to: folder.appendingPathComponent("\(base) — \(i + 1).pdf")) else {
                try? FileManager.default.removeItem(at: folder)
                throw ConvertError(tr("не получилось сохранить PDF", "couldn't save the PDF"))
            }
        }
        return folder
    }

    /// Рисуем изображение на A4 через Core Graphics: подходит для фонового потока.
    /// ImageIO учитывает EXIF-ориентацию; крупные фото ограничены по разрешению.
    private static func imagePDF(_ src: URL) throws -> PDFDocument {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 2480]
        guard let source = imageSource(src),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw ConvertError(tr("не читается картинка", "can't read the image"))
        }
        let data = NSMutableData()
        var bounds = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &bounds, nil) else {
            throw ConvertError(tr("не удалось создать страницу PDF", "couldn't create the PDF page"))
        }
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(bounds)
        let margin: CGFloat = 36
        let scale = min((bounds.width - 2 * margin) / CGFloat(image.width),
                        (bounds.height - 2 * margin) / CGFloat(image.height))
        let width = CGFloat(image.width) * scale, height = CGFloat(image.height) * scale
        context.draw(image, in: CGRect(x: (bounds.width - width) / 2, y: (bounds.height - height) / 2,
                                      width: width, height: height))
        context.endPDFPage()
        context.closePDF()
        guard let doc = PDFDocument(data: data as Data), doc.pageCount == 1 else {
            throw ConvertError(tr("не удалось создать страницу PDF", "couldn't create the PDF page"))
        }
        return doc
    }

    /// Картинки и PDF по порядку → один PDF.
    private static func combinePDF(_ urls: [URL]) throws -> URL {
        guard let first = urls.first else { throw ConvertError(tr("нет картинок или PDF", "no images or PDFs")) }
        let result = PDFDocument()
        // PDFKit может читать ресурсы страниц лениво: держим исходные документы до записи.
        var sources: [PDFDocument] = []
        for u in urls {
            switch FileKind.of(u) {
            case .pdf:
                let doc = try openPDF(u)
                sources.append(doc)
                guard doc.pageCount > 0 else { throw ConvertError(tr("в PDF нет страниц", "the PDF has no pages")) }
                for i in 0..<doc.pageCount {
                    guard let p = doc.page(at: i)?.copy() as? PDFPage else {
                        throw ConvertError(tr("не читается страница PDF", "can't read the PDF page"))
                    }
                    result.insert(p, at: result.pageCount)
                }
            case .image:
                let doc = try imagePDF(u)
                sources.append(doc)
                guard let page = doc.page(at: 0)?.copy() as? PDFPage else {
                    throw ConvertError(tr("не читается картинка", "can't read the image"))
                }
                result.insert(page, at: result.pageCount)
            default:
                throw ConvertError(tr("нужны картинки или PDF", "images or PDFs required"))
            }
        }
        let out = output(for: first, ext: "pdf", suffix: urls.count > 1 ? tr("вместе", "combined") : nil)
        let saved = withExtendedLifetime(sources) { result.write(to: out) }
        guard saved else {
            try? FileManager.default.removeItem(at: out)
            throw ConvertError(tr("не получилось сохранить PDF", "couldn't save the PDF"))
        }
        return out
    }

    // MARK: Видео

    /// MOV ↔ MP4: сначала без перекодирования (мгновенно), если кодеки не подходят — с перекодированием.
    private static func remux(_ src: URL, type: AVFileType, ext: String, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        do {
            return try await export(src, preset: AVAssetExportPresetPassthrough, type: type, ext: ext, progress: progress)
        } catch {
            try Task.checkCancellation()
            return try await export(src, preset: AVAssetExportPresetHighestQuality, type: type, ext: ext, progress: progress)
        }
    }

    private static func export(_ src: URL, preset: String, type: AVFileType, ext: String, suffix: String? = nil,
                               mute: Bool = false, trim: VideoTrim.Range? = nil,
                               progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let asset = AVURLAsset(url: src)
        var source: AVAsset = asset
        if mute {
            let comp = AVMutableComposition()
            let duration = try await asset.load(.duration)
            for t in try await asset.loadTracks(withMediaType: .video) {
                let ct = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
                try ct?.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: t, at: .zero)
                ct?.preferredTransform = try await t.load(.preferredTransform)
            }
            source = comp
        }
        guard let session = AVAssetExportSession(asset: source, presetName: preset), session.supportedFileTypes.contains(type) else {
            throw ConvertError(tr("это видео так не сохранить", "can't export this video"))
        }
        if let trim {
            let duration = try await VideoTrim.duration(of: asset)
            guard trim.isValid(for: duration), trim.isEdited(for: duration) else { throw VideoTrim.unavailable }
            session.timeRange = trim.timeRange
        }
        let staging = try StagedMediaOutput(source: src, ext: ext, suffix: suffix)
        defer { staging.cleanUp() }
        session.outputURL = staging.file
        session.outputFileType = type
        session.shouldOptimizeForNetworkUse = true
        let box = SessionBox(session)
        let poll = Task {
            while !Task.isCancelled {
                progress(Double(box.session.progress))
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
        }
        defer { poll.cancel() }
        try Task.checkCancellation()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                box.session.exportAsynchronously { c.resume() }
                if Task.isCancelled { box.session.cancelExport() }
            }
        } onCancel: { box.session.cancelExport() }
        try Task.checkCancellation()
        guard box.session.status == .completed else {
            throw box.session.error.map(ConvertError.readable) ?? ConvertError(tr("не получилось", "failed"))
        }
        return try staging.commit()
    }

    /// GIF длиннее весит сотни мегабайт, поэтому берём начало.
    static let gifSeconds = 15.0

    /// 10 кадров в секунду, до 480 px.
    private static func videoToGIF(_ src: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let asset = AVURLAsset(url: src)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else { throw VideoTrim.unavailable }
        let fps = 10.0
        let count = max(Int(min(duration, gifSeconds) * fps), 1)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 480, height: 480)
        let tolerance = CMTime(seconds: 0.05, preferredTimescale: 600)
        gen.requestedTimeToleranceBefore = tolerance
        gen.requestedTimeToleranceAfter = tolerance
        let staging = try StagedMediaOutput(source: src, ext: "gif")
        defer { staging.cleanUp() }
        guard let dest = CGImageDestinationCreateWithURL(staging.file as CFURL, UTType.gif.identifier as CFString, count, nil) else {
            throw ConvertError(tr("не получилось создать GIF", "couldn't create the GIF"))
        }
        CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let frame = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1 / fps]] as CFDictionary
        for i in 0..<count {
            try Task.checkCancellation()
            let time = CMTime(seconds: Double(i) / fps, preferredTimescale: 600)
            let (img, _) = try await withTaskCancellationHandler {
                try await gen.image(at: time)
            } onCancel: { gen.cancelAllCGImageGeneration() }
            CGImageDestinationAddImage(dest, img, frame)
            progress(Double(i + 1) / Double(count))
        }
        guard CGImageDestinationFinalize(dest) else { throw ConvertError(tr("не получилось сохранить GIF", "couldn't save the GIF")) }
        try Task.checkCancellation()
        return try staging.commit()
    }

    private static func videoFrame(_ src: URL, at time: Double) async throws -> URL {
        let asset = AVURLAsset(url: src)
        let bounds = try await VideoTrim.frameBounds(of: asset)
        guard bounds.contains(time) else { throw ConvertError(tr("Этот момент вне видеодорожки", "This time is outside the video track")) }
        let frame = try await VideoTrim.frame(of: asset, at: time)
        let staging = try StagedMediaOutput(source: src, ext: "png", suffix: tr("кадр", "frame"))
        defer { staging.cleanUp() }
        guard let dest = CGImageDestinationCreateWithURL(staging.file as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw ConvertError(tr("не получилось сохранить кадр", "couldn't save the frame"))
        }
        CGImageDestinationAddImage(dest, frame.image, nil)
        guard CGImageDestinationFinalize(dest) else { throw ConvertError(tr("не получилось сохранить кадр", "couldn't save the frame")) }
        return try staging.commit()
    }

    // MARK: Аудио и ffmpeg

    private static func afconvert(_ src: URL, ext: String, _ args: [String], suffix: String? = nil) async throws -> URL {
        let staging = try StagedMediaOutput(source: src, ext: ext, suffix: suffix)
        defer { staging.cleanUp() }
        let (code, log) = try await Shell.runCancellable("/usr/bin/afconvert", [src.path, staging.file.path] + args)
        guard code == 0 else {
            throw ConvertError.tool(log)
        }
        return try staging.commit()
    }

    private static func ff(_ src: URL, ext: String, _ args: [String]) async throws -> URL {
        guard ffmpeg != nil else { throw ConvertError(tr("для \(ext.uppercased()) нужен ffmpeg", "\(ext.uppercased()) needs ffmpeg")) }
        let staging = try StagedMediaOutput(source: src, ext: ext)
        defer { staging.cleanUp() }
        try await runFF(src, staging.file, args)
        return try staging.commit()
    }

    private static func runFF(_ src: URL, _ out: URL, _ args: [String]) async throws {
        guard let ffmpeg else { throw ConvertError(tr("нужен ffmpeg", "needs ffmpeg")) }
        let (code, log) = try await Shell.runCancellable(ffmpeg, ["-hide_banner", "-loglevel", "error", "-nostdin", "-y", "-i", src.path] + args + [out.path])
        guard code == 0 else {
            throw ConvertError.tool(log)
        }
    }

    // MARK: Документы

    /// Читаем DOCX/DOC/RTF/ODT/HTML/TXT/MD. HTML и Word читаются через WebKit/AppKit — только на главном потоке.
    @MainActor
    private static func read(_ src: URL) throws -> NSAttributedString {
        let ext = src.pathExtension.lowercased(), data = try Data(contentsOf: src, options: .mappedIfSafe)
        guard !data.isEmpty else { throw ConvertError(tr("файл пустой", "the file is empty")) }
        if ["txt", "md", "markdown"].contains(ext) {
            guard let s = TextFormats.decode(data) else {
                throw ConvertError(tr("не удалось прочитать текст (кодировка)", "can't read the text (encoding)"))
            }
            return ext == "txt" ? NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: 13)])
                                : TextFormats.attributed(markdown: s)
        }
        let type = try officeType(data, ext: ext)
        // Без <meta charset> AppKit читает HTML как латиницу и портит кириллицу.
        if type == .html || ["html", "htm"].contains(ext), String(data: data, encoding: .utf8) != nil {
            return try NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.html,
                .characterEncoding: String.Encoding.utf8.rawValue, .baseURL: src.deletingLastPathComponent()], documentAttributes: nil)
        }
        return try NSAttributedString(url: src, options: type.map { [.documentType: $0] } ?? [:], documentAttributes: nil)
    }

    /// Тип документа по содержимому. Без него AppKit читает испорченный DOCX как простой текст — и «готовый» PDF полон мусора.
    /// У .doc внутри часто RTF или веб-страница, такие открываются по-своему.
    private static func officeType(_ data: Data, ext: String) throws -> NSAttributedString.DocumentType? {
        guard ["docx", "doc", "odt", "rtf"].contains(ext) else { return nil }
        let zip = data.starts(with: [0x50, 0x4B, 0x03, 0x04]), ole = data.starts(with: [0xD0, 0xCF, 0x11, 0xE0])
        if ole, ext == "docx" { throw ConvertError(tr("документ защищён паролем", "the document is password-protected")) }   // зашифрованный DOCX
        if ole { return .docFormat }
        if zip { return ext == "odt" ? .openDocument : .officeOpenXML }
        if data.starts(with: Data("{\\rtf".utf8)) { return .rtf }
        let start = String(decoding: data.prefix(400), as: UTF8.self).lowercased()
        if ext == "doc", start.contains("<html") || start.contains("<!doctype html") { return .html }
        throw ConvertError(damaged(as: ext))
    }

    private static func damaged(as ext: String) -> String {
        tr("это не \(ext.uppercased()) или файл повреждён", "this isn't a \(ext.uppercased()) file or it is damaged")
    }

    private static func write(_ s: NSAttributedString, type: NSAttributedString.DocumentType, to url: URL) throws {
        var attrs: [NSAttributedString.DocumentAttributeKey: Any] = [.documentType: type]
        if type == .plain || type == .html { attrs[.characterEncoding] = String.Encoding.utf8.rawValue }
        let data = try s.data(from: NSRange(location: 0, length: s.length), documentAttributes: attrs)
        try data.write(to: url)
    }

    private static func document(_ src: URL, ext: String, type: NSAttributedString.DocumentType) async throws -> URL {
        try await MainActor.run {
            let s = try read(src)
            let out = output(for: src, ext: ext)
            try write(s, type: type, to: out)
            return out
        }
    }

    /// Документ → PDF формата A4 через печать в файл.
    private static func documentToPDF(_ src: URL) async throws -> URL {
        try await MainActor.run {
            let s = try read(src)
            let out = output(for: src, ext: "pdf")
            let info = NSPrintInfo(dictionary: [.jobSavingURL: out])
            info.jobDisposition = .save
            info.paperSize = NSSize(width: 595, height: 842)
            info.topMargin = 56; info.bottomMargin = 56; info.leftMargin = 56; info.rightMargin = 56
            info.horizontalPagination = .fit
            info.verticalPagination = .automatic
            info.isHorizontallyCentered = false
            info.isVerticallyCentered = false
            let width = info.paperSize.width - info.leftMargin - info.rightMargin
            let view = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 100))
            view.isVerticallyResizable = true
            view.textContainer?.widthTracksTextView = true
            view.textStorage?.setAttributedString(s)
            if let lm = view.layoutManager, let tc = view.textContainer {
                lm.ensureLayout(for: tc)
                view.setFrameSize(NSSize(width: width, height: max(lm.usedRect(for: tc).height + 20, 100)))
            }
            let op = NSPrintOperation(view: view, printInfo: info)
            op.showsPrintPanel = false
            op.showsProgressPanel = false
            guard op.run(), FileManager.default.fileExists(atPath: out.path) else {
                throw ConvertError(tr("не получилось сохранить PDF", "couldn't save the PDF"))
            }
            return out
        }
    }

    /// Простой Markdown: заголовки по размеру шрифта, списки, жирный, курсив, ссылки, абзацы.
    private static func documentToMarkdown(_ src: URL) async throws -> URL {
        try await MainActor.run {
            let markdown = TextFormats.markdown(from: try read(src))
            let out = output(for: src, ext: "md")
            try markdown.write(to: out, atomically: true, encoding: .utf8)
            return out
        }
    }

    // MARK: Архивы

    private static func zip(_ urls: [URL]) throws -> URL {
        guard let first = urls.first else { throw ConvertError(tr("нет файлов", "no files")) }
        if urls.count == 1 {
            let out = output(for: first, ext: "zip")
            var isDirectory: ObjCBool = false
            _ = FileManager.default.fileExists(atPath: first.path, isDirectory: &isDirectory)
            let options = ["-c", "-k", "--sequesterRsrc"] + (isDirectory.boolValue ? ["--keepParent"] : [])
            let (code, log) = Shell.run("/usr/bin/ditto", options + [first.path, out.path])
            guard code == 0 else { try? FileManager.default.removeItem(at: out); throw ConvertError.tool(log, else: tr("не получилось собрать ZIP", "couldn't create the ZIP")) }
            return out
        }
        let out = output(for: first.deletingLastPathComponent().appendingPathComponent(tr("Архив", "Archive")), ext: "zip")
        let operands = try ArchiveOperands(urls)
        defer { operands.cleanUp() }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        p.currentDirectoryURL = operands.directory
        p.arguments = ["-r", "-q", "-X", out.path, "--"] + operands.names
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        try p.run()
        done.wait()
        guard p.terminationStatus == 0 else {
            try? FileManager.default.removeItem(at: out)
            throw ConvertError(tr("не получилось собрать ZIP", "couldn't create the ZIP"))
        }
        return out
    }

    /// Распаковка ZIP, TAR, TAR.GZ и GZIP.
    private static func extract(_ src: URL) throws -> URL {
        let result = try unpacked(src)
        keepQuarantine(from: src, to: result)
        return result
    }

    /// Архив скачан из интернета — значит, и его содержимое тоже. Без этой пометки macOS не проверит программу,
    /// которая приехала внутри, перед первым запуском. ZIP её получает от ditto, а tar и gunzip пометку теряют.
    private static func keepQuarantine(from src: URL, to result: URL) {
        let name = "com.apple.quarantine"
        let size = getxattr(src.path, name, nil, 0, 0, 0)
        guard size > 0 else { return }
        var bytes = [UInt8](repeating: 0, count: size)
        guard getxattr(src.path, name, &bytes, size, 0, 0) == size else { return }
        // Бит 0x40 — «человек уже разрешил открыть». Разрешал он архив, а не то, что внутри.
        var fields = String(decoding: bytes, as: UTF8.self).components(separatedBy: ";")
        if let flags = UInt32(fields[0], radix: 16) { fields[0] = String(format: "%04x", flags & ~0x40) }
        let mark = Array(fields.joined(separator: ";").utf8)
        func set(_ path: String) -> Bool { setxattr(path, name, mark, mark.count, 0, XATTR_NOFOLLOW) == 0 }
        let inside = FileManager.default.enumerator(at: result, includingPropertiesForKeys: nil)
        for url in sequence(first: result, next: { _ in inside?.nextObject() as? URL }) where !set(url.path) && errno == EACCES {
            var info = stat()   // файл «только для чтения»: права вернём
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT != S_IFLNK, chmod(url.path, info.st_mode | S_IWUSR) == 0 else { continue }
            _ = set(url.path)
            chmod(url.path, info.st_mode)
        }
    }

    private static func unpacked(_ src: URL) throws -> URL {
        let name = src.lastPathComponent.lowercased()
        let broken = tr("архив повреждён или в нём неизвестный формат", "the archive is damaged or has an unknown format")
        if name.hasSuffix(".zip") { return try unzip(src) }
        if name.hasSuffix(".tar") || name.hasSuffix(".tar.gz") || name.hasSuffix(".tgz") {
            // «k.tar.gz» → «k», а не «k.tar»
            let folder = output(for: name.hasSuffix(".tar.gz") ? src.deletingPathExtension() : src, ext: "", directory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let flag = name.hasSuffix(".tar") ? "-xf" : "-xzf"
            let (code, log) = Shell.run("/usr/bin/tar", [flag, src.path, "-C", folder.path])
            guard code == 0 else { removeIfEmpty(folder); throw ConvertError.tool(log, else: broken) }
            return folder
        }
        if name.hasSuffix(".gz") {
            // файл без .gz рядом: a.txt.gz → a.txt (внутри бинарный поток, поэтому пишем в файл, а не в строку)
            let original = src.deletingPathExtension()
            let target = output(for: original, ext: original.pathExtension)
            guard let handle = try? FileHandle(forWritingTo: createEmpty(target)) else {
                throw ConvertError(tr("не получилось распаковать", "couldn't extract"))
            }
            defer { try? handle.close() }
            do { try run("/usr/bin/gunzip", ["-c", src.path], to: handle) } catch {
                try? FileManager.default.removeItem(at: target)
                throw ConvertError(tr("архив повреждён", "the archive is damaged"))
            }
            return target
        }
        throw ConvertError(tr("этот архив не распаковать", "can't extract this archive"))
    }

    /// Архив не открылся — пустую папку не оставляем; то, что успело распаковаться, не трогаем.
    private static func removeIfEmpty(_ folder: URL) {
        if (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true { try? FileManager.default.removeItem(at: folder) }
    }

    private static func unzip(_ src: URL) throws -> URL {
        let folder = output(for: src, ext: "", directory: true)
        let (code, log) = Shell.run("/usr/bin/ditto", ["-x", "-k", src.path, folder.path])
        guard code == 0 else { removeIfEmpty(folder); throw ConvertError.tool(log, else: tr("архив повреждён", "the archive is damaged")) }
        return folder
    }

    private static func tarArchive(_ urls: [URL]) throws -> URL {
        guard let first = urls.first else { throw ConvertError(tr("нет файлов", "no files")) }
        let operands = try ArchiveOperands(urls)
        defer { operands.cleanUp() }
        let out = output(for: urls.count == 1 ? first : first.deletingLastPathComponent().appendingPathComponent(tr("Архив", "Archive")), ext: "tar")
        let (code, log) = Shell.run("/usr/bin/tar", ["-cf", out.path, "-C", operands.directory.path, "--"] + operands.names)
        guard code == 0 else { try? FileManager.default.removeItem(at: out); throw ConvertError.tool(log, else: tr("не получилось собрать TAR", "couldn't create the TAR")) }
        return out
    }

    /// Один файл → .gz рядом с оригиналом.
    private static func gzipFile(_ src: URL) throws -> URL {
        guard !isDirectory(src) else {
            throw ConvertError(tr("GZIP сжимает отдельный файл. Для папки выбери ZIP или TAR.",
                                  "GZIP compresses a single file. Choose ZIP or TAR for a folder."))
        }
        let ext = src.pathExtension.isEmpty ? "gz" : src.pathExtension + ".gz"
        let out = output(for: src, ext: ext)
        let handle = try FileHandle(forWritingTo: createEmpty(out))
        defer { try? handle.close() }
        do {
            try run("/usr/bin/gzip", ["-c", src.path], to: handle)
        } catch {
            try? FileManager.default.removeItem(at: out)
            throw error
        }
        return out
    }

    /// Создаёт пустой файл и возвращает его адрес (для записи потоком).
    private static func createEmpty(_ url: URL) -> URL {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        return url
    }

    /// Запуск программы с выводом прямо в файл: годится и для бинарных данных.
    private static func run(_ path: String, _ args: [String], to handle: FileHandle) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = handle
        p.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        try p.run()
        done.wait()
        guard p.terminationStatus == 0 else { throw ConvertError(tr("не получилось", "failed")) }
    }

    // MARK: Субтитры SRT ↔ VTT

    /// VTT начинается с «WEBVTT», часы необязательны, в таймингах точка и настройки строки; в SRT — запятая и номера.
    private static func subtitle(_ src: URL, toVTT: Bool) throws -> URL {
        let raw = try Data(contentsOf: src)
        guard let text = TextFormats.decode(raw) else {
            throw ConvertError(tr("не удалось прочитать субтитры (кодировка)", "can't read the subtitles (encoding)"))
        }
        let blocks = text.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var out: [String] = []
        for block in blocks {
            let lines = block.components(separatedBy: "\n")
            guard let index = lines.firstIndex(where: { $0.contains("-->") }), let (start, end) = TextFormats.timing(lines[index]) else { continue }
            let separator = toVTT ? "." : ","
            let line = TextFormats.stamp(start, separator: separator) + " --> " + TextFormats.stamp(end, separator: separator)
            out.append((toVTT ? "" : "\(out.count + 1)\n") + line + "\n" + lines[(index + 1)...].joined(separator: "\n"))
        }
        guard !out.isEmpty else { throw ConvertError(tr("в файле нет субтитров", "no subtitles in the file")) }
        let content = (toVTT ? "WEBVTT\n\n" : "") + out.joined(separator: "\n\n") + "\n"
        let outURL = output(for: src, ext: toVTT ? "vtt" : "srt")
        try content.write(to: outURL, atomically: true, encoding: .utf8)
        return outURL
    }

    // MARK: Таблицы CSV ↔ TSV

    /// Разбор с кавычками: поле в кавычках может содержать разделитель и переносы строк.
    static func parseTable(_ text: String, delimiter: Character) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], field = ""
        var quoted = false
        var fieldStarted = false
        var chars = Array(text.replacingOccurrences(of: "\r\n", with: "\n"))
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c != "\n" { fieldStarted = true }
            if quoted {
                if c == "\"" {
                    if i + 1 < chars.count, chars[i + 1] == "\"" { field.append("\""); i += 1 } else { quoted = false }
                } else { field.append(c) }
            } else if c == "\"", field.isEmpty {   // кавычка внутри слова (5") — обычный символ
                quoted = true
            } else if c == delimiter {
                row.append(field); field = ""
            } else if c == "\n" {
                row.append(field); rows.append(row); row = []; field = ""; fieldStarted = false
            } else {
                field.append(c)
            }
            i += 1
        }
        if fieldStarted || !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        chars = []
        return rows
    }

    private static func table(_ src: URL, delimiter: String, ext: String) throws -> URL {
        let raw = try Data(contentsOf: src)
        guard let text = TextFormats.decode(raw) else {
            throw ConvertError(tr("не удалось прочитать таблицу (кодировка)", "can't read the table (encoding)"))
        }
        let from: Character = src.pathExtension.lowercased() == "tsv" ? "\t" : TextFormats.delimiter(of: text)
        let rows = parseTable(text, delimiter: from)
        let d = delimiter
        let out = rows.map { row in
            row.map { cell -> String in
                // в TSV кавычек нет: табуляцию и переносы заменяем пробелом
                if d == "\t" { return cell.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ") }
                let needsQuotes = cell.contains(d) || cell.contains("\"") || cell.contains("\n")
                return needsQuotes ? "\"" + cell.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : cell
            }.joined(separator: d)
        }.joined(separator: "\n") + "\n"
        let outURL = output(for: src, ext: ext)
        try out.write(to: outURL, atomically: true, encoding: .utf8)
        return outURL
    }

    // MARK: EPUB из текста и документов

    /// Одна глава: абзацы из текста документа. Минимальный корректный EPUB 3.
    private static func epub(_ src: URL) async throws -> URL {
        let plain: String = try await MainActor.run { try read(src).string }
        let paragraphs = plain.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { "<p>" + TextFormats.xml($0) + "</p>" }
        let title = TextFormats.xml(src.deletingPathExtension().lastPathComponent)
        // язык по содержимому: есть кириллица — русский, иначе английский
        let lang = plain.range(of: #"[\p{Script=Cyrillic}]"#, options: .regularExpression) != nil ? "ru" : "en"
        let modified = ISO8601DateFormatter().string(from: Date())
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("NotchHub-epub-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let oebps = dir.appendingPathComponent("OEBPS", isDirectory: true)
        let meta = dir.appendingPathComponent("META-INF", isDirectory: true)
        try FileManager.default.createDirectory(at: oebps, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: meta, withIntermediateDirectories: true)
        try "application/epub+zip".write(to: dir.appendingPathComponent("mimetype"), atomically: true, encoding: .ascii)
        try """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
        """.write(to: meta.appendingPathComponent("container.xml"), atomically: true, encoding: .utf8)
        let id = UUID().uuidString
        try """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">urn:uuid:\(id)</dc:identifier><dc:title>\(title)</dc:title><dc:language>\(lang)</dc:language><meta property="dcterms:modified">\(modified)</meta></metadata><manifest><item id="c1" href="content.xhtml" media-type="application/xhtml+xml"/><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/></manifest><spine><itemref idref="c1"/></spine></package>
        """.write(to: oebps.appendingPathComponent("content.opf"), atomically: true, encoding: .utf8)
        try """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>\(title)</title></head><body>\(paragraphs.joined(separator: "\n"))</body></html>
        """.write(to: oebps.appendingPathComponent("content.xhtml"), atomically: true, encoding: .utf8)
        try """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>\(title)</title></head><body><nav epub:type="toc"><ol><li><a href="content.xhtml">\(title)</a></li></ol></nav></body></html>
        """.write(to: oebps.appendingPathComponent("nav.xhtml"), atomically: true, encoding: .utf8)
        let out = output(for: src, ext: "epub")
        // mimetype должен идти первым и без сжатия — так устроен EPUB; zip работает из папки книги
        do {
            try zip(in: dir, ["-X0", out.path, "mimetype"])
            try zip(in: dir, ["-Xr", out.path, "META-INF", "OEBPS"])
        } catch {
            try? FileManager.default.removeItem(at: out)
            throw ConvertError(tr("не получилось собрать EPUB", "couldn't build the EPUB"))
        }
        return out
    }

    private static func zip(in dir: URL, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        p.arguments = args
        p.currentDirectoryURL = dir
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        try p.run()
        done.wait()
        guard p.terminationStatus == 0 else { throw ConvertError(tr("не получилось собрать EPUB", "couldn't build the EPUB")) }
    }
}

/// Names are operands, including names such as "-m": the "./" prefix keeps an
/// archiver from reading a selected filename as an option (Move would delete the
/// original). Files from different folders are staged as copies with unique
/// names, because flattening paths loses colliding ones; originals stay untouched.
private struct ArchiveOperands {
    let directory: URL
    let names: [String]
    private let staged: Bool

    init(_ urls: [URL]) throws {
        let parent = urls[0].deletingLastPathComponent()
        if urls.allSatisfy({ $0.deletingLastPathComponent().standardizedFileURL == parent.standardizedFileURL }) {
            directory = parent; staged = false
            names = urls.map { "./" + $0.lastPathComponent }
            return
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Kladovka-Archive-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        directory = folder; staged = true
        do {
            var used = Set<String>()
            names = try urls.map { source in
                let ext = source.pathExtension
                let base = ext.isEmpty ? source.lastPathComponent : source.deletingPathExtension().lastPathComponent
                var name = source.lastPathComponent
                var index = 2
                while used.contains(name.lowercased()) {
                    name = base + " (\(index))" + (ext.isEmpty ? "" : "." + ext)
                    index += 1
                }
                used.insert(name.lowercased())
                try FileManager.default.copyItem(at: source, to: folder.appendingPathComponent(name))
                return "./" + name
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    func cleanUp() { if staged { try? FileManager.default.removeItem(at: directory) } }
}

/// AVAssetExportSession не Sendable — держим его в коробке, чтобы опрашивать прогресс из задачи.
private final class SessionBox: @unchecked Sendable {
    let session: AVAssetExportSession
    init(_ s: AVAssetExportSession) { session = s }
}

/// Keep incomplete media out of Finder and the shelf. The staging directory is
/// on the same volume as the destination, so a successful export is published by moving it.
private struct StagedMediaOutput {
    let source: URL
    let ext: String
    let suffix: String?
    let directory: URL
    var file: URL { directory.appendingPathComponent("output").appendingPathExtension(ext) }

    init(source: URL, ext: String, suffix: String? = nil) throws {
        self.source = source
        self.ext = ext
        self.suffix = suffix
        directory = Converter.output(for: source, ext: ext, suffix: suffix).deletingLastPathComponent()
            .appendingPathComponent(".Kladovka-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }

    func commit() throws -> URL {
        while true {
            try Task.checkCancellation()
            let destination = Converter.output(for: source, ext: ext, suffix: suffix)
            do {
                try FileManager.default.moveItem(at: file, to: destination)
                return destination
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            }
        }
    }

    func cleanUp() { try? FileManager.default.removeItem(at: directory) }
}

// MARK: - Запуск: прогресс, «выезд», полка

@MainActor
final class ConverterService: ObservableObject {
    @Published var running = 0

    var onStart: (@MainActor (ConvertAction, [URL]) -> Void)?
    var onProgress: (@MainActor (Double) -> Void)?
    var onDone: (@MainActor (ConvertAction, [URL], String?) -> Void)?   // результаты, подпись
    var onFail: (@MainActor (ConvertAction, String) -> Void)?
    var onNoPDFReduction: (@MainActor (Int) -> Void)?
    var onChoosePDFCompression: (@MainActor ([URL]) -> Void)?
    var onChooseVideoEdit: (@MainActor (VideoTrim.Tool, URL, NSPoint?) -> Void)?
    var onChooseRotation: (@MainActor ([URL], NSPoint?) -> Void)?
    var onAnchoredJob: (@MainActor (ConversionJob, NSPoint) -> Void)?
    var onAnchoredResults: (@MainActor ([URL]) -> Void)?

    enum PDFResult {
        case smaller([URL], String?)
        case unchanged(Int)
        case failed(String)
    }
    var onShelf: (@MainActor ([URL]) -> Void)?
    /// «Один PDF»: сначала открыть чёлку с файлами, где порядок задают перетаскиванием.
    var onCompose: (@MainActor ([URL]) -> Void)?

    func run(_ action: ConvertAction, _ urls: [URL], pdfLevel: PDFCompressionLevel? = nil,
             videoEdit: VideoTrim.Edit? = nil, rotation: ImageRotation? = nil, at point: NSPoint? = nil,
             pdfFinished: (@MainActor (PDFResult) -> Bool)? = nil) {
        guard !urls.isEmpty else { return }
        if let tool = VideoTrim.Tool(actionID: action.id) {
            guard urls.count == 1, tool.supports(urls[0]) else {
                onFail?(action, tr("Выбери один поддерживаемый видеофайл", "Choose one supported video file"))
                return
            }
            if videoEdit == nil, let onChooseVideoEdit { onChooseVideoEdit(tool, urls[0], point); return }
        }
        if action.id == ImageRotation.actionID, rotation == nil, let onChooseRotation {
            onChooseRotation(urls, point)
            return
        }
        if action.id == "pdf.compress", pdfLevel == nil, let onChoosePDFCompression {
            onChoosePDFCompression(urls)
            return
        }
        if action.id.hasPrefix("multi.pdf"), !Converter.canCombinePDF(urls) {
            onFail?(action, tr("Для одного PDF выбери только изображения и PDF. Документы и папки сначала нужно преобразовать отдельно.",
                               "To create one PDF, choose only images and PDFs. Convert documents and folders separately first."))
            return
        }
        Catalog.noteUse(action.id)
        if action.id.hasPrefix("act.") { perform(action.id, urls); return }
        if action.id == "multi.pdf", urls.count > 1, let compose = onCompose {
            compose(Converter.ordered(action.id, urls))
            return
        }
        guard action.available else {
            onFail?(action, action.needsFFmpeg ? tr("нужен ffmpeg: brew install ffmpeg", "needs ffmpeg: brew install ffmpeg") : tr("нужна macOS 14", "needs macOS 14"))
            return
        }
        let id = action.id
        let urls = Converter.ordered(id, urls)   // порядок задаём явно, а не тем, как пришли файлы
        let multi = Catalog.isMultiID(id, count: urls.count)
        let job: ConversionJob?
        running += 1
        if let point, let onAnchoredJob {
            let interruptible = id.hasPrefix("vid.") || id.hasPrefix("aud.") || id == "to.webp"
            let anchored = ConversionJob(action: action, files: urls, canCancelCurrent: interruptible,
                                         canStopAfterCurrent: !multi && urls.count > 1)
            job = anchored
            onAnchoredJob(anchored, point)
        } else {
            job = nil
            onStart?(action, urls)
        }
        let report = onProgress
        Task {
            let pdfCompression = id == "pdf.compress"
            let comparesSizes = !pdfCompression && (id.contains("compress") || id == "vid.720" || id == "vid.1080")
            let sizeBefore = !comparesSizes ? 0 : await Shell.background {
                urls.reduce(UInt64(0)) { $0 + Cleanup.size(of: $1) }
            }
            var unchangedPDFs = 0
            var pdfBefore: UInt64 = 0
            var pdfAfter: UInt64 = 0
            var shortened = false   // GIF взял только начало видео
            var results: [URL] = []
            var errors: [String] = []
            var note: String?
            defer {
                job?.finish(.init(files: results, unchanged: unchangedPDFs, failed: errors.count, firstError: errors.first,
                                  stopped: job?.stopRequested == true && job?.processed != urls.count, note: note))
            }
            if multi {
                let r: Result<URL, ConvertError> = await Shell.background {
                    do { return .success(try Converter.performMulti(id, urls)) } catch { return .failure(.readable(error)) }
                }
                switch r {
                case .success(let u): results.append(u)
                case .failure(let e): errors.append(e.message)
                }
            } else {
                for (i, u) in urls.enumerated() {
                    if job?.stopRequested == true { break }
                    do {
                        // тяжёлая работа — не на главном потоке
                        let worker = Task.detached(priority: .userInitiated) {
                            let before = pdfCompression ? try Converter.fileBytes(u) : 0
                            let result = try await Converter.perform(id, u, pdfLevel: pdfLevel ?? .balanced,
                                                                     videoEdit: videoEdit, rotation: rotation) { p in
                                Task { @MainActor in
                                    if let job { job.update(fileIndex: i, fraction: p) }
                                    else { report?((Double(i) + p) / Double(urls.count)) }
                                }
                            }
                            let after = pdfCompression ? ((try? Converter.fileBytes(result)) ?? 0) : 0
                            return (result, before, after)
                        }
                        job?.cancelCurrent = { worker.cancel() }
                        let (r, before, after) = try await worker.value
                        results.append(r)
                        if id == "vid.gif", let length = try? await AVURLAsset(url: u).load(.duration).seconds, length > Converter.gifSeconds + 0.5 { shortened = true }
                        pdfBefore += before
                        pdfAfter += after
                    } catch Converter.PDFCompressionOutcome.noReduction {
                        unchangedPDFs += 1
                    } catch is CancellationError {
                        if job?.stopRequested == true { break }
                        errors.append(tr("Операция прервана", "Operation interrupted"))
                    } catch {
                        errors.append(ConvertError.readable(error).message)
                    }
                    job?.cancelCurrent = nil
                    job?.completeFile()
                }
            }
            running -= 1
            if job?.stopRequested == true, job?.processed != urls.count {
                if !results.isEmpty { onAnchoredResults?(results) }
                return
            }
            if results.isEmpty, errors.isEmpty, unchangedPDFs > 0 {
                if pdfFinished?(.unchanged(unchangedPDFs)) != true, job?.wasPresented != true { onNoPDFReduction?(unchangedPDFs) }
                return
            }
            if results.isEmpty {
                Log.write("Конвертер \(id): не получилось — \(errors.first ?? "?")")
                let message = errors.first ?? tr("не получилось", "failed")
                if pdfFinished?(.failed(message)) != true, job?.wasPresented != true { onFail?(action, message) }
                return
            }
            if !errors.isEmpty { Log.write("Конвертер \(id): \(errors.count) из \(urls.count) не получилось") }
            // для сжатия — насколько стало меньше
            if pdfCompression {
                if pdfAfter > 0 {
                    let before = diskText(pdfBefore), after = diskText(pdfAfter)
                    note = before == after ? "\(pdfBefore) → \(pdfAfter) B" : "\(before) → \(after)"
                }
                if unchangedPDFs > 0 {
                    let unchanged = tr("Без изменений: \(unchangedPDFs)", "Unchanged: \(unchangedPDFs)")
                    note = [note, unchanged].compactMap { $0 }.joined(separator: " · ")
                }
                if !errors.isEmpty {
                    let failed = tr("Ошибки: \(errors.count)", "Failed: \(errors.count)")
                    note = [note, failed].compactMap { $0 }.joined(separator: " · ")
                }
            } else if comparesSizes {
                let after = results.reduce(UInt64(0)) { $0 + Cleanup.size(of: $1) }
                note = "\(diskText(sizeBefore)) → \(diskText(after))"
            } else if id == "img.ocr" || id.hasSuffix(".text") {
                note = tr("текст скопирован", "text copied")
            } else if shortened, errors.isEmpty {
                note = tr("Взято начало, \(Int(Converter.gifSeconds)) с. Нужен другой кусок — сначала обрежь видео", "First \(Int(Converter.gifSeconds)) s only. For another part, trim the video first")
            } else if !errors.isEmpty {
                note = tr("не получилось: \(errors.count)", "failed: \(errors.count)")
            }
            if pdfCompression { _ = pdfFinished?(.smaller(results, note)) }
            if job?.wasPresented == true, let onAnchoredResults { onAnchoredResults(results) }
            else { onDone?(action, results, note) }
        }
    }

    private func perform(_ id: String, _ urls: [URL]) {
        switch id {
        case "act.shelf": onShelf?(urls)
        case "act.airdrop": NSSharingService(named: .sendViaAirDrop)?.perform(withItems: urls)
        case "act.path":
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
        case "act.terminal":
            var dir: ObjCBool = false
            let u = urls[0]
            let folder = FileManager.default.fileExists(atPath: u.path, isDirectory: &dir) && dir.boolValue ? u : u.deletingLastPathComponent()
            if let term = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") {
                NSWorkspace.shared.open([folder], withApplicationAt: term, configuration: NSWorkspace.OpenConfiguration())
            }
        case "act.reveal": NSWorkspace.shared.activateFileViewerSelecting(urls)
        default: break
        }
    }
}

extension Catalog {
    /// «Один PDF» всегда собирает файлы вместе; ZIP и TAR — вместе, когда файлов несколько.
    static func isMultiID(_ id: String, count: Int) -> Bool { id.hasPrefix("multi.pdf") || (["zip", "arc.tar"].contains(id) && count > 1) }
}
