/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program. If not, see <https://www.gnu.org/licenses/>.
 */

import AppKit
import Combine
import Defaults
import Foundation

/// Shared identity and paths for the browser subtitles bridge.
///
/// The extension ID is pinned by the public key embedded in the extension's
/// manifest.json (the matching private key lives at scripts/chrome-extension-key.pem),
/// so "Load unpacked" from any folder yields the same ID and the native
/// messaging manifests below never need rewriting.
enum BrowserSubtitles {
    static let nativeHostName = "com.eave.subtitles"
    static let extensionID = "ebfnpkhhnbcknalpfljoiogpakhbemfo"

    /// Browsers whose now-playing state the extension subtitles may decorate.
    /// Everything here exposes the standard native messaging manifest location.
    static let supportedBrowserBundleIDs: Set<String> = [
        "com.google.Chrome",
        "com.google.Chrome.beta",
        "com.google.Chrome.canary",
        "com.google.Chrome.dev",
        "com.microsoft.edgemac",
        "com.brave.Browser",
        "company.thebrowser.Arc",
        "org.chromium.Chromium",
    ]

    /// (display name, Application Support relative path of the browser's user
    /// data root). A manifest is written only when the root exists, so browsers
    /// that are not installed are never given stray directories.
    static let browserRoots: [(name: String, relativePath: String)] = [
        ("Chrome", "Library/Application Support/Google/Chrome"),
        ("Chrome Beta", "Library/Application Support/Google/Chrome Beta"),
        ("Chrome Dev", "Library/Application Support/Google/Chrome Dev"),
        ("Chrome Canary", "Library/Application Support/Google/Chrome Canary"),
        ("Edge", "Library/Application Support/Microsoft Edge"),
        ("Brave", "Library/Application Support/BraveSoftware/Brave-Browser"),
        ("Arc", "Library/Application Support/Arc/User Data"),
        ("Chromium", "Library/Application Support/Chromium"),
    ]

    static var bridgeDirectory: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("Eave", isDirectory: true)
    }

    /// Where the app unpacks the extension for the user to load in the browser.
    static var extensionDirectory: URL {
        bridgeDirectory.appendingPathComponent("ChromeExtension", isDirectory: true)
    }

    /// Where the native messaging host script is copied. It cannot stay inside
    /// the app bundle because the copy step there does not reliably preserve
    /// the executable bit the host needs.
    static var hostScriptURL: URL {
        bridgeDirectory
            .appendingPathComponent("NativeHost", isDirectory: true)
            .appendingPathComponent("eave-native-host.pl")
    }

    static var socketPath: String {
        bridgeDirectory.appendingPathComponent("chrome-subtitles.sock").path
    }

    /// The JSON Chrome reads when the extension calls connectNative.
    static func nativeMessagingManifest() -> [String: Any] {
        [
            "name": nativeHostName,
            "description": "Receives browser video subtitles for Eave.",
            "path": hostScriptURL.path,
            "type": "stdio",
            "allowed_origins": ["chrome-extension://\(extensionID)/"],
        ]
    }
}

/// One message from the extension, relayed through the native messaging host.
private struct BrowserSubtitleMessage: Decodable {
    let type: String
    let text: String?
    let hasLine: Bool?
    let captionsAvailable: Bool?
    let currentTime: Double?
    let url: String?
    let title: String?
    // Diagnostics (type == "diag")
    let cues: Int?
    let cur: Int?
    let tlEnd: Int?
    let cap: Bool?
    let dom: String?
    let vis: String?
    let hasVideo: Bool?
}

/// A small POSIX Unix-domain-socket server.
///
/// The native messaging host is spawned by Chrome, so it cannot talk to Eave
/// in process; it connects here instead. The wire format on the socket is one
/// JSON message per write -- the length-prefixed native messaging framing
/// starts and ends inside the host script.
final class BrowserSubtitleSocketServer {
    private let queue = DispatchQueue(label: "app.eave.browser-subtitles")
    private let socketPath: String
    private var listenFD: Int32 = -1
    private var listenSource: DispatchSourceRead?
    private var clients: [Int32: ClientConnection] = [:]

