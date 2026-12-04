import ImageIO
import UniformTypeIdentifiers
import XCTest

/// `TextContrast` on synthetic bitmaps (pklnx/dokumentum-legacy#276): the measurement is taken on the element's own pixels, so content
/// connected to the frame's edge cannot carry it, and one dark component cannot carry faint text. No app is
/// launched.
final class TextContrastTests: XCTestCase {
    /// A bitmap of one colour to draw rectangles on, top row first.
    private struct Canvas {
        let width: Int
        let height: Int
        var pixels: [UInt32]

        init(width: Int, height: Int, fill: UInt32) {
            self.width = width
            self.height = height
            pixels = [UInt32](repeating: fill, count: width * height)
        }

        mutating func fill(x: Int, y: Int, width: Int, height: Int, _ colour: UInt32) {
            for row in y..<(y + height) {
                for column in x..<(x + width) {
                    pixels[row * self.width + column] = colour
                }
            }
        }

        /// `count` glyph-like bars of 3 × 8 px (`height` px when given), 3 px apart, from `x`, `y`: `count`
        /// components of 24 px each.
        mutating func glyphs(_ count: Int, x: Int, y: Int, _ colour: UInt32, height: Int = 8) {
            for index in 0..<count {
                fill(x: x + index * 6, y: y, width: 3, height: height, colour)
            }
        }

        func contrast(minimum: Double = 4.5, excludingBottomRows: Int = 0) -> TextContrast? {
            TextContrast(
                pixels: pixels, width: width, minimum: minimum, excludingBottomRows: excludingBottomRows)
        }

        /// The same bitmap with every pixel drawn as 2 × 2, as a 2× screenshot shows it.
        func doubled() -> Canvas {
            var canvas = Canvas(width: width * 2, height: height * 2, fill: 0)
            for row in 0..<height {
                for column in 0..<width {
                    canvas.fill(x: column * 2, y: row * 2, width: 2, height: 2, pixels[row * width + column])
                }
            }
            return canvas
        }

        func png() -> Data? {
            var bytes: [UInt8] = []
            for rgb in pixels {
                bytes += [UInt8(rgb >> 16 & 0xff), UInt8(rgb >> 8 & 0xff), UInt8(rgb & 0xff), 0xff]
            }
            let data = NSMutableData()
            guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
                let provider = CGDataProvider(data: Data(bytes) as CFData),
                let image = CGImage(
                    width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                    space: sRGB, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
                let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
            else { return nil }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { return nil }
            return data as Data
        }
    }

    private static let light: UInt32 = 0xfcfbfb
    /// The footer's mutated grey of pklnx/dokumentum-legacy#276, 3.99:1 on `light`.
    private static let faint: UInt32 = 0x7d7d7d
    private static let dark: UInt32 = 0x262626

    /// The sidebar footer of pklnx/dokumentum-legacy#276: faint text, and the desktop behind the window's rounded corner inside the frame.
    private func footerWithCornerWedge() -> Canvas {
        var canvas = Canvas(width: 120, height: 42, fill: Self.light)
        canvas.glyphs(12, x: 30, y: 16, Self.faint)
        // The wedge: 21 px of several dark colours in the bottom-left corner, touching the edge.
        let wedge: [UInt32] = [0x41303d, 0x533b3c, 0x656778, 0x3a2c35]
        var drawn = 0
        for row in 0..<6 {
            for column in 0..<(6 - row) where drawn < 22 {
                canvas.fill(x: column, y: 41 - row, width: 1, height: 1, wedge[drawn % wedge.count])
                drawn += 1
            }
        }
        return canvas
    }

    func testFaintTextIsNotCarriedByADarkWedgeAtTheEdge() throws {
        let contrast = try XCTUnwrap(footerWithCornerWedge().contrast())
        XCTAssertEqual(contrast.background, Self.light)
        XCTAssertEqual(contrast.text, Self.faint, "\(contrast)")
        XCTAssertEqual(contrast.ratio, 3.99, accuracy: 0.01)
        XCTAssertEqual(contrast.pixelsReachingMinimum, 0)
        XCTAssertEqual(contrast.keptComponents, 12)
        XCTAssertEqual(contrast.keptPixels, 12 * 24)
        XCTAssertEqual(contrast.droppedPixels, 21, "the wedge is 21 px in this bitmap")
        // The whole frame's measure, the one before pklnx/dokumentum-legacy#276, passed on the wedge.
        XCTAssertGreaterThan(contrast.frameRatio, 4.5)
        XCTAssertGreaterThanOrEqual(contrast.framePixelsReachingMinimum, 10)
        XCTAssertEqual(
            contrast.failure(minimum: 4.5, minimumPixels: 10, minimumShare: 0.5),
            "only 0 px reach 4.5:1, 10 needed")
    }

    /// The constructed case of pklnx/dokumentum-legacy#193's review: white on a light fill, with the black list around the capsule.
    func testACapsulesSurroundIsDroppedAndTheTextIsMeasuredOnTheFill() throws {
        var canvas = Canvas(width: 100, height: 60, fill: 0x000000)
        canvas.fill(x: 10, y: 5, width: 80, height: 50, 0xd9c2ff)
        canvas.glyphs(8, x: 26, y: 26, 0xffffff)
        let contrast = try XCTUnwrap(canvas.contrast())
        XCTAssertEqual(contrast.background, 0xd9c2ff)
        XCTAssertEqual(contrast.text, 0xffffff)
        XCTAssertEqual(contrast.ratio, 1.60, accuracy: 0.01)
        XCTAssertEqual(contrast.pixelsReachingMinimum, 0)
        XCTAssertEqual(contrast.droppedPixels, 100 * 60 - 80 * 50)
        XCTAssertGreaterThan(contrast.framePixelsReachingMinimum, 1000, "the surround carried the old count")
        XCTAssertNotNil(contrast.failure(minimum: 4.5, minimumPixels: 10, minimumShare: 0.5))
    }

    /// A correct capsule: the surround is dropped and the text keeps its ratio on the fill.
    func testACorrectCapsuleKeepsItsRatio() throws {
        var canvas = Canvas(width: 100, height: 60, fill: 0x000000)
        canvas.fill(x: 10, y: 5, width: 80, height: 50, 0x8a3ffc)
        canvas.glyphs(8, x: 26, y: 26, 0xffffff)
        let contrast = try XCTUnwrap(canvas.contrast())
        XCTAssertEqual(contrast.background, 0x8a3ffc)
        XCTAssertEqual(contrast.ratio, 5.00, accuracy: 0.01)
        XCTAssertEqual(contrast.pixelsReachingMinimum, 8 * 24)
        XCTAssertNil(contrast.failure(minimum: 4.5, minimumPixels: 10, minimumShare: 0.5))
    }

    /// A dark icon clear of the edge beside faint text: the ratio and the count pass on the icon, the share fails.
    func testFaintTextBesideOneDarkInnerComponentFailsOnTheShare() throws {
        var canvas = Canvas(width: 120, height: 42, fill: Self.light)
        canvas.fill(x: 8, y: 14, width: 12, height: 12, Self.dark)
        canvas.glyphs(12, x: 30, y: 16, Self.faint)
        let contrast = try XCTUnwrap(canvas.contrast())
        XCTAssertEqual(contrast.text, Self.dark)
        XCTAssertGreaterThan(contrast.ratio, 4.5)
        XCTAssertEqual(contrast.pixelsReachingMinimum, 144)
        XCTAssertEqual(contrast.sizedComponents, 13)
        XCTAssertEqual(contrast.reachingComponents, 1)
        XCTAssertEqual(
            contrast.failure(minimum: 4.5, minimumPixels: 10, minimumShare: 0.5),
            "only 1 of 13 components reach 4.5:1, a share of 0.5 needed")
        // A call site that knows its element holds weaker content beside the text turns the rule off.
        XCTAssertNil(contrast.failure(minimum: 4.5, minimumPixels: 10, minimumShare: 0))
    }

