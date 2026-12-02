import Foundation
import XCTest
@testable import XMoneyCore

final class ApiResponseModelsTests: XCTestCase {
    func testSessionTokenResponseParsesToken() {
        let response = SessionTokenResponse(apiMap: ["token": "abc-123"])
        XCTAssertEqual(response.token, "abc-123")
    }

    func testSiteConfigParsesFlags() {
        let config = SiteConfig(apiMap: [
            "whitelabelPaymentForm": false,
            "checkNameWithoutSaveCard": true,
            "nameCheckValidationEnabled": true,
            "cryptoEnabled": true,
        ])
        XCTAssertFalse(config.whitelabelPaymentForm)
        XCTAssertTrue(config.checkNameWithoutSaveCard)
        XCTAssertTrue(config.nameCheckValidationEnabled)
        XCTAssertTrue(config.cryptoEnabled)

        let missing = SiteConfig(apiMap: [:])
        XCTAssertFalse(missing.cryptoEnabled)
        XCTAssertFalse(SiteConfig(apiMap: ["cryptoEnabled": false]).cryptoEnabled)
    }

    func testSavedCardsResponseParsesApiShape() {
        let map: [String: Any] = [
            "data": [
                [
                    "id": 141973,
                    "customerId": 62833,
                    "type": "mastercard",
                    "cardNumber": "555555******5599",
                    "expiryMonth": "12",
                    "expiryYear": "2034",
                    "nameOnCard": "Minas Kitsos",
                    "cardHolderCountry": "RO",
                    "bankName": "ING",
                ],
                [
                    "id": 143072,
                    "customerId": 62833,
                    "type": "visa",
                    "cardNumber": "411111******1111",
                    "expiryMonth": "12",
                    "expiryYear": "2028",
                    "nameOnCard": "TestCata",
                    "cardHolderCountry": NSNull(),
                    "bankName": "",
                ],
            ],
        ]
        let cards = SavedCardsResponse(apiMap: map).data
        XCTAssertEqual(cards.count, 2)

        let first = cards[0]
        XCTAssertEqual(first.id, "141973")
        XCTAssertEqual(first.customerId, "62833")
        XCTAssertEqual(first.cardType, "mastercard")
        XCTAssertEqual(first.cardBrand, "mastercard")
        XCTAssertEqual(first.cardNumber, "555555******5599")
        XCTAssertEqual(first.cardExpiryDate, "12/34")
        XCTAssertEqual(first.nameOnCard, "Minas Kitsos")
        XCTAssertEqual(first.cardHolderCountry, "RO")
        XCTAssertEqual(first.bankName, "ING")

        let second = cards[1]
        XCTAssertEqual(second.id, "143072")
        XCTAssertEqual(second.cardBrand, "visa")
        XCTAssertEqual(second.cardExpiryDate, "12/28")
        XCTAssertNil(second.cardHolderCountry)
        XCTAssertNil(second.bankName)
    }

    func testWalletParamsParsesAllowedCardNetworks() {
        let params = WalletParams(apiMap: [
            "allowedCardNetworks": ["MASTERCARD", "VISA"],
            "gateway": "xmoneypay",
            "gatewayMerchantId": "googlePay_10722",
            "merchantName": "TestxMoney",
            "merchantCountry": "RO",
            "merchantId": "googlePay_10722",
            "merchantOrigin": "",
        ])
        XCTAssertEqual(params.gateway, "xmoneypay")
        XCTAssertEqual(params.gatewayMerchantId, "googlePay_10722")
        XCTAssertEqual(params.merchantId, "googlePay_10722")
        XCTAssertEqual(params.merchantName, "TestxMoney")
        XCTAssertEqual(params.merchantCountry, "RO")
        XCTAssertNil(params.merchantOrigin)
        XCTAssertEqual(params.supportedNetworks, ["MASTERCARD", "VISA"])
    }

