import AVFoundation
import ImageIO
import MediaPlayer
import Network
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// A small web server on the phone that hands chosen photos and videos to the TV.
/// Each file sits behind a random name, and only while the app is open.
final class MediaServer: @unchecked Sendable {
    struct Item: Sendable {
        let file: URL
        let type: String
    }

    static let shared = MediaServer()
    private let queue = DispatchQueue(label: "media")
    private var items: [String: Item] = [:]
    private var listener: NWListener?

    /// Addresses for the file itself, and for a black page that shows it full screen.
    func share(_ item: Item) async -> (media: URL, page: URL)? {
        guard let port = await start(), let host = HomeNetwork.wifiAddress() else { return nil }
        let name = UUID().uuidString.lowercased()
        queue.sync { items[name] = item }
        let base = "http://\(host):\(port)/"
        return (URL(string: base + name + "." + item.file.pathExtension.lowercased())!, URL(string: base + "show/" + name)!)
    }

    func stop() {
        queue.sync {
            listener?.cancel()
            listener = nil
            items = [:]
        }
    }

    private func start() async -> UInt16? {
        if queue.sync(execute: { listener == nil }) {
            guard let new = try? NWListener(using: .tcp) else { return nil }
            new.newConnectionHandler = { [weak self] in self?.answer($0) }
            new.start(queue: queue)
            queue.sync { listener = new }
        }
        for _ in 0..<30 {
            if let port = queue.sync(execute: { listener?.state == .ready ? listener?.port?.rawValue : nil }) { return port }
            try? await Task.sleep(for: .milliseconds(100))
        }
        stop()
        return nil
    }

    private func answer(_ link: NWConnection) {
        link.start(queue: queue)
        read(link, Data())
    }

    private func read(_ link: NWConnection, _ so: Data) {
        link.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, done, error in
            guard let self, let data, error == nil else { return link.cancel() }
            let all = so + data
            if all.range(of: Data("\r\n\r\n".utf8)) != nil {
                self.reply(to: String(decoding: all, as: UTF8.self), on: link)
            } else if done || all.count > 32768 {
                link.cancel()
            } else {
                self.read(link, all)
            }
        }
    }

    private func reply(to request: String, on link: NWConnection) {
        let lines = request.components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ").map(String.init)
        guard first.count > 1, ["GET", "HEAD"].contains(first[0]) else { return finish(link, "405 Method Not Allowed", [:], Data()) }
        let parts = first[1].split(separator: "/").map(String.init)
        let name = (parts.last ?? "").components(separatedBy: ".")[0]
        guard let item = items[name] else { return finish(link, "404 Not Found", [:], Data()) }
        if parts.first == "show" {
            let source = "/\(name).\(item.file.pathExtension.lowercased())"
            let body = item.type.hasPrefix("video") ? "<video src=\"\(source)\" autoplay controls></video>" : "<img src=\"\(source)\">"
            let page = "<!doctype html><meta charset=utf-8><style>html,body{margin:0;height:100%;background:#000}"
                + "img,video{width:100vw;height:100vh;object-fit:contain}</style>" + body
            return finish(link, "200 OK", ["Content-Type": "text/html"], Data(page.utf8))
        }
        guard let handle = try? FileHandle(forReadingFrom: item.file), let size = try? handle.seekToEnd(), size > 0 else {
            return finish(link, "404 Not Found", [:], Data())
        }
        var from: UInt64 = 0, to = size - 1, status = "200 OK"
        var headers = ["Content-Type": item.type, "Accept-Ranges": "bytes"]
        if let range = lines.first(where: { $0.lowercased().hasPrefix("range: bytes=") }) {
            let ends = range.dropFirst(13).split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            if ends.count == 2 {
                if let start = UInt64(ends[0]) {
                    from = start
                    if let end = UInt64(ends[1]) { to = min(end, size - 1) }
                } else if let tail = UInt64(ends[1]) {
                    from = size - min(tail, size)
                }
            }
            guard from <= to else { return finish(link, "416 Range Not Satisfiable", ["Content-Range": "bytes */\(size)"], Data()) }
            status = "206 Partial Content"
            headers["Content-Range"] = "bytes \(from)-\(to)/\(size)"
        }
        headers["Content-Length"] = String(to - from + 1)
        try? handle.seek(toOffset: from)
        let wantsBody = first[0] == "GET"
        link.send(content: head(status, headers), completion: .contentProcessed { [weak self] error in
            if error != nil || !wantsBody { self?.end(link) } else { self?.pump(handle, to - from + 1, link) }
        })
    }

    private func pump(_ handle: FileHandle, _ left: UInt64, _ link: NWConnection) {
        guard left > 0, let part = try? handle.read(upToCount: Int(min(left, 262_144))), !part.isEmpty else { return end(link) }
        link.send(content: part, completion: .contentProcessed { [weak self] error in
            if error != nil { link.cancel() } else { self?.pump(handle, left - UInt64(part.count), link) }
        })
    }

    private func head(_ status: String, _ headers: [String: String]) -> Data {
        Data(("HTTP/1.1 \(status)\r\n" + headers.map { "\($0.key): \($0.value)\r\n" }.joined() + "Connection: close\r\n\r\n").utf8)
    }

    private func finish(_ link: NWConnection, _ status: String, _ headers: [String: String], _ body: Data) {
        var all = headers
        all["Content-Length"] = String(body.count)
        link.send(content: head(status, all) + body, completion: .contentProcessed { [weak self] _ in self?.end(link) })
    }

    private func end(_ link: NWConnection) {
        link.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in link.cancel() })
    }
}