    /// Good text beside a weaker icon (the overdue deadline's red, about 3.5:1): the icon cannot fail the text.
    func testGoodTextBesideAWeakerIconPasses() throws {
        var canvas = Canvas(width: 120, height: 42, fill: Self.light)
        canvas.fill(x: 8, y: 14, width: 12, height: 12, 0x888888)
        canvas.glyphs(12, x: 30, y: 16, Self.dark)
        let contrast = try XCTUnwrap(canvas.contrast())
        XCTAssertEqual(contrast.text, Self.dark)
        XCTAssertEqual(contrast.pixelsReachingMinimum, 12 * 24)
        XCTAssertEqual(contrast.sizedComponents, 13)
        XCTAssertEqual(contrast.reachingComponents, 12)
        XCTAssertNil(contrast.failure(minimum: 4.5, minimumPixels: 10, minimumShare: 0.5))
    }

    /// Components under 4 px (dots, antialiasing) do not vote in the majority rule.
    func testSmallComponentsDoNotCountForTheShare() throws {
        var canvas = Canvas(width: 120, height: 42, fill: Self.light)
        canvas.glyphs(4, x: 30, y: 16, Self.dark)
        for index in 0..<10 {
            canvas.fill(x: 10 + index * 4, y: 34, width: 1, height: 1, Self.faint)
        }
        let contrast = try XCTUnwrap(canvas.contrast())
        XCTAssertEqual(contrast.keptComponents, 14)
        XCTAssertEqual(contrast.sizedComponents, 4)
        XCTAssertEqual(contrast.reachingComponents, 4)
        XCTAssertNil(contrast.failure(minimum: 4.5, minimumPixels: 10, minimumShare: 0.5))
    }

    /// Nothing clear of the edge: its own failure, never the whole frame's measure.
    func testNothingClearOfTheEdgeFails() throws {
        var canvas = Canvas(width: 60, height: 20, fill: Self.light)
        // Dark text that runs into the frame's edge on both sides, as one component.
        canvas.fill(x: 0, y: 8, width: 60, height: 4, Self.dark)
        let contrast = try XCTUnwrap(canvas.contrast())
        XCTAssertEqual(contrast.keptPixels, 0)
        XCTAssertEqual(contrast.text, contrast.background)
        XCTAssertEqual(contrast.ratio, 1)
        XCTAssertEqual(contrast.framePixelsReachingMinimum, 240, "the old measure passed here")
        XCTAssertEqual(
            contrast.failure(minimum: 4.5, minimumPixels: 10, minimumShare: 0.5),
            "nothing in the frame is clear of its edge, so there is no text to measure")

        let empty = try XCTUnwrap(Canvas(width: 60, height: 20, fill: Self.light).contrast())
        XCTAssertEqual(
            empty.failure(minimum: 4.5, minimumPixels: 10, minimumShare: 0),
            "nothing in the frame is clear of its edge, so there is no text to measure")
    }

    /// A material's noise under 1.3:1 is background: it neither joins glyphs to the edge nor counts as content.
    func testNoiseUnderTheContentThresholdIsBackground() throws {
        var canvas = Canvas(width: 120, height: 42, fill: Self.light)
        // 1.1:1 against the background, in a band from edge to edge under the glyphs.
        canvas.fill(x: 0, y: 14, width: 120, height: 12, 0xf0efef)
        canvas.glyphs(12, x: 30, y: 16, Self.dark)
        let contrast = try XCTUnwrap(canvas.contrast())
        XCTAssertEqual(contrast.keptComponents, 12)
        XCTAssertEqual(contrast.droppedPixels, 0)
        XCTAssertNil(contrast.failure(minimum: 4.5, minimumPixels: 10, minimumShare: 0.5))
    }

    /// Diagonal neighbours are one component (8-connectivity): a diagonal line from the edge is dropped whole.
    func testComponentsAreEightConnected() throws {
        var canvas = Canvas(width: 40, height: 40, fill: Self.light)
        for step in 0..<20 {
            canvas.fill(x: step, y: step, width: 1, height: 1, Self.dark)
        }
        let contrast = try XCTUnwrap(canvas.contrast())
        XCTAssertEqual(contrast.droppedPixels, 20)
        XCTAssertEqual(contrast.keptPixels, 0)
    }

    /// Content at 1.35:1 is content: the threshold's upper side (pklnx/dokumentum-legacy#287, 2). Raised to 1.55 the glyphs are background.
    func testContentJustAboveTheThresholdIsKept() throws {
        var canvas = Canvas(width: 120, height: 42, fill: Self.light)
        canvas.glyphs(12, x: 30, y: 16, 0xdbdbdb)
        let contrast = try XCTUnwrap(canvas.contrast())
        XCTAssertEqual(
            TextContrast.ratio(TextContrast.luminance(0xdbdbdb), TextContrast.luminance(Self.light)), 1.35,
            accuracy: 0.02)
        XCTAssertEqual(contrast.keptComponents, 12)
        XCTAssertEqual(contrast.keptPixels, 12 * 24)
        XCTAssertEqual(contrast.text, 0xdbdbdb)
    }

    /// Half of the sized components reaching the minimum passes, one less fails (pklnx/dokumentum-legacy#287, 3): `>=` in the share.
    func testTheShareBoundaryIsInclusive() throws {
        var canvas = Canvas(width: 120, height: 42, fill: Self.light)
        canvas.glyphs(6, x: 4, y: 4, Self.dark)
        canvas.glyphs(6, x: 4, y: 24, Self.faint)
        let contrast = try XCTUnwrap(canvas.contrast())
        XCTAssertEqual(contrast.sizedComponents, 12)
        XCTAssertEqual(contrast.reachingComponents, 6)
        XCTAssertNil(contrast.failure(minimum: 4.5, minimumPixels: 10, minimumShare: 0.5))

        var fewer = Canvas(width: 120, height: 42, fill: Self.light)
        fewer.glyphs(5, x: 4, y: 4, Self.dark)
        fewer.glyphs(7, x: 4, y: 24, Self.faint)
        let below = try XCTUnwrap(fewer.contrast())
        XCTAssertEqual(below.reachingComponents, 5)
        XCTAssertEqual(
            below.failure(minimum: 4.5, minimumPixels: 10, minimumShare: 0.5),
            "only 5 of 12 components reach 4.5:1, a share of 0.5 needed")
    }

