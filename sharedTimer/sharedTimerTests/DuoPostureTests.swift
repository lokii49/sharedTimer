import Testing
import UIKit
@testable import sharedTimer

/// iPhone Duo (1.0.17): which layout the fold and hinge give, and where the pages split.
@Suite struct DuoPostureTests {
    let fold = CGRect(x: 463, y: 0, width: 25, height: 669)

    @Test func noFoldKeepsThePhoneLayout() {
        // A Pro Max in landscape (956×440) has no fold: one screen, however wide.
        for posture in [HingePosture.none, .open, .halfOpen, .closed] {
            #expect(DuoPosture.layout(idiom: .phone, fold: nil, posture: posture, standable: true) == .phone)
        }
    }

    @Test func openFlatSplitsIntoPages() {
        #expect(DuoPosture.layout(idiom: .phone, fold: fold, posture: .open, standable: true) == .spread)
        // A fold reported before the hinge says anything still splits.
        #expect(DuoPosture.layout(idiom: .phone, fold: fold, posture: .none, standable: true) == .spread)
    }

    @Test func standingNeedsATimerThatCanStand() {
        #expect(DuoPosture.layout(idiom: .phone, fold: fold, posture: .halfOpen, standable: true) == .stand)
        #expect(DuoPosture.layout(idiom: .phone, fold: fold, posture: .halfOpen, standable: false) == .spread)
    }

    @Test func closedAndIPadNeverSplit() {
        #expect(DuoPosture.layout(idiom: .phone, fold: fold, posture: .closed, standable: true) == .phone)
        #expect(DuoPosture.layout(idiom: .pad, fold: fold, posture: .open, standable: true) == .phone)
    }

    @Test func onlyAFoldTopToBottomInsideTheScreenSplits() {
        let screen = CGSize(width: 951, height: 669)
        #expect(DuoPosture.verticalFold(in: [fold], screen: screen) == fold)
        // Across the screen (held the other way): no pages.
        #expect(DuoPosture.verticalFold(in: [CGRect(x: 0, y: 463, width: 669, height: 25)], screen: CGSize(width: 669, height: 951)) == nil)
        // At an edge: nothing to split.
        #expect(DuoPosture.verticalFold(in: [CGRect(x: 0, y: 0, width: 20, height: 669)], screen: screen) == nil)
        #expect(DuoPosture.verticalFold(in: [], screen: screen) == nil)
    }

    @Test func pagesMeetAtTheFold() {
        let pages = DuoPosture.pages(width: 951, fold: fold)
        #expect(pages.left == 463)
        #expect(pages.gutter == 25)
        #expect(pages.right == 463)
        // A fold past the edge never gives a negative page.
        let off = DuoPosture.pages(width: 400, fold: fold)
        #expect(off.left == 400 && off.gutter == 0 && off.right == 0)
    }

    @Test func pagesSplitAtTheRealFoldInANarrowerContainer() {
        // The Duo open: fold at 455, 40 wide; a tab 80 pt narrower than the screen
        // (the system rail on the right) still splits at the fold, not mid-width.
        let fold = CGRect(x: 455, y: 0, width: 40, height: 669)
        let tab = DuoPosture.pages(in: CGRect(x: 0, y: 0, width: 871, height: 669), fold: fold)
        #expect(tab.left == 455 && tab.gutter == 40 && tab.right == 376)
        // A container starting right of the screen's edge measures from its own edge.
        let shifted = DuoPosture.pages(in: CGRect(x: 20, y: 0, width: 931, height: 669), fold: fold)
        #expect(shifted.left == 435 && shifted.gutter == 40 && shifted.right == 456)
    }

    @Test func standWaitsForTheHingeToSettle() {
        let now = Date()
        #expect(!DuoPosture.standSettled(halfOpenSince: nil, now: now))
        #expect(!DuoPosture.standSettled(halfOpenSince: now.addingTimeInterval(-0.2), now: now), "passing through half open")
        #expect(DuoPosture.standSettled(halfOpenSince: now.addingTimeInterval(-DuoPosture.standDwell), now: now))
    }

    @Test func whatCanStand() {
        let running = TimerPayload(id: UUID().uuidString, label: "Pasta", endDate: Date().addingTimeInterval(600), duration: 900)
        #expect(DuoPosture.standable(running, readOnly: false))
        #expect(DuoPosture.standable(running.paused(), readOnly: false))
        #expect(!DuoPosture.standable(running, readOnly: true))
        #expect(!DuoPosture.standable(nil, readOnly: false))
        let finished = TimerPayload(id: UUID().uuidString, label: "Tea", endDate: Date().addingTimeInterval(-5), duration: 240)
        #expect(!DuoPosture.standable(finished, readOnly: false))
    }
}
