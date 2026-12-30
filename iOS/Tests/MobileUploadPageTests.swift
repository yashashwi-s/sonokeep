import JavaScriptCore
import XCTest
@testable import SonoKeep

/// Runs the script of the page that a computer's browser shows for Wi-Fi transfer.
final class MobileUploadPageTests: XCTestCase {
    private static let browser = #"""
    var elements = {}, sent = [], pins = [], open = true;
    function makeElement() {
      return {
        listeners: {}, style: {}, value: '', classList: { add() {}, remove() {} },
        addEventListener(name, run) { this.listeners[name] = run; },
        appendChild() {}, prepend() {}, click() {}, focus() {}, select() {}
      };
    }
    var document = {
      listeners: {},
      addEventListener(name, run) { this.listeners[name] = run; },
      getElementById(id) { return elements[id] || (elements[id] = makeElement()); },
      createElement: makeElement
    };
    var File = class { constructor(name) { this.name = name; this.size = 1; } };
    var fetch = async (url, options) => { pins.push(options.headers['X-SonoKeep-PIN']); return { ok: true, status: 200 }; };
    var XMLHttpRequest = class {
      constructor() { this.upload = {}; }
      open() {}
      setRequestHeader() {}
      send(file) {
        sent.push(file.name); this.status = 200; this.responseText = '{"status":"imported"}';
        this.onload(); this.onloadend();
      }
    };
    // What a browser hands over can only be read until the drop's first await.
    function dropped(name) {
      return {
        webkitGetAsEntry: () => open ? { isFile: true, file: (done) => done(new File(name)) } : null,
        getAsFile: () => open ? new File(name) : null
      };
    }
    """#

    private static let drop = #"""
    elements.pinInput.value = '１２３４５６';
    document.listeners.drop({
      preventDefault() {},
      dataTransfer: { files: [], items: [dropped('one.mp3'), dropped('two.flac'), dropped('three.wav')] }
    });
    open = false;
    """#

    /// Only the first file of a drop was sent. The others were asked for after the browser had emptied the drop.
    /// The whole page takes a drop: beside the box, the browser opened the file in place of the page.
    func testEveryDroppedFileIsSentAndAFullWidthPINCounts() throws {
        let page = WiFiBrowserTransferServer.uploadPageHTML
        let start = try XCTUnwrap(page.range(of: "<script>"))
        let end = try XCTUnwrap(page.range(of: "</script>"))
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript(Self.browser)
        context.evaluateScript(String(page[start.upperBound..<end.lowerBound]))
        context.evaluateScript(Self.drop)
        XCTAssertNil(context.exception?.toString())
        XCTAssertEqual(context.evaluateScript("sent.join()")?.toString(), "one.mp3,two.flac,three.wav")
        XCTAssertEqual(context.evaluateScript("pins.join()")?.toString(), "123456,123456,123456")
    }
}