    func testTransactionParsesFullApiShape() {
        let map: [String: Any] = [
            "id": 726549,
            "transactionStatus": "complete-ok",
            "amount": "100.0000",
            "currencyKey": "EUR",
            "amountInEuro": "100.0000",
            "customerData": [
                "id": 62833,
                "siteId": 10722,
                "identifier": "customer-12333",
                "firstName": "John",
                "lastName": "Doe",
                "country": "RO",
                "state": "",
                "city": "Bucharest",
                "zipCode": "",
                "address": "",
                "phone": "",
                "email": "john.doe@test.com",
                "isWhitelisted": 0,
                "isWhitelistedUntil": NSNull(),
                "creationDate": "2025-12-14T16:40:00+00:00",
                "creationTimestamp": 1_765_730_400,
            ],
            "externalOrderId": "order-1786545845128",
            "description": "Embeddable Configuration - Payment Card",
        ]
        let tx = Transaction(apiMap: map)
        XCTAssertEqual(tx.id, "726549")
        XCTAssertEqual(tx.status, "complete-ok")
        XCTAssertEqual(tx.amount, "100.0000")
        XCTAssertEqual(tx.currencyKey, "EUR")
        XCTAssertEqual(tx.amountInEuro, "100.0000")
        XCTAssertEqual(tx.externalOrderId, "order-1786545845128")
        XCTAssertEqual(tx.description, "Embeddable Configuration - Payment Card")
        XCTAssertTrue(tx.isComplete)
        XCTAssertTrue(tx.isSuccessfulComplete)

        let customer = tx.customerData
        XCTAssertEqual(customer?.id, "62833")
        XCTAssertEqual(customer?.siteId, "10722")
        XCTAssertEqual(customer?.identifier, "customer-12333")
        XCTAssertEqual(customer?.firstName, "John")
        XCTAssertEqual(customer?.lastName, "Doe")
        XCTAssertEqual(customer?.country, "RO")
        XCTAssertNil(customer?.state)
        XCTAssertEqual(customer?.city, "Bucharest")
        XCTAssertEqual(customer?.email, "john.doe@test.com")
        XCTAssertEqual(customer?.isWhitelisted, false)
        XCTAssertNil(customer?.isWhitelistedUntil)
        XCTAssertEqual(customer?.creationDate, "2025-12-14T16:40:00+00:00")
        XCTAssertEqual(customer?.creationTimestamp, 1_765_730_400)
    }

    func testOrderInputParsesDecodedPayload() {
        let map: [String: Any] = [
            "publicKey": "pk_test_123",
            "cardTransactionMode": "authAndCapture",
            "invoiceEmail": "merchant@test.com",
            "saveCard": true,
            "cardId": 141973,
            "backUrl": "https://merchant.example/return",
            "customData": "{\"foo\":1}",
            "customer": [
                "identifier": "customer-12333",
                "firstName": "John",
                "lastName": "Doe",
                "country": "RO",
                "city": "Bucharest",
                "phone": "",
                "email": "john.doe@test.com",
                "tags": ["vip", "test"],
            ],
            "order": [
                "orderId": "order-1786545845128",
                "type": "purchase",
                "amount": 100,
                "currency": "EUR",
                "description": "Embeddable Configuration - Payment Card",
                "intervalType": "month",
                "intervalValue": "1",
                "retryPayment": "true",
                "trialAmount": 0,
                "firstBillDate": "2026-09-01",
            ],
        ]
        let input = OrderInput(apiMap: map)
        XCTAssertEqual(input.publicKey, "pk_test_123")
        XCTAssertEqual(input.cardTransactionMode, "authAndCapture")
        XCTAssertEqual(input.invoiceEmail, "merchant@test.com")
        XCTAssertTrue(input.saveCard)
        XCTAssertEqual(input.cardId, "141973")
        XCTAssertEqual(input.customData, "{\"foo\":1}")

        let customer = input.customer
        XCTAssertEqual(customer?.identifier, "customer-12333")
        XCTAssertEqual(customer?.firstName, "John")
        XCTAssertEqual(customer?.lastName, "Doe")
        XCTAssertEqual(customer?.country, "RO")
        XCTAssertEqual(customer?.city, "Bucharest")
        XCTAssertNil(customer?.phone)
        XCTAssertEqual(customer?.email, "john.doe@test.com")
        XCTAssertEqual(customer?.tags, ["vip", "test"])

        let order = input.order
        XCTAssertEqual(order?.orderId, "order-1786545845128")
        XCTAssertEqual(order?.type, "purchase")
        XCTAssertEqual(order?.amount, 100.0)
        XCTAssertEqual(order?.currency, "EUR")
        XCTAssertEqual(order?.description, "Embeddable Configuration - Payment Card")
        XCTAssertEqual(order?.intervalType, "month")
        XCTAssertEqual(order?.intervalValue, "1")
        XCTAssertEqual(order?.retryPayment, "true")
        XCTAssertEqual(order?.trialAmount, 0.0)
        XCTAssertEqual(order?.firstBillDate, "2026-09-01")

        let info = input.toInfo()
        XCTAssertEqual(info.cardTransactionMode, "authAndCapture")
        XCTAssertFalse(info.isVerifyCard)
        XCTAssertEqual(info.amount, 100.0)
        XCTAssertEqual(info.currency, "EUR")
        XCTAssertEqual(info.externalOrderId, "order-1786545845128")
        XCTAssertFalse(info.isRecurring)
    }

