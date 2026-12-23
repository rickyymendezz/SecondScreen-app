import XCTest
@testable import SecondScreenCore

final class LogicTests: XCTestCase {
    private func p(_ x: Double, _ y: Double) -> Point { Point(x: x, y: y) }

    // MARK: Live touch

    func testLivePressesAtOnceAndHoldsUntilLifted() {
        var g = GestureMachine()
        XCTAssertEqual(g.began([1: p(5, 5)], at: 0), [.down(p(5, 5), clicks: 1)])
        XCTAssertFalse(g.needsTicks)
        XCTAssertEqual(g.tick(at: 3), [], "holding stays a press")
        XCTAssertEqual(g.moved([1: p(6, 5)], at: 3.1), [.drag(p(6, 5))], "a fader moves with the first point")
        XCTAssertEqual(g.ended([1: p(6, 5)], at: 3.2), [.up(p(6, 5))])
        XCTAssertEqual(g.began([2: p(5, 5)], at: 3.3), [.down(p(5, 5), clicks: 1)])
        XCTAssertEqual(g.ended([2: p(5, 5)], at: 3.35), [.up(p(5, 5))])
        XCTAssertEqual(g.began([3: p(5, 5)], at: 3.5), [.down(p(5, 5), clicks: 2)])
    }

    func testLiveNewestFingerTakesOver() {
        var g = GestureMachine()
        _ = g.began([1: p(0, 0)], at: 0)
        XCTAssertEqual(g.began([2: p(100, 0)], at: 0.1), [.up(p(0, 0)), .down(p(100, 0), clicks: 1)])
        XCTAssertEqual(g.moved([1: p(9, 9)], at: 0.2), [], "the first finger has let go")
        XCTAssertEqual(g.ended([1: p(9, 9)], at: 0.3), [], "lifting it does not release the second")
        XCTAssertEqual(g.began([3: p(200, 0)], at: 0.4), [.up(p(100, 0)), .down(p(200, 0), clicks: 1)])
        XCTAssertEqual(g.ended([3: p(200, 0)], at: 0.5), [.up(p(200, 0))])
        XCTAssertEqual(g.began([4: p(300, 0)], at: 0.6), [.down(p(300, 0), clicks: 1)], "while finger 2 still rests")
        XCTAssertEqual(g.ended([2: p(100, 0), 4: p(300, 0)], at: 0.7), [.up(p(300, 0))])
    }

    func testLiveTenRapidTapsAllRegister() {
        var g = GestureMachine()
        for tap in 0..<10 {
            let (place, time) = (p(Double(tap % 2) * 100, Double(tap) * 40), Double(tap) * 0.08)
            XCTAssertEqual(g.began([tap: place], at: time), [.down(place, clicks: 1)])
            XCTAssertEqual(g.ended([tap: place], at: time + 0.04), [.up(place)])
        }
    }

    func testLiveMovingFaderIgnoresOtherFingers() {
        var g = GestureMachine()
        _ = g.began([1: p(0, 0)], at: 0)
        _ = g.moved([1: p(0, 40)], at: 0.02)
        _ = g.moved([1: p(0, 1)], at: 0.03)
        XCTAssertEqual(g.began([2: p(50, 0)], at: 0.04), [], "also when it is back where it started")
        XCTAssertEqual(g.moved([1: p(0, 50), 2: p(60, 0)], at: 0.05), [.drag(p(0, 50))])
        XCTAssertEqual(g.ended([1: p(0, 50)], at: 0.1), [.up(p(0, 50))])
        XCTAssertEqual(g.ended([2: p(60, 0)], at: 0.2), [])
    }

    func testLiveTwoFingersScrollWithMomentum() {
        var g = GestureMachine()
        _ = g.began([1: p(0, 0)], at: 0)
        XCTAssertEqual(g.began([2: p(100, 0)], at: 0.03), [], "the first press stays until it is clear what this is")
        XCTAssertTrue(g.needsTicks)
        XCTAssertEqual(g.moved([1: p(0, 5), 2: p(100, 5)], at: 0.04), [])
        XCTAssertEqual(g.moved([1: p(0, 20), 2: p(100, 20)], at: 0.05),
                       [.up(p(0, 0)), .scroll(at: p(50, 0), dx: 0, dy: 20, phase: .began)])
        _ = g.moved([1: p(0, 60), 2: p(100, 60)], at: 0.08)
        XCTAssertEqual(g.ended([1: p(0, 60), 2: p(100, 60)], at: 0.09).count, 2)
        XCTAssertTrue(g.needsTicks)
        XCTAssertEqual(g.began([3: p(7, 7)], at: 0.2), [.scroll(at: p(50, 60), dx: 0, dy: 0, phase: .momentumEnded),
                                                       .down(p(7, 7), clicks: 1)], "a touch stops it and presses")
    }

