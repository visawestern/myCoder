import Testing
import CoreGraphics
@testable import myCoder

@Suite("Стартовый сплеш: временная шкала и геометрия")
struct SplashTimelineTests {
    @Test("старт: ничего не нарисовано, экран непрозрачен")
    func start() {
        let s = SplashTimeline.state(at: 0)
        #expect(s.trace == 0)
        #expect(s.padsLit == 0)
        #expect(s.wordmark == 0)
        #expect(s.opacity == 1)
    }

    @Test("ток растёт монотонно, площадки загораются по порядку")
    func traceIsMonotonic() {
        var previous = -1.0
        var previousPads = 0
        for step in 0...90 {
            let s = SplashTimeline.state(at: Double(step) / 100)
            #expect(s.trace >= previous)
            #expect(s.padsLit >= previousPads)
            previous = s.trace
            previousPads = s.padsLit
        }
        let done = SplashTimeline.state(at: SplashTimeline.traceDuration)
        #expect(done.trace == 1)
        #expect(done.padsLit == SplashTimeline.padThresholds.count)
    }

    @Test("надпись появляется после тока, к 1.5 с экран ещё виден, потом растворяется")
    func wordmarkAndFade() {
        #expect(SplashTimeline.state(at: 0.85).wordmark == 0)
        #expect(SplashTimeline.state(at: 1.25).wordmark == 1)
        #expect(SplashTimeline.state(at: 1.5).opacity == 1)
        let mid = SplashTimeline.state(at: 1.5 + SplashTimeline.fadeDuration / 2).opacity
        #expect(mid > 0 && mid < 1)
        #expect(SplashTimeline.state(at: SplashTimeline.totalDuration + 1).opacity == 0)
        #expect(SplashTimeline.state(at: -5) == SplashTimeline.state(at: 0))
    }

    @Test("под тестами и с MYCODER_NO_SPLASH=1 сплеш не показывается")
    func enabled() {
        #expect(SplashTimeline.isEnabled(environment: [:], runningTests: false))
        #expect(!SplashTimeline.isEnabled(environment: [:], runningTests: true))
        #expect(!SplashTimeline.isEnabled(environment: ["MYCODER_NO_SPLASH": "1"], runningTests: false))
    }

    @Test("знак вписывается в прямоугольник по центру без искажения")
    func geometryFits() {
        let rect = CGRect(x: 0, y: 0, width: 260, height: 200)
        let t = PCBMarkGeometry.transform(fitting: rect)
        #expect(t.a == t.d)
        let box = PCBMarkGeometry.viewBox.applying(t)
        #expect(box.minX >= -0.01 && box.maxX <= rect.width + 0.01)
        #expect(box.minY >= -0.01 && box.maxY <= rect.height + 0.01)
        #expect(abs(box.midX - rect.midX) < 0.01 && abs(box.midY - rect.midY) < 0.01)
        for pad in PCBMarkGeometry.pads {
            #expect(PCBMarkGeometry.viewBox.contains(pad))
        }
    }
}