    func testConfirmPaymentResponseParsesNestedBackUrl() {
        let response = ConfirmPaymentResponse(apiMap: [
            "code": 200,
            "status": "ok",
            "data": [
                "transaction": [
                    "transactionId": 99,
                    "status": "pending-redirect",
                    "responseStatus": "3d-pending",
                    "redirectUrl": "https://acs.example/challenge",
                ],
                "threeDSFlowUrl": "https://3ds.example/flow",
                "result": "encoded",
                "orderRequest": [
                    "processing": ["backUrl": "https://merchant.example/return"],
                ],
            ],
        ])
        XCTAssertEqual(response.code, 200)
        XCTAssertEqual(response.data?.transaction?.transactionId, "99")
        XCTAssertEqual(response.data?.threeDSFlowUrl, "https://3ds.example/flow")
        XCTAssertEqual(response.data?.orderRequestBackUrl, "https://merchant.example/return")
    }

    func testParseAcceptsHttpsThreeDSURL() throws {
        let parsed = try makePaymentService().parse(threeDSResponse(url: "https://acs.example/challenge"))
        guard case let .needs3DS(challenge) = parsed.submission else {
            return XCTFail("expected needs3DS")
        }
        XCTAssertEqual(challenge.url.absoluteString, "https://acs.example/challenge")
    }

    func testParseRejectsNonHttpsThreeDSURL() {
        XCTAssertThrowsError(try makePaymentService().parse(threeDSResponse(url: "http://acs.example/challenge"))) { error in
            let paymentError = error as? PaymentError
            XCTAssertEqual(paymentError?.code, "THREE_DS_ERROR")
            XCTAssertEqual(paymentError?.message, "Missing 3DS URL")
        }
    }

    func testParseAcceptsStringSuccessCode() throws {
        let parsed = try makePaymentService().parse(ConfirmPaymentResponse(apiMap: [
            "code": "201",
            "message": "Created",
            "data": [
                "transactionId": 728772,
                "isRedirect": true,
                "redirect": [
                    "url": "https://pm-redirects.stripe.com/authorize/example",
                    "formMethod": "GET",
                ],
            ],
        ]))
        guard case .needs3DS = parsed.submission else {
            return XCTFail("expected needs3DS")
        }
        XCTAssertEqual(parsed.transactionId, "728772")
    }

    func testParseTreatsCryptoRedirectAsThreeDS() throws {
        let stripeURL = "https://pm-redirects.stripe.com/authorize/acct_1UYPf73UukRSbFJH/pa_nonce_Ve3VdjdMuWVqEj5CX1AoeRId4qufr1c"
        let parsed = try makePaymentService().parse(ConfirmPaymentResponse(apiMap: [
            "code": 201,
            "message": "Created",
            "data": [
                "orderId": 201342,
                "transactionId": 728772,
                "is3d": 1,
                "isRedirect": true,
                "redirect": [
                    "url": stripeURL,
                    "formMethod": "GET",
                    "params": [String: Any](),
                ],
                "customerId": 63393,
            ],
        ]))
        guard case let .needs3DS(challenge) = parsed.submission else {
            return XCTFail("expected needs3DS")
        }
        XCTAssertEqual(challenge.url.absoluteString, stripeURL)
        XCTAssertEqual(challenge.formMethod, "GET")
        XCTAssertTrue(challenge.formParams.isEmpty)
        XCTAssertEqual(parsed.transactionId, "728772")
    }