    func testLiveSecondFingerThatDoesNotScrollIsAPress() {
        let second: [GestureMachine.Action] = [.up(p(0, 0)), .down(p(100, 0), clicks: 1)]
        func pair() -> GestureMachine {
            var g = GestureMachine()
            XCTAssertEqual(g.began([1: p(0, 0), 2: p(100, 0)], at: 0), [.down(p(0, 0), clicks: 1)])
            return g
        }
        var g = pair()
        XCTAssertEqual(g.tick(at: 0.1), [])
        XCTAssertEqual(g.tick(at: 0.13), second, "both stay still")
        XCTAssertEqual(g.moved([1: p(0, 40), 2: p(100, 40)], at: 0.2), [.drag(p(100, 40))], "too late to scroll")
        g = pair()
        XCTAssertEqual(g.ended([2: p(100, 0)], at: 0.05), second + [.up(p(100, 0))], "a quick tap registers")
        g = pair()
        XCTAssertEqual(g.ended([1: p(0, 0)], at: 0.05), second)
        XCTAssertEqual(g.ended([2: p(100, 0)], at: 1), [.up(p(100, 0))])
        g = pair()
        XCTAssertEqual(g.ended([1: p(0, 0), 2: p(100, 0)], at: 0.05), second + [.up(p(100, 0))])
        g = pair()
        XCTAssertEqual(g.moved([1: p(0, 12)], at: 0.05), [.drag(p(0, 12))], "a fader keeps the button")
        XCTAssertEqual(g.ended([2: p(100, 0)], at: 0.1), [])
        g = pair()
        XCTAssertEqual(g.moved([2: p(100, 12)], at: 0.05), second + [.drag(p(100, 12))])
        g = pair()
        XCTAssertEqual(g.moved([1: p(-12, 0), 2: p(112, 0)], at: 0.05), second + [.drag(p(112, 0))], "apart is not a scroll")
        g = pair()
        XCTAssertEqual(g.began([3: p(50, 50)], at: 0.05), second + [], "the third may scroll with the second")
        XCTAssertEqual(g.cancel(), [.up(p(100, 0))])
    }

    func testLiveLateSecondFingerNeverScrolls() {
        var g = GestureMachine()
        _ = g.began([1: p(0, 0)], at: 0)
        XCTAssertEqual(g.began([2: p(50, 0)], at: 0.07), [.up(p(0, 0)), .down(p(50, 0), clicks: 1)])
        XCTAssertEqual(g.moved([1: p(0, 30), 2: p(50, 30)], at: 0.1), [.drag(p(50, 30))])
    }

    func testStyleChangeReleasesTheButton() {
        var g = GestureMachine()
        _ = g.began([1: p(3, 3)], at: 0)
        XCTAssertEqual(g.change(to: .scroll), [.up(p(3, 3))])
        XCTAssertEqual(g.style, .scroll)
        XCTAssertEqual(g.ended([1: p(3, 3)], at: 0.1), [])
    }

    func testLiveCancelInEveryState() {
        var g = GestureMachine()
        XCTAssertEqual(g.cancel(), [])
        _ = g.began([1: p(1, 1)], at: 0)
        XCTAssertEqual(g.cancel(), [.up(p(1, 1))])
        _ = g.began([1: p(1, 1), 2: p(9, 1)], at: 1)
        XCTAssertEqual(g.cancel(), [.up(p(1, 1))])
        _ = g.began([1: p(0, 0), 2: p(10, 0)], at: 2)
        _ = g.moved([1: p(0, 40), 2: p(10, 40)], at: 2.05)
        XCTAssertEqual(g.cancel(), [.scroll(at: p(5, 40), dx: 0, dy: 0, phase: .ended)])
        _ = g.began([1: p(0, 0), 2: p(10, 0)], at: 3)
        _ = g.moved([1: p(0, 40), 2: p(10, 40)], at: 3.05)
        _ = g.ended([1: p(0, 40), 2: p(10, 40)], at: 3.06)
        XCTAssertEqual(g.cancel(), [.scroll(at: p(5, 40), dx: 0, dy: 0, phase: .momentumEnded)])
        XCTAssertFalse(g.needsTicks)
    }

