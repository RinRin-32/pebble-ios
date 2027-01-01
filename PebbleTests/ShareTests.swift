import Foundation
import ImageIO
import Testing
import UIKit
import UniformTypeIdentifiers
import WebKit

@testable import Pebble

@Suite struct SharedContentTests {
    @Test func messageKeepsTheNoteApart() throws {
        var content = SharedContent()
        #expect(throws: SharedContent.Problem.nothing) { try content.prepared(note: "Hi") }
        content.add(text: " https://example.com/ ")
        content.add(text: "https://example.com/")
        #expect(
            try content.prepared(note: "Sum this up\n").message
                == "Sum this up\n\nShared from my phone:\n\nhttps://example.com/"
        )
        #expect(try content.prepared(note: "").message == "Shared from my phone:\n\nhttps://example.com/")
        var file = SharedContent()
        try file.add(file: Data("a".utf8), name: "a.txt", type: .plainText)
        #expect(try file.prepared(note: "").message == "Shared from my phone.")
        #expect(try file.prepared(note: "Read this").message == "Read this")
    }

    @Test func onlyWhatPebbleCanRead() throws {
        var content = SharedContent()
        let big = Data(count: SharedContent.maxBytes + 1)
        #expect(throws: SharedContent.Problem.tooBig("a.pdf", "4 MB")) {
            try content.add(file: big, name: "a.pdf", type: .pdf)
        }
        #expect(throws: SharedContent.Problem.unknownKind("a.zip")) {
            try content.add(file: Data([1]), name: "a.zip", type: .zip)
        }
        #expect(throws: SharedContent.Problem.unknownKind("a.txt")) {
            try content.add(file: Data([0xff, 0xfe, 0xff]), name: "a.txt", type: .plainText)
        }
        #expect(throws: SharedContent.Problem.damaged("a.png")) {
            try content.add(file: Data("no picture".utf8), name: "a.png", type: .png)
        }
        let long = Data(count: SharedContent.maxTextBytes + 1)
        #expect(throws: SharedContent.Problem.tooBig("a.txt", "512 KB of text")) {
            try content.add(file: long, name: "a.txt", type: .plainText)
        }
        #expect(content.files.isEmpty)
        for i in 0..<SharedContent.maxFiles {
            try content.add(file: Data("a".utf8), name: "\(i).json", type: .json)
        }
        #expect(throws: SharedContent.Problem.tooMany) {
            try content.add(file: Data("a".utf8), name: "x", type: .json)
        }
    }

    /// pebble cuts a first message after 4096 characters, and says nothing.
    @Test func longTextIsSentAsAFile() throws {
        let max = PebbleAPI.maxQuestion
        var content = SharedContent()
        let text = String(repeating: "é", count: max - 23)
        content.add(text: text)
        let fits = try content.prepared(note: "")
        #expect(fits.message.unicodeScalars.count == max && fits.files.isEmpty)
        let long = try content.prepared(note: "Sum this up")
        #expect(long.message == "Sum this up")
        #expect(long.files == [Upload(name: "Shared text.txt", type: "text/plain", data: Data(text.utf8))])
        #expect(throws: SharedContent.Problem.noteTooLong) {
            try content.prepared(note: String(repeating: "a", count: max + 1))
        }
    }

    @Test func notMoreThanTheShareSheetCanHold() throws {
        var content = SharedContent()
        let pdf = Data(count: SharedContent.maxBytes)
        for i in 0..<5 { try content.add(file: pdf, name: "\(i).pdf", type: .pdf) }
        #expect(throws: SharedContent.Problem.tooMuch) { try content.add(file: pdf, name: "x.pdf", type: .pdf) }
    }

    /// A photo as an iPhone makes them: 3000 x 1000 points of green, with a made-up place.
    /// Not made here: the Macs of GitHub may not be able to write HEIC.
    private static func photo() throws -> Data {
        try Data(contentsOf: URL(filePath: #filePath).deletingLastPathComponent().appending(path: "place.heic"))
    }

    @Test func picturesAreSmallerAndHaveNoPlace() throws {
        let original = try Self.photo()
        func properties(_ data: Data) throws -> [CFString: Any] {
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        }
        #expect(try properties(original)[kCGImagePropertyGPSDictionary] != nil)

        var content = SharedContent()
        try content.add(file: original, name: "IMG_1.HEIC", type: .heic)
        #expect(content.files[0].name == "IMG_1.jpg" && content.files[0].type == "image/jpeg")
        let sent = try properties(content.files[0].data)
        #expect(sent[kCGImagePropertyPixelWidth] as? Int == 2048)
        #expect(sent[kCGImagePropertyGPSDictionary] == nil)
    }

    /// iOS hands over a black picture instead of an error.
    @Test func aDamagedPictureIsNotSentAsABlackOne() throws {
        var photo = try Self.photo()
        let pixels = try #require(photo.range(of: Data("mdat".utf8))).upperBound
        for i in (pixels + 400)..<photo.count { photo[i] = 0 }
        var content = SharedContent()
        #expect(throws: SharedContent.Problem.damaged("IMG_1.HEIC")) {
            try content.add(file: photo, name: "IMG_1.HEIC", type: .heic)
        }
    }

    @Test func aFileNameCannotAddAHeader() {
        let file = Upload(name: "a\"\r\nX: y\".txt", type: "text/plain", data: Data("hello".utf8))
        let form = String(decoding: PebbleAPI.form(Data("{}".utf8), [file], boundary: "B"), as: UTF8.self)
        #expect(
            form == "--B\r\nContent-Disposition: form-data; name=\"meta\"\r\n\r\n{}\r\n"
                + "--B\r\nContent-Disposition: form-data; name=\"file\"; filename=\"aX: y.txt\"\r\n"
                + "Content-Type: text/plain\r\n\r\nhello\r\n--B--\r\n")
    }
}

extension LogoutTests {
    @Test(.timeLimit(.minutes(1))) func theShareSheetHasTheLoginOnlyWhileItIsOn() async {
        let settings = Settings(defaults: defaults)
        settings.use(old)
        let data = FakeData([login()])
        let model = AppModel(settings: settings, data: data)
        await model.updateSharedLogin()
        #expect(SharedLogin.read() == nil)
        settings.sharing = true
        await model.updateSharedLogin()
        let shared = SharedLogin(address: "http://localhost:1/", cookie: "turnstone_auth_console=old")
        #expect(SharedLogin.read() == shared)
        settings.sharing = false
        await model.updateSharedLogin()
        #expect(SharedLogin.read() == nil)
        settings.sharing = true
        await model.updateSharedLogin()
        #expect(SharedLogin.read() == shared)
        // Even if WebKit does not answer.
        data.answers = 0
        let logout = Task { await model.logOut() }
        while SharedLogin.read() != nil { await Task.yield() }
        data.answerAll()
        await logout.value
        #expect(SharedLogin.read() == nil)
    }

    @Test(.timeLimit(.minutes(1))) func aStartAfterALogoutClearsTheShareSheet() async {
        let settings = Settings(defaults: defaults)
        settings.use(old)
        settings.sharing = true
        let data = FakeData([login()])
        #expect(await removal(data, muchTime).begin(old))
        SharedLogin(address: "http://localhost:1/", cookie: "old").save()
        data.answers = 0
        let model = AppModel(settings: settings, data: data, limit: muchTime)
        #expect(SharedLogin.read() == nil)
        data.answerAll()
        await model.starting?.value
        #expect(SharedLogin.read() == nil)
    }
}