    func testParseAppendsGatewayRedirectParamsForGet() throws {
        let parsed = try makePaymentService().parse(ConfirmPaymentResponse(apiMap: [
            "code": 201,
            "data": [
                "transactionId": "5",
                "isRedirect": true,
                "redirect": [
                    "url": "https://gateway.example/authorize?a=1",
                    "formMethod": "get",
                    "params": ["b": "2"],
                ],
            ],
        ]))
        guard case let .needs3DS(challenge) = parsed.submission else {
            return XCTFail("expected needs3DS")
        }
        XCTAssertEqual(challenge.url.absoluteString, "https://gateway.example/authorize?a=1&b=2")
        XCTAssertFalse(challenge.isPost)
    }

    func testParseKeepsPostGatewayRedirectFormFields() throws {
        let parsed = try makePaymentService().parse(ConfirmPaymentResponse(apiMap: [
            "code": 201,
            "message": "Created",
            "data": [
                "orderId": 99,
                "transactionId": 4242,
                "is3d": 1,
                "isRedirect": true,
                "redirect": [
                    "url": "https://secure.xmoney.com/acs20",
                    "formMethod": "POST",
                    "params": [
                        "PaReq": "PAREQvalue",
                        "MD": "md-1",
                        "TermsUrl": "https://merchant.example/3ds/return",
                    ],
                ],
            ],
        ]))
        guard case let .needs3DS(challenge) = parsed.submission else {
            return XCTFail("expected needs3DS")
        }
        XCTAssertTrue(challenge.isPost)
        XCTAssertEqual(challenge.url.absoluteString, "https://secure.xmoney.com/acs20")
        XCTAssertEqual(challenge.formParams["PaReq"], "PAREQvalue")
        XCTAssertEqual(challenge.formParams["MD"], "md-1")
        XCTAssertEqual(challenge.formParams["TermsUrl"], "https://merchant.example/3ds/return")
        XCTAssertEqual(parsed.transactionId, "4242")
    }

    func testParseCheckoutGooglePayPendingRedirectUsesFlowURL() throws {
        let parsed = try makePaymentService().parse(ConfirmPaymentResponse(apiMap: [
            "code": 200,
            "status": "Request Completed",
            "data": [
                "transaction": [
                    "transactionId": 726612,
                    "status": "pending-redirect",
                    "responseStatus": "3d-pending",
                    "is3d": 1,
                    "redirectUrl": "https://xmoney.uat.radarpayment.online/payment/rest/getwhitepageurl.do?mdOrder=abc",
                    "redirectParams": ["paReq": "White page paReq"],
                    "redirectMethod": "POST",
                ],
                "orderRequest": ["processing": ["backUrl": "https://merchant.example/inline-checkout"]],
                "result": "encoded-result",
                "threeDSFlowUrl": "https://secure-stage.xmoney.com/secure/three-d-s-flow?cartId=abc",
            ],
        ]))
        guard case let .needs3DS(challenge) = parsed.submission else {
            return XCTFail("expected needs3DS")
        }
        XCTAssertEqual(challenge.url.absoluteString, "https://secure-stage.xmoney.com/secure/three-d-s-flow?cartId=abc")
        XCTAssertFalse(challenge.isPost)
        XCTAssertTrue(challenge.formParams.isEmpty)
        XCTAssertEqual(parsed.transactionId, "726612")
    }

    func testParseTransactionRedirectURLWithBackURLIsNeeds3DS() throws {
        let parsed = try makePaymentService().parse(ConfirmPaymentResponse(apiMap: [
            "code": 200,
            "status": "ok",
            "data": [
                "orderRequest": ["processing": ["backUrl": "https://merchant.example/return"]],
                "transaction": [
                    "transactionId": "tx-gpay",
                    "status": "pending",
                    "redirectUrl": "https://acs.example/wallet-challenge",
                ],
            ],
        ]))
        guard case let .needs3DS(challenge) = parsed.submission else {
            return XCTFail("expected needs3DS")
        }
        XCTAssertEqual(challenge.url.absoluteString, "https://acs.example/wallet-challenge")
        XCTAssertEqual(parsed.transactionId, "tx-gpay")
    }

