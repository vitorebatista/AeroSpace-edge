@testable import AppBundle
import AppKit
import Common

final class TestWindow: Window, CustomStringConvertible {
    private var _rect: Rect?
    // In production, getAxRect is a real suspension point (the read is dispatched to the app AX thread), but the mock
    // returns right away. The hook is reset after the first invocation
    @MainActor var onNextGetAxRectForTest: (@MainActor () async throws -> ())?
    var isMacosFullscreenForTest = false
    var isHiddenInCornerForTest = false

    @MainActor
    private init(_ id: OpaqueWindowId, _ parent: NonLeafTreeNodeObject, _ adaptiveWeight: CGFloat, _ rect: Rect?) {
        _rect = rect
        super.init(id: id, TestApp.shared, lastFloatingSize: nil, parent: parent, adaptiveWeight: adaptiveWeight, index: INDEX_BIND_LAST)
    }

    @discardableResult
    @MainActor
    static func new(id: OpaqueWindowId, parent: NonLeafTreeNodeObject, adaptiveWeight: CGFloat = 1, rect: Rect? = nil) -> TestWindow {
        let wi = TestWindow(id, parent, adaptiveWeight, rect)
        TestApp.shared._windows.append(wi)
        return wi
    }

    nonisolated var description: String { "TestWindow(\(windowId))" }

    @MainActor
    override func nativeFocus() {
        appForTests = TestApp.shared
        TestApp.shared.focusedWindow = self
    }

    override func closeAxWindow() {
        unbindFromParent()
    }

    override func getTitle(_ cm: CancellationMode) async throws -> String { description }

    @MainActor override func getAxRect(_ cm: CancellationMode) async throws -> Rect? { // todo change to not Optional
        if let hook = onNextGetAxRectForTest {
            onNextGetAxRectForTest = nil
            try await hook()
        }
        return _rect
    }

    override func setAxFrame(_ topLeft: Point?, _ size: CGSize?) {
        let cur = _rect ?? Rect(topLeftX: 0, topLeftY: 0, width: 0, height: 0)
        _rect = Rect(
            topLeftX: topLeft?.x ?? cur.topLeftX,
            topLeftY: topLeft?.y ?? cur.topLeftY,
            width: size?.width ?? cur.width,
            height: size?.height ?? cur.height,
        )
    }

    @MainActor override func getAxSize(_ cm: CancellationMode) async throws -> CGSize? {
        _rect.map { CGSize(width: $0.width, height: $0.height) }
    }

    override func setAxFrame(_ topLeft: Point?, _ size: CGSize?) {} // Tests check weights

    override func isMacosFullscreen(_ cm: CancellationMode) async throws -> Bool { isMacosFullscreenForTest }

    override var isHiddenInCorner: Bool { isHiddenInCornerForTest }
}

extension OpaqueWindowId: ExpressibleByIntegerLiteral {
    public init(integerLiteral value: UInt64) { self.init(value) }
}