    // MARK: Scroll touch

    private func scrolling() -> GestureMachine {
        var g = GestureMachine()
        _ = g.change(to: .scroll)
        return g
    }


    func testTapAndDoubleTap() {
        var g = scrolling()
        XCTAssertEqual(g.began([1: p(50, 50)], at: 0), [])
        XCTAssertEqual(g.ended([1: p(52, 50)], at: 0.1), [.down(p(50, 50), clicks: 1), .up(p(50, 50))])
        _ = g.began([2: p(55, 50)], at: 0.2)
        XCTAssertEqual(g.ended([2: p(55, 50)], at: 0.3), [.down(p(55, 50), clicks: 2), .up(p(55, 50))])
        _ = g.began([3: p(55, 50)], at: 2)
        XCTAssertEqual(g.ended([3: p(55, 50)], at: 2.1).first, .down(p(55, 50), clicks: 1))
        _ = g.began([4: p(300, 50)], at: 2.2)
        XCTAssertEqual(g.ended([4: p(300, 50)], at: 2.3).first, .down(p(300, 50), clicks: 1), "too far apart")
    }

    func testOneFingerScrollsFromWhereItLanded() {
        var g = scrolling()
        _ = g.began([1: p(0, 0)], at: 0)
        XCTAssertEqual(g.moved([1: p(0, 5)], at: 0.1), [])
        XCTAssertEqual(g.moved([1: p(0, 20)], at: 0.2), [.scroll(at: p(0, 0), dx: 0, dy: 20, phase: .began)])
        XCTAssertEqual(g.moved([1: p(3, 30)], at: 0.3), [.scroll(at: p(3, 30), dx: 3, dy: 10, phase: .changed)])
        XCTAssertEqual(g.tick(at: 5), [], "a scroll never arms")
        XCTAssertEqual(g.ended([1: p(3, 30)], at: 5), [.scroll(at: p(3, 30), dx: 0, dy: 0, phase: .ended)],
                       "resting before lifting leaves no momentum")
        XCTAssertFalse(g.needsTicks)
    }

    func testTwoFingersScroll() {
        for together in [true, false] {
            var g = scrolling()
            if together {
                XCTAssertEqual(g.began([1: p(0, 0), 2: p(10, 0)], at: 0), [])
            } else {
                _ = g.began([1: p(0, 0)], at: 0)
                XCTAssertEqual(g.began([2: p(10, 0)], at: 0.05), [])
            }
            XCTAssertEqual(g.moved([1: p(0, 20), 2: p(10, 20)], at: 0.1),
                           [.scroll(at: p(5, 0), dx: 0, dy: 20, phase: .began)])
            XCTAssertEqual(g.ended([1: p(0, 20)], at: 0.2), [])
            XCTAssertEqual(g.moved([2: p(10, 25)], at: 0.3), [.scroll(at: p(10, 25), dx: 0, dy: 5, phase: .changed)],
                           "lifting one finger does not jump")
            XCTAssertEqual(g.ended([2: p(10, 25)], at: 1), [.scroll(at: p(10, 25), dx: 0, dy: 0, phase: .ended)])
        }
    }

    func testTwoFingersThatDoNotMoveDoNothing() {
        var g = scrolling()
        _ = g.began([1: p(0, 0), 2: p(10, 0)], at: 0)
        XCTAssertEqual(g.tick(at: 1), [])
        XCTAssertEqual(g.ended([1: p(0, 0), 2: p(10, 0)], at: 1), [])
    }

    /// Moves one finger down at 1000 points per second and lifts it.
    private func flicked() -> GestureMachine {
        var g = scrolling()
        _ = g.began([1: p(0, 0)], at: 0)
        for step in 1...10 { _ = g.moved([1: p(0, Double(step) * 10)], at: Double(step) / 100) }
        XCTAssertEqual(g.ended([1: p(0, 100)], at: 0.1), [.scroll(at: p(0, 100), dx: 0, dy: 0, phase: .ended),
                                                          .scroll(at: p(0, 100), dx: 0, dy: 0, phase: .momentumBegan)])
        XCTAssertTrue(g.needsTicks)
        return g
    }

