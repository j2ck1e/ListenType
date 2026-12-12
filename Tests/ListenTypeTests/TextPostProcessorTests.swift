import XCTest
@testable import ListenTypeCore

final class TextPostProcessorTests: XCTestCase {
    func testStripsWhisperTagsAndNormalizesWhitespace() {
        let raw = "  [музыка]   привет ,   как дела ?  (аплодисменты) "
        XCTAssertEqual(TextPostProcessor.clean(raw), "Привет, как дела?")
    }

    func testStripsEnglishTagsAndBlankAudio() {
        let raw = "[BLANK_AUDIO] hello world [music]!"
        XCTAssertEqual(TextPostProcessor.clean(raw), "Hello world!")
    }

    func testReturnsEmptyForOnlyTags() {
        let raw = "[музыка] (тишина) ♪ lalala ♪"
        XCTAssertEqual(TextPostProcessor.clean(raw), "")
    }

    func testPreservesValidRussianAndNumbers() {
        let raw = "Встреча в 14:30, версия 3.14 готова."
        XCTAssertEqual(TextPostProcessor.clean(raw), "Встреча в 14:30, версия 3.14 готова.")
    }
}
