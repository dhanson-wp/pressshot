import Cocoa
import XCTest

/// The tools a person keeps at the top of the menu bar menu.
@MainActor
final class PressShotMenuShortcutsTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!
    override func setUp() {
        suite = "pressshot-menu-shortcuts-" + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)
    }
    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    func testRecordGIFJoinsTheThreeOriginalRowsByDefault() {
        XCTAssertEqual(PressShotMenuShortcuts.shown(defaults: defaults), [.screenshot, .markup, .record, .gif])
        XCTAssertEqual(PressShotMenuShortcuts.hidden(defaults: defaults),
                       [.fullScreen, .recordFullScreen, .scroll, .text, .openImage])
    }

    func testTickingAToolAddsItAfterTheOthersAndUntickingReturnsItToMoreTools() {
        XCTAssertTrue(PressShotMenuShortcuts.set(.scroll, shown: true, defaults: defaults))
        XCTAssertEqual(PressShotMenuShortcuts.shown(defaults: defaults), [.screenshot, .markup, .record, .gif, .scroll])
        XCTAssertFalse(PressShotMenuShortcuts.hidden(defaults: defaults).contains(.scroll))
        XCTAssertTrue(PressShotMenuShortcuts.set(.markup, shown: false, defaults: defaults))
        XCTAssertEqual(PressShotMenuShortcuts.shown(defaults: defaults), [.screenshot, .record, .gif, .scroll])
        XCTAssertTrue(PressShotMenuShortcuts.hidden(defaults: defaults).contains(.markup))
    }

    func testASixthToolIsRefused() {
        XCTAssertTrue(PressShotMenuShortcuts.canShow(.text, defaults: defaults))
        PressShotMenuShortcuts.set(.text, shown: true, defaults: defaults)
        XCTAssertFalse(PressShotMenuShortcuts.canShow(.scroll, defaults: defaults))
        XCTAssertFalse(PressShotMenuShortcuts.set(.scroll, shown: true, defaults: defaults))
        XCTAssertEqual(PressShotMenuShortcuts.shown(defaults: defaults).count, PressShotMenuShortcuts.maximum)
        XCTAssertFalse(PressShotMenuShortcuts.shown(defaults: defaults).contains(.scroll))
    }

    func testTheLastToolStaysTicked() {
        for tool in [PressShotMenuTool.screenshot, .markup, .record] {
            XCTAssertTrue(PressShotMenuShortcuts.set(tool, shown: false, defaults: defaults))
        }
        XCTAssertFalse(PressShotMenuShortcuts.canHide(.gif, defaults: defaults))
        XCTAssertFalse(PressShotMenuShortcuts.set(.gif, shown: false, defaults: defaults))
        XCTAssertEqual(PressShotMenuShortcuts.shown(defaults: defaults), [.gif])
    }

    func testMovingAToolChangesTheMenuOrderAndStopsAtTheEnds() {
        PressShotMenuShortcuts.move(.gif, by: -3, defaults: defaults)
        XCTAssertEqual(PressShotMenuShortcuts.shown(defaults: defaults), [.gif, .screenshot, .markup, .record])
        PressShotMenuShortcuts.move(.gif, by: -1, defaults: defaults)
        XCTAssertEqual(PressShotMenuShortcuts.shown(defaults: defaults), [.gif, .screenshot, .markup, .record])
        PressShotMenuShortcuts.move(.record, by: 1, defaults: defaults)
        XCTAssertEqual(PressShotMenuShortcuts.shown(defaults: defaults), [.gif, .screenshot, .markup, .record])
        PressShotMenuShortcuts.move(.screenshot, by: 1, defaults: defaults)
        XCTAssertEqual(PressShotMenuShortcuts.shown(defaults: defaults), [.gif, .markup, .screenshot, .record])
    }

    func testASavedListWithUnknownRepeatedOrExtraToolsIsCleanedUp() {
        defaults.set(["gif", "retired-tool", "gif", "scroll", "text", "record", "markup", "screenshot"],
                     forKey: PressShotMenuShortcuts.userDefaultsKey)
        XCTAssertEqual(PressShotMenuShortcuts.shown(defaults: defaults), [.gif, .scroll, .text, .record, .markup])
        defaults.set(["retired-tool"], forKey: PressShotMenuShortcuts.userDefaultsKey)
        XCTAssertEqual(PressShotMenuShortcuts.shown(defaults: defaults), PressShotMenuShortcuts.defaultTools)
    }

    func testRestoreDefaultsBringsBackTheFourRows() {
        PressShotMenuShortcuts.set(.gif, shown: false, defaults: defaults)
        PressShotMenuShortcuts.move(.record, by: -2, defaults: defaults)
        PressShotMenuShortcuts.reset(defaults: defaults)
        XCTAssertEqual(PressShotMenuShortcuts.shown(defaults: defaults), [.screenshot, .markup, .record, .gif])
    }

    func testEveryToolHasANameASymbolAndItsOwnAction() {
        for tool in PressShotMenuTool.allCases {
            XCTAssertFalse(tool.title.isEmpty)
            XCTAssertNotNil(NSImage(systemSymbolName: tool.symbolName, accessibilityDescription: nil), tool.rawValue)
        }
        XCTAssertEqual(Set(PressShotMenuTool.allCases.map(\.title)).count, PressShotMenuTool.allCases.count)
        XCTAssertEqual(PressShotMenuTool.gif.hotkeySlot, .recordGIF)
        XCTAssertNil(PressShotMenuTool.openImage.hotkeySlot)
    }

    func testTheMenuOpensWithTheChosenToolsInOrder() {
        final class Target: NSObject { @objc func act() {} }
        let target = Target()
        let menu = PressShotMenu.build(target: target,
            tools: [(.gif, #selector(Target.act)), (.screenshot, #selector(Target.act))],
            recent: #selector(Target.act), library: #selector(Target.act), destinations: #selector(Target.act),
            settings: #selector(Target.act), quit: #selector(Target.act),
            recentItems: [], primaryTitle: nil, libraryConnected: false)
        let top = menu.items.dropFirst().prefix { !$0.isSeparatorItem }
        XCTAssertEqual(top.map(\.title), ["Record GIF", "Screenshot"])
        XCTAssertTrue(top.allSatisfy { $0.target === target && $0.image != nil })
    }
}