    /// Delivered on the internal queue; callers are expected to hop threads.
    var onFrame: ((Data) -> Void)?
    /// Delivered on the internal queue; callers are expected to hop threads.
    var onClientCountChanged: ((Int) -> Void)?

    private struct ClientConnection {
        let fd: Int32
        let source: DispatchSourceRead
        var buffer: Data
    }

    init(socketPath: String) {
        self.socketPath = socketPath
    }

    var clientCount: Int { clients.count }

    func start() {
        guard listenFD == -1 else { return }

        // A leftover socket file from a crashed run would fail bind().
        try? FileManager.default.removeItem(atPath: socketPath)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        // utf8CString includes the NUL terminator sun_path requires.
        let pathBytes = Array(socketPath.utf8CString)
        guard pathBytes.count <= 104 else {
            close(fd)
            return
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { destination in
            destination.baseAddress!.copyMemory(
                from: pathBytes,
                byteCount: pathBytes.count * MemoryLayout<CChar>.size
            )
        }

        let bindResult = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                bind(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0, listen(fd, 8) == 0 else {
            close(fd)
            return
        }

        // The listener must be non-blocking: accept() on a blocking socket
        // would park the dispatch queue inside its own event handler after
        // the first client, starving every client read source on the same
        // queue forever. EWOULDBLOCK is what lets the accept loop return.
        let currentFlags = fcntl(fd, F_GETFL, 0)
        guard currentFlags >= 0 else {
            close(fd)
            return
        }
        guard fcntl(fd, F_SETFL, currentFlags | O_NONBLOCK) >= 0 else {
            close(fd)
            return
        }

        listenFD = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            self?.acceptClients()
        }
        source.setCancelHandler { [fd] in
            close(fd)
        }
        source.resume()
        listenSource = source
    }

    func stop() {
        for connection in clients.values {
            connection.source.cancel()
            close(connection.fd)
        }
        clients.removeAll()
        listenSource?.cancel()
        listenSource = nil
        listenFD = -1
        try? FileManager.default.removeItem(atPath: socketPath)
    }

    private func acceptClients() {
        while true {
            let fd = accept(listenFD, nil, nil)
            if fd == -1 {
                if errno == EWOULDBLOCK || errno == EAGAIN { return }
                continue
            }

            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self] in
                self?.readFromClient(fd)
            }
            source.setCancelHandler { [fd] in
                close(fd)
            }
            source.resume()
            clients[fd] = ClientConnection(fd: fd, source: source, buffer: Data())

            // The host relays this to the extension, which lights its badge.
            let status = Data("{\"type\":\"status\",\"connected\":true}".utf8)
            status.withUnsafeBytes { bytes in
                _ = write(fd, bytes.baseAddress, bytes.count)
            }

            onClientCountChanged?(clients.count)
        }
    }

    private func readFromClient(_ fd: Int32) {
        guard clients[fd] != nil else { return }

        var chunk = [UInt8](repeating: 0, count: 65_536)
        let readCount = read(fd, &chunk, chunk.count)
        guard readCount > 0 else {
            removeClient(fd)
            return
        }

        clients[fd]?.buffer.append(contentsOf: chunk[0..<readCount])
        drainFrames(fd: fd)
    }

    private func drainFrames(fd: Int32) {
        guard var connection = clients[fd] else { return }

        while connection.buffer.count >= 4 {
            let length = UInt32(connection.buffer[0])
                | UInt32(connection.buffer[1]) << 8
                | UInt32(connection.buffer[2]) << 16
                | UInt32(connection.buffer[3]) << 24
            let total = 4 + Int(length)
            // A garbage or malicious length must not pin the buffer forever.
            guard length < 4 * 1_024 * 1_024 else {
                removeClient(fd)
                return
            }
            guard connection.buffer.count >= total else { break }

            let payload = connection.buffer.subdata(in: 4..<total)
            connection.buffer.removeSubrange(0..<total)
            onFrame?(payload)
        }

        clients[fd] = connection
    }

    private func removeClient(_ fd: Int32) {
        guard let connection = clients.removeValue(forKey: fd) else { return }
        connection.source.cancel()
        onClientCountChanged?(clients.count)
    }
}

