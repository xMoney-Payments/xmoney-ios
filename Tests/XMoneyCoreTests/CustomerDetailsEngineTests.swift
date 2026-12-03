import XCTest
@testable import XMoneyCore

@MainActor
final class CustomerDetailsEngineTests: XCTestCase {
    func testMissingDetailsAreRejected() async throws {
        let session = try makeSession(card: true, fields: .init(email: true))
        _ = try await session.bind(intent: intent)
        let missing = await session.submitNewCard(card, presenter: Presenter(), customerDetails: nil)
        XCTAssertEqual(rejection(missing), .invalidCustomerDetails)
    }

    func testBlankEmailIsRejected() async throws {
        let session = try makeSession(card: true, fields: .init(email: true))
        _ = try await session.bind(intent: intent)
        let blank = await session.submitNewCard(
            card,
            presenter: Presenter(),
            customerDetails: CustomerDetails(email: "  ")
        )
        XCTAssertEqual(rejection(blank), .invalidCustomerDetails)
    }

    func testMalformedEmailIsRejected() async throws {
        let session = try makeSession(card: true, fields: .init(email: true))
        _ = try await session.bind(intent: intent)
        let malformed = await session.submitNewCard(
            card,
            presenter: Presenter(),
            customerDetails: CustomerDetails(email: "not-an-email")
        )
        XCTAssertEqual(rejection(malformed), .invalidCustomerDetails)
    }

    func testValidEmailIsNotRejectedAsIncomplete() async throws {
        let session = try makeSession(card: true, fields: .init(email: true))
        _ = try await session.bind(intent: intent)
        let accepted = await session.submitNewCard(
            card,
            presenter: Presenter(),
            customerDetails: CustomerDetails(email: "ada@example.com")
        )
        XCTAssertNil(rejection(accepted))
    }

    func testInvalidUsPostalCodeIsRejected() async throws {
        let session = try makeSession(card: true, fields: .init(address: true))
        _ = try await session.bind(intent: intent)
        let details = CustomerDetails(
            country: "US",
            region: "California",
            city: "San Francisco",
            postalCode: "12",
            address: "1 Market"
        )
        let invalidPostal = await session.submitNewCard(card, presenter: Presenter(), customerDetails: details)
        XCTAssertEqual(rejection(invalidPostal), .invalidCustomerDetails)
    }

    func testRegionRequiredCountryWithoutRegionIsRejected() async throws {
        let session = try makeSession(card: true, fields: .init(address: true))
        _ = try await session.bind(intent: intent)
        var details = CustomerDetails()
        details.fullName = "Ada Lovelace"
        details.country = "US"
        details.address = "1 Market"
        details.city = "San Francisco"
        details.postalCode = "94105"
        let missingRegion = await session.submitNewCard(card, presenter: Presenter(), customerDetails: details)
        XCTAssertEqual(rejection(missingRegion), .invalidCustomerDetails)
    }

    func testDisabledCollectionIgnoresTheFieldsOverride() async throws {
        let session = try makeSession(card: false, fields: .init(email: true), fieldsStatus: 500)
        let state = try await session.bind(intent: intent)
        XCTAssertFalse(state.customerDetailsVisibility.isActive)
    }

    func testFieldsFailureCollectsNothingAndLeavesCryptoAvailable() async throws {
        let failed = try makeSession(card: true, fields: nil, handler: { request in
            if request.url?.path.contains("/config") == true {
                return (200, json(["cryptoEnabled": true]))
            }
            return stub(request, fieldsStatus: 500)
        })
        let failedState = try await failed.bind(intent: intent)
        XCTAssertTrue(failedState.isCryptoAvailable)
        XCTAssertFalse(failedState.customerDetailsVisibility.isActive)

        let open = try makeSession(card: false, fields: nil, fieldsStatus: 500)
        let state = try await open.bind(intent: intent)
        XCTAssertFalse(state.customerDetailsVisibility.isActive)
    }

    func testFieldsFailureIsRetriedOnceBeforeGivingUp() async throws {
        let counter = RequestCounter()
        let session = try makeSession(card: true, fields: nil, handler: { request in
            if request.url?.path.contains("inline-checkout/fields") == true { counter.increment() }
            return stub(request, fieldsStatus: 500)
        })
        let state = try await session.bind(intent: intent)
        XCTAssertFalse(state.customerDetailsVisibility.isActive)
        XCTAssertEqual(counter.value, 2)
    }

    func testFieldsRecoverOnTheRetry() async throws {
        let counter = RequestCounter()
        let session = try makeSession(card: true, fields: nil, handler: { request in
            if request.url?.path.contains("inline-checkout/fields") == true {
                return (counter.increment() == 1 ? 500 : 200, json(["data": ["email"]]))
            }
            return stub(request, fieldsStatus: 200)
        })
        let state = try await session.bind(intent: intent)
        XCTAssertTrue(state.customerDetailsVisibility.showEmail)
    }