    /// With every kept component under 4 px the majority rule has no voter and passes; the ratio and the pixel
    /// count still apply (pklnx/dokumentum-legacy#287, 4).
    func testWithNoSizedComponentTheMajorityRulePassesVacuously() throws {
        var canvas = Canvas(width: 120, height: 42, fill: Self.light)
        for index in 0..<12 {
            canvas.fill(x: 10 + index * 4, y: 20, width: 1, height: 1, Self.dark)
        }
        let contrast = try XCTUnwrap(canvas.contrast())
        XCTAssertEqual(contrast.sizedComponents, 0)
        XCTAssertEqual(contrast.keptComponents, 12)
        XCTAssertNil(contrast.failure(minimum: 4.5, minimumPixels: 10, minimumShare: 0.5))
        // The ratio still applies.
        var faint = Canvas(width: 120, height: 42, fill: Self.light)
        for index in 0..<12 {
            faint.fill(x: 10 + index * 4, y: 20, width: 1, height: 1, Self.faint)
        }
        XCTAssertNotNil(try XCTUnwrap(faint.contrast()).failure(minimum: 4.5, minimumPixels: 10, minimumShare: 0.5))
    }

    /// The false pass of pklnx/dokumentum-legacy#287, 1: faint text joined to the frame's edge is dropped, and a dark inner icon passes the
    /// ratio, the count and the share (1 of 1). The dropped share flags it; a surround does not count.
    func testFaintTextJoinedToTheEdgeBesideADarkIconFailsOnTheDroppedShare() throws {
        var canvas = Canvas(width: 120, height: 42, fill: Self.light)
        canvas.fill(x: 8, y: 14, width: 12, height: 12, Self.dark)
        canvas.glyphs(12, x: 30, y: 16, Self.faint)
        // A line of the same faint colour from the glyphs to the right edge joins them into one dropped component.
        canvas.fill(x: 30, y: 24, width: 90, height: 1, Self.faint)
        let contrast = try XCTUnwrap(canvas.contrast())
        XCTAssertEqual(contrast.keptComponents, 1)
        XCTAssertEqual(contrast.sizedComponents, 1)
        XCTAssertEqual(contrast.reachingComponents, 1)
        XCTAssertNil(contrast.failure(minimum: 4.5, minimumPixels: 10, minimumShare: 0.5), "the old rules pass")
        XCTAssertGreaterThan(contrast.droppedSmallPixels, 0)
        XCTAssertGreaterThan(contrast.droppedShare, 0.5)
        XCTAssertNotNil(
            contrast.failure(minimum: 4.5, minimumPixels: 10, minimumShare: 0.5, maximumDroppedShare: 0.5))
    }

    /// The capsule's surround and the corner wedge are not text: they do not raise the dropped share much.
    func testASurroundAndAWedgeDoNotCountAsADroppedShare() throws {
        var capsule = Canvas(width: 100, height: 60, fill: 0x000000)
        capsule.fill(x: 10, y: 5, width: 80, height: 50, 0x8a3ffc)
        capsule.glyphs(8, x: 26, y: 26, 0xffffff)
        let capsuleContrast = try XCTUnwrap(capsule.contrast())
        XCTAssertEqual(capsuleContrast.droppedSmallPixels, 0, "the surround is bulk")
        XCTAssertEqual(capsuleContrast.droppedShare, 0)

        let wedge = try XCTUnwrap(footerWithCornerWedge().contrast())
        // The wedge is strong (5.4 to 12.8:1), so it is not faint text joined to the edge (pklnx/dokumentum-legacy#356).
        XCTAssertEqual(wedge.droppedPixels, 21)
        XCTAssertEqual(wedge.droppedStrongPixels, 21)
        XCTAssertEqual(wedge.droppedSmallPixels, 0)
        XCTAssertEqual(wedge.droppedShare, 0)
    }

    /// `assertTextContrast` passes its default to every call site that does not name a share: a pin, because the
    /// tests below hand 0.5 in explicitly (pklnx/dokumentum-legacy#287, review N4).
    func testTheDefaultMaximumDroppedShareIsAHalf() {
        XCTAssertEqual(TextContrast.defaultMaximumDroppedShare, 0.5)
        XCTAssertEqual(TextContrast.bulkFraction, 0.1)
    }

    /// A dropped share of exactly 0.5 passes, one pixel more fails: `>` in the share (pklnx/dokumentum-legacy#287, review N4).
    func testTheDroppedShareBoundaryIsInclusive() throws {
        // A dark 12 × 12 block clear of the edge (144 px kept) and a faint one of the same size on the right edge.
        func canvas(extraDroppedPixels: Int) -> Canvas {
            var canvas = Canvas(width: 120, height: 42, fill: Self.light)
            canvas.fill(x: 8, y: 14, width: 12, height: 12, Self.dark)
            canvas.fill(x: 108, y: 14, width: 12, height: 12, Self.faint)
            if extraDroppedPixels > 0 {
                canvas.fill(x: 107, y: 14, width: 1, height: extraDroppedPixels, Self.faint)
            }
            return canvas
        }
        let half = try XCTUnwrap(canvas(extraDroppedPixels: 0).contrast())
        XCTAssertEqual(half.keptPixels, 144)
        XCTAssertEqual(half.droppedSmallPixels, 144)
        XCTAssertEqual(half.droppedShare, 0.5)
        XCTAssertNil(
            half.failure(
                minimum: 4.5, minimumPixels: 10, minimumShare: 0.5,
                maximumDroppedShare: TextContrast.defaultMaximumDroppedShare))

        let over = try XCTUnwrap(canvas(extraDroppedPixels: 1).contrast())
        XCTAssertEqual(over.droppedSmallPixels, 145)
        XCTAssertGreaterThan(over.droppedShare, 0.5)
        XCTAssertNotNil(
            over.failure(
                minimum: 4.5, minimumPixels: 10, minimumShare: 0.5,
                maximumDroppedShare: TextContrast.defaultMaximumDroppedShare))
    }

    /// A dropped component of exactly a tenth of the frame still counts; one pixel more is bulk and never counts
    /// (pklnx/dokumentum-legacy#287, review N3 and N4).
    func testADroppedComponentOfExactlyATenthOfTheFrameCounts() throws {
        func canvas(extraPixel: Bool) -> Canvas {
            var canvas = Canvas(width: 100, height: 100, fill: Self.light)
            canvas.fill(x: 40, y: 60, width: 12, height: 12, Self.dark)
            // 50 × 20 = 1000 px, a tenth of 10 000, on the left edge.
            canvas.fill(x: 0, y: 10, width: 50, height: 20, Self.faint)
            if extraPixel {
                canvas.fill(x: 0, y: 30, width: 1, height: 1, Self.faint)
            }
            return canvas
        }
        XCTAssertEqual(TextContrast.bulkFraction * 10_000, 1000, "the frame's tenth is exact in a Double")
        let tenth = try XCTUnwrap(canvas(extraPixel: false).contrast())
        XCTAssertEqual(tenth.droppedPixels, 1000)
        XCTAssertEqual(tenth.droppedSmallPixels, 1000)
        XCTAssertNotNil(
            tenth.failure(
                minimum: 4.5, minimumPixels: 10, minimumShare: 0.5,
                maximumDroppedShare: TextContrast.defaultMaximumDroppedShare))

        let bulk = try XCTUnwrap(canvas(extraPixel: true).contrast())
        XCTAssertEqual(bulk.droppedPixels, 1001)
        XCTAssertEqual(bulk.droppedSmallPixels, 0, "a component over a tenth of the frame is bulk")
        XCTAssertEqual(bulk.droppedShare, 0)
        XCTAssertNil(
            bulk.failure(
                minimum: 4.5, minimumPixels: 10, minimumShare: 0.5,
                maximumDroppedShare: TextContrast.defaultMaximumDroppedShare))
    }

