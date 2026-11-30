import Darwin
import Foundation

public struct AgentRequest: Codable, Equatable, Sendable {
    public enum Command: String, Codable, Sendable {
        /// The user selects a new area; the request waits for that selection.
        case capture
        /// The newest image already in the pile.
        case latest
        /// Metadata of all screenshots currently in the pile, newest first.
        case pile
        /// One or more screenshots already in the pile.
        case screenshots
        /// A whole display, without the user's involvement.
        case screen
        /// The open windows that `window` can capture.
        case windows
        /// One window's own content, even when other windows cover it.
        case window
    }

    public var command: Command
    /// Shown to the user during area selection.
    public var reason: String?
    /// 1-based position in the display list; 1 is the display with the menu bar.
    public var display: Int?
    /// Window filters: an application name or bundle identifier, a title fragment, or an exact window ID.
    public var app: String?
    public var title: String?
    public var windowID: UInt32?
    /// Pile filters for `screenshots`: number of newest items, specific IDs, 1-based positions, or pinned only.
    public var count: Int?
    public var ids: [UUID]?
    public var indices: [Int]?
    public var pinnedOnly: Bool?

    public init(
        command: Command, reason: String? = nil, display: Int? = nil, app: String? = nil, title: String? = nil,
        windowID: UInt32? = nil, count: Int? = nil, ids: [UUID]? = nil, indices: [Int]? = nil,
        pinnedOnly: Bool? = nil
    ) {
        self.command = command
        self.reason = reason
        self.display = display
        self.app = app
        self.title = title
        self.windowID = windowID
        self.count = count
        self.ids = ids
        self.indices = indices
        self.pinnedOnly = pinnedOnly
    }
}

public struct AgentScreenshot: Codable, Equatable, Sendable {
    public static let defaultBatchLimit = 10
    public static let maxBatchLimit = 20

    /// 1-based position in the pile, where 1 is the newest capture.
    public var index: Int
    public var id: UUID
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var createdAt: Date
    public var isPinned: Bool
    /// Nil when pinned or expiry is turned off.
    public var expiresAt: Date?
    /// Included by `screenshots`; omitted by `pile` listings.
    public var pngData: Data?
    /// Set when `pngData` was already scaled down for the agent; `pixelWidth`/`pixelHeight` remain the original size.
    public var scaledWidth: Int?
    public var scaledHeight: Int?

    public init(
        index: Int, id: UUID, pixelWidth: Int, pixelHeight: Int, createdAt: Date, isPinned: Bool,
        expiresAt: Date? = nil, pngData: Data? = nil, scaledWidth: Int? = nil, scaledHeight: Int? = nil
    ) {
        self.index = index
        self.id = id
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.createdAt = createdAt
        self.isPinned = isPinned
        self.expiresAt = expiresAt
        self.pngData = pngData
        self.scaledWidth = scaledWidth
        self.scaledHeight = scaledHeight
    }

    /// Selects items from a newest-first pile according to the request's filters.
    /// Returns the chosen `(1-based index, item)` pairs and the total number of matching items before capping.
    public static func select<Item>(
        from items: [Item],
        id: (Item) -> UUID,
        isPinned: (Item) -> Bool,
        count: Int? = nil,
        ids: [UUID]? = nil,
        indices: [Int]? = nil,
        pinnedOnly: Bool? = nil,
        defaultLimit: Int = defaultBatchLimit,
        maxLimit: Int = maxBatchLimit
    ) -> (selected: [(index: Int, item: Item)], totalMatching: Int) {
        let indexed = items.enumerated().map { (index: $0.offset + 1, item: $0.element) }
        let onlyPinned = pinnedOnly == true
        let limit = min(max(1, count ?? defaultLimit), maxLimit)

        let matched: [(index: Int, item: Item)]
        if let ids {
            var seen = Set<UUID>()
            let byID = Dictionary(uniqueKeysWithValues: indexed.map { (id($0.item), $0) })
            matched = ids.compactMap { requestedID in
                guard seen.insert(requestedID).inserted, let entry = byID[requestedID] else { return nil }
                return !onlyPinned || isPinned(entry.item) ? entry : nil
            }
        } else if let indices {
            var seen = Set<Int>()
            matched = indices.compactMap { position in
                guard position >= 1, position <= indexed.count, seen.insert(position).inserted else { return nil }
                let entry = indexed[position - 1]
                return !onlyPinned || isPinned(entry.item) ? entry : nil
            }
        } else {
            matched = onlyPinned ? indexed.filter { isPinned($0.item) } : indexed
        }

        return (Array(matched.prefix(limit)), matched.count)
    }
}

