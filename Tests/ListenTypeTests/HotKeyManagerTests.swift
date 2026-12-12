import AppKit
import XCTest
@testable import ListenTypeCore

final class HotKeyManagerTests: XCTestCase {
    func testHoldModeRightOptionOnly() {
        let hk = HotKeyManager()
        hk.rightOnly = true
        hk.mode = .hold

        var events: [String] = []
        hk.onStart = { events.append("start") }
        hk.onEnd = { events.append("end") }
        hk.onCancel = { events.append("cancel") }

        // Left option ignored
        hk.handleFlags(keyCode: HotKeyManager.leftOptionKey, flags: .option)
        XCTAssertFalse(hk.isRecording)
        XCTAssertEqual(events, [])

        // Right option starts and releasing stops
        hk.handleFlags(keyCode: HotKeyManager.rightOptionKey, flags: .option)
        XCTAssertTrue(hk.isRecording)
        hk.handleFlags(keyCode: HotKeyManager.rightOptionKey, flags: [])
        XCTAssertFalse(hk.isRecording)
        XCTAssertEqual(events, ["start", "end"])
    }

    func testHoldModeKeyDownCancels() {
        let hk = HotKeyManager()
        hk.rightOnly = true
        hk.mode = .hold

        var cancelled = false
        hk.onCancel = { cancelled = true }

        hk.handleFlags(keyCode: HotKeyManager.rightOptionKey, flags: .option)
        XCTAssertTrue(hk.isRecording)
        hk.handleKeyDown(keyCode: 12)
        XCTAssertFalse(hk.isRecording)
        XCTAssertTrue(cancelled)
    }

    func testToggleModeStartStopAndChordIgnored() {
        let hk = HotKeyManager()
        hk.rightOnly = false
        hk.mode = .toggle

        var events: [String] = []
        hk.onStart = { events.append("start") }
        hk.onEnd = { events.append("end") }
        hk.onCancel = { events.append("cancel") }

        // Option + other key chord should NOT start toggle recording
        hk.handleFlags(keyCode: HotKeyManager.leftOptionKey, flags: .option)
        hk.handleKeyDown(keyCode: 8)
        hk.handleFlags(keyCode: HotKeyManager.leftOptionKey, flags: [])
        XCTAssertFalse(hk.isRecording)
        XCTAssertEqual(events, [])

        // Clean tap starts
        hk.handleFlags(keyCode: HotKeyManager.leftOptionKey, flags: .option)
        hk.handleFlags(keyCode: HotKeyManager.leftOptionKey, flags: [])
        XCTAssertTrue(hk.isRecording)
        XCTAssertEqual(events, ["start"])

        // Second clean tap stops
        hk.handleFlags(keyCode: HotKeyManager.rightOptionKey, flags: .option)
        hk.handleFlags(keyCode: HotKeyManager.rightOptionKey, flags: [])
        XCTAssertFalse(hk.isRecording)
        XCTAssertEqual(events, ["start", "end"])
    }

    func testToggleModeEscapeCancels() {
        let hk = HotKeyManager()
        hk.rightOnly = true
        hk.mode = .toggle

        var events: [String] = []
        hk.onStart = { events.append("start") }
        hk.onCancel = { events.append("cancel") }

        hk.handleFlags(keyCode: HotKeyManager.rightOptionKey, flags: .option)
        hk.handleFlags(keyCode: HotKeyManager.rightOptionKey, flags: [])
        XCTAssertTrue(hk.isRecording)

        hk.handleKeyDown(keyCode: HotKeyManager.escapeKey)
        XCTAssertFalse(hk.isRecording)
        XCTAssertEqual(events, ["start", "cancel"])
    }
}
