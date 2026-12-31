import UIKit
import XCTest

/// Temporary: what the week strip looks like after "Alle passen", as text for the job's log.
@MainActor final class StripTests: XCTestCase {
    let app = XCUIApplication()
    var out = ""
    var report = ""

    func say(_ text: String) {
        report += text + "\n"
        try? report.write(toFile: "\(out)/report.txt", atomically: true, encoding: .utf8)
    }

    /// Bright pixels per 10 pt band of the top 300 pt, and the frames of the strip's buttons.
    func look(_ name: String, tree: Bool = false) {
        say("### \(name) \(Date.now)")
        let image = app.screenshot().image
        let (w, h) = (Int(image.size.width), Int(image.size.height))
        var pixels = [UInt8](repeating: 0, count: w * h)
        pixels.withUnsafeMutableBytes { raw in
            let context = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            if let cg = image.cgImage { context?.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h)) }
        }
        say("bright per 10 pt: " + (0..<30).map { band in
            String(pixels[(band * 10 * w)..<((band + 1) * 10 * w)].count { $0 > 110 })
        }.joined(separator: " "))
        let days = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Dezember' OR label CONTAINS 'Januar'"))
        for button in days.allElementsBoundByIndex.prefix(16) { say("  \(button.label) \(button.frame) hittable \(button.isHittable)") }
        if tree { say(app.debugDescription) }
    }

    func testStrip() throws {
        let variant = ProcessInfo.processInfo.environment["STRIP"] ?? "0"
        out = "/tmp/strip/v\(variant)"
        try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
        app.launchArguments = ["-server", "http://127.0.0.1:8765", "-signedIn", "YES"]
        app.launchEnvironment = ["STRIP": variant, "STRIP_LOG": "\(out)/scroll.log"]
        app.launch()
        sleep(15)
        look("start", tree: true)
        for step in 1...2 {
            let chip = app.buttons.matching(NSPredicate(format: "label CONTAINS 'zu prüfen'")).firstMatch
            guard chip.waitForExistence(timeout: 20) else { look("no chip \(step)", tree: true); XCTFail("no chip"); return }
            chip.tap()
            sleep(4)
            look("\(step) before")
            let button = app.buttons["Alle passen"].firstMatch
            guard button.waitForExistence(timeout: 10) else { look("no button \(step)", tree: true); XCTFail("no button"); return }
            button.tap()
            sleep(8)
            look("\(step) after")
        }
        app.swipeUp(); sleep(1); app.swipeDown(); sleep(2)
        look("scrolled")
    }
}