public struct AgentWindow: Codable, Equatable, Sendable {
    public var id: UInt32
    public var app: String
    public var bundleID: String
    public var title: String
    public var width: Int
    public var height: Int
    /// False for minimized windows and windows on another Space; these have no current content.
    public var isOnScreen: Bool

    public init(
        id: UInt32, app: String, bundleID: String, title: String, width: Int, height: Int, isOnScreen: Bool
    ) {
        self.id = id
        self.app = app
        self.bundleID = bundleID
        self.title = title
        self.width = width
        self.height = height
        self.isOnScreen = isOnScreen
    }

    /// `windows` is ordered front to back; the first match is the topmost one.
    public static func best(in windows: [AgentWindow], id: UInt32?, app: String?, title: String?) -> AgentWindow? {
        if let id { return windows.first { $0.id == id } }
        let app = app?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let title = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let titled = windows.filter { title.isEmpty || $0.title.localizedCaseInsensitiveContains(title) }
        guard !app.isEmpty else { return titled.first }
        // An exact name beats a fragment, so "Code" does not pick "Xcode" when VS Code is open.
        return titled.first { $0.app.lowercased() == app || $0.bundleID.lowercased() == app }
            ?? titled.first { $0.app.lowercased().contains(app) }
    }
}

public struct AgentResponse: Codable, Equatable, Sendable {
    public var pngData: Data?
    public var pixelWidth: Int?
    public var pixelHeight: Int?
    public var error: String?
    public var windows: [AgentWindow]?
    /// The captured window, for a `window` request.
    public var window: AgentWindow?
    /// Pile entries for `pile` (metadata only) and `screenshots` (with PNG data).
    public var screenshots: [AgentScreenshot]?
    /// Total matching screenshots in the pile before batch limits were applied.
    public var totalCount: Int?

    public init(
        pngData: Data? = nil, pixelWidth: Int? = nil, pixelHeight: Int? = nil, error: String? = nil,
        windows: [AgentWindow]? = nil, window: AgentWindow? = nil, screenshots: [AgentScreenshot]? = nil,
        totalCount: Int? = nil
    ) {
        self.pngData = pngData
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.error = error
        self.windows = windows
        self.window = window
        self.screenshots = screenshots
        self.totalCount = totalCount
    }

    public static func image(_ pngData: Data, pixelWidth: Int, pixelHeight: Int) -> AgentResponse {
        AgentResponse(pngData: pngData, pixelWidth: pixelWidth, pixelHeight: pixelHeight)
    }

    public static func failure(_ message: String) -> AgentResponse { AgentResponse(error: message) }
}

public enum AgentBridgeError: LocalizedError, Equatable {
    case pathTooLong
    case socketFailed(Int32)
    case notRunning
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .pathTooLong: return L10n.text("The agent socket path is too long.")
        case .socketFailed(let code): return L10n.format("The agent socket could not be opened (errno %d).", code)
        case .notRunning:
            return L10n.text("SnapPile is not running, or agent access is turned off in its Settings.")
        case .invalidResponse: return L10n.text("SnapPile did not answer the request.")
        }
    }
}

/// One request per connection: the client writes JSON and closes its write side,
/// the app answers with JSON and closes the connection.
public enum AgentSocket {
    public static var defaultURL: URL {
        let identifier = Bundle.main.bundleIdentifier ?? "de.wdnhfr.snappile"
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(identifier, isDirectory: true)
            .appendingPathComponent("agent.sock")
    }

    static let requestLimit = 64 * 1024
    // Base64 of the store's 256 MiB PNG limit plus JSON overhead.
    static let responseLimit = 400 * 1024 * 1024

