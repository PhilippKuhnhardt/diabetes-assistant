import XCTest

/// Temporary: what the week strip looks like after "Alle passen".
@MainActor final class StripTests: XCTestCase {
    let app = XCUIApplication()
    var out = ""

    func shot(_ name: String) {
        try? app.screenshot().pngRepresentation.write(to: URL(filePath: "\(out)/\(name).png"))
        try? app.debugDescription.write(toFile: "\(out)/\(name).txt", atomically: true, encoding: .utf8)
    }

    func testStrip() throws {
        let variant = ProcessInfo.processInfo.environment["STRIP"] ?? "0"
        out = "/tmp/strip/v\(variant)"
        try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
        addUIInterruptionMonitor(withDescription: "alert") { $0.buttons.element(boundBy: 0).tap(); return true }
        app.launchArguments = ["-server", "http://127.0.0.1:8765", "-signedIn", "YES"]
        app.launchEnvironment = ["STRIP": variant, "STRIP_LOG": "\(out)/scroll.log"]
        app.launch()
        sleep(8)
        shot("0-start")
        app.tabBars.buttons["Verlauf"].tap()
        sleep(4)
        shot("1-verlauf")
        for step in 2...3 {
            let button = app.buttons["Alle passen"]
            if !button.waitForExistence(timeout: 5) {
                app.scrollViews.buttons.matching(NSPredicate(format: "label CONTAINS 'zu prüfen'")).firstMatch.tap()
                sleep(3)
            }
            shot("\(step)-before")
            guard button.waitForExistence(timeout: 5) else { XCTFail("no button in step \(step)"); return }
            button.tap()
            sleep(1)
            shot("\(step)-after1")
            sleep(6)
            shot("\(step)-after7")
        }
        app.swipeUp(); sleep(1); app.swipeDown(); sleep(2)
        shot("4-scrolled")
        app.tabBars.buttons["Heute"].tap(); sleep(1)
        app.tabBars.buttons["Verlauf"].tap(); sleep(2)
        shot("5-back")
    }
}
