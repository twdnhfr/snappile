import AppKit
import XCTest

@testable import SnapPileCore

@MainActor
final class AgentBridgeTests: XCTestCase {
    private func png(width: Int = 10, height: Int = 10) -> Data {
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: width * 4, bitsPerPixel: 32)!
        for offset in stride(from: 0, to: width * height * 4, by: 4) {
            bitmap.bitmapData![offset] = 40
            bitmap.bitmapData![offset + 1] = 160
            bitmap.bitmapData![offset + 2] = 220
            bitmap.bitmapData![offset + 3] = 255
        }
        return bitmap.representation(using: .png, properties: [:])!
    }

    /// Unix socket paths are limited to 104 bytes, so stay short.
    private func socketURL() -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sp-\(UUID().uuidString.prefix(8))", isDirectory: true)
            .appendingPathComponent("agent.sock")
    }

    private func json(_ data: Data?) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(data)) as? [String: Any])
    }

    func testSocketRoundTripDeliversRequestAndImage() async throws {
        let url = socketURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let image = png()
        var received: AgentRequest?
        let server = AgentSocketServer(url: url)
        try server.start { request in
            received = request
            return .image(image, pixelWidth: 10, pixelHeight: 10)
        }
        defer { server.stop() }

        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let response = try await Task.detached {
            try AgentSocketClient.send(AgentRequest(command: .capture, reason: "Show the dialog"), to: url, timeout: 5)
        }.value
        XCTAssertEqual(received, AgentRequest(command: .capture, reason: "Show the dialog"))
        XCTAssertEqual(response, .image(image, pixelWidth: 10, pixelHeight: 10))

        server.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testClientReportsMissingApp() {
        XCTAssertThrowsError(try AgentSocketClient.send(AgentRequest(command: .latest), to: socketURL(), timeout: 1)) {
            XCTAssertEqual($0 as? AgentBridgeError, .notRunning)
        }
    }

    func testMCPHandshakeAndToolList() throws {
        let server = MCPServer { _ in
            XCTFail("No tool call expected")
            return .failure("")
        }
        let initialize = try json(
            server.handle(
                Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#.utf8))
        )
        let result = try XCTUnwrap(initialize["result"] as? [String: Any])
        XCTAssertEqual(result["protocolVersion"] as? String, "2025-03-26")
        XCTAssertNotNil((result["capabilities"] as? [String: Any])?["tools"])

        XCTAssertNil(server.handle(Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)))

        let list = try json(server.handle(Data(#"{"jsonrpc":"2.0","id":"a","method":"tools/list"}"#.utf8)))
        XCTAssertEqual(list["id"] as? String, "a")
        let tools = try XCTUnwrap((list["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        XCTAssertEqual(
            tools.compactMap { $0["name"] as? String },
            [
                "request_screenshot", "get_latest_screenshot", "list_screenshots", "get_screenshots",
                "capture_screen", "list_windows", "capture_window",
            ])

        let unknown = try json(server.handle(Data(#"{"jsonrpc":"2.0","id":2,"method":"resources/list"}"#.utf8)))
        XCTAssertEqual((unknown["error"] as? [String: Any])?["code"] as? Int, -32601)
    }

    func testMCPToolCallReturnsImageAndForwardsReason() throws {
        let image = png()
        var forwarded: AgentRequest?
        let server = MCPServer { request in
            forwarded = request
            return .image(image, pixelWidth: 10, pixelHeight: 10)
        }
        let reply = try json(
            server.handle(
                Data(
                    #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"request_screenshot","arguments":{"reason":" Error dialog "}}}"#
                        .utf8)))
        XCTAssertEqual(forwarded, AgentRequest(command: .capture, reason: "Error dialog"))
        let content = try XCTUnwrap((reply["result"] as? [String: Any])?["content"] as? [[String: Any]])
        XCTAssertEqual(content.first?["type"] as? String, "image")
        XCTAssertEqual(content.first?["mimeType"] as? String, "image/png")
        XCTAssertEqual(Data(base64Encoded: try XCTUnwrap(content.first?["data"] as? String)), image)
        XCTAssertEqual(content.last?["text"] as? String, "Screenshot, 10 × 10 px.")
    }

    func testMCPScreenCaptureForwardsDisplay() throws {
        var forwarded: [AgentRequest] = []
        let server = MCPServer { request in
            forwarded.append(request)
            return .image(self.png(), pixelWidth: 10, pixelHeight: 10)
        }
        for arguments in ["{}", #"{"display":2}"#] {
            let call =
                #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"capture_screen","arguments":"#
                + arguments + "}}"
            _ = server.handle(Data(call.utf8))
        }
        XCTAssertEqual(forwarded, [AgentRequest(command: .screen), AgentRequest(command: .screen, display: 2)])
    }

    func testMCPIgnoresBooleanAndInvalidNumericArguments() {
        var forwarded: [AgentRequest] = []
        let server = MCPServer { request in
            forwarded.append(request)
            return .image(self.png(), pixelWidth: 10, pixelHeight: 10)
        }
        let calls = [
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"capture_screen","arguments":{"display":true}}}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"capture_screen","arguments":{"display":1.5}}}"#,
            #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"capture_window","arguments":{"window_id":true}}}"#,
            #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"capture_window","arguments":{"window_id":-1}}}"#,
        ]
        for call in calls { _ = server.handle(Data(call.utf8)) }
        XCTAssertEqual(
            forwarded,
            [
                AgentRequest(command: .screen, display: nil),
                AgentRequest(command: .screen, display: nil),
                AgentRequest(command: .window, windowID: nil),
                AgentRequest(command: .window, windowID: nil),
            ])
    }

    private let windows = [
        AgentWindow(
            id: 1, app: "Xcode", bundleID: "com.apple.dt.Xcode", title: "SnapPile", width: 800, height: 600,
            isOnScreen: true),
        AgentWindow(
            id: 2, app: "Code", bundleID: "com.microsoft.VSCode", title: "notes.md", width: 800, height: 600,
            isOnScreen: true),
        AgentWindow(
            id: 3, app: "Safari", bundleID: "com.apple.Safari", title: "Docs – Apple", width: 1200, height: 800,
            isOnScreen: true),
        AgentWindow(
            id: 4, app: "Safari", bundleID: "com.apple.Safari", title: "GitHub", width: 1200, height: 800,
            isOnScreen: false),
    ]

    func testWindowMatchingPrefersExactAppsAndTopmostWindow() {
        XCTAssertEqual(AgentWindow.best(in: windows, id: nil, app: "safari", title: nil)?.id, 3)
        XCTAssertEqual(AgentWindow.best(in: windows, id: nil, app: "com.apple.Safari", title: "github")?.id, 4)
        XCTAssertEqual(AgentWindow.best(in: windows, id: nil, app: "Code", title: nil)?.id, 2)
        XCTAssertEqual(AgentWindow.best(in: windows, id: nil, app: "xco", title: nil)?.id, 1)
        XCTAssertEqual(AgentWindow.best(in: windows, id: nil, app: nil, title: "notes")?.id, 2)
        XCTAssertEqual(AgentWindow.best(in: windows, id: nil, app: nil, title: nil)?.id, 1)
        XCTAssertEqual(AgentWindow.best(in: windows, id: 4, app: "Xcode", title: nil)?.id, 4)
        XCTAssertNil(AgentWindow.best(in: windows, id: nil, app: "Chrome", title: nil))
    }

    func testMCPListsAndCapturesWindows() throws {
        var forwarded: [AgentRequest] = []
        let windows = windows
        let server = MCPServer { request in
            forwarded.append(request)
            if request.command == .windows { return AgentResponse(windows: windows) }
            var response = AgentResponse.image(self.png(), pixelWidth: 10, pixelHeight: 10)
            response.window = windows[2]
            return response
        }
        let list = try json(
            server.handle(
                Data(#"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"list_windows"}}"#.utf8)))
        let text = try XCTUnwrap(
            ((list["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String)
        XCTAssertTrue(text.contains(#"3: Safari (com.apple.Safari) · "Docs – Apple" · 1200 × 800 pt"#))
        XCTAssertTrue(text.contains(#"4: Safari (com.apple.Safari) · "GitHub" · 1200 × 800 pt · minimized"#))

        let call =
            #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"capture_window","#
            + #""arguments":{"app":"Safari","title":"Docs","window_id":3}}}"#
        let capture = try json(server.handle(Data(call.utf8)))
        let content = try XCTUnwrap((capture["result"] as? [String: Any])?["content"] as? [[String: Any]])
        XCTAssertEqual(content.last?["text"] as? String, #"Window 3 of Safari, "Docs – Apple", 10 × 10 px."#)
        XCTAssertEqual(
            forwarded,
            [
                AgentRequest(command: .windows),
                AgentRequest(command: .window, app: "Safari", title: "Docs", windowID: 3),
            ])
    }

    func testMCPToolCallReportsAppErrors() throws {
        let server = MCPServer { _ in .failure("The pile is empty.") }
        let reply = try json(
            server.handle(
                Data(#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"get_latest_screenshot"}}"#.utf8))
        )
        let result = try XCTUnwrap(reply["result"] as? [String: Any])
        XCTAssertEqual(result["isError"] as? Bool, true)
        XCTAssertEqual((result["content"] as? [[String: Any]])?.first?["text"] as? String, "The pile is empty.")
    }

    func testLargeImagesAreScaledDownForTheAgent() throws {
        XCTAssertNil(MCPServer.downscaled(png(width: 40, height: 20), maxEdge: 40))
        let scaled = try XCTUnwrap(MCPServer.downscaled(png(width: 80, height: 40), maxEdge: 40))
        XCTAssertEqual(scaled.width, 40)
        XCTAssertEqual(scaled.height, 20)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: scaled.data))
        XCTAssertEqual(rep.pixelsWide, 40)
    }

    func testPileSelectionFiltersByCountIndicesIDsAndPinned() {
        struct Stub {
            let id: UUID
            let isPinned: Bool
        }
        let items = [
            Stub(id: UUID(), isPinned: false),
            Stub(id: UUID(), isPinned: true),
            Stub(id: UUID(), isPinned: false),
            Stub(id: UUID(), isPinned: true),
        ]

        let all = AgentScreenshot.select(from: items, id: \.id, isPinned: \.isPinned)
        XCTAssertEqual(all.selected.map(\.index), [1, 2, 3, 4])
        XCTAssertEqual(all.totalMatching, 4)

        let newestTwo = AgentScreenshot.select(from: items, id: \.id, isPinned: \.isPinned, count: 2)
        XCTAssertEqual(newestTwo.selected.map(\.index), [1, 2])
        XCTAssertEqual(newestTwo.totalMatching, 4)

        let byIndices = AgentScreenshot.select(from: items, id: \.id, isPinned: \.isPinned, indices: [3, 1, 3, 99, 0])
        XCTAssertEqual(byIndices.selected.map(\.index), [3, 1])
        XCTAssertEqual(byIndices.totalMatching, 2)

        let byIDs = AgentScreenshot.select(
            from: items, id: \.id, isPinned: \.isPinned, ids: [items[3].id, items[1].id, items[3].id, UUID()])
        XCTAssertEqual(byIDs.selected.map(\.index), [4, 2])
        XCTAssertEqual(byIDs.totalMatching, 2)

        let pinned = AgentScreenshot.select(from: items, id: \.id, isPinned: \.isPinned, pinnedOnly: true)
        XCTAssertEqual(pinned.selected.map(\.index), [2, 4])
        XCTAssertEqual(pinned.totalMatching, 2)

        let capped = AgentScreenshot.select(
            from: items, id: \.id, isPinned: \.isPinned, count: 99, defaultLimit: 2, maxLimit: 3)
        XCTAssertEqual(capped.selected.map(\.index), [1, 2, 3])
        XCTAssertEqual(capped.totalMatching, 4)
    }

    func testMCPListsPileAndFetchesMultipleScreenshots() throws {
        let id1 = UUID()
        let id2 = UUID()
        let id3 = UUID()
        let image1 = png(width: 12, height: 8)
        let image2 = png(width: 20, height: 10)
        let image3 = png(width: 16, height: 16)
        let now = Date()
        let pile = [
            AgentScreenshot(
                index: 1, id: id1, pixelWidth: 12, pixelHeight: 8, createdAt: now, isPinned: true,
                pngData: image1),
            AgentScreenshot(
                index: 2, id: id2, pixelWidth: 2400, pixelHeight: 1200, createdAt: now.addingTimeInterval(-30),
                isPinned: false, expiresAt: now.addingTimeInterval(600), pngData: image2, scaledWidth: 20,
                scaledHeight: 10),
            AgentScreenshot(
                index: 3, id: id3, pixelWidth: 16, pixelHeight: 16, createdAt: now.addingTimeInterval(-60),
                isPinned: false, expiresAt: now.addingTimeInterval(300), pngData: image3),
        ]

        var forwarded: [AgentRequest] = []
        var returnEmptyPile = true
        let server = MCPServer { request in
            forwarded.append(request)
            if request.command == .pile {
                return AgentResponse(screenshots: returnEmptyPile ? [] : pile, totalCount: returnEmptyPile ? 0 : 3)
            }
            if request.count == 2 {
                return AgentResponse(screenshots: Array(pile.prefix(2)), totalCount: 3)
            }
            return AgentResponse(screenshots: pile, totalCount: 3)
        }

        let emptyList = try json(
            server.handle(
                Data(#"{"jsonrpc":"2.0","id":10,"method":"tools/call","params":{"name":"list_screenshots"}}"#.utf8)))
        XCTAssertNil((emptyList["result"] as? [String: Any])?["isError"])
        XCTAssertEqual(
            (((emptyList["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String),
            "The pile is empty.")

        returnEmptyPile = false
        let list = try json(
            server.handle(
                Data(#"{"jsonrpc":"2.0","id":11,"method":"tools/call","params":{"name":"list_screenshots"}}"#.utf8)))
        let listText = try XCTUnwrap(
            ((list["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String)
        XCTAssertTrue(listText.contains("1 (newest): \(id1.uuidString) · 12 × 8 px"))
        XCTAssertTrue(listText.contains("pinned"))
        XCTAssertTrue(listText.contains("2: \(id2.uuidString) · 2400 × 1200 px"))
        XCTAssertTrue(listText.contains("expires in"))

        let fetchAll = try json(
            server.handle(
                Data(#"{"jsonrpc":"2.0","id":12,"method":"tools/call","params":{"name":"get_screenshots"}}"#.utf8)))
        let content = try XCTUnwrap((fetchAll["result"] as? [String: Any])?["content"] as? [[String: Any]])
        XCTAssertEqual(content.count, 6)
        XCTAssertEqual(content[0]["type"] as? String, "image")
        XCTAssertEqual(Data(base64Encoded: try XCTUnwrap(content[0]["data"] as? String)), image1)
        XCTAssertTrue((content[1]["text"] as? String ?? "").contains("#1 (newest) · id \(id1.uuidString)"))
        XCTAssertTrue((content[1]["text"] as? String ?? "").contains("pinned"))
        XCTAssertEqual(Data(base64Encoded: try XCTUnwrap(content[2]["data"] as? String)), image2)
        XCTAssertTrue((content[3]["text"] as? String ?? "").contains("2400 × 1200 px, scaled to 20 × 10 px"))
        XCTAssertEqual(Data(base64Encoded: try XCTUnwrap(content[4]["data"] as? String)), image3)

        let filteredCall =
            #"{"jsonrpc":"2.0","id":13,"method":"tools/call","params":{"name":"get_screenshots","#
            + #""arguments":{"count":2,"indices":[1,2],"ids":["\#(id1.uuidString)"],"pinned_only":true}}}"#
        let filtered = try json(server.handle(Data(filteredCall.utf8)))
        let filteredContent = try XCTUnwrap((filtered["result"] as? [String: Any])?["content"] as? [[String: Any]])
        XCTAssertEqual(filteredContent.count, 5)
        XCTAssertTrue((filteredContent.last?["text"] as? String ?? "").contains("Showing 2 of 3 matching screenshots"))
        XCTAssertEqual(
            forwarded.last,
            AgentRequest(command: .screenshots, count: 2, ids: [id1], indices: [1, 2], pinnedOnly: true))

        let badIDs = try json(
            server.handle(
                Data(
                    #"{"jsonrpc":"2.0","id":14,"method":"tools/call","params":{"name":"get_screenshots","arguments":{"ids":["not-a-uuid"]}}}"#
                        .utf8)))
        XCTAssertEqual((badIDs["result"] as? [String: Any])?["isError"] as? Bool, true)

        let badIndices = try json(
            server.handle(
                Data(
                    #"{"jsonrpc":"2.0","id":15,"method":"tools/call","params":{"name":"get_screenshots","arguments":{"indices":[0,-2]}}}"#
                        .utf8)))
        XCTAssertEqual((badIndices["result"] as? [String: Any])?["isError"] as? Bool, true)
    }
}
