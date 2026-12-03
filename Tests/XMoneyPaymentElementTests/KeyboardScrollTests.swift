import UIKit
import XCTest
@testable import XMoneyPaymentElement

final class KeyboardScrollTests: XCTestCase {
    func testOffsetMovesAFieldThatSitsUnderTheKeyboard() {
        let target = KeyboardScroll.targetOffset(
            fieldRect: CGRect(x: 16, y: 700, width: 300, height: 44),
            bounds: CGRect(x: 0, y: 0, width: 390, height: 800),
            contentSize: CGSize(width: 390, height: 1600),
            contentOffset: .zero,
            keyboardFrame: CGRect(x: 0, y: 500, width: 390, height: 300)
        )
        XCTAssertEqual(target, CGPoint(x: 0, y: 268))
    }

    func testOffsetLeavesAnAlreadyVisibleFieldAlone() {
        let target = KeyboardScroll.targetOffset(
            fieldRect: CGRect(x: 16, y: 100, width: 300, height: 44),
            bounds: CGRect(x: 0, y: 0, width: 390, height: 800),
            contentSize: CGSize(width: 390, height: 1600),
            contentOffset: .zero,
            keyboardFrame: CGRect(x: 0, y: 700, width: 390, height: 300)
        )
        XCTAssertNil(target)
    }

    func testOffsetClampsToTheContent() {
        let target = KeyboardScroll.targetOffset(
            fieldRect: CGRect(x: 16, y: 700, width: 300, height: 44),
            bounds: CGRect(x: 0, y: 0, width: 390, height: 800),
            contentSize: CGSize(width: 390, height: 800),
            contentOffset: .zero,
            keyboardFrame: CGRect(x: 0, y: 500, width: 390, height: 300)
        )
        XCTAssertNil(target)
    }

    func testOffsetRevealsARowBelowTheVisibleBottom() {
        let target = KeyboardScroll.targetOffset(
            fieldRect: CGRect(x: 16, y: 900, width: 300, height: 64),
            bounds: CGRect(x: 0, y: 0, width: 390, height: 700),
            contentSize: CGSize(width: 390, height: 1600),
            contentOffset: .zero,
            keyboardFrame: CGRect(x: 0, y: 700, width: 390, height: 0),
            padding: 16
        )
        XCTAssertEqual(target, CGPoint(x: 0, y: 280))
    }

    func testOffsetRevealsAFieldAboveTheVisibleTop() {
        let target = KeyboardScroll.targetOffset(
            fieldRect: CGRect(x: 16, y: 180, width: 300, height: 44),
            bounds: CGRect(x: 0, y: 200, width: 390, height: 400),
            contentSize: CGSize(width: 390, height: 2000),
            contentOffset: CGPoint(x: 0, y: 200),
            keyboardFrame: CGRect(x: 0, y: 600, width: 390, height: 200)
        )
        XCTAssertEqual(target, CGPoint(x: 0, y: 156))
    }

    func testOffsetClampsUsingTheAdjustedContentInset() {
        // Content 1000 tall in an 800 viewport with a 34 pt bottom inset: the last reachable offset is 234.
        let target = KeyboardScroll.targetOffset(
            fieldRect: CGRect(x: 16, y: 950, width: 300, height: 44),
            bounds: CGRect(x: 0, y: 0, width: 390, height: 800),
            contentSize: CGSize(width: 390, height: 1000),
            contentOffset: .zero,
            keyboardFrame: CGRect(x: 0, y: 500, width: 390, height: 300),
            contentInset: UIEdgeInsets(top: 0, left: 0, bottom: 34, right: 0)
        )
        XCTAssertEqual(target, CGPoint(x: 0, y: 234))
    }

    func testOffsetMayScrollBackUnderATopInset() {
        let target = KeyboardScroll.targetOffset(
            fieldRect: CGRect(x: 16, y: -60, width: 300, height: 44),
            bounds: CGRect(x: 0, y: -50, width: 390, height: 800),
            contentSize: CGSize(width: 390, height: 1600),
            contentOffset: CGPoint(x: 0, y: -50),
            keyboardFrame: CGRect(x: 0, y: 900, width: 390, height: 0),
            contentInset: UIEdgeInsets(top: 50, left: 0, bottom: 0, right: 0)
        )
        XCTAssertNil(target)
    }
}