    func testFlickSlowsDownAndEnds() {
        var g = flicked()
        var steps: [Double] = []
        var last: ScrollPhase?
        var time = 0.1
        while g.needsTicks, time < 10 {
            time += 1.0 / 60
            for case let .scroll(_, dx, dy, phase) in g.tick(at: time) {
                XCTAssertEqual(dx, 0)
                steps.append(dy)
                last = phase
            }
        }
        XCTAssertEqual(last, .momentumEnded)
        XCTAssertEqual(steps[0], 1000.0 / 60, accuracy: 0.5, "it goes on at the speed of the finger")
        XCTAssertTrue(zip(steps, steps.dropFirst()).allSatisfy { $0 > $1 })
        XCTAssertEqual(steps.reduce(0, +), 495, accuracy: 5)
        XCTAssertEqual(time, 2.4, accuracy: 0.1)
        XCTAssertEqual(g.tick(at: 20), [])
    }

    func testTouchStopsMomentumWithoutClicking() {
        var g = flicked()
        _ = g.tick(at: 0.2)
        let stop = GestureMachine.Action.scroll(at: p(0, 100), dx: 0, dy: 0, phase: .momentumEnded)
        XCTAssertEqual(g.began([2: p(50, 50)], at: 0.3), [stop])
        XCTAssertEqual(g.tick(at: 1), [], "holding does not arm either")
        XCTAssertEqual(g.ended([2: p(50, 50)], at: 1.1), [])
        _ = g.began([3: p(50, 50)], at: 2)
        XCTAssertEqual(g.ended([3: p(50, 50)], at: 2.1).count, 2, "the next tap clicks")

        g = flicked()
        _ = g.began([2: p(50, 50)], at: 0.3)
        XCTAssertEqual(g.moved([2: p(50, 80)], at: 0.35), [.scroll(at: p(50, 50), dx: 0, dy: 30, phase: .began)],
                       "it can go straight on scrolling")

        g = flicked()
        XCTAssertEqual(g.began([:], at: 0.3), [stop], "also when the touch is beside the picture")
        XCTAssertFalse(g.needsTicks)
    }

    func testHoldThenLiftIsOneRightClick() {
        var g = scrolling()
        _ = g.began([1: p(5, 5)], at: 0)
        XCTAssertEqual(g.tick(at: 0.4), [])
        XCTAssertEqual(g.tick(at: 0.5), [.armed(p(5, 5))])
        XCTAssertEqual(g.tick(at: 0.6), [])
        XCTAssertEqual(g.moved([1: p(9, 5)], at: 0.7), [], "a finger is never quite still")
        XCTAssertEqual(g.ended([1: p(9, 5)], at: 0.8), [.rightClick(p(5, 5))])
    }

    func testHoldThenMoveIsADrag() {
        var g = scrolling()
        _ = g.began([1: p(0, 0)], at: 0)
        _ = g.tick(at: 0.5)
        XCTAssertEqual(g.moved([1: p(20, 0)], at: 0.6), [.down(p(0, 0), clicks: 1), .drag(p(20, 0))])
        XCTAssertEqual(g.began([2: p(90, 90)], at: 1), [])
        XCTAssertEqual(g.moved([1: p(30, 0), 2: p(80, 90)], at: 1.1), [.drag(p(30, 0))])
        XCTAssertEqual(g.ended([1: p(30, 0)], at: 1.2), [.up(p(30, 0))])
        XCTAssertEqual(g.moved([2: p(10, 10)], at: 1.3), [], "the leftover finger does nothing")
        XCTAssertEqual(g.ended([2: p(10, 10)], at: 1.4), [])
    }

    func testCancelInEveryState() {
        func check(_ expected: [GestureMachine.Action], _ message: String, _ prepare: (inout GestureMachine) -> Void) {
            var g = scrolling()
            prepare(&g)
            XCTAssertEqual(g.cancel(), expected, message)
            XCTAssertFalse(g.needsTicks, message)
            XCTAssertEqual(g.cancel(), [], message)
        }
        check([], "idle") { _ in }
        check([], "pressed") { _ = $0.began([1: self.p(0, 0)], at: 0) }
        check([], "armed") { _ = $0.began([1: self.p(0, 0)], at: 0); _ = $0.tick(at: 0.5) }
        check([.up(p(50, 0))], "dragging") {
            _ = $0.began([1: self.p(0, 0)], at: 0)
            _ = $0.tick(at: 0.5)
            _ = $0.moved([1: self.p(50, 0)], at: 0.6)
        }
        check([.scroll(at: p(50, 0), dx: 0, dy: 0, phase: .ended)], "scrolling") {
            _ = $0.began([1: self.p(0, 0)], at: 0)
            _ = $0.moved([1: self.p(50, 0)], at: 0.1)
        }
        check([.scroll(at: p(0, 100), dx: 0, dy: 0, phase: .momentumEnded)], "coasting") { $0 = self.flicked() }
    }

