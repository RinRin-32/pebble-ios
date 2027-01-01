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
            case .noteTooLong: "Your text is too long. pebble takes up to \(PebbleAPI.maxQuestion) characters here."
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

    /// Pages and text, in order.
    var texts: [String] = []
    var files: [Upload] = []

    mutating func add(text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Safari gives the address twice.
        if !text.isEmpty, !texts.contains(text) { texts.append(text) }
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

    /// The first message of the chat and its files. What was shared stays apart from
    /// what the person wrote. pebble cuts a long message, so long text becomes a file.
    func prepared(note: String) throws(Problem) -> (message: String, files: [Upload]) {
        guard !texts.isEmpty || !files.isEmpty else { throw .nothing }
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard note.unicodeScalars.count <= PebbleAPI.maxQuestion else { throw .noteTooLong }
        let alone = note.isEmpty ? "Shared from my phone." : note
        guard !texts.isEmpty else { return (alone, files) }
        let text = texts.joined(separator: "\n\n")
        let message = (note.isEmpty ? "" : note + "\n\n") + "Shared from my phone:\n\n" + text
        if message.unicodeScalars.count <= PebbleAPI.maxQuestion { return (message, files) }
        var all = self
        try all.add(file: Data(text.utf8), name: "Shared text.txt", type: .plainText)
        return (alone, all.files)
    }

    /// A JPEG of at most 2048 points a side, read without unpacking the whole
    /// picture. It has none of the original's data, such as the place.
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
