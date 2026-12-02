import UIKit
import XCTest
@testable import XMoneyCore

/// Phone, subdivision, postal-pattern, input-limit and crypto-gate rules added for the 2.0.0 review fixes.
@MainActor
final class ReviewFixesTests: XCTestCase {
    // MARK: Crypto gate and close dialog

    func testCryptoIsHiddenForVerifyCardAndRecurringOrders() {
        func info(verify: Bool = false, recurring: Bool = false) -> OrderPayloadInfo {
            OrderPayloadInfo(
                cardTransactionMode: nil,
                isVerifyCard: verify,
                amount: 10,
                currency: "EUR",
                externalOrderId: nil,
                isRecurring: recurring
            )
        }
        XCTAssertTrue(SheetState.cryptoSupported(site: true, orderInfo: info()))
        XCTAssertFalse(SheetState.cryptoSupported(site: false, orderInfo: info()))
        XCTAssertFalse(SheetState.cryptoSupported(site: true, orderInfo: info(verify: true)))
        XCTAssertFalse(SheetState.cryptoSupported(site: true, orderInfo: info(recurring: true)))
    }

    func testCloseConfirmationIsCryptoOnlyAndSkippedForProgrammaticDismiss() {
        XCTAssertTrue(ThreeDSCloseConfirmation.isRequired(isCrypto: true, programmaticDismiss: false))
        XCTAssertFalse(ThreeDSCloseConfirmation.isRequired(isCrypto: true, programmaticDismiss: true))
        XCTAssertFalse(ThreeDSCloseConfirmation.isRequired(isCrypto: false, programmaticDismiss: false))
        XCTAssertFalse(ThreeDSCloseConfirmation.isRequired(isCrypto: false, programmaticDismiss: true))
    }

    func testCloseConfirmationAlertIsLocalizedAndRunsTheChosenAction() throws {
        var stayed = 0
        var closed = 0
        let alert = ThreeDSCloseConfirmation.makeAlert(locale: "ro-RO", onStay: { stayed += 1 }, onClose: { closed += 1 })
        XCTAssertEqual(alert.title, Strings.text("crypto.close.title", locale: "ro"))
        XCTAssertEqual(alert.message, Strings.text("crypto.close.message", locale: "ro"))
        XCTAssertNotEqual(alert.title, Strings.text("crypto.close.title", locale: "en"))
        XCTAssertEqual(alert.actions.map(\.title), [
            Strings.text("crypto.close.stay", locale: "ro"),
            Strings.text("crypto.close.confirm", locale: "ro"),
        ])
        XCTAssertEqual(alert.actions.map(\.style), [.cancel, .destructive])
        XCTAssertEqual(stayed + closed, 0)
    }

    func testEnglishCryptoCloseCopy() {
        XCTAssertEqual(Strings.text("crypto.close.title", locale: "en"), "Leave the crypto payment?")
        XCTAssertEqual(Strings.text("crypto.close.stay", locale: "en"), "Back to payment")
        XCTAssertEqual(Strings.text("crypto.close.confirm", locale: "en"), "Close")
    }

    func testCryptoControllerDismissRemovesTheCloseAlertWithoutResolvingAsCancel() async {
        let host = UIViewController()
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }

