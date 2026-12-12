import SwiftUI
import XCTest
@testable import Kima

/// A detail page's room takes its colours from the cover, and falls back to the app's violet when the cover has none
/// worth taking: no palette at all, or a grey one (a black-and-white photo, a grey sleeve).
final class KimaRoomTests: XCTestCase {
    private func palette(_ vibrant: Color) -> CoverArtPalette {
        CoverArtPalette(vibrant: vibrant, darkVibrant: vibrant, darkMuted: vibrant)
    }

    func testAColourfulCoverGivesItsOwnRoom() {
        let red = palette(Color(red: 0.8, green: 0.15, blue: 0.1))
        XCTAssertEqual(KimaRoom(palette: red).palette, red)
    }

    func testAGreyCoverGivesTheVioletRoom() {
        let grey = palette(Color(red: 0.52, green: 0.5, blue: 0.5))
        XCTAssertNil(KimaRoom(palette: grey).palette)
    }

    func testNoPaletteGivesTheVioletRoom() {
        XCTAssertNil(KimaRoom(palette: nil).palette)
    }
}
