import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A file as pebble takes it with a new chat.
struct Upload: Equatable, Sendable {
    var name: String
    var type: String
    var data: Data
}

/// What was shared, made ready for pebble. No iOS calls to the outside here.
struct SharedContent: Equatable, Sendable {
    enum Problem: Error, Equatable {
        case tooBig(String, String), unknownKind(String), damaged(String), tooMany, tooMuch, noteTooLong, nothing

        var message: String {
            switch self {
            case .tooBig(let name, let limit): "“\(name)” is too big. pebble takes up to \(limit)."
            case .unknownKind(let name): "pebble cannot read “\(name)”. It takes pictures, PDFs and text."
            case .damaged(let name): "“\(name)” cannot be opened. The file may be damaged."
            case .tooMany: "At most \(SharedContent.maxFiles) files at a time."
            case .tooMuch: "This is too much at once. Share fewer files."
            case .noteTooLong: "Your text is too long. It can have up to \(SharedContent.maxNote) characters."
            case .nothing: "There is nothing here that pebble can read."
            }
        }
    }

    /// The limits of pebble for a new chat.
    static let maxFiles = 10
    static let maxBytes = 4 * 1024 * 1024
    static let maxTextBytes = 512 * 1024
    /// Our own: iOS ends a share sheet that needs much memory.
    static let maxTotal = 20 * 1024 * 1024

    var pages: [String] = []
    var texts: [String] = []
    var files: [Upload] = []

    mutating func add(text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Safari gives the address twice.
        guard !text.isEmpty, !pages.contains(text), !texts.contains(text) else { return }
        if Self.isPage(text) { pages.append(text) } else { texts.append(text) }
    }

    private static func isPage(_ text: String) -> Bool {
        guard !text.contains(where: \.isWhitespace), let url = URL(string: text) else { return false }
        return ["http", "https"].contains(url.scheme?.lowercased()) && url.host()?.isEmpty == false
    }

    mutating func add(file data: Data, name: String, type: UTType) throws(Problem) {
        guard files.count < Self.maxFiles else { throw .tooMany }
        var file = Upload(name: name, type: type.preferredMIMEType ?? "text/plain", data: data)
        if type.conforms(to: .image) {
            guard let small = Self.smaller(data) else { throw .damaged(name) }
            file = Upload(name: (name as NSString).deletingPathExtension + ".jpg", type: "image/jpeg", data: small)
        } else if !type.conforms(to: .pdf) {
            guard type.conforms(to: .text), String(data: data, encoding: .utf8) != nil else {
                throw .unknownKind(name)
            }
            guard data.count <= Self.maxTextBytes else { throw .tooBig(name, "512 KB of text") }
            // pebble takes any text/…, but few of the others.
            if !file.type.hasPrefix("text/") { file.type = "text/plain" }
        }
        guard file.data.count <= Self.maxBytes else { throw .tooBig(name, "4 MB") }
        guard files.reduce(file.data.count, { $0 + $1.data.count }) <= Self.maxTotal else { throw .tooMuch }
        files.append(file)
    }

    /// The first message of the chat and its files. pebble takes the message as the
    /// person's own words, which can allow something. So shared text is always a file.
    func prepared(note: String) throws(Problem) -> (message: String, files: [Upload]) {
        guard !pages.isEmpty || !texts.isEmpty || !files.isEmpty else { throw .nothing }
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard note.unicodeScalars.count <= Self.maxNote else { throw .noteTooLong }
        func message(_ pages: [String], hasText: Bool) -> String {
            var parts = note.isEmpty ? [] : [note]
            if !pages.isEmpty { parts += ["Shared from my phone:"] + pages }
            if hasText { parts.append(Self.textIsInTheFile) }
            return parts.isEmpty ? "Shared from my phone." : parts.joined(separator: "\n\n")
        }
        var (inMessage, inFile) = (pages, texts)
        // pebble cuts a longer one without a word, so many addresses go into the file too.
        if message(pages, hasText: !texts.isEmpty).unicodeScalars.count > PebbleAPI.maxQuestion {
            (inMessage, inFile) = ([], pages + texts)
        }
        var all = self
        if !inFile.isEmpty {
            try all.add(file: Data(inFile.joined(separator: "\n\n").utf8), name: Self.textFile, type: .plainText)
        }
        return (message(inMessage, hasText: !inFile.isEmpty), all.files)
    }
    /// Less than a message, to leave room for the app's own words.
    static let maxNote = 4000
    private static let textFile = "Shared text.txt"
    private static let textIsInTheFile = "The text shared from my phone is in the file “\(textFile)”."

    /// A JPEG of at most 2048 points a side. It has none of the original's data,
    /// such as the place.
    static func smaller(_ data: Data) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2048,
        ]
        let result = NSMutableData()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
            // Of a damaged picture iOS makes a black one, without an error. It has no data.
            image.dataProvider?.data != nil,
            let target = CGImageDestinationCreateWithData(result, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(target) ? result as Data : nil
    }
}