    /// An empty frame is never under the bar; a frame above its bottom edge is (pklnx/dokumentum-legacy#287, N2).
    func testAnEmptyFrameIsNotUnderTheNavigationBar() {
        typealias Accepted = UITestApp.AcceptedAuditIssue
        XCTAssertFalse(Accepted.isUnderBar(.zero, barBottom: 100))
        XCTAssertTrue(Accepted.isUnderBar(CGRect(x: 0, y: 40, width: 200, height: 30), barBottom: 100))
        let edge = 100 + Accepted.underBarMargin
        XCTAssertFalse(Accepted.isUnderBar(CGRect(x: 0, y: edge, width: 200, height: 30), barBottom: 100))
    }

    /// Where the English audit leaves the settings' "Reminders" footnote: its top 150.33 under a bar that ends at
    /// 132 (pklnx/dokumentum-legacy#287, B1: measured on iPhone 18 Pro, iOS 27.0). The margin is 24 pt and holds up to, not including, it.
    func testTheFootnoteWhereTheAuditLeavesItIsUnderTheBar() {
        typealias Accepted = UITestApp.AcceptedAuditIssue
        XCTAssertEqual(Accepted.underBarMargin, 24)
        let footnote = CGRect(x: 32, y: 150.33, width: 321.67, height: 103.33)
        XCTAssertTrue(Accepted.isUnderBar(footnote, barBottom: 132))
        let justInside = CGRect(x: 32, y: 132 + 23.9, width: 322, height: 103)
        XCTAssertTrue(Accepted.isUnderBar(justInside, barBottom: 132))
        let justOutside = CGRect(x: 32, y: 132 + 24, width: 322, height: 103)
        XCTAssertFalse(Accepted.isUnderBar(justOutside, barBottom: 132))
    }

    /// The condition of an accepted issue (#66): a set field must equal the run's, ignoring case; a nil field matches
    /// anything; a run whose value is unknown fails a set field.
    func testAConditionHoldsOnlyWhereItsSetFieldsAgree() {
        typealias Condition = UITestApp.AcceptedAuditIssue.Condition
        let both = Condition(contentSize: "AccessibilityXXXL", appearance: "dark")
        XCTAssertTrue(both.holds(contentSize: "AccessibilityXXXL", appearance: "dark"))
        XCTAssertTrue(both.holds(contentSize: "accessibilityxxxl", appearance: "DARK"), "case is ignored")
        XCTAssertFalse(both.holds(contentSize: nil, appearance: "dark"), "the default size")
        XCTAssertFalse(both.holds(contentSize: "XXXL", appearance: "dark"), "another size")
        XCTAssertFalse(both.holds(contentSize: "AccessibilityXXXL", appearance: "light"))
        XCTAssertFalse(both.holds(contentSize: "AccessibilityXXXL", appearance: nil), "an unknown appearance")
        XCTAssertFalse(both.holds(contentSize: nil, appearance: nil))
        let sizeOnly = Condition(contentSize: "AccessibilityXXXL", appearance: nil)
        XCTAssertTrue(sizeOnly.holds(contentSize: "AccessibilityXXXL", appearance: "light"))
        XCTAssertTrue(sizeOnly.holds(contentSize: "AccessibilityXXXL", appearance: nil))
        XCTAssertFalse(sizeOnly.holds(contentSize: nil, appearance: "dark"))
        XCTAssertTrue(Condition().holds(contentSize: nil, appearance: nil), "no field: any run")
    }

    #if os(iOS)
        /// The take-over notice's "Contrast failed" is accepted at AccessibilityXXXL in dark only (#66; maintainer, Q3:
        /// the `textClipped` entry on the same element stays as it is). Counter-proof: drop the size from the entry's
        /// condition, and the default-size and XXXL cases fail.
        @MainActor
        func testTheTakeOverNoticeContrastIsAcceptedAtAccessibilityXXXLInDarkOnly() throws {
            let notice = UITestApp.acceptedAuditIssues.filter { $0.identifier == "fallbackTakeover.notice" }
            let contrast = try XCTUnwrap(notice.first { $0.auditType == .contrast })
            XCTAssertTrue(contrast.isInForce(contentSize: "AccessibilityXXXL", appearance: "dark"))
            XCTAssertFalse(contrast.isInForce(contentSize: nil, appearance: "dark"), "the default size")
            XCTAssertFalse(contrast.isInForce(contentSize: "AccessibilityXXXL", appearance: "light"))
            XCTAssertFalse(contrast.isInForce(contentSize: "XXXL", appearance: "dark"))
            XCTAssertFalse(contrast.isInForce(contentSize: "AccessibilityXXXL", appearance: nil))
            // The other entry of the element has no condition and stays as it was.
            let clipped = try XCTUnwrap(notice.first { $0.auditType == .textClipped })
            XCTAssertNil(clipped.condition)
            XCTAssertTrue(clipped.isInForce(contentSize: nil, appearance: nil))
        }
    #endif

    /// The sheet's own bar, not the lowest bottom edge of all (pklnx/dokumentum-legacy#287, N1).
    @MainActor
    func testTheFrontBarIsTheSheetsOwn() {
        let library = (frame: CGRect(x: 0, y: 0, width: 400, height: 140), hittable: false)
        let sheet = (frame: CGRect(x: 0, y: 60, width: 400, height: 56), hittable: true)
        XCTAssertEqual(UITestApp.frontBarBottom([library, sheet]), 116, "the maximum of all would be 140")
        XCTAssertEqual(UITestApp.frontBarBottom([sheet, library]), 116)
        XCTAssertEqual(UITestApp.frontBarBottom([library]), 140, "none hittable: the lowest-starting of all")
        XCTAssertEqual(UITestApp.frontBarBottom([]), 0)
        // The lowest-starting bar's own bottom, not the largest bottom of the pool.
        let hiddenLibrary = (frame: library.frame, hittable: false)
        let hiddenSheet = (frame: sheet.frame, hittable: false)
        XCTAssertEqual(UITestApp.frontBarBottom([hiddenLibrary, hiddenSheet]), 116, "none hittable")
        let otherLibrary = (frame: library.frame, hittable: true)
        XCTAssertEqual(UITestApp.frontBarBottom([otherLibrary, sheet]), 116, "both hittable")
        let covered = (frame: CGRect(x: 0, y: 80, width: 400, height: 56), hittable: false)
        XCTAssertEqual(UITestApp.frontBarBottom([sheet, covered]), 116, "a hittable bar wins over a lower covered one")
        XCTAssertEqual(UITestApp.frontBarBottom([(frame: .zero, hittable: true)]), 0, "an empty frame is no bar")
    }