/// Owns the browser subtitles bridge: the socket the extension host connects
/// to, the on-disk install the extension and its native messaging manifests
/// need, and the forwarding of subtitle lines into MusicManager's lyric state.
@MainActor
final class BrowserSubtitleManager: ObservableObject {
    static let shared = BrowserSubtitleManager()

    /// How many native messaging hosts currently hold the socket. Zero means
    /// no extension is talking to Eave (yet).
    @Published private(set) var clientCount: Int = 0
    @Published private(set) var lastMessageAt: Date?
    /// Browsers found installed when the bridge support was last installed.
    @Published private(set) var installedBrowserNames: [String] = []

    private var server: BrowserSubtitleSocketServer?
    private var cancellables = Set<AnyCancellable>()

    private init() {
        Defaults.publisher(.browserSubtitlesEnabled)
            .receive(on: RunLoop.main)
            .sink { [weak self] change in
                guard let self else { return }
                if change.newValue {
                    self.enable()
                } else {
                    self.disable()
                }
            }
            .store(in: &cancellables)

        // The publisher only fires on changes; a persisted-on setting needs the
        // bridge brought up right now, on launch.
        if Defaults[.browserSubtitlesEnabled] {
            enable()
        }
    }

    // MARK: - Lifecycle

    private func enable() {
        installSupport()
        startServerIfNeeded()
    }

    private func disable() {
        server?.stop()
        server = nil
        clientCount = 0
    }

    private func startServerIfNeeded() {
        guard server == nil else { return }

        let newServer = BrowserSubtitleSocketServer(socketPath: BrowserSubtitles.socketPath)
        newServer.onFrame = { [weak self] data in
            DispatchQueue.main.async {
                self?.handleFrame(data)
            }
        }
        newServer.onClientCountChanged = { [weak self] count in
            DispatchQueue.main.async {
                self?.clientCount = count
            }
        }
        newServer.start()
        server = newServer
    }

    private func handleFrame(_ data: Data) {
        lastMessageAt = Date()
        guard let message = try? JSONDecoder().decode(BrowserSubtitleMessage.self, from: data) else {
            print("BrowserSubtitleBridge frame decode failed: \(String(data: data, encoding: .utf8) ?? "<binary>")")
            return
        }

        if message.type == "diag" {
            #if DEBUG
            print(
                "BrowserSubtitleBridge diag: cues=\(message.cues ?? -99) tlEnd=\(message.tlEnd ?? -1)s " +
                "cur=\(message.cur ?? -1)s cap=\(message.cap ?? false) vis=\(message.vis ?? "?") " +
                "video=\(message.hasVideo ?? false) dom='\(message.dom ?? "")' url=\(message.url ?? "?")"
            )
            #endif
            return
        }

        guard message.type == "subtitle" else { return }

        let hasLine = message.hasLine == true && !(message.text ?? "").isEmpty
        // No line *and* the page says no caption state at all is the viewer
        // having turned CC off; no line while captions could still appear is
        // just a gap between lines. The manager clears fast for the first and
        // holds the last line through the second.
        let captionsOff = !hasLine && message.captionsAvailable == false
        #if DEBUG
        print("BrowserSubtitleBridge frame: hasLine=\(hasLine) captionsOff=\(captionsOff) text=\(message.text ?? "nil")")
        #endif
        MusicManager.shared.renewBrowserSubtitle(
            hasLine ? message.text : nil,
            captionsOff: captionsOff
        )
    }