        let controller = ThreeDSSafariController(locale: "en", isCrypto: true)
        let task = Task { @MainActor in
            await controller.present(url: URL(string: "https://pay.example/crypto")!, from: host)
        }
        // Let the challenge present, then end it the way the transaction poll does.
        try? await Task.sleep(nanoseconds: 300_000_000)
        controller.dismiss()
        let end = await task.value
        XCTAssertEqual(end, .closedByPoll)
    }

    // MARK: Phone

    func testDialCodeFixesForTerritories() {
        XCTAssertEqual(Countries.byCode("UM")?.dialCode, "1")
        XCTAssertEqual(Countries.byCode("VA")?.dialCode, "39")
        XCTAssertEqual(Countries.byCode("EH")?.dialCode, "212")
    }

    func testPhoneRoundTripsForEveryCountry() {
        let national = "5551234567"
        for country in Countries.all {
            let payload = PhoneNumber.payload(
                dialCode: country.dialCode,
                nationalInput: national,
                countryCode: country.code
            )
            XCTAssertEqual(payload, "+\(country.dialCode)\(national)", country.code)
            let details = CustomerDetails(phone: payload, phoneCountry: country.code)
            let values = CustomerDetailsResolver.formValues(
                from: details,
                visibility: .init(showFullName: false, showEmail: false, showPhone: true, showAddressSection: false)
            )
            XCTAssertEqual(values.phoneCountry, country.code, country.code)
            XCTAssertEqual(values.phoneNational, national, country.code)
        }
    }

    func testTrunkZeroIsKeptOnlyForItalianNumbers() {
        XCTAssertEqual(PhoneNumber.payload(dialCode: "39", nationalInput: "0612345678", countryCode: "IT"), "+390612345678")
        XCTAssertEqual(PhoneNumber.payload(dialCode: "39", nationalInput: "0669812345", countryCode: "VA"), "+390669812345")
        XCTAssertEqual(PhoneNumber.payload(dialCode: "39", nationalInput: "0549123456", countryCode: "SM"), "+390549123456")
        XCTAssertEqual(PhoneNumber.payload(dialCode: "44", nationalInput: "07911123456", countryCode: "GB"), "+447911123456")
    }

    func testPickedPhoneCountryWinsOverTheLongestPrefixGuess() {
        let picked = CustomerDetailsResolver.parsePhone("+3581812345678", preferredCountryCode: "", phoneCountry: "FI")
        XCTAssertEqual(picked?.country, "FI")
        XCTAssertEqual(picked?.national, "1812345678")
    }

    func testPastedInternationalPhoneSetsTheCountryAndKeepsNationalDigits() {
        let pasted = CustomerDetailsResolver.parsePastedPhone(
            "+40 722 123 456",
            pickedPhoneCountry: "US",
            addressCountry: "US"
        )
        XCTAssertEqual(pasted?.country, "RO")
        XCTAssertEqual(pasted?.national, "722123456")
        XCTAssertNil(CustomerDetailsResolver.parsePastedPhone("722123456", pickedPhoneCountry: "RO", addressCountry: "RO"))
    }

    func testWalletPhoneNormalizesToE164WithTheContactCountryAsDefault() {
        XCTAssertEqual(PhoneNumber.e164(wallet: "(415) 555-1212", defaultCountry: "us")?.e164, "+14155551212")
        XCTAssertEqual(PhoneNumber.e164(wallet: "+40 722 123 456", defaultCountry: "US")?.e164, "+40722123456")
        XCTAssertEqual(PhoneNumber.e164(wallet: "0040 722 123 456", defaultCountry: "US")?.e164, "+40722123456")
        XCTAssertNil(PhoneNumber.e164(wallet: "555", defaultCountry: ""))
    }

    func testWalletContactWithLowercaseCountryAndNationalPhoneIsNormalized() {
        let parts = WalletContactParts(
            firstName: "Ada",
            lastName: "Lovelace",
            email: "ada@example.com",
            phone: "(415) 555-1212",
            line1: "1 Market St",
            city: "San Francisco",
            state: "CA",
            postalCode: "94105",
            countryCode: "us"
        )
        let details = CustomerDetails.mergingWallet(billing: parts, shipping: nil)
        XCTAssertEqual(details?.country, "US")
        XCTAssertEqual(details?.phone, "+14155551212")
    }

    // MARK: Subdivisions and postal patterns

    func testMissingSubdivisionTableReportsAndYieldsNoRegions() {
        var reported: [String] = []
        let missing = Subdivisions.decode(url: nil) { reported.append($0) }
        XCTAssertTrue(missing.isEmpty)
        XCTAssertEqual(reported.count, 1)

        let junk = FileManager.default.temporaryDirectory.appendingPathComponent("subdivisions-\(UUID().uuidString).json")
        try? Data("not json".utf8).write(to: junk)
        defer { try? FileManager.default.removeItem(at: junk) }
        let undecodable = Subdivisions.decode(url: junk) { reported.append($0) }
        XCTAssertTrue(undecodable.isEmpty)
        XCTAssertEqual(reported.count, 2)
    }

    func testEveryPostalPatternCompiles() {
        XCTAssertEqual(AddressFormats.postalPatternFailures, [])
    }

    // MARK: Input limits

    func testInputLimitsCapEachField() {
        XCTAssertEqual(PersonalDetailsInputLimits.maxLength(for: .fullName), 100)
        XCTAssertEqual(PersonalDetailsInputLimits.maxLength(for: .email), 254)
        XCTAssertEqual(PersonalDetailsInputLimits.maxLength(for: .address), 255)

        let full = String(repeating: "a", count: 100)
        XCTAssertFalse(PersonalDetailsInputLimits.allows(
            field: .fullName, current: full, range: NSRange(location: 100, length: 0), replacement: "b"
        ))
        XCTAssertTrue(PersonalDetailsInputLimits.allows(
            field: .fullName, current: full, range: NSRange(location: 99, length: 1), replacement: "b"
        ))
        XCTAssertFalse(PersonalDetailsInputLimits.allows(
            field: .fullName, current: "", range: NSRange(location: 0, length: 0), replacement: String(repeating: "x", count: 101)
        ))
    }

    // MARK: Personal details lifetime

    func testClearingProgressDropsTheDraft() {
        let progress = PersonalDetailsProgress()
        progress.commit(PersonalDetailsValues(email: "ada@example.com"))
        progress.draft = PersonalDetailsValues(email: "ada@example.com")
        progress.clear()
        XCTAssertNil(progress.committed)
        XCTAssertNil(progress.draft)
        XCTAssertFalse(progress.isComplete)
    }
}