    /// The scope of `auditAccessibility(scope:)` (pklnx/dokumentum-legacy#280): an issue on another section's element of the app does not
    /// fail the export's audit, which at the end of the iPhone's settings also reports the "Reminders" rows. The
    /// audit's own runs could not show it (with the filter off, two runs still passed: the issues are not reported
    /// in every run), so the filter is pinned here. Counter-proof: make `auditCoverage` ignore `scope` → the
    /// "Reminders" and the import's identifiers are `counted`.
    @MainActor
    func testTheAuditScopeKeepsOtherSectionsOut() {
        let scope = ["archiveExport."]
        func coverage(_ identifier: String, _ scope: [String]?) -> UITestApp.AuditCoverage {
            UITestApp.auditCoverage(ofIdentifier: identifier, scope: scope)
        }
        XCTAssertEqual(coverage("archiveExport.start", scope), .counted)
        XCTAssertEqual(coverage("archiveExport.withoutPDF.5EED", scope), .counted)
        XCTAssertEqual(coverage("settings.reminders.footnote", scope), .outOfScope)
        XCTAssertEqual(coverage("archiveImport.start", scope), .outOfScope, "the import is not the export")
        XCTAssertEqual(coverage("documentList", scope), .outOfScope)
        // Not the app's: listed, whatever the scope.
        XCTAssertEqual(coverage("", scope), .notTheApps)
        XCTAssertEqual(coverage("Reminders", scope), .notTheApps)
        XCTAssertEqual(coverage("archiveExport", scope), .notTheApps, "no prefix without its dot")
        // Without a scope every one of the app's counts, as in the audits of the other tests.
        XCTAssertEqual(coverage("settings.reminders.footnote", nil), .counted)
        XCTAssertEqual(coverage("archiveImport.start", nil), .counted)
        XCTAssertEqual(coverage("", nil), .notTheApps)
        // Several prefixes: an identifier under any of them is in scope (`settingsAuditScope`).
        XCTAssertEqual(coverage("matching.save", ["settings", "matching."]), .counted)
        XCTAssertEqual(coverage("archiveExport.start", ["settings", "matching."]), .outOfScope)
    }

    @MainActor
    func testTheContentSizeNameMapsToItsCategory() {
        XCTAssertEqual(UITestApp.contentSizeCategory(named: "XXXL"), "UICTContentSizeCategoryXXXL")
        XCTAssertEqual(
            UITestApp.contentSizeCategory(named: "AccessibilityXXXL"), "UICTContentSizeCategoryAccessibilityXXXL")
        XCTAssertNil(UITestApp.contentSizeCategory(named: nil))
        XCTAssertNil(UITestApp.contentSizeCategory(named: ""))
        XCTAssertNil(UITestApp.contentSizeCategory(named: "Huge"))
    }

    /// The PNG path decodes to the same pixels as the bitmap it was written from.
    func testAPNGMeasuresAsItsPixels() throws {
        let canvas = footerWithCornerWedge()
        let fromPixels = try XCTUnwrap(canvas.contrast())
        let fromPNG = try XCTUnwrap(TextContrast(png: try XCTUnwrap(canvas.png()), minimum: 4.5))
        XCTAssertEqual(fromPNG.background, fromPixels.background)
        XCTAssertEqual(fromPNG.text, fromPixels.text)
        XCTAssertEqual(fromPNG.ratio, fromPixels.ratio)
        XCTAssertEqual(fromPNG.keptPixels, fromPixels.keptPixels)
        XCTAssertEqual(fromPNG.droppedPixels, fromPixels.droppedPixels)
        XCTAssertEqual(fromPNG.framePixelsReachingMinimum, fromPixels.framePixelsReachingMinimum)
    }

    // MARK: Strong dropped text and the band (pklnx/dokumentum-legacy#356)

    /// The failure `assertTextContrast` reports with the default share.
    private func failure(_ contrast: TextContrast) -> String? {
        contrast.failure(
            minimum: 4.5, minimumPixels: 10, minimumShare: 0.5,
            maximumDroppedShare: TextContrast.defaultMaximumDroppedShare)
    }

    /// 6 strong glyphs clear of the edge: 144 kept pixels that pass the ratio, the count and the majority.
    private func keptGlyphs(on canvas: inout Canvas, _ colour: UInt32) {
        canvas.glyphs(6, x: 60, y: 16, colour)
    }

    /// A tight frame as tall as its text: the first glyphs sit on the left and top edge and the halos join them
    /// into one dropped group, as the two-window note's in dark (`archiveExport.running`).
    private func tightFrame(background: UInt32, text: UInt32) -> Canvas {
        var canvas = Canvas(width: 120, height: 42, fill: background)
        keptGlyphs(on: &canvas, text)
        canvas.glyphs(8, x: 0, y: 0, text)
        canvas.fill(x: 0, y: 4, width: 48, height: 1, text)
        return canvas
    }

    /// (a) Strong text joined to the edge is not faint: the group is dropped but does not count, in light on dark
    /// and dark on light. Before pklnx/dokumentum-legacy#356 its share was above 0.5 and failed.
    func testStrongGlyphsOnTheLeftAndTopEdgeHaveNoDroppedShare() throws {
        for (background, text) in [(Self.dark, Self.light), (Self.light, Self.dark)] {
            let contrast = try XCTUnwrap(tightFrame(background: background, text: text).contrast())
            XCTAssertEqual(contrast.keptPixels, 144)
            XCTAssertGreaterThan(contrast.droppedStrongPixels, 144, "the group is dropped")
            XCTAssertEqual(contrast.droppedSmallPixels, 0)
            XCTAssertEqual(contrast.droppedShare, 0)
            let dropped = Double(contrast.droppedStrongPixels)
            let before = dropped / (dropped + Double(contrast.keptPixels))
            XCTAssertGreaterThan(before, 0.5, "counted as faint, the share is above 0.5: \(before)")
            XCTAssertNil(failure(contrast))
        }
    }

    /// (b) The floor: 20 columns of 1 × 9 px on the top edge are 180 faint-sized components and fail the share;
    /// the same columns of 10 px are strong and do not count.
    func testADroppedComponentOfTenStrongPixelsIsExemptAndOneOfNineIsNot() throws {
        func canvas(columnHeight: Int) -> Canvas {
            var canvas = Canvas(width: 120, height: 42, fill: Self.light)
            keptGlyphs(on: &canvas, Self.dark)
            for index in 0..<20 {
                canvas.fill(x: index * 2, y: 0, width: 1, height: columnHeight, Self.dark)
            }
            return canvas
        }
        XCTAssertEqual(TextContrast.strongComponentPixels, 10)
        let nine = try XCTUnwrap(canvas(columnHeight: 9).contrast())
        XCTAssertEqual(nine.droppedSmallPixels, 180)
        XCTAssertEqual(nine.droppedStrongPixels, 0)
        XCTAssertGreaterThan(nine.droppedShare, 0.5)
        let nineFailure = try XCTUnwrap(failure(nine))
        XCTAssertTrue(nineFailure.contains("dropped share"), nineFailure)

        let ten = try XCTUnwrap(canvas(columnHeight: 10).contrast())
        XCTAssertEqual(ten.droppedSmallPixels, 0)
        XCTAssertEqual(ten.droppedStrongPixels, 200)
        XCTAssertNil(failure(ten))
    }

    /// (c) The documented blind spot: a dropped component that mixes 200 faint pixels with 10 strong ones counts as
    /// strong, and passes. Judged per pixel, the 200 faint ones would be a share above 0.5.
    func testADroppedComponentThatMixesFaintAndStrongPixelsCountsAsStrong() throws {
        var canvas = Canvas(width: 120, height: 42, fill: Self.light)
        keptGlyphs(on: &canvas, Self.dark)
        canvas.fill(x: 0, y: 0, width: 1, height: 10, Self.dark)
        canvas.fill(x: 1, y: 0, width: 100, height: 2, Self.faint)
        let contrast = try XCTUnwrap(canvas.contrast())
        XCTAssertEqual(contrast.droppedPixels, 210)
        XCTAssertEqual(contrast.droppedStrongPixels, 210)
        XCTAssertEqual(contrast.droppedSmallPixels, 0)
        XCTAssertNil(failure(contrast))
        XCTAssertGreaterThan(200.0 / (200 + Double(contrast.keptPixels)), 0.5, "per pixel it would fail")
    }

