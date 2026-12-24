import AVFoundation
import Flutter
import UIKit
import XCTest
@testable import Runner

class RunnerTests: XCTestCase {
  func testRoleResetRestoresEngineSelection() throws {
    let voices = AVSpeechSynthesisVoice.speechVoices()
    let defaultID = AVSpeechSynthesisVoice(language: "zh-CN")?.identifier
    guard let narrator = voices.first(where: { $0.identifier != defaultID }),
          let role = voices.first(where: { $0.identifier != narrator.identifier }) else {
      throw XCTSkip("Two installed voices required")
    }
    let bridge = SystemTtsBridge()
    func send(_ method: String, _ arguments: [String: String]) {
      bridge.handle(FlutterMethodCall(methodName: method, arguments: arguments)) { value in
        XCTAssertFalse(value is FlutterError)
      }
    }
    let data = try JSONSerialization.data(withJSONObject: [
      "name": narrator.name, "locale": narrator.language
    ])
    send("initialize", ["engine": String(decoding: data, as: UTF8.self)])
    XCTAssertEqual(bridge.voice?.identifier, narrator.identifier)
    send("setVoice", ["voice": role.identifier])
    XCTAssertEqual(bridge.voice?.identifier, role.identifier)
    send("setVoice", [:])
    XCTAssertEqual(bridge.voice?.identifier, narrator.identifier)
  }
}