    // MARK: Geometry

    func testPictureFitsAndMapsInBothOrientations() throws {
        let landscape = try XCTUnwrap(PictureFit(pictureWidth: 1600, pictureHeight: 1000, viewWidth: 1180, viewHeight: 820))
        XCTAssertEqual(landscape.width, 1180, accuracy: 0.001)
        XCTAssertEqual(landscape.y, (820 - 737.5) / 2, accuracy: 0.001)
        XCTAssertFalse(landscape.contains(p(10, 10)))
        let middle = landscape.fraction(of: p(590, 410))
        XCTAssertEqual(middle.x, 0.5, accuracy: 0.0001)
        XCTAssertEqual(middle.y, 0.5, accuracy: 0.0001)
        let outside = landscape.fraction(of: p(-5, 900))
        XCTAssertEqual(outside.x, 0)
        XCTAssertEqual(outside.y, 1)
        let portrait = try XCTUnwrap(PictureFit(pictureWidth: 1600, pictureHeight: 1000, viewWidth: 820, viewHeight: 1180))
        XCTAssertEqual(portrait.height, 512.5, accuracy: 0.001)
        XCTAssertNil(PictureFit(pictureWidth: 0, pictureHeight: 1, viewWidth: 1, viewHeight: 1))
    }

    func testVideoSize() {
        func size(_ dw: Int, _ dh: Int, _ w: Int, _ h: Int, _ scale: Double) -> [Int] {
            let s = videoSize(displayWidth: dw, displayHeight: dh, deviceWidth: w, deviceHeight: h, scale: scale)
            return [s.width, s.height]
        }
        XCTAssertEqual(size(3024, 1964, 1640, 2360, 1), [2360, 1532], "a device held upright gets the same size")
        XCTAssertEqual(size(1280, 800, 2360, 1640, 1), [1280, 800], "never enlarged")
        XCTAssertTrue(size(3024, 1964, 2360, 1640, 0.6).allSatisfy { $0 % 2 == 0 })
    }

    func testTargetDisplay() {
        XCTAssertEqual(targetDisplay(mode: .mirror, main: 1, extended: nil), 1)
        XCTAssertEqual(targetDisplay(mode: .mirror, main: 1, extended: 3), 1)
        XCTAssertEqual(targetDisplay(mode: .extend, main: 1, extended: 3), 3)
        XCTAssertNil(targetDisplay(mode: .extend, main: 1, extended: nil))
        XCTAssertNil(targetDisplay(mode: .extend, main: 3, extended: 3))
    }

    func testExtendedDisplaySize() {
        for (width, height) in [(1640, 2360), (2360, 1640)] {
            let size = extendedDisplaySize(deviceWidth: width, deviceHeight: height)
            XCTAssertEqual([size.width, size.height], [1180, 820], "held either way")
        }
        let phone = extendedDisplaySize(deviceWidth: 1179, deviceHeight: 2556)
        XCTAssertEqual([phone.width, phone.height], [1278, 588], "even, and never larger than the device")
    }

    func testGlobalPosition() {
        let left = CGRect(x: -1180, y: -200, width: 1180, height: 820)
        XCTAssertEqual(globalPosition(x: 0, y: 0, in: left), CGPoint(x: -1180, y: -200))
        XCTAssertEqual(globalPosition(x: 1, y: 1, in: left), CGPoint(x: -1, y: 619), "stays on the display")
        XCTAssertEqual(globalPosition(x: -3, y: 9, in: left), CGPoint(x: -1180, y: 619))
        let middle = globalPosition(x: 0.5, y: 0.5, in: CGRect(x: 1440, y: 0, width: 1921, height: 1081))
        XCTAssertEqual(middle, CGPoint(x: 2400, y: 540))
    }

    // MARK: Fingers from the device