    func testCardSubmitProceedsWithoutCustomerDetailsWhenFieldsAreUnavailable() async throws {
        let confirmBody = RequestBody()
        let http = HTTPClient(execute: { @Sendable request in
            if request.url?.path.contains("payment-request") == true {
                confirmBody.set(request.httpBody)
            }
            let (status, data) = stub(request, fieldsStatus: 500, paymentAccepted: true)
            let response = HTTPURLResponse(
                url: request.url ?? URL(string: "https://invalid.local")!,
                statusCode: status,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (data, response)
        })
        var config = PaymentConfig(publicKey: "pk_test_stub")
        config.customerDetails.card = true
        let session = try PaymentSession(configuration: config, intent: intent, http: http)
        let state = try await session.bind(intent: intent)
        XCTAssertFalse(state.customerDetailsVisibility.isActive)

        let cardResult = await session.submitNewCard(card, presenter: Presenter(), customerDetails: nil)
        XCTAssertEqual(cardResult.status, .complete)
        let body = String(data: confirmBody.value, encoding: .utf8) ?? ""
        XCTAssertFalse(body.contains("customerDetails"))
        XCTAssertTrue(body.contains("name=\"cardNumber\""))
    }

    func testLocalValidationFailureDoesNotConsumeTheOrder() async throws {
        let session = try makeSession(card: true, fields: .init(email: true))
        _ = try await session.bind(intent: intent)
        let rejected = await session.submitNewCard(
            card,
            presenter: Presenter(),
            customerDetails: CustomerDetails(email: "not-an-email")
        )
        XCTAssertEqual(rejected.status, .failed)
        XCTAssertFalse(session.isOrderConsumed)
        XCTAssertFalse(session.isProcessing)

        let retried = await session.submitNewCard(
            card,
            presenter: Presenter(),
            customerDetails: CustomerDetails(email: "ada@example.com")
        )
        XCTAssertNil(rejection(retried))
    }

    func testInvalidCustomerDetailsHasItsOwnErrorCode() {
        XCTAssertEqual(PaymentError.invalidCustomerDetails.code, "CUSTOMER_DETAILS_INVALID")
        XCTAssertTrue(PaymentError.invalidCustomerDetails.isLocalValidationFailure)
        XCTAssertFalse(PaymentError.payment("x").isLocalValidationFailure)
        guard case .customerDetailsInvalid = PaymentError.from(code: "CUSTOMER_DETAILS_INVALID", message: "m") else {
            return XCTFail("code should map back to customerDetailsInvalid")
        }
    }

    func testCryptoSubmitFieldSet() throws {
        let service = PaymentService(http: HTTPClient(), env: try XCTUnwrap(PaymentEnvironment(publicKey: "pk_test_stub")))
        var details = CustomerDetails()
        details.email = "ada@example.com"
        let fields = service.cryptoFields(orderPayload: "payload", orderChecksum: "checksum", customerDetails: details)
        XCTAssertEqual(fields["paymentMethod"], "crypto")
        XCTAssertNil(fields["cardNumber"])
        XCTAssertTrue(fields["customerDetails"]?.contains("ada@example.com") == true)
        XCTAssertEqual(PaymentKind.acceptHeader(fields: fields), "application/json")
    }

    private func rejection(_ result: EngineResult) -> PaymentError? {
        guard result.status == .failed, result.errorMessage == "Customer details are incomplete" else { return nil }
        return .invalidCustomerDetails
    }

    private func makeSession(
        card: Bool,
        fields: PaymentConfig.CustomerDetailsConfig.Fields?,
        fieldsStatus: Int = 200,
        handler: (@Sendable (URLRequest) -> (Int, Data))? = nil
    ) throws -> PaymentSession {
        let http = HTTPClient(execute: { @Sendable request in
            let (status, data) = handler?(request) ?? stub(request, fieldsStatus: fieldsStatus)
            let response = HTTPURLResponse(
                url: request.url ?? URL(string: "https://invalid.local")!,
                statusCode: status,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (data, response)
        })
        var config = PaymentConfig(publicKey: "pk_test_stub")
        config.customerDetails.card = card
        config.customerDetails.fields = fields
        return try PaymentSession(configuration: config, intent: intent, http: http)
    }

    private let intent = PaymentIntent(orderPayload: OrderPayload("e30="), orderChecksum: OrderChecksum("cs"))
    private let card = CardInput(number: "4242424242424242", expiryMonth: "12", expiryYear: "30", cvv: "123")
}

private final class RequestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    @discardableResult
    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

private final class Presenter: ThreeDSPresenter {
    func presentThreeDS(url: URL, isCrypto: Bool) async -> ThreeDSChallengeEnd { .userCanceled(bankHandoff: false) }
    func dismissThreeDS() {}
}

private func stub(_ request: URLRequest, fieldsStatus: Int, paymentAccepted: Bool = false) -> (Int, Data) {
    let path = request.url?.path ?? ""
    if path.contains("session-token") { return (200, json(["token": "sess-1"])) }
    if path.contains("inline-checkout/fields") {
        if fieldsStatus != 200 { return (fieldsStatus, json(["message": "no"])) }
        return (200, json(["data": ["email"]]))
    }
    if path.contains("payment-request") {
        return (200, json(["code": 201, "data": ["transactionId": "tx-1"]]))
    }
    if path.contains("transaction") {
        let status = paymentAccepted ? "complete-ok" : "complete"
        return (200, json(["transactionId": "tx-1", "transactionStatus": status]))
    }
    return (200, json([:]))
}

private final class RequestBody: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func set(_ body: Data?) {
        lock.lock()
        defer { lock.unlock() }
        data = body ?? Data()
    }

    var value: Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}

private func json(_ value: [String: Any]) -> Data {
    try! JSONSerialization.data(withJSONObject: value)
}
