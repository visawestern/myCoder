import Testing
import CoreGraphics
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Живой прогон 2026-11-21: окно `myCoder` восстановилось шире экрана
/// (intrinsic-ширина композера с длинным gguf-id), macOS центрирует его — и
/// оба сайдбара вместе с блоком «Цель» обрезаются. Логика клампа вынесена в
/// чистую функцию, чтобы сохранённый раздутый frame не пережил запуск.
@Suite("Window Frame Fit")
struct WindowFrameFitLogicTests {
    /// Экран 1920×1055 с доком/менюбаром.
    private let visible = CGRect(x: 0, y: 0, width: 1920, height: 1055)

    @Test("A frame that already fits is returned unchanged")
    func fitsUnchanged() {
        let frame = CGRect(x: 100, y: 100, width: 1200, height: 750)
        #expect(WindowFrameFitLogic.fit(frame, visible: visible) == frame)
    }

    @Test("A frame wider than the screen is clamped to the screen width")
    func clampsWidth() {
        let frame = CGRect(x: 0, y: 100, width: 2600, height: 750)
        let fitted = WindowFrameFitLogic.fit(frame, visible: visible)
        #expect(fitted.width == 1920)
        #expect(fitted.minX == 0)
        #expect(fitted.height == 750)
        #expect(fitted.minY == 100)
    }

    @Test("A frame taller than the screen is clamped to the screen height")
    func clampsHeight() {
        let frame = CGRect(x: 100, y: 0, width: 1200, height: 1600)
        let fitted = WindowFrameFitLogic.fit(frame, visible: visible)
        #expect(fitted.height == 1055)
        #expect(fitted.minY == 0)
        #expect(fitted.width == 1200)
        #expect(fitted.minX == 100)
    }

    @Test("A frame wider and taller is clamped on both axes")
    func clampsBoth() {
        let frame = CGRect(x: -400, y: -300, width: 3000, height: 2000)
        let fitted = WindowFrameFitLogic.fit(frame, visible: visible)
        #expect(fitted == visible)
    }

    @Test("A frame hanging off the left edge is moved fully inside")
    func movesInFromLeft() {
        let frame = CGRect(x: -300, y: 100, width: 1200, height: 750)
        let fitted = WindowFrameFitLogic.fit(frame, visible: visible)
        #expect(fitted.minX == visible.minX)
        #expect(fitted.maxX <= visible.maxX)
        #expect(fitted.size == frame.size)
    }

    @Test("A frame hanging off the right edge is moved fully inside")
    func movesInFromRight() {
        let frame = CGRect(x: 1400, y: 100, width: 1200, height: 750)
        let fitted = WindowFrameFitLogic.fit(frame, visible: visible)
        #expect(fitted.maxX == visible.maxX)
        #expect(fitted.minX >= visible.minX)
        #expect(fitted.size == frame.size)
    }

    @Test("A frame above the screen is moved down inside")
    func movesInFromTop() {
        let frame = CGRect(x: 100, y: 800, width: 1200, height: 750)
        let fitted = WindowFrameFitLogic.fit(frame, visible: visible)
        #expect(fitted.maxY == visible.maxY)
        #expect(fitted.minY >= visible.minY)
    }

    @Test("A frame below the screen is moved up inside")
    func movesInFromBottom() {
        let frame = CGRect(x: 100, y: -500, width: 1200, height: 750)
        let fitted = WindowFrameFitLogic.fit(frame, visible: visible)
        #expect(fitted.minY == visible.minY)
        #expect(fitted.maxY <= visible.maxY)
    }

    @Test("An empty visible area leaves the frame untouched")
    func emptyVisibleArea() {
        let frame = CGRect(x: 100, y: 100, width: 1200, height: 750)
        #expect(WindowFrameFitLogic.fit(frame, visible: .zero) == frame)
        #expect(WindowFrameFitLogic.fit(frame,
                                       visible: CGRect(x: 0, y: 0, width: 0, height: 100)) == frame)
        #expect(WindowFrameFitLogic.fit(frame,
                                       visible: CGRect(x: 0, y: 0, width: 1920, height: 0)) == frame)
    }

    @Test("Fits reports whether a frame is fully inside the visible area")
    func fitsPredicate() {
        #expect(WindowFrameFitLogic.fits(CGRect(x: 0, y: 0, width: 1920, height: 1055),
                                        visible: visible))
        #expect(!WindowFrameFitLogic.fits(CGRect(x: 0, y: 0, width: 1921, height: 1055),
                                          visible: visible))
        #expect(!WindowFrameFitLogic.fits(CGRect(x: -1, y: 0, width: 100, height: 100),
                                          visible: visible))
        #expect(!WindowFrameFitLogic.fits(CGRect(x: 0, y: 0, width: 100, height: 100),
                                          visible: .zero))
    }

    @Test("needsFit mirrors fits and is false for unknown screens")
    func needsFitPredicate() {
        #expect(!WindowFrameFitLogic.needsFit(CGRect(x: 100, y: 100, width: 1200, height: 750),
                                              visible: visible))
        #expect(WindowFrameFitLogic.needsFit(CGRect(x: 0, y: 0, width: 2600, height: 750),
                                             visible: visible))
        #expect(!WindowFrameFitLogic.needsFit(CGRect(x: 0, y: 0, width: 2600, height: 750),
                                              visible: .zero))
    }

    @Test("fittedFrame: влезающее на любом экране окно не трогается")
    func fittedFrameLeavesFittingOnAnyScreen() {
        let second = CGRect(x: 1920, y: 0, width: 1280, height: 800)
        let frame = CGRect(x: 2000, y: 100, width: 1000, height: 700)
        #expect(WindowFrameFitLogic.fittedFrame(frame, visibles: [visible, second]) == frame)
    }

    @Test("fittedFrame: растянутое на два экрана окно не трогается")
    func fittedFrameLeavesSpanningWindow() {
        let second = CGRect(x: 1920, y: 0, width: 1280, height: 800)
        let spanning = CGRect(x: 1500, y: 100, width: 1200, height: 700)
        #expect(WindowFrameFitLogic.fittedFrame(spanning, visibles: [visible, second]) == spanning)
    }

    @Test("fittedFrame: после отключения монитора окно ужимается в оставшийся экран")
    func fittedFrameClampsAfterDisconnect() {
        let frame = CGRect(x: -200, y: 100, width: 2600, height: 900)
        let fitted = WindowFrameFitLogic.fittedFrame(frame, visibles: [visible])
        #expect(WindowFrameFitLogic.fits(fitted, visible: visible))
        #expect(fitted.width == visible.width)
    }

    @Test("Fitting never grows a small frame")
    func neverGrows() {
        let frame = CGRect(x: 10, y: 10, width: 400, height: 300)
        let fitted = WindowFrameFitLogic.fit(frame, visible: visible)
        #expect(fitted == frame)
    }
}