    /// A progress frame as the Mac shows it: 480 × 35, the label dark glyphs in rows 2 to 14, the empty gap, and the
    /// bar's fill from the left edge in rows 21 to 28, at 4.0:1 (never 4.5:1).
    private func labelAboveBar() -> Canvas {
        var canvas = Canvas(width: 480, height: 35, fill: Self.light)
        canvas.glyphs(12, x: 30, y: 2, Self.dark, height: 13)
        canvas.fill(x: 0, y: 21, width: 100, height: 8, Self.faint)
        return canvas
    }

    /// (d) The bar is faint and drops the share whatever change 1 does: only the cut removes it. A band of 17 rows
    /// lies in the gap (valid: 14 to 19 rows).
    func testALabelAboveABarFailsWholeAndPassesWithTheBarCut() throws {
        let whole = try XCTUnwrap(labelAboveBar().contrast())
        XCTAssertEqual(whole.droppedSmallPixels, 800)
        XCTAssertEqual(whole.keptPixels, 12 * 39)
        let wholeFailure = try XCTUnwrap(failure(whole))
        XCTAssertTrue(wholeFailure.contains("dropped share"), wholeFailure)

        let cut = try XCTUnwrap(labelAboveBar().contrast(excludingBottomRows: 17))
        XCTAssertEqual(cut.cutRows, 17)
        XCTAssertEqual(cut.droppedPixels, 0)
        XCTAssertEqual(cut.droppedShare, 0)
        XCTAssertEqual(cut.lastRowContentPixels, 0)
        XCTAssertNil(failure(cut))
        for rows in 14...19 {
            XCTAssertNil(failure(try XCTUnwrap(labelAboveBar().contrast(excludingBottomRows: rows))), "\(rows)")
        }
    }

    /// (e) A bar above its label, with the band: the bar stays measured and the share still fails, with the share's
    /// message, not the guard's. The band of 8 rows cuts the empty foot (27 rows are kept; the label ends at row 24).
    func testALabelBelowABarStillFailsOnTheDroppedShareWithTheBand() throws {
        func canvas() -> Canvas {
            var canvas = Canvas(width: 480, height: 35, fill: Self.light)
            canvas.fill(x: 0, y: 2, width: 100, height: 4, Self.faint)
            canvas.glyphs(8, x: 30, y: 14, Self.dark, height: 11)
            return canvas
        }
        let contrast = try XCTUnwrap(canvas().contrast(excludingBottomRows: 8))
        XCTAssertEqual(contrast.lastRowContentPixels, 0, "the guard stays clean")
        XCTAssertEqual(contrast.droppedSmallPixels, 400)
        XCTAssertEqual(contrast.keptPixels, 8 * 33)
        let message = try XCTUnwrap(failure(contrast))
        XCTAssertTrue(message.contains("dropped share"), message)
        XCTAssertFalse(message.contains("last row"), message)
    }

    /// (f) A 2× screenshot of a 1× frame, with the band in points: the same result as at 1×. A band as tall as the
    /// frame or taller is refused, not a crash.
    func testTheBandScalesWithTheScreenshotAndATallBandIsRefused() throws {
        let canvas = labelAboveBar()
        let one = try XCTUnwrap(
            TextContrast(png: try XCTUnwrap(canvas.png()), minimum: 4.5, excludingBottom: 17, frameWidth: 480))
        let two = try XCTUnwrap(
            TextContrast(
                png: try XCTUnwrap(canvas.doubled().png()), minimum: 4.5, excludingBottom: 17, frameWidth: 480))
        XCTAssertEqual(one.cutRows, 17)
        XCTAssertEqual(two.cutRows, 34)
        XCTAssertEqual(two.ratio, one.ratio)
        XCTAssertEqual(two.droppedShare, one.droppedShare)
        XCTAssertEqual(two.keptPixels, one.keptPixels * 4)
        XCTAssertNil(failure(one))
        XCTAssertNil(failure(two))
        XCTAssertEqual(TextContrast.rowsCut(points: 17, pngWidth: 960, frameWidth: 480), 34)
        XCTAssertEqual(TextContrast.rowsCut(points: 8.4, pngWidth: 480, frameWidth: 480), 8)
        XCTAssertNil(TextContrast.rowsCut(points: 17, pngWidth: 960, frameWidth: 0))

        XCTAssertNil(canvas.contrast(excludingBottomRows: 35), "as tall as the frame")
        XCTAssertNil(canvas.contrast(excludingBottomRows: 100), "taller than the frame")
        XCTAssertNil(canvas.contrast(excludingBottomRows: -1))
        XCTAssertNotNil(canvas.contrast(excludingBottomRows: 34), "one row left")
        XCTAssertNil(
            TextContrast(png: try XCTUnwrap(canvas.png()), minimum: 4.5, excludingBottom: 35, frameWidth: 480))
        XCTAssertNil(
            TextContrast(png: try XCTUnwrap(canvas.png()), minimum: 4.5, excludingBottom: 17, frameWidth: 0),
            "a cut needs the frame's width")
    }

    /// (g) The guard: a band that slices the label, or leaves the bar's top row, fails with its message. Without
    /// the guard the sliced strong glyphs are dropped, exempt, and the frame passes silently.
    func testABandThatSlicesTheLabelFailsOnTheGuard() throws {
        func canvas() -> Canvas {
            var canvas = Canvas(width: 480, height: 35, fill: Self.light)
            canvas.glyphs(8, x: 30, y: 2, Self.dark, height: 8)
            canvas.glyphs(8, x: 100, y: 16, Self.dark, height: 8)
            return canvas
        }
        let sliced = try XCTUnwrap(canvas().contrast(excludingBottomRows: 14))
        XCTAssertEqual(sliced.droppedStrongPixels, 8 * 15, "the lower glyphs are cut to rows 16 to 20, 5 px tall")
        XCTAssertEqual(sliced.droppedSmallPixels, 0)
        XCTAssertGreaterThan(sliced.lastRowContentPixels, 0)
        let message = try XCTUnwrap(failure(sliced))
        XCTAssertTrue(message.contains("last row"), message)

        // The bar's top row left in: the band of 12 rows of the real frame.
        let barLeft = try XCTUnwrap(labelAboveBar().contrast(excludingBottomRows: 12))
        XCTAssertGreaterThan(barLeft.lastRowContentPixels, 0)
        XCTAssertNotNil(failure(barLeft))

        // A clean cut passes.
        let clean = try XCTUnwrap(canvas().contrast(excludingBottomRows: 20))
        XCTAssertEqual(clean.lastRowContentPixels, 0)
        XCTAssertNil(failure(clean))
    }

    /// The guard trips on a sliver, not only on a whole glyph: a descender cut to its top rows leaves 1 to 3 content
    /// px in the last row, and that is enough. Here the sliver is a column 1 to 3 px wide, not rows, and it runs on
    /// into the band. The kept text is clean, so only the guard can fail the frame.
    func testTheGuardTripsOnAOneToThreePixelSliver() throws {
        for sliver in 1...3 {
            var canvas = Canvas(width: 480, height: 35, fill: Self.light)
            canvas.glyphs(8, x: 30, y: 4, Self.dark, height: 8)
            canvas.fill(x: 200, y: 20, width: sliver, height: 8, Self.dark)
            let contrast = try XCTUnwrap(canvas.contrast(excludingBottomRows: 14))
            XCTAssertEqual(contrast.lastRowContentPixels, sliver, "\(sliver)")
            let message = try XCTUnwrap(failure(contrast), "\(sliver)")
            XCTAssertTrue(message.contains("last row"), message)
        }
    }