// MARK: Photos sheet

struct MovieFile: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + received.file.pathExtension)
            try FileManager.default.copyItem(at: received.file, to: copy)
            return MovieFile(url: copy)
        }
    }
}

struct SharedMedia: Identifiable {
    let id = UUID()
    let item: MediaServer.Item
    let preview: UIImage?

    static func load(_ picked: PhotosPickerItem) async -> SharedMedia? {
        if picked.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
            guard let movie = try? await picked.loadTransferable(type: MovieFile.self) else { return nil }
            let file = await mp4(movie.url) ?? movie.url
            let maker = AVAssetImageGenerator(asset: AVURLAsset(url: file))
            maker.appliesPreferredTrackTransform = true
            maker.maximumSize = CGSize(width: 900, height: 900)
            let frame = try? await maker.image(at: .zero).image
            return SharedMedia(item: .init(file: file, type: file.pathExtension.lowercased() == "mov" ? "video/quicktime" : "video/mp4"),
                               preview: frame.map { UIImage(cgImage: $0) })
        }
        guard let data = try? await picked.loadTransferable(type: Data.self) else { return nil }
        return await photo(data)
    }

    /// TVs can't show every iPhone photo, so send a JPEG no bigger than a 4K screen.
    static func photo(_ data: Data) async -> SharedMedia? {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: 3840] as [CFString: Any]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let picture = UIImage(cgImage: image)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        guard let jpeg = picture.jpegData(compressionQuality: 0.88), (try? jpeg.write(to: file)) != nil else { return nil }
        return SharedMedia(item: .init(file: file, type: "image/jpeg"), preview: await picture.byPreparingThumbnail(ofSize: fit(picture.size, 900)))
    }

    private static func fit(_ size: CGSize, _ most: CGFloat) -> CGSize {
        let scale = min(1, most / max(size.width, size.height))
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    /// Repacks an iPhone video as MP4 without changing its quality.
    private static func mp4(_ movie: URL) async -> URL? {
        guard let work = AVAssetExportSession(asset: AVURLAsset(url: movie), presetName: AVAssetExportPresetPassthrough) else { return nil }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        work.shouldOptimizeForNetworkUse = true
        guard (try? await work.export(to: file, as: .mp4)) != nil else { return nil }
        return file
    }
}

