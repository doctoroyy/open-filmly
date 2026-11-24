import CoreFoundation
import Foundation

// MARK: - 字幕编码自动识别与 UTF-8 标准化

/// 将常见的中文外挂字幕编码（UTF-8 BOM、UTF-16 LE/BE、GBK / GB18030）无损转为标准 UTF-8。
///
/// 避免 VLC/播放器在未显式指定字符集时将简体/繁体中文字幕渲染成乱码或方框。
public enum SubtitleTextNormalizer {
    public static func decodeToString(_ data: Data) -> String {
        guard !data.isEmpty else { return "" }
        let bytes = [UInt8](data)

        // 1. UTF-8 BOM
        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF {
            if let text = String(data: Data(bytes.dropFirst(3)), encoding: .utf8) {
                return text
            }
        }

        // 2. UTF-16 LE BOM
        if bytes.count >= 2, bytes[0] == 0xFF, bytes[1] == 0xFE {
            if let text = String(data: Data(bytes.dropFirst(2)), encoding: .utf16LittleEndian) {
                return text
            }
        }

        // 3. UTF-16 BE BOM
        if bytes.count >= 2, bytes[0] == 0xFE, bytes[1] == 0xFF {
            if let text = String(data: Data(bytes.dropFirst(2)), encoding: .utf16BigEndian) {
                return text
            }
        }

        // 4. 严格 UTF-8 校验，若存在明显高字节乱码特征则回退至中文多字节编码
        if let utf8 = String(data: data, encoding: .utf8), !looksLikeMojibake(utf8) {
            return utf8
        }

        // 5. CoreFoundation 原生 GB18030 / GBK 解码
        let cfEncoding = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        let nsEncoding = CFStringConvertEncodingToNSStringEncoding(cfEncoding)
        if let gbkText = NSString(data: data, encoding: nsEncoding) as String?, !gbkText.isEmpty {
            return gbkText
        }

        // 6. Big5 回退
        let big5Encoding = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.big5.rawValue)
        )
        if let big5Text = NSString(data: data, encoding: big5Encoding) as String?, !big5Text.isEmpty {
            return big5Text
        }

        return String(decoding: data, as: UTF8.self)
    }

    public static func toUtf8Data(_ data: Data) -> Data {
        guard !data.isEmpty else { return Data() }
        return Data(decodeToString(data).utf8)
    }

    private static func looksLikeMojibake(_ text: String) -> Bool {
        if text.isEmpty { return false }
        if text.contains("\u{FFFD}") { return true }
        let hasCjk = text.range(of: #"[\u4e00-\u9fff]"#, options: .regularExpression) != nil
        if hasCjk { return false }
        var highLatinCount = 0
        var asciiLetterCount = 0
        for scalar in text.unicodeScalars {
            if (0x00A0...0x00FF).contains(scalar.value) || (0x0400...0x04FF).contains(scalar.value) {
                highLatinCount += 1
            } else if (0x41...0x5A).contains(scalar.value) || (0x61...0x7A).contains(scalar.value) {
                asciiLetterCount += 1
            }
        }
        return highLatinCount >= 8 && highLatinCount > asciiLetterCount
    }
}

// MARK: - 同级外挂字幕探测器

/// 视频同目录外挂字幕条目。
public struct ExternalSubtitleFile: Equatable, Hashable, Sendable {
    public let path: String
    public let label: String
    public let languageHint: String?

    public init(path: String, label: String, languageHint: String? = nil) {
        self.path = path
        self.label = label
        self.languageHint = languageHint
    }

    public var uriString: String {
        if let url = URL(string: path), url.scheme != nil {
            return url.absoluteString
        }
        return URL(fileURLWithPath: path).absoluteString
    }
}

/// 同级外挂字幕匹配与中文优先排序服务。
public enum ExternalSubtitleFinder {
    public static let supportedExtensions: Set<String> = [
        "srt", "ass", "ssa", "vtt", "sub",
    ]

    private static let langTagRegex = try! NSRegularExpression(
        pattern: #"(?i)\.(chs|cht|zh|zh-cn|zh-tw|zh-hk|chi|cn|tc|sc|en|eng|ja|jp|jpn|ko|kor|fr|de|es|ru)(?:\.|$)"#
    )

    public static func findForLocalVideo(_ mediaPathOrUri: String) -> [ExternalSubtitleFile] {
        let localPath: String
        if mediaPathOrUri.hasPrefix("file://"), let url = URL(string: mediaPathOrUri) {
            localPath = url.path
        } else if let url = URL(string: mediaPathOrUri), url.scheme != nil, url.scheme != "file" {
            return []
        } else {
            localPath = mediaPathOrUri
        }

        let videoURL = URL(fileURLWithPath: localPath)
        guard FileManager.default.fileExists(atPath: videoURL.path) else {
            return []
        }
        let dirURL = videoURL.deletingLastPathComponent()
        guard let siblingURLs = try? FileManager.default.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        let paths = siblingURLs
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .map(\.path)
        return findAmongSiblings(mediaPath: videoURL.path, siblingPaths: paths)
    }

    public static func findAmongSiblings(mediaPath: String, siblingPaths: [String]) -> [ExternalSubtitleFile] {
        let stem = URL(fileURLWithPath: mediaPath).deletingPathExtension().lastPathComponent.lowercased()
        guard !stem.isEmpty else { return [] }

        var results: [ExternalSubtitleFile] = []
        for sibling in siblingPaths {
            let siblingURL = URL(fileURLWithPath: sibling)
            let name = siblingURL.lastPathComponent
            let ext = siblingURL.pathExtension.lowercased()
            guard supportedExtensions.contains(ext) else { continue }

            let lower = name.lowercased()
            let nameStem = siblingURL.deletingPathExtension().lastPathComponent.lowercased()
            guard nameStem == stem || lower.hasPrefix("\(stem).") else { continue }

            let lang = detectLanguage(from: name)
            results.append(
                ExternalSubtitleFile(
                    path: sibling,
                    label: labelFor(filename: name, language: lang),
                    languageHint: lang
                )
            )
        }

        return results.sorted { lhs, rhs in
            priorityScore(lhs.languageHint) < priorityScore(rhs.languageHint)
        }
    }

    private static func detectLanguage(from filename: String) -> String? {
        let range = NSRange(filename.startIndex..., in: filename)
        guard let match = langTagRegex.firstMatch(in: filename, range: range),
              let capRange = Range(match.range(at: 1), in: filename) else {
            return nil
        }
        return String(filename[capRange]).lowercased()
    }

    private static func labelFor(filename: String, language: String?) -> String {
        let ext = URL(fileURLWithPath: filename).pathExtension.uppercased()
        switch language {
        case "chs", "sc", "zh-cn", "cn", "zh", "chi": return "简体中文 (\(ext))"
        case "cht", "tc", "zh-tw", "zh-hk": return "繁体中文 (\(ext))"
        case "en", "eng": return "English (\(ext))"
        case "ja", "jp", "jpn": return "日本語 (\(ext))"
        case "ko", "kor": return "한국어 (\(ext))"
        case let tag?: return "\(tag.uppercased()) (\(ext))"
        case nil: return "\(filename)"
        }
    }

    private static func priorityScore(_ language: String?) -> Int {
        switch language {
        case "chs", "sc", "zh-cn", "cn", "zh", "chi": return 0
        case "cht", "tc", "zh-tw", "zh-hk": return 1
        case "en", "eng": return 2
        case .some: return 3
        case nil: return 4
        }
    }
}
