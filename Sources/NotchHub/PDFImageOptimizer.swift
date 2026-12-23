import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import zlib

/// Updates image objects in the original PDF graph. Page instructions,
/// text, paths, fonts, links, and metadata never pass through a renderer.
enum PDFImageOptimizer {
    private typealias JSONObject = [String: Any]

    static var bundledTool: URL? {
        guard #available(macOS 15.0, *) else { return nil }
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/QPDF/bin/qpdf")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    static func write(_ input: URL, to output: URL, level: PDFCompressionLevel, tool: URL) throws -> Bool {
        let inputBytes = try Converter.fileBytes(input)
        guard inputBytes <= 96 * 1024 * 1024 else { return false }
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent("kladovka-pdf-" + UUID().uuidString)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: scratch) }

        let json = scratch.appendingPathComponent("objects.json")
        let prefix = scratch.appendingPathComponent("stream")
        let (readStatus, _) = Shell.run(tool.path, [
            "--json-output=2", "--decode-level=none", "--json-stream-data=file",
            "--json-stream-prefix=" + prefix.path, input.path, json.path
        ])
        guard readStatus == 0, try Converter.fileBytes(json) <= 16 * 1024 * 1024,
              let root = try JSONSerialization.jsonObject(with: Data(contentsOf: json)) as? JSONObject,
              let pair = root["qpdf"] as? [JSONObject], pair.count == 2,
              pair[0]["jsonversion"] as? Int == 2 else { return false }
        let objects = pair[1]
        let references = referenceCounts(in: objects)
        let edge: Int
        switch level {
        case .gentle: edge = 2400
        case .balanced: edge = 1600
        case .strong: edge = 1100
        }

        var updated: JSONObject = [:]
        var pixelsProcessed = 0
        for (key, value) in objects {
            guard let object = value as? JSONObject, let stream = object["stream"] as? JSONObject,
                  let dict = stream["dict"] as? JSONObject, dict["/Subtype"] as? String == "/Image",
                  colorComponents(dict["/ColorSpace"], in: objects) == 3,
                  let width = dict["/Width"] as? Int, let height = dict["/Height"] as? Int,
                  max(width, height) > edge, width > 0, height > 0,
                  width <= 8192, height <= 8192, width * height <= 32_000_000 else { continue }

            pixelsProcessed += width * height
            if pixelsProcessed > 700_000_000 { break }

            let scale = Double(edge) / Double(max(width, height))
            let targetWidth = max(1, Int((Double(width) * scale).rounded()))
            let targetHeight = max(1, Int((Double(height) * scale).rounded()))
            guard let image = imageStream(stream, dict: dict, in: scratch, width: width, height: height),
                  let resized = thumbnail(image.source, edge: edge),
                  resized.colorSpace?.model == .rgb,
                  resized.width == targetWidth, resized.height == targetHeight,
                  let jpeg = encodeJPEG(resized, level: level) else { continue }

            var oldBytes = image.bytes
            var newBytes = jpeg.count
            var maskUpdate: (key: String, dict: JSONObject, data: Data)?
            if let reference = dict["/SMask"] {
                guard let id = reference as? String, references[id] == 1,
                      let mask = objects["obj:" + id] as? JSONObject,
                      let maskStream = mask["stream"] as? JSONObject,
                      let maskDict = maskStream["dict"] as? JSONObject,
                      maskDict["/Subtype"] as? String == "/Image",
                      maskDict["/ColorSpace"] as? String == "/DeviceGray",
                      maskDict["/Matte"] == nil, maskDict["/SMask"] == nil,
                      (maskDict["/Width"] as? Int) == width, (maskDict["/Height"] as? Int) == height,
                      let originalMask = imageStream(maskStream, dict: maskDict, in: scratch, width: width, height: height),
                      let smallMask = thumbnail(originalMask.source, edge: edge),
                      let alpha = encodeMask(smallMask, width: targetWidth, height: targetHeight) else { continue }
                maskUpdate = ("obj:" + id, maskDict, alpha)
                oldBytes += originalMask.bytes
                newBytes += alpha.count
            }
            guard newBytes < oldBytes else { continue }
            updated[key] = try streamObject(dict, data: jpeg, width: targetWidth, height: targetHeight,
                                             filter: "/DCTDecode", in: scratch)
            if let maskUpdate {
                updated[maskUpdate.key] = try streamObject(maskUpdate.dict, data: maskUpdate.data,
                    width: targetWidth, height: targetHeight, filter: "/FlateDecode", in: scratch)
            }
        }
        guard !updated.isEmpty else { return false }
        let patch = scratch.appendingPathComponent("patch.json")
        try JSONSerialization.data(withJSONObject: ["qpdf": [pair[0], updated]]).write(to: patch)
        let (writeStatus, _) = Shell.run(tool.path, [
            "--update-from-json=" + patch.path, "--object-streams=generate",
            "--recompress-flate", "--compression-level=9", input.path, output.path
        ])
        return writeStatus == 0 && (try? Converter.fileBytes(output)).map { $0 < inputBytes } == true
    }

    private static func referenceCounts(in objects: JSONObject) -> [String: Int] {
        var counts: [String: Int] = [:]
        var pending = Array(objects.values)
        while let item = pending.popLast() {
            if let value = item as? String, objects["obj:" + value] != nil {
                counts[value, default: 0] += 1
            } else if let children = item as? JSONObject {
                pending.append(contentsOf: children.values)
            } else if let children = item as? [Any] {
                pending.append(contentsOf: children)
            }
        }
        return counts
    }

    private static func colorComponents(_ color: Any?, in objects: JSONObject) -> Int? {
        var value = color
        if let ref = color as? String {
            if ref == "/DeviceRGB" { return 3 }
            value = (objects["obj:" + ref] as? JSONObject)?["value"]
        }
        guard let icc = value as? [String], icc.count == 2, icc.first == "/ICCBased",
              let profile = objects["obj:" + icc[1]] as? JSONObject,
              let stream = profile["stream"] as? JSONObject, let dict = stream["dict"] as? JSONObject else { return nil }
        return dict["/N"] as? Int
    }

    private static func imageStream(_ stream: JSONObject, dict: JSONObject, in scratch: URL,
                                    width: Int, height: Int) -> (source: CGImageSource, bytes: Int)? {
        guard dict["/BitsPerComponent"] as? Int == 8,
              ["/Mask", "/ImageMask", "/Decode", "/Alternates", "/SMaskInData"].allSatisfy({ dict[$0] == nil }),
              let file = stream["datafile"] as? String,
              let number = URL(fileURLWithPath: file).lastPathComponent.split(separator: "-").last,
              let id = Int(number), id > 0,
              file == scratch.appendingPathComponent("stream-\(id)").path,
              let size = try? Converter.fileBytes(URL(fileURLWithPath: file)), size <= 16 * 1024 * 1024,
              let data = try? Data(contentsOf: URL(fileURLWithPath: file)) else { return nil }

        let rawJPEG = (dict["/Filter"] as? String) == "/DCTDecode"
        let wrappedJPEG = (dict["/Filter"] as? [String]) == ["/FlateDecode", "/DCTDecode"]
        guard rawJPEG || wrappedJPEG, supportsDecodeParameters(dict["/DecodeParms"], wrapped: wrappedJPEG) else { return nil }
        let jpeg: Data?
        if wrappedJPEG {
            jpeg = inflateJPEG(data)
        } else {
            jpeg = data
        }
        guard let jpeg, let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              props[kCGImagePropertyPixelWidth] as? Int == width,
              props[kCGImagePropertyPixelHeight] as? Int == height,
              CGImageSourceGetType(source) as String? == UTType.jpeg.identifier else { return nil }
        return (source, data.count)
    }

    private static func supportsDecodeParameters(_ value: Any?, wrapped: Bool) -> Bool {
        func defaultsOnly(_ object: Any?) -> Bool {
            if object == nil || object is NSNull { return true }
            guard let dict = object as? JSONObject else { return false }
            return dict.keys.allSatisfy { $0 == "/Quality" }
        }
        if value == nil || value is NSNull { return true }
        if !wrapped { return defaultsOnly(value) }
        guard let array = value as? [Any], array.count == 2 else { return false }
        return (array[0] is NSNull || (array[0] as? JSONObject)?.isEmpty == true) && defaultsOnly(array[1])
    }

    private static func inflateJPEG(_ data: Data) -> Data? {
        // Cap decompression of the wrapper independent of JPEG pixel count.
        let limit = 24 * 1024 * 1024
        var capacity = min(limit, max(128 * 1024, data.count * 4))
        while true {
            var bytes = Data(count: capacity)
            var written = uLongf(capacity)
            let status = bytes.withUnsafeMutableBytes { out in
                data.withUnsafeBytes { source in
                    uncompress(out.bindMemory(to: Bytef.self).baseAddress, &written,
                               source.bindMemory(to: Bytef.self).baseAddress, uLong(data.count))
                }
            }
            if status == Z_OK {
                bytes.count = Int(written)
                return bytes
            }
            guard status == Z_BUF_ERROR, capacity < limit else { return nil }
            capacity = min(capacity * 2, limit)
        }
    }

    private static func thumbnail(_ source: CGImageSource, edge: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: edge
        ] as CFDictionary)
    }

    private static func encodeJPEG(_ image: CGImage, level: PDFCompressionLevel) -> Data? {
        let quality: Double
        switch level {
        case .gentle: quality = 0.78
        case .balanced: quality = 0.65
        case .strong: quality = 0.55
        }
        let data = NSMutableData()
        guard let encoder = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(encoder, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(encoder) ? data as Data : nil
    }

    private static func encodeMask(_ image: CGImage, width: Int, height: Int) -> Data? {
        guard image.colorSpace?.model == .monochrome,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let pixels = context.data else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let inputCount = width * height
        var compressed = Data(count: Int(compressBound(uLong(inputCount))))
        var written = uLongf(compressed.count)
        let status = compressed.withUnsafeMutableBytes { out in
            compress2(out.bindMemory(to: Bytef.self).baseAddress, &written,
                      pixels.assumingMemoryBound(to: Bytef.self), uLong(inputCount), Z_BEST_COMPRESSION)
        }
        guard status == Z_OK else { return nil }
        compressed.count = Int(written)
        return compressed
    }

    private static func streamObject(_ original: JSONObject, data: Data, width: Int, height: Int,
                                     filter: String, in scratch: URL) throws -> JSONObject {
        var dict = original
        dict["/Width"] = width
        dict["/Height"] = height
        dict["/Filter"] = filter
        dict.removeValue(forKey: "/DecodeParms")
        dict.removeValue(forKey: "/Length")
        let file = scratch.appendingPathComponent("image-" + UUID().uuidString)
        try data.write(to: file)
        return ["stream": ["dict": dict, "datafile": file.path]]
    }
}
