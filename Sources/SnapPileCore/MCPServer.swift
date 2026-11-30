import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A Model Context Protocol server over stdio (newline-delimited JSON-RPC)
/// that forwards tool calls to the running app.
public final class MCPServer {
    public typealias Bridge = (AgentRequest) throws -> AgentResponse

    static let supportedVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]
    /// Vision models downscale larger images anyway; sending less keeps the context small.
    public static let maxImageEdge = 1568

    private let bridge: Bridge

    public init(bridge: @escaping Bridge = { try AgentSocketClient.send($0) }) {
        self.bridge = bridge
    }

    public func run() {
        while let line = readLine(strippingNewline: true) {
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty, let reply = handle(Data(line.utf8)) else {
                continue
            }
            FileHandle.standardOutput.write(reply + Data("\n".utf8))
        }
    }

    /// Returns the reply to one message, or nil for notifications.
    public func handle(_ message: Data) -> Data? {
        guard let object = try? JSONSerialization.jsonObject(with: message) as? [String: Any] else {
            return reply(id: NSNull(), error: (-32700, "Parse error"))
        }
        guard let id = object["id"], !(id is NSNull) else { return nil }
        guard let method = object["method"] as? String else {
            return reply(id: id, error: (-32600, "Invalid request"))
        }
        let params = object["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String ?? ""
            return reply(
                id: id,
                result: [
                    "protocolVersion": Self.supportedVersions.contains(requested)
                        ? requested : Self.supportedVersions[0],
                    "capabilities": ["tools": [String: Any]()],
                    "serverInfo": [
                        "name": "snappile",
                        "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                            ?? "dev",
                    ],
                    "instructions":
                        "SnapPile is the user's temporary screenshot pile on macOS. Use get_screenshots or "
                        + "list_screenshots to read screenshots already in the pile, request_screenshot to let the "
                        + "user select an area, or capture_screen / capture_window to see the screen right away.",
                ])
        case "ping":
            return reply(id: id, result: [:])
        case "tools/list":
            return reply(id: id, result: ["tools": Self.tools])
        case "tools/call":
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            switch params["name"] as? String {
            case "request_screenshot":
                let reason = (arguments["reason"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                return reply(id: id, result: call(AgentRequest(command: .capture, reason: reason)))
            case "get_latest_screenshot":
                return reply(id: id, result: call(AgentRequest(command: .latest)))
            case "list_screenshots":
                return reply(id: id, result: listScreenshots())
            case "get_screenshots":
                return reply(id: id, result: getScreenshots(arguments: arguments))
            case "capture_screen":
                let display = Self.intArgument(arguments["display"])
                return reply(id: id, result: call(AgentRequest(command: .screen, display: display)))
            case "list_windows":
                return reply(id: id, result: listWindows())
            case "capture_window":
                let request = AgentRequest(
                    command: .window, app: arguments["app"] as? String, title: arguments["title"] as? String,
                    windowID: Self.uint32Argument(arguments["window_id"]))
                return reply(id: id, result: call(request))
            default:
                return reply(id: id, error: (-32602, "Unknown tool"))
            }
        default:
            return reply(id: id, error: (-32601, "Method not found"))
        }
    }

    static let tools: [[String: Any]] = [
        [
            "name": "request_screenshot",
            "description":
                "Ask the user to capture an area of their screen with SnapPile. The user sees your reason, "
                + "selects the area (or cancels with Esc), and the PNG is returned. Blocks until the user finishes.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "reason": [
                        "type": "string",
                        "description": "Short note shown to the user, e.g. \"Show me the error dialog\".",
                    ]
                ],
            ],
        ],
        [
            "name": "get_latest_screenshot",
            "description":
                "Return the newest screenshot in the user's SnapPile pile without asking the user. "
                + "Use it when the user says they just captured something.",
            "inputSchema": ["type": "object", "properties": [String: Any]()],
        ],
        [
            "name": "list_screenshots",
            "description":
                "List all screenshots currently in the user's SnapPile pile, newest first, with 1-based position, "
                + "ID, dimensions, timestamp, and pin status. Does not transfer image data.",
            "inputSchema": ["type": "object", "properties": [String: Any]()],
        ],
        [
            "name": "get_screenshots",
            "description":
                "Return one or more screenshots from the user's SnapPile pile without asking the user. With no "
                + "arguments, returns all screenshots in the pile (up to 10, newest first). Use count, indices "
                + "(1 = newest), ids from list_screenshots, or pinned_only to pick specific screenshots.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "count": [
                        "type": "integer", "minimum": 1, "maximum": AgentScreenshot.maxBatchLimit,
                        "description": "Number of newest screenshots to return (default: all up to 10).",
                    ],
                    "indices": [
                        "type": "array",
                        "items": ["type": "integer", "minimum": 1],
                        "description": "1-based positions in the pile, where 1 is the newest screenshot.",
                    ],
                    "ids": [
                        "type": "array",
                        "items": ["type": "string"],
                        "description": "Specific screenshot UUIDs from list_screenshots.",
                    ],
                    "pinned_only": [
                        "type": "boolean",
                        "description": "When true, return only pinned screenshots.",
                    ],
                ],
            ],
        ],
        [
            "name": "capture_screen",
            "description":
                "Capture a whole display immediately, without asking the user. Works only when the user has "
                + "allowed captures without selection in SnapPile's Settings.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "display": [
                        "type": "integer", "minimum": 1,
                        "description": "Display number; 1 (default) is the display with the menu bar.",
                    ]
                ],
            ],
        ],
        [
            "name": "list_windows",
            "description":
                "List the user's open windows, front to back, with application, title, and window ID. "
                + "Works only when the user has allowed captures without selection in SnapPile's Settings.",
            "inputSchema": ["type": "object", "properties": [String: Any]()],
        ],
        [
            "name": "capture_window",
            "description":
                "Capture one window's content without asking the user, even when other windows cover it. "
                + "Pick it by application and optionally title; the topmost match wins. Minimized windows and "
                + "windows on another Space cannot be captured. Works only when the user has allowed captures "
                + "without selection in SnapPile's Settings.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "app": [
                        "type": "string",
                        "description": "Application name or bundle ID, e.g. \"Safari\" or \"com.google.Chrome\".",
                    ],
                    "title": ["type": "string", "description": "Part of the window title."],
                    "window_id": ["type": "integer", "description": "Exact ID from list_windows."],
                ],
            ],
        ],
    ]

    private func listScreenshots() -> [String: Any] {
        let response: AgentResponse
        do { response = try bridge(AgentRequest(command: .pile)) } catch {
            return Self.toolError(error.localizedDescription)
        }
        if let message = response.error { return Self.toolError(message) }
        let items = response.screenshots ?? []
        guard !items.isEmpty else {
            return ["content": [["type": "text", "text": "The pile is empty."]]]
        }
        let now = Date()
        let lines = items.map { item in
            let position = item.index == 1 ? "1 (newest)" : "\(item.index)"
            let status = Self.statusText(for: item, now: now)
            return
                "\(position): \(item.id.uuidString) · \(item.pixelWidth) × \(item.pixelHeight) px"
                + " · \(Self.timestampText(item.createdAt)) · \(status)"
        }
        return ["content": [["type": "text", "text": lines.joined(separator: "\n")]]]
    }

    private func getScreenshots(arguments: [String: Any]) -> [String: Any] {
        var ids: [UUID]?
        if let rawIDs = arguments["ids"] {
            guard let strings = rawIDs as? [String] else {
                return Self.toolError("Provide one or more valid screenshot IDs from list_screenshots.")
            }
            let parsed = strings.compactMap(UUID.init(uuidString:))
            guard !parsed.isEmpty else {
                return Self.toolError("Provide one or more valid screenshot IDs from list_screenshots.")
            }
            ids = parsed
        }
        var indices: [Int]?
        if let rawIndices = arguments["indices"] {
            guard let values = rawIndices as? [Any] else {
                return Self.toolError("Provide one or more 1-based screenshot positions.")
            }
            let parsed = values.compactMap(Self.intArgument).filter { $0 >= 1 }
            guard !parsed.isEmpty else {
                return Self.toolError("Provide one or more 1-based screenshot positions.")
            }
            indices = parsed
        }
        let count = Self.intArgument(arguments["count"]).flatMap { $0 >= 1 ? $0 : nil }
        let pinnedOnly = Self.boolArgument(arguments["pinned_only"])

        let request = AgentRequest(
            command: .screenshots, count: count, ids: ids, indices: indices, pinnedOnly: pinnedOnly)
        let response: AgentResponse
        do { response = try bridge(request) } catch { return Self.toolError(error.localizedDescription) }
        if let message = response.error { return Self.toolError(message) }
        guard let items = response.screenshots, !items.isEmpty else {
            return Self.toolError(AgentBridgeError.invalidResponse.localizedDescription)
        }

        var content: [[String: Any]] = []
        for item in items {
            guard let png = item.pngData else {
                return Self.toolError(AgentBridgeError.invalidResponse.localizedDescription)
            }
            var data = png
            var scaledSuffix = ""
            if let scaledWidth = item.scaledWidth, let scaledHeight = item.scaledHeight {
                scaledSuffix = ", scaled to \(scaledWidth) × \(scaledHeight) px"
            } else if let scaled = Self.downscaled(png, maxEdge: Self.maxImageEdge) {
                data = scaled.data
                scaledSuffix = ", scaled to \(scaled.width) × \(scaled.height) px"
            }
            let position = item.index == 1 ? "#1 (newest)" : "#\(item.index)"
            let pinSuffix = item.isPinned ? " · pinned" : ""
            let label =
                "\(position) · id \(item.id.uuidString) · \(item.pixelWidth) × \(item.pixelHeight) px\(scaledSuffix)"
                + " · \(Self.timestampText(item.createdAt))\(pinSuffix)."
            content.append(["type": "image", "data": data.base64EncodedString(), "mimeType": "image/png"])
            content.append(["type": "text", "text": label])
        }
        if let total = response.totalCount, total > items.count {
            content.append([
                "type": "text",
                "text":
                    "Showing \(items.count) of \(total) matching screenshots in the pile. "
                    + "Use list_screenshots and ids or indices to fetch others.",
            ])
        }
        return ["content": content]
    }

    private func listWindows() -> [String: Any] {
        let response: AgentResponse
        do { response = try bridge(AgentRequest(command: .windows)) } catch {
            return Self.toolError(error.localizedDescription)
        }
        if let message = response.error { return Self.toolError(message) }
        let lines = (response.windows ?? []).map { window in
            "\(window.id): \(window.app) (\(window.bundleID)) · \"\(window.title)\" · \(window.width) × \(window.height) pt"
                + (window.isOnScreen ? "" : " · minimized or on another Space")
        }
        return ["content": [["type": "text", "text": lines.isEmpty ? "No windows." : lines.joined(separator: "\n")]]]
    }

    private func call(_ request: AgentRequest) -> [String: Any] {
        let response: AgentResponse
        do { response = try bridge(request) } catch { return Self.toolError(error.localizedDescription) }
        if let message = response.error { return Self.toolError(message) }
        guard let png = response.pngData, let width = response.pixelWidth, let height = response.pixelHeight else {
            return Self.toolError(AgentBridgeError.invalidResponse.localizedDescription)
        }
        var summary = "Screenshot, \(width) × \(height) px"
        if let window = response.window {
            summary = "Window \(window.id) of \(window.app), \"\(window.title)\", \(width) × \(height) px"
        }
        var data = png
        if let scaled = Self.downscaled(png, maxEdge: Self.maxImageEdge) {
            data = scaled.data
            summary += ", scaled to \(scaled.width) × \(scaled.height) px"
        }
        return [
            "content": [
                ["type": "image", "data": data.base64EncodedString(), "mimeType": "image/png"],
                ["type": "text", "text": summary + "."],
            ]
        ]
    }

    /// Returns nil when the image already fits.
    public static func downscaled(_ png: Data, maxEdge: Int = maxImageEdge) -> (data: Data, width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
            let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
            max(width, height) > maxEdge,
            let image = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxEdge,
                ] as CFDictionary)
        else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return (output as Data, image.width, image.height)
    }

    private static func intArgument(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let integer = number.intValue
        guard Double(integer) == number.doubleValue else { return nil }
        return integer
    }

    private static func uint32Argument(_ value: Any?) -> UInt32? {
        guard let value = intArgument(value), value >= 0, value <= Int(UInt32.max) else { return nil }
        return UInt32(value)
    }

    private static func boolArgument(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    private static func timestampText(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(
            format: "%04d-%02d-%02d %02d:%02d:%02d",
            parts.year ?? 0, parts.month ?? 0, parts.day ?? 0,
            parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
    }

    private static func statusText(for item: AgentScreenshot, now: Date) -> String {
        if item.isPinned { return "pinned" }
        guard let expiresAt = item.expiresAt else { return "no expiry" }
        let remaining = max(0, expiresAt.timeIntervalSince(now))
        if remaining <= 0 { return "expiring" }
        if remaining < 60 { return "expires in \(Int(ceil(remaining))) s" }
        return "expires in \(Int(ceil(remaining / 60))) min"
    }

    private static func toolError(_ message: String) -> [String: Any] {
        ["content": [["type": "text", "text": message]], "isError": true]
    }

    private func reply(id: Any, result: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "result": result])
    }

    private func reply(id: Any, error: (code: Int, message: String)) -> Data? {
        try? JSONSerialization.data(
            withJSONObject: ["jsonrpc": "2.0", "id": id, "error": ["code": error.code, "message": error.message]])
    }
}
