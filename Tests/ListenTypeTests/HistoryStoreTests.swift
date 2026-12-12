import XCTest
@testable import ListenTypeCore

final class HistoryStoreTests: XCTestCase {
    func testStoresNewestFirstAndEnforcesLimit() {
        let store = HistoryStore(limit: 3)
        store.add("   ")
        XCTAssertTrue(store.entries.isEmpty)

        store.add("one")
        store.add("two")
        store.add("three")
        store.add("four")

        XCTAssertEqual(store.entries.map(\.text), ["four", "three", "two"])

        store.clear()
        XCTAssertTrue(store.entries.isEmpty)
    }

    func testPreviewTruncatesLongMultilineText() {
        let long = String(repeating: "а", count: 60) + "\nвторая строка"
        let entry = DictationEntry(text: long)
        XCTAssertEqual(entry.preview.count, 50)
        XCTAssertTrue(entry.preview.hasSuffix("…"))
    }
}