struct PhotosSheet: View {
    @Environment(Hub.self) private var hub
    @Environment(\.dismiss) private var dismiss
    @State private var picked: [PhotosPickerItem] = []
    @State private var items: [SharedMedia] = []
    @State private var index = 0
    @State private var loading = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                Chooser()
                if items.indices.contains(index) {
                    Group {
                        if let preview = items[index].preview { Image(uiImage: preview).resizable().scaledToFit() }
                        else { Image(systemName: "film").font(.system(size: 60)).foregroundStyle(Look.quiet) }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity).clipShape(RoundedRectangle(cornerRadius: 18))
                    HStack(spacing: 14) {
                        step("chevron.left", "Previous", by: -1)
                        Text("\(index + 1) of \(items.count)").font(.system(size: 17, weight: .semibold)).monospacedDigit().frame(maxWidth: .infinity)
                        step("chevron.right", "Next", by: 1)
                    }
                    Button("Not showing? Try the TV's browser") { send(inBrowser: true) }.font(.system(size: 15, weight: .medium))
                } else {
                    Spacer()
                    Text(loading ? "Getting them ready" : "Pick photos or videos to show on the TV. Keep this open while they are on screen.")
                        .font(.system(size: 17)).foregroundStyle(Look.quiet).multilineTextAlignment(.center)
                    if loading { ProgressView() }
                    Spacer()
                }
                PhotosPicker(selection: $picked, maxSelectionCount: 30, selectionBehavior: .ordered, matching: .any(of: [.images, .videos])) {
                    Text(items.isEmpty ? "Choose photos" : "Choose others").font(.system(size: 17, weight: .semibold)).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large).foregroundStyle(Look.ink)
            }
            .padding(20).tint(Look.tint)
            .navigationTitle("Photos on the TV").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .onChange(of: picked) { _, new in
            guard !new.isEmpty else { return }
            loading = true
            items = []
            index = 0
            Task {
                for one in new {
                    guard let media = await SharedMedia.load(one) else { continue }
                    items.append(media)
                    if items.count == 1 { send() }
                }
                loading = false
                if items.isEmpty { hub.say("Those couldn't be opened") }
            }
        }
        .onDisappear { MediaServer.shared.stop() }
    }

    private func step(_ symbol: String, _ name: String, by amount: Int) -> some View {
        Button {
            hub.buzz()
            index += amount
            send()
        } label: {
            Symbol(name: symbol).frame(width: 84, height: 54).background(Raised(shape: RoundedRectangle(cornerRadius: 20)))
        }
        .disabled(!items.indices.contains(index + amount)).opacity(items.indices.contains(index + amount) ? 1 : 0.4)
        .accessibilityLabel(name)
    }

    private func send(inBrowser: Bool = false) {
        let media = items[index]
        Task { await hub.share(media.item, inBrowser: inBrowser) }
    }
}

// MARK: iPhone volume buttons

/// Turns presses of the iPhone's volume buttons into presses for the TV, while the app is on screen.
@MainActor
final class VolumeButtons {
    private lazy var view = MPVolumeView(frame: CGRect(x: -400, y: -400, width: 10, height: 10))
    private var watch: NSKeyValueObservation?
    private var own: Float = 0.5
    private var last: Float = 0.5
    private var before: Float?
    private var press: ((Bool) -> Void)?

    func start(_ press: @escaping (Bool) -> Void) {
        self.press = press
        guard watch == nil else { return }
        let audio = AVAudioSession.sharedInstance()
        try? audio.setCategory(.ambient, options: .mixWithOthers)
        try? audio.setActive(true)
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        // Its being on screen also stops iOS from showing its own volume bar.
        window?.insertSubview(view, at: 0)
        view.alpha = 0.01
        before = audio.outputVolume
        own = min(max(audio.outputVolume, 0.2), 0.8)
        last = audio.outputVolume
        if own != audio.outputVolume { set(own) }
        watch = audio.observe(\.outputVolume, options: .new) { [weak self] _, change in
            guard let now = change.newValue else { return }
            Task { @MainActor in self?.changed(to: now) }
        }
    }

    func stop() {
        guard watch != nil else { return }
        watch = nil
        if let before { set(before) }
        before = nil
        view.removeFromSuperview()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func changed(to now: Float) {
        let up = now > last
        last = now
        guard watch != nil, abs(now - own) > 0.01 else { return }
        press?(up)
        set(own)
    }

    private func set(_ level: Float) {
        // The slider only exists once iOS has laid the view out.
        DispatchQueue.main.async { [view] in view.subviews.compactMap { $0 as? UISlider }.first?.value = level }
    }
}