    /// The guard reads the last row kept, not the band's first row. A real descender ends in the last row kept, with
    /// nothing below it: here the sliver is rows 18 to 20 of a cut of 14 (rows 0 to 20 kept, the band is 21 to 34),
    /// a column 1 to 3 px wide. A guard that reads the band's first row sees nothing and passes it.
    func testTheGuardReadsTheLastRowKeptWhenTheSliverEndsThere() throws {
        for sliver in 1...3 {
            var canvas = Canvas(width: 480, height: 35, fill: Self.light)
            canvas.glyphs(8, x: 30, y: 4, Self.dark, height: 8)
            canvas.fill(x: 200, y: 18, width: sliver, height: 3, Self.dark)
            let contrast = try XCTUnwrap(canvas.contrast(excludingBottomRows: 14))
            XCTAssertEqual(contrast.lastRowContentPixels, sliver, "\(sliver)")
            let message = try XCTUnwrap(failure(contrast), "\(sliver)")
            XCTAssertTrue(message.contains("last row"), message)
        }
    }

    /// The guard runs only when the band is above 0: a frame as tall as its text has content in its last row, as the
    /// two-window note does (`archiveExport.running`: 5 content pixels in its last row).
    func testWithoutABandTheLastRowMayHoldContent() throws {
        var canvas = Canvas(width: 120, height: 12, fill: Self.light)
        canvas.glyphs(12, x: 20, y: 2, Self.dark)
        canvas.glyphs(4, x: 94, y: 4, Self.dark)
        let contrast = try XCTUnwrap(canvas.contrast())
        XCTAssertEqual(contrast.lastRowContentPixels, 4 * 3)
        XCTAssertEqual(contrast.cutRows, 0)
        XCTAssertEqual(contrast.droppedStrongPixels, 4 * 24)
        XCTAssertNil(failure(contrast))
    }

    // MARK: A row's separator and the band (#65)

    /// The invoice row in dark at 3x, scaled down to a few glyphs: white text on `#2c2c2e` with the row separator,
    /// 3 px of `#404043` that run from x 32 to the right edge, in the three last rows.
    private func rowWithSeparator() -> Canvas {
        var canvas = Canvas(width: 370, height: 52, fill: 0x2c2c2e)
        canvas.glyphs(12, x: 40, y: 10, 0xffffff, height: 14)
        canvas.fill(x: 32, y: 49, width: 338, height: 3, 0x404043)
        return canvas
    }

    func testARowSeparatorAtTheFootFailsWholeAndPassesWithTheBandCut() throws {
        let whole = try XCTUnwrap(rowWithSeparator().contrast())
        let wholeFailure = try XCTUnwrap(failure(whole))
        XCTAssertTrue(wholeFailure.contains("dropped share"), wholeFailure)

        // The band of the call site, 2 pt, is 6 rows at 3x.
        let cut = try XCTUnwrap(rowWithSeparator().contrast(excludingBottomRows: 6))
        XCTAssertEqual(cut.droppedPixels, 0)
        XCTAssertEqual(cut.lastRowContentPixels, 0)
        XCTAssertNil(failure(cut))
        XCTAssertEqual(TextContrast.rowsCut(points: 2, pngWidth: 1110, frameWidth: 370), 6)
    }

    func testABandOfOneRowLeavesTheSeparatorAndFailsOnTheGuard() throws {
        let cut = try XCTUnwrap(rowWithSeparator().contrast(excludingBottomRows: 1))
        XCTAssertGreaterThan(cut.lastRowContentPixels, 0)
        let message = try XCTUnwrap(failure(cut))
        XCTAssertTrue(message.contains("last row"), message)
    }

    // MARK: The window in view (#65)

    /// A synthetic primary screen, not a measured one: 1920x1080, a menu bar of 33 pt and a Dock of 90 pt, in AppKit's
    /// bottom-left coordinates. (The visible frame measured on the Mac mini starts at y=30; only the arithmetic matters
    /// here.)
    private static let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    private static let visible = CGRect(x: 0, y: 90, width: 1920, height: 957)

    func testAWindowFrameInTheBottomLeftConvertsToTheTopLeft() {
        let window = CGRect(x: 478, y: 90, width: 1100, height: 960)
        XCTAssertEqual(
            ScreenFrames.topLeft(window, screenHeight: 1080), CGRect(x: 478, y: 30, width: 1100, height: 960))
        XCTAssertEqual(
            ScreenFrames.topLeft(Self.visible, screenHeight: 1080), CGRect(x: 0, y: 33, width: 1920, height: 957))
    }

    func testTheWindowFrameValueSitsUnderTheMenuBarAndCentred() {
        XCTAssertEqual(
            ScreenFrames.windowFrameValue(visibleFrame: Self.visible, screenFrame: Self.screen),
            "410 327 1100 720 0 0 1920 1080")
        // A visible frame that does not start at 0, 0 (a second origin) keeps the offsets.
        XCTAssertEqual(
            ScreenFrames.windowFrameValue(
                visibleFrame: CGRect(x: 100, y: 50, width: 1400, height: 800),
                screenFrame: CGRect(x: 100, y: 0, width: 1400, height: 880)),
            "250 130 1100 720 100 0 1400 880")
        // A visible frame smaller than the window cuts the window to it.
        XCTAssertEqual(
            ScreenFrames.windowFrameValue(
                visibleFrame: CGRect(x: 0, y: 0, width: 800, height: 600),
                screenFrame: CGRect(x: 0, y: 0, width: 800, height: 624)),
            "0 0 800 600 0 0 800 624")
    }

    /// The window at its default size grows downward to its minimum height of about 917 and still ends above the
    /// Dock.
    func testTheFixedWindowEndsAboveTheDockAtTheMinimumHeight() throws {
        let value = ScreenFrames.windowFrameValue(visibleFrame: Self.visible, screenFrame: Self.screen)
        let numbers = value.split(separator: " ").compactMap { Double($0) }
        XCTAssertEqual(numbers.count, 8)
        let window = CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
        let top = ScreenFrames.topLeft(window, screenHeight: 1080)
        let grown = CGRect(x: top.minX, y: top.minY, width: 1100, height: 917)
        XCTAssertTrue(ScreenFrames.lies(grown, inside: ScreenFrames.topLeft(Self.visible, screenHeight: 1080)))
    }

    func testAnElementInsideTheVisibleFrameLiesInIt() {
        let visible = ScreenFrames.topLeft(Self.visible, screenHeight: 1080)
        XCTAssertTrue(ScreenFrames.lies(CGRect(x: 900, y: 900, width: 100, height: 24), inside: visible))
        XCTAssertTrue(ScreenFrames.lies(visible, inside: visible), "the frame itself")
    }