    static func withAddress<T>(of url: URL, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) throws -> T {
        var address = sockaddr_un()
        let path = Array(url.path.utf8)
        guard path.count < MemoryLayout.size(ofValue: address.sun_path) else { throw AgentBridgeError.pathTooLong }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path) }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }

    /// Blocking I/O with timeouts; a vanished peer must not raise SIGPIPE.
    static func configure(_ descriptor: Int32, timeout: TimeInterval) {
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) & ~O_NONBLOCK)
        var one: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var time = timeval(tv_sec: Int(timeout), tv_usec: 0)
        for option in [SO_RCVTIMEO, SO_SNDTIMEO] {
            setsockopt(descriptor, SOL_SOCKET, option, &time, socklen_t(MemoryLayout<timeval>.size))
        }
    }

    static func readAll(_ descriptor: Int32, limit: Int) -> Data? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            if count == 0 { return data }
            if count < 0 {
                if errno == EINTR { continue }
                return nil
            }
            data.append(buffer, count: count)
            if data.count > limit { return nil }
        }
    }

    @discardableResult
    static func writeAll(_ descriptor: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let count = write(descriptor, raw.baseAddress! + offset, raw.count - offset)
                if count < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += count
            }
            return true
        }
    }
}

/// Listens on a Unix socket that only the current user can reach.
public final class AgentSocketServer {
    public typealias Handler = @MainActor (AgentRequest) async -> AgentResponse

    private let url: URL
    private let queue = DispatchQueue(label: "de.wdnhfr.snappile.agent")
    private var source: DispatchSourceRead?

    public init(url: URL = AgentSocket.defaultURL) {
        self.url = url
    }

    deinit { stop() }

    public func start(handler: @escaping Handler) throws {
        stop()
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // createDirectory does not tighten an existing directory.
        guard chmod(directory.path, 0o700) == 0 else { throw AgentBridgeError.socketFailed(errno) }
        // A crashed session may have left its socket behind; only one instance runs.
        unlink(url.path)
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listener >= 0 else { throw AgentBridgeError.socketFailed(errno) }
        do {
            let bound = try AgentSocket.withAddress(of: url) { bind(listener, $0, $1) }
            guard bound == 0, chmod(url.path, 0o600) == 0, listen(listener, 8) == 0,
                fcntl(listener, F_SETFL, O_NONBLOCK) == 0
            else { throw AgentBridgeError.socketFailed(errno) }
        } catch {
            close(listener)
            unlink(url.path)
            throw error
        }
        let source = DispatchSource.makeReadSource(fileDescriptor: listener, queue: queue)
        source.setEventHandler {
            while true {
                let client = accept(listener, nil, nil)
                guard client >= 0 else { return }
                DispatchQueue.global(qos: .userInitiated).async { Self.serve(client, handler: handler) }
            }
        }
        source.setCancelHandler { close(listener) }
        source.resume()
        self.source = source
    }

    public func stop() {
        guard let source else { return }
        source.cancel()
        self.source = nil
        unlink(url.path)
    }

    private static func serve(_ client: Int32, handler: @escaping Handler) {
        AgentSocket.configure(client, timeout: 30)
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(client, &uid, &gid) == 0, uid == getuid(),
            let data = AgentSocket.readAll(client, limit: AgentSocket.requestLimit),
            let request = try? JSONDecoder().decode(AgentRequest.self, from: data)
        else {
            close(client)
            return
        }
        Task {
            let response = await handler(request)
            DispatchQueue.global(qos: .userInitiated).async {
                let payload = (try? JSONEncoder().encode(response)) ?? Data()
                AgentSocket.writeAll(client, payload)
                close(client)
            }
        }
    }
}

public enum AgentSocketClient {
    /// Blocks until the app answers; a capture waits for the user's selection.
    public static func send(
        _ request: AgentRequest, to url: URL = AgentSocket.defaultURL, timeout: TimeInterval = 600
    ) throws -> AgentResponse {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw AgentBridgeError.socketFailed(errno) }
        defer { close(descriptor) }
        AgentSocket.configure(descriptor, timeout: timeout)
        let connected = try AgentSocket.withAddress(of: url) { connect(descriptor, $0, $1) }
        guard connected == 0 else { throw AgentBridgeError.notRunning }
        guard AgentSocket.writeAll(descriptor, try JSONEncoder().encode(request)),
            shutdown(descriptor, SHUT_WR) == 0,
            let data = AgentSocket.readAll(descriptor, limit: AgentSocket.responseLimit),
            let response = try? JSONDecoder().decode(AgentResponse.self, from: data)
        else { throw AgentBridgeError.invalidResponse }
        return response
    }
}