    func testParseTopLevelRedirectURLWithBackURLIsNeeds3DS() throws {
        let parsed = try makePaymentService().parse(ConfirmPaymentResponse(apiMap: [
            "code": 201,
            "status": "ok",
            "data": [
                "redirectUrl": "https://acs.example/wallet-challenge",
                "orderRequest": ["processing": ["backUrl": "https://merchant.example/return"]],
                "transaction": ["transactionId": "tx-gpay", "status": "pending"],
            ],
        ]))
        guard case let .needs3DS(challenge) = parsed.submission else {
            return XCTFail("expected needs3DS")
        }
        XCTAssertEqual(challenge.url.absoluteString, "https://acs.example/wallet-challenge")
        XCTAssertEqual(parsed.transactionId, "tx-gpay")
    }

    func testParseReadsTransactionNestedRedirectURL() throws {
        let parsed = try makePaymentService().parse(ConfirmPaymentResponse(apiMap: [
            "code": 200,
            "data": [
                "transaction": [
                    "transactionId": 12,
                    "status": "pending",
                    "redirect": ["url": "https://acs.example/nested"],
                ],
            ],
        ]))
        guard case let .needs3DS(challenge) = parsed.submission else {
            return XCTFail("expected needs3DS")
        }
        XCTAssertEqual(challenge.url.absoluteString, "https://acs.example/nested")
    }

    func testParseAcceptsMissingCodeWhenRedirectPresent() throws {
        let parsed = try makePaymentService().parse(ConfirmPaymentResponse(apiMap: [
            "message": "Created",
            "data": [
                "transactionId": 9,
                "is3d": 1,
                "isRedirect": true,
                "redirect": [
                    "url": "https://secure.xmoney.com/acs20",
                    "formMethod": "POST",
                    "params": ["MD": "md"],
                ],
            ],
        ]))
        guard case let .needs3DS(challenge) = parsed.submission else {
            return XCTFail("expected needs3DS")
        }
        XCTAssertTrue(challenge.isPost)
        XCTAssertEqual(challenge.formParams["MD"], "md")
        XCTAssertEqual(parsed.transactionId, "9")
    }

    func testParseMissingCodeWithoutRedirectIsInvalid() {
        XCTAssertThrowsError(try makePaymentService().parse(ConfirmPaymentResponse(apiMap: [
            "data": ["transactionId": 9],
        ]))) { error in
            XCTAssertEqual((error as? PaymentError)?.code, "PAYMENT_ERROR")
        }
    }

    func testParseNonHttpsRedirectStillThrowsThreeDS() {
        XCTAssertThrowsError(try makePaymentService().parse(ConfirmPaymentResponse(apiMap: [
            "code": 201,
            "data": ["transactionId": 7, "is3d": 1, "isRedirect": true, "redirectUrl": "http://acs.example/challenge"],
        ]))) { error in
            XCTAssertEqual((error as? PaymentError)?.code, "THREE_DS_ERROR")
        }
    }

    func testParseApprovedWithBackURLPollsTheTransaction() throws {
        let parsed = try makePaymentService().parse(ConfirmPaymentResponse(apiMap: [
            "code": 200,
            "data": [
                "transaction": ["transactionId": 55, "status": "approved", "responseStatus": "complete-ok"],
                "orderRequest": ["processing": ["backUrl": "https://merchant.example/return"]],
                "result": "enc",
            ],
        ]))
        guard case let .redirect(url) = parsed.submission else {
            return XCTFail("expected back URL redirect")
        }
        XCTAssertTrue(url.absoluteString.contains("status=complete-ok"))
        XCTAssertEqual(parsed.transactionId, "55")
    }

    func testParseIs3dWithoutURLFallsBackToPolling() throws {
        let parsed = try makePaymentService().parse(ConfirmPaymentResponse(apiMap: [
            "code": 201,
            "data": ["transactionId": 77, "is3d": 1],
        ]))
        guard case let .transaction(id) = parsed.submission else {
            return XCTFail("expected transaction polling")
        }
        XCTAssertEqual(id, "77")
        XCTAssertEqual(parsed.transactionId, "77")
    }