    /// As measured: the undo notice at y 1033 to 1057 under a visible frame that ends at 990, and the saved frame's
    /// window that ends at 1067.
    func testAnElementUnderTheDockOrOffTheScreenDoesNotLieInTheVisibleFrame() {
        let visible = ScreenFrames.topLeft(Self.visible, screenHeight: 1080)
        XCTAssertEqual(visible.maxY, 990)
        XCTAssertFalse(ScreenFrames.lies(CGRect(x: 900, y: 1033, width: 100, height: 24), inside: visible))
        XCTAssertFalse(ScreenFrames.lies(CGRect(x: 900, y: 980, width: 100, height: 24), inside: visible), "half under")
        XCTAssertFalse(ScreenFrames.lies(CGRect(x: 900, y: 20, width: 100, height: 24), inside: visible), "menu bar")
        XCTAssertFalse(ScreenFrames.lies(CGRect(x: 1850, y: 500, width: 100, height: 24), inside: visible), "right")
        XCTAssertFalse(ScreenFrames.lies(.zero, inside: visible), "an empty frame")
        XCTAssertFalse(ScreenFrames.lies(CGRect(x: 900, y: 900, width: 0, height: 24), inside: visible), "no width")
    }

    // MARK: The date picker's measurements (#67)

    /// A date picker's popover button 120 pt wide: white title on the left, the tinted chevron in its last 17 pt, on
    /// the glass. As a 3x screenshot of 360 columns the strip is 51 columns wide.
    private func datePickerButton(chevron: UInt32 = 0xd4d2f9, scale: Int = 1) -> Canvas {
        var canvas = Canvas(width: 120, height: 36, fill: 0x424245)
        canvas.glyphs(14, x: 8, y: 12, 0xffffff, height: 12)  // the month title, white
        canvas.fill(x: 107, y: 14, width: 2, height: 8, chevron)  // the chevron, 8 px high
        canvas.fill(x: 109, y: 16, width: 2, height: 4, chevron)
        return scale == 1 ? canvas : canvas.doubled()
    }

    private func width(of png: Data) throws -> Int {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil)).width
    }

    /// The strip keeps the trailing points, scaled by the screenshot's width over the frame's.
    func testTheTrailingStripKeepsTheLastPointsAtTheScreenshotsScale() throws {
        let button = datePickerButton()
        let one = try XCTUnwrap(
            TextContrast.trailingStrip(png: try XCTUnwrap(button.png()), points: 17, frameWidth: 120))
        XCTAssertEqual(try width(of: one), 17)
        let two = try XCTUnwrap(
            TextContrast.trailingStrip(
                png: try XCTUnwrap(datePickerButton(scale: 2).png()), points: 17, frameWidth: 120))
        XCTAssertEqual(try width(of: two), 34)
        // The strip holds the chevron and no title: the farthest pixel is the tint, not white.
        let measured = try XCTUnwrap(TextContrast(png: one, minimum: 4.5))
        XCTAssertEqual(measured.text, 0xd4d2f9)
        XCTAssertEqual(measured.background, 0x424245)
        XCTAssertNil(measured.failure(minimum: 4.5, minimumPixels: 10, minimumShare: 0.5))
        XCTAssertTrue(TextContrast.isClose(measured.text, to: 0xd4d2f9))
        // Not narrower than the screenshot, empty, or without a width: nothing.
        XCTAssertNil(TextContrast.trailingStrip(png: try XCTUnwrap(button.png()), points: 120, frameWidth: 120))
        XCTAssertNil(TextContrast.trailingStrip(png: try XCTUnwrap(button.png()), points: 0, frameWidth: 120))
        XCTAssertNil(TextContrast.trailingStrip(png: try XCTUnwrap(button.png()), points: 17, frameWidth: 0))
        XCTAssertNil(TextContrast.trailingStrip(png: Data("no png".utf8), points: 17, frameWidth: 120))
    }

    /// Counter-proof of the pin on the crop (DN2 of #45): a strip that reaches the white month title measures white as
    /// the text, which is not close to the tint, so the pin fails; the same strip still reaches 4.5:1.
    func testAStripThatReachesTheWhiteTitleFailsThePinOnTheTint() throws {
        let png = try XCTUnwrap(datePickerButton().png())
        let wide = try XCTUnwrap(TextContrast.trailingStrip(png: png, points: 90, frameWidth: 120))
        let measured = try XCTUnwrap(TextContrast(png: wide, minimum: 4.5))
        XCTAssertEqual(measured.text, 0xffffff)
        XCTAssertNil(measured.failure(minimum: 4.5, minimumPixels: 10, minimumShare: 0.5), "the ratio alone passes")
        XCTAssertFalse(TextContrast.isClose(measured.text, to: 0xd4d2f9), "the pin catches it")
    }

    /// Counter-proof of the chevron's ratio: the brand tint in dark is 3.64:1 on the glass.
    func testTheChevronInTheBrandTintFailsTheRatio() throws {
        let png = try XCTUnwrap(datePickerButton(chevron: 0x9791f1).png())
        let strip = try XCTUnwrap(TextContrast.trailingStrip(png: png, points: 17, frameWidth: 120))
        let measured = try XCTUnwrap(TextContrast(png: strip, minimum: 4.5))
        XCTAssertEqual(measured.ratio, 3.64, accuracy: 0.01)
        XCTAssertEqual(
            measured.failure(minimum: 4.5, minimumPixels: 10, minimumShare: 0.5), "only 0 px reach 4.5:1, 10 needed")
    }

    /// The measure-only call for today's number (D1 of #45) judges no ratio, but it still fails on an empty
    /// measurement: a frame that holds only the disc, nothing clear of the edge, or a stray pixel. A real glyph passes.
    func testTheGuardOfAMeasurementWithoutARatioFailsOnAnEmptyFrame() throws {
        let disc: UInt32 = 0x585865
        // The number: glyph-like bars in the tint on the disc, clear of the edge.
        var number = Canvas(width: 44, height: 44, fill: disc)
        number.glyphs(3, x: 14, y: 14, 0xd4d2f9, height: 16)
        XCTAssertNil(try XCTUnwrap(number.contrast()).guardFailure(minimumPixels: 10))
        // A faint ratio does not fail the guard (the ratio is not gated): the same number in a colour near the disc.
        var faint = Canvas(width: 44, height: 44, fill: disc)
        faint.glyphs(3, x: 14, y: 14, 0x7a7a8a, height: 16)
        XCTAssertNil(try XCTUnwrap(faint.contrast()).guardFailure(minimumPixels: 10))
        // Only the disc: one colour, nothing to measure.
        let onlyDisc = try XCTUnwrap(Canvas(width: 44, height: 44, fill: disc).contrast())
        XCTAssertEqual(
            onlyDisc.guardFailure(minimumPixels: 10),
            "nothing in the frame is clear of its edge, so there is no text to measure")
        // The disc's rim and the glass around it: content joined to the edge, nothing clear of it.
        var rim = Canvas(width: 44, height: 44, fill: 0x424245)
        rim.fill(x: 0, y: 14, width: 44, height: 16, 0x6a6a80)
        XCTAssertEqual(
            try XCTUnwrap(rim.contrast()).guardFailure(minimumPixels: 10),
            "nothing in the frame is clear of its edge, so there is no text to measure")
        // A stray pixel or two.
        var stray = Canvas(width: 44, height: 44, fill: disc)
        stray.fill(x: 20, y: 20, width: 2, height: 2, 0xd4d2f9)
        XCTAssertEqual(try XCTUnwrap(stray.contrast()).guardFailure(minimumPixels: 10), "only 4 kept px, 10 needed")
    }
}
