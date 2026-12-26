import Testing
import SwiftUI
@testable import sharedTimer

/// iPhone Duo (1.0.17): when the app shows its list beside the picked timer.
struct DuoPostureTests {
    @Test func onlyAnIPhoneLayoutRegularBothWaysSpreads() {
        // The Duo open.
        #expect(DuoPosture.spreads(horizontal: .regular, vertical: .regular, iPadLayout: false))
        // The Duo's cover, any iPhone upright.
        #expect(!DuoPosture.spreads(horizontal: .compact, vertical: .regular, iPadLayout: false))
        // A Pro Max turned: wide, but short.
        #expect(!DuoPosture.spreads(horizontal: .regular, vertical: .compact, iPadLayout: false))
        // An iPhone turned.
        #expect(!DuoPosture.spreads(horizontal: .compact, vertical: .compact, iPadLayout: false))
        // The iPad keeps its own split.
        #expect(!DuoPosture.spreads(horizontal: .regular, vertical: .regular, iPadLayout: true))
        // Unknown size classes stay the phone.
        #expect(!DuoPosture.spreads(horizontal: nil, vertical: nil, iPadLayout: false))
    }
}