    func testFingerNumbersAreUsedAgain() {
        var ids = FingerIDs<String>()
        XCTAssertEqual((0..<11).map { ids.add("\($0)") }, [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, nil])
        XCTAssertEqual(ids.add("4"), 4, "a finger keeps its number")
        XCTAssertEqual(ids.remove("4"), 4)
        XCTAssertNil(ids.remove("4"))
        XCTAssertEqual(ids.add("new"), 4)
    }

    /// From a finger on the iPad to a place among all displays, as both apps do it.
    func testTouchLandsOnTheExtendedDisplayWhereverItIs() throws {
        let fit = try XCTUnwrap(PictureFit(pictureWidth: 2360, pictureHeight: 1640, viewWidth: 1180, viewHeight: 820))
        for display in [CGRect(x: -1180, y: 0, width: 1180, height: 820), CGRect(x: 1440, y: -820, width: 1180, height: 820),
                        CGRect(x: 0, y: 900, width: 1180, height: 820)] {
            var translator = TouchTranslator()
            for finger in [p(0, 0), p(300, 410), p(1180, 820)] {
                let place = fit.fraction(of: finger)
                let touch = FingerTouch(id: 0, phase: .down, x: place.x, y: place.y)
                let actions = translator.receive([touch], at: 0, width: Float(fit.width), height: Float(fit.height), now: 100)
                guard case let .down(point, 1) = actions.first else { return XCTFail("no press") }
                let back = translator.fraction(of: point), global = globalPosition(x: back.x, y: back.y, in: display)
                XCTAssertEqual(global.x, display.minX + finger.x, accuracy: 1)
                XCTAssertEqual(global.y, display.minY + finger.y, accuracy: 1)
                XCTAssertTrue(display.contains(global))
                _ = translator.cancel()
            }
        }
    }

    func testTranslatorKeepsFingersApartAndUsesTheDeviceClock() {
        func touch(_ id: UInt8, _ phase: FingerTouch.Phase, _ x: Float) -> FingerTouch { FingerTouch(id: id, phase: phase, x: x, y: 0) }
        var t = TouchTranslator()
        func send(_ fingers: [FingerTouch], _ time: Double) -> [GestureMachine.Action] {
            t.receive(fingers, at: time, width: 1000, height: 500, now: time + 5000)
        }
        XCTAssertEqual(send([touch(0, .down, 0)], 0), [.down(p(0, 0), clicks: 1)])
        XCTAssertEqual(send([touch(1, .down, 0.5)], 1), [.up(p(0, 0)), .down(p(500, 0), clicks: 1)])
        XCTAssertEqual(send([touch(0, .up, 0), touch(1, .move, 0.75)], 2), [.drag(p(750, 0))])
        XCTAssertEqual(send([touch(1, .up, 0.75), touch(2, .down, 0.25)], 3), [.up(p(750, 0)), .down(p(250, 0), clicks: 1)])
        XCTAssertEqual(send([touch(2, .cancel, 0)], 4), [.up(p(250, 0))])
        XCTAssertEqual(t.change(to: .live), [], "no change")
        XCTAssertEqual(t.change(to: .scroll), [])
        XCTAssertEqual(send([touch(0, .down, 0.5)], 10), [])
        XCTAssertEqual(t.tick(now: 5010.4), [])
        XCTAssertEqual(t.tick(now: 5010.6), [.armed(p(500, 0))], "held for half a second")
        XCTAssertEqual(send([touch(0, .up, 0.5)], 11), [.rightClick(p(500, 0))])
    }

    func testDelayStats() {
        var stats = DelayStats()
        XCTAssertEqual(stats.take().average, 0)
        for value in 1...100 { stats.add(seconds: Double(value) / 1000) }
        let result = stats.take()
        XCTAssertEqual(result.average, 50.5, accuracy: 0.001)
        XCTAssertEqual(result.high, 95, accuracy: 0.001)
        XCTAssertEqual(stats.take().high, 0, "each value counts once")
    }

    // MARK: Frame gate

    func testGateKeepsOnlyTheNewestFrame() {
        var gate = FrameGate<Int>(limit: 2)
        XCTAssertEqual(gate.offer(1), 1)
        XCTAssertEqual(gate.offer(2), 2)
        XCTAssertNil(gate.offer(3))
        XCTAssertNil(gate.offer(4))
        XCTAssertEqual(gate.finished(), 4)
        XCTAssertNil(gate.finished())
        XCTAssertNil(gate.finished())
        XCTAssertEqual(gate.offer(5), 5)
    }
}