    func testParseRedirectWithBlankURLFallsBackToPolling() throws {
        let parsed = try makePaymentService().parse(ConfirmPaymentResponse(apiMap: [
            "code": 201,
            "data": [
                "transactionId": 78,
                "isRedirect": true,
                "redirect": ["url": "  ", "formMethod": "GET"],
            ],
        ]))
        guard case .transaction = parsed.submission else {
            return XCTFail("expected transaction polling")
        }
    }

    func testParseIs3dWithoutURLUsesBackURLBeforePolling() throws {
        let parsed = try makePaymentService().parse(ConfirmPaymentResponse(apiMap: [
            "code": 201,
            "data": [
                "transactionId": 79,
                "is3d": true,
                "orderRequest": ["processing": ["backUrl": "https://merchant.example/return"]],
            ],
        ]))
        guard case let .redirect(url) = parsed.submission else {
            return XCTFail("expected back URL redirect")
        }
        XCTAssertTrue(url.absoluteString.hasPrefix("https://merchant.example/return"))
    }

    func testParseIs3dWithoutURLOrTransactionIsInvalid() {
        XCTAssertThrowsError(try makePaymentService().parse(ConfirmPaymentResponse(apiMap: [
            "code": 201,
            "data": ["is3d": 1],
        ]))) { error in
            XCTAssertEqual((error as? PaymentError)?.code, "PAYMENT_ERROR")
        }
    }

    func testCryptoConfirmRequestsJSON() async throws {
        let http = HTTPClient(execute: { @Sendable request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
            let response = HTTPURLResponse(
                url: request.url ?? URL(string: "https://secure-stage.xmoney.com/payment-request")!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            let body = Data(#"{"code":201,"data":{"transactionId":"9"}}"#.utf8)
            return (body, response)
        })
        let service = PaymentService(http: http, env: PaymentEnvironment(publicKey: "pk_test_stub")!)
        let response = try await service.confirmPayment(
            fields: service.cryptoFields(orderPayload: "payload", orderChecksum: "checksum")
        )
        XCTAssertEqual(response.code, 201)
    }

    func testCardConfirmRequestsJSONAndKeepsBrowserAcceptField() async throws {
        let http = HTTPClient(execute: { @Sendable request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
            let body = String(data: request.httpBody ?? Data(), encoding: .utf8) ?? ""
            XCTAssertTrue(body.contains("name=\"browserAcceptHeader\"\r\n\r\n*/*\r\n"))
            let response = HTTPURLResponse(
                url: request.url ?? URL(string: "https://secure-stage.xmoney.com/payment-request")!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (Data(#"{"code":200,"data":{"transactionId":"1"}}"#.utf8), response)
        })
        let service = PaymentService(http: http, env: PaymentEnvironment(publicKey: "pk_test_stub")!)
        let response = try await service.confirmPayment(fields: service.cardFields(
            card: CardInput(number: "4111111111111111", expiryMonth: "12", expiryYear: "30", cvv: "123"),
            orderPayload: "payload",
            orderChecksum: "checksum"
        ))
        XCTAssertEqual(response.code, 200)
    }

    func testCryptoFieldsSendCryptoPaymentMethod() {
        let fields = makePaymentService().cryptoFields(orderPayload: "payload", orderChecksum: "checksum")
        XCTAssertEqual(fields["jsonRequest"], "payload")
        XCTAssertEqual(fields["checksum"], "checksum")
        XCTAssertEqual(fields["paymentMethod"], "crypto")
        XCTAssertNil(fields["transactionType"])
        XCTAssertNil(fields["transactionOption"])
        XCTAssertNil(fields["cardNumber"])
        XCTAssertNil(fields["cardId"])
        XCTAssertNil(fields["digitalWalletType"])
    }

    private func makePaymentService() -> PaymentService {
        PaymentService(http: HTTPClient(), env: PaymentEnvironment(publicKey: "pk_test_stub")!)
    }

    private func threeDSResponse(url: String) -> ConfirmPaymentResponse {
        ConfirmPaymentResponse(apiMap: [
            "code": 200,
            "status": "ok",
            "data": [
                "transaction": [
                    "transactionId": 99,
                    "status": "pending-redirect",
                    "responseStatus": "3d-pending",
                    "redirectUrl": url,
                ],
            ],
        ])
    }
}
