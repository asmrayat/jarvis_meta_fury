// Jarvis - JarvisMemoryTests.swift
// "Jarvis, remember that…" voice phrases and the memory prompt block.

import XCTest
@testable import OpenVision

final class JarvisMemoryTests: XCTestCase {

    func testSavePhrases() {
        XCTAssertEqual(JarvisMemory.parse("remember that my car is parked on level 3, bay 42"),
                       .save("my car is parked on level 3, bay 42"))
        XCTAssertEqual(JarvisMemory.parse("remember this: the wifi password is Tiger99"),
                       .save("the wifi password is Tiger99"))
        XCTAssertEqual(JarvisMemory.parse("Remember, my locker number is 17"), .save("my locker number is 17"))
        XCTAssertEqual(JarvisMemory.parse("Don't forget my mum's birthday is May 3rd"),
                       .save("my mum's birthday is May 3rd"))
        XCTAssertEqual(JarvisMemory.parse("keep in mind that I'm allergic to nuts"), .save("I'm allergic to nuts"))
        XCTAssertEqual(JarvisMemory.parse("Jarvis remember that I parked at Tesco"), .save("I parked at Tesco"))
    }

    func testBareRememberSavesLastAnswer() {
        XCTAssertEqual(JarvisMemory.parse("Remember this."), .save(""))
        XCTAssertEqual(JarvisMemory.parse("remember"), .save(""))
        XCTAssertEqual(JarvisMemory.parse("save this to memory"), .save(""))
    }

    func testNotMemoryCommands() {
        XCTAssertNil(JarvisMemory.parse("what's the weather"))
        XCTAssertNil(JarvisMemory.parse("remember what I told you about my car?"))   // a question
        XCTAssertNil(JarvisMemory.parse("remember to buy milk"))                      // a reminder
        XCTAssertNil(JarvisMemory.parse("remember this person as Sara"))              // face recognition
        XCTAssertNil(JarvisMemory.parse("remember this is Sara"))                     // face recognition
        XCTAssertNil(JarvisMemory.parse("remember when we went to Paris"))
    }

    func testForgetAndList() {
        XCTAssertEqual(JarvisMemory.parse("forget that"), .forgetLast)
        XCTAssertEqual(JarvisMemory.parse("What do you remember?"), .list)
        XCTAssertEqual(JarvisMemory.parse("what do you remember about me"), .list)
    }

    func testPromptSection() {
        XCTAssertEqual(JarvisMemory.promptSection([:]), "")
        let block = JarvisMemory.promptSection([
            "2026-12-18 23:45": "My car is on level 3",
            "2026-12-01 09:00": "I'm allergic to nuts",
        ])
        XCTAssertTrue(block.contains("- 2026-12-18 23:45: My car is on level 3"))
        // Oldest first, newest last.
        let nuts = block.range(of: "allergic")!.lowerBound
        let car = block.range(of: "level 3")!.lowerBound
        XCTAssertLessThan(nuts, car)
    }

    func testPromptSectionKeepsNewest() {
        var memories: [String: String] = [:]
        for day in 10...29 { memories["2026-11-\(day) 08:00"] = "fact \(day)" }
        let block = JarvisMemory.promptSection(memories, limit: 5)
        XCTAssertTrue(block.contains("fact 29"))
        XCTAssertFalse(block.contains("fact 10"))
    }
}