    // MARK: - Install

    /// Copies the bundled extension and native host to their stable on-disk
    /// homes and writes the native messaging manifest for every installed
    /// browser. Idempotent; run again whenever the bundle contents change.
    func installSupport() {
        let fileManager = FileManager.default
        // The extension files bundle at the resources root: project groups are
        // navigator-only structure and do not create bundle subdirectories.
        guard let bundleResources = Bundle.main.resourceURL else {
            print("BrowserSubtitleManager: bundle resources missing")
            return
        }
        let extensionFileNames = ["manifest.json", "background.js", "content.js", "injected-main.js"]
        for name in extensionFileNames
        where !fileManager.fileExists(atPath: bundleResources.appendingPathComponent(name).path) {
            print("BrowserSubtitleManager: bundled \(name) missing")
            return
        }
        let bundledHost = bundleResources.appendingPathComponent("eave-native-host.pl")
        guard fileManager.fileExists(atPath: bundledHost.path) else {
            print("BrowserSubtitleManager: bundled eave-native-host.pl missing")
            return
        }

        do {
            try fileManager.createDirectory(at: BrowserSubtitles.bridgeDirectory, withIntermediateDirectories: true)

            let extensionDestination = BrowserSubtitles.extensionDirectory
            try fileManager.createDirectory(at: extensionDestination, withIntermediateDirectories: true)
            for name in extensionFileNames {
                let destination = extensionDestination.appendingPathComponent(name)
                if fileManager.fileExists(atPath: destination.path) {
                    try fileManager.removeItem(at: destination)
                }
                try fileManager.copyItem(at: bundleResources.appendingPathComponent(name), to: destination)
            }

            let hostDestination = BrowserSubtitles.hostScriptURL
            try fileManager.createDirectory(
                at: hostDestination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if fileManager.fileExists(atPath: hostDestination.path) {
                try fileManager.removeItem(at: hostDestination)
            }
            try fileManager.copyItem(at: bundledHost, to: hostDestination)
            try fileManager.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: hostDestination.path
            )
        } catch {
            print("BrowserSubtitleManager: install failed: \(error)")
            return
        }

        let manifest = BrowserSubtitles.nativeMessagingManifest()
        let manifestData = try? JSONSerialization.data(
            withJSONObject: manifest,
            options: [.prettyPrinted, .sortedKeys]
        )
        guard let manifestData else { return }

        var installed: [String] = []
        let home = fileManager.homeDirectoryForCurrentUser
        for browser in BrowserSubtitles.browserRoots {
            let browserRoot = home.appendingPathComponent(browser.relativePath)
            // Only browsers that exist get the manifest; creating the
            // directory for a browser that is not installed is clutter with
            // no reader.
            guard fileManager.fileExists(atPath: browserRoot.path) else { continue }

            let hostDirectory = browserRoot.appendingPathComponent("NativeMessagingHosts", isDirectory: true)
            do {
                try fileManager.createDirectory(at: hostDirectory, withIntermediateDirectories: true)
                try manifestData.write(
                    to: hostDirectory.appendingPathComponent("\(BrowserSubtitles.nativeHostName).json"),
                    options: .atomic
                )
                installed.append(browser.name)
            } catch {
                print("BrowserSubtitleManager: manifest for \(browser.name) failed: \(error)")
            }
        }
        installedBrowserNames = installed
    }

    /// Shows the unpacked-extension folder the user loads in the browser.
    func revealExtensionFolder() {
        installSupport()
        let directory = BrowserSubtitles.extensionDirectory
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([directory])
    }

    /// The one-line instruction users need after enabling the toggle.
    static var setupHint: String {
        "Load the unpacked extension from ~/Library/Application Support/Eave/ChromeExtension at chrome://extensions (Developer mode)."
    }
}
