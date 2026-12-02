import Contacts
import Foundation
import PassKit
#if canImport(XMoneyCore)
import XMoneyCore
#endif

package final class ApplePayHandler: NSObject, PKPaymentAuthorizationControllerDelegate, DigitalWalletAuthorizing {
    private let engine: PaymentEngine
    private let presenter: ThreeDSPresenter
    private let orderInfo: OrderPayloadInfo
    /// Captured on the main actor with the sheet state. Not read from the engine later.
    private let customerDetailsVisibility: CustomerDetailsVisibility

    private var controller: PKPaymentAuthorizationController?
    private var continuation: CheckedContinuation<EngineResult, Never>?
    private var authorizationCompletion: ((PKPaymentAuthorizationResult) -> Void)?
    private var challengeReady: (() -> Void)?
    private var handingOffToThreeDS = false
    private var didProduceResult = false

    /// PassKit holds its delegate weakly, and the surfaces release their
    /// handler as soon as the result is delivered — while PassKit may still
    /// be showing the success tick or the error. Without this, the later
    /// `paymentAuthorizationControllerDidFinish` has no receiver, `dismiss()`
    /// is never called and the sheet can't be closed. Set while the sheet is
    /// on screen; cleared once PassKit has dismissed it.
    private var presentationRetain: ApplePayHandler?

    /// `true` once the user authorizes a payment (token submit / 3DS may follow).
    /// Pre-authorize sheet dismiss is canceled without this flag.
    package private(set) var didAuthorizePayment = false

    package init(
        engine: PaymentEngine,
        presenter: ThreeDSPresenter,
        orderInfo: OrderPayloadInfo,
        customerDetailsVisibility: CustomerDetailsVisibility
    ) {
        self.engine = engine
        self.presenter = presenter
        self.orderInfo = orderInfo
        self.customerDetailsVisibility = customerDetailsVisibility
        super.init()
    }

    package func start() async -> EngineResult {
        let params: WalletParams
        do {
            params = try await engine.walletParams(walletType: "applePay")
        } catch let error as PaymentError {
            return .failed(error)
        } catch {
            return failureResult(message: error.localizedDescription)
        }

        guard let merchantId = params.merchantId, !merchantId.isEmpty else {
            return failureResult(message: "Missing Apple Pay merchant ID from wallet params.")
        }

        guard let currency = orderInfo.currency, !currency.isEmpty, let amount = orderInfo.amount else {
            return failureResult(message: PaymentError.missingApplePayAmountOrCurrency)
        }

        // canMakePayments(usingNetworks:) is unreliable on Simulator.
        guard ApplePayCapabilities.canMakePayments() else {
            return failureResult(
                message: "Apple Pay is not available on this device. " +
                    "Add the Apple Pay capability in Xcode with merchant ID \"\(merchantId)\" and test on a physical device."
            )
        }

        let request = buildRequest(params: params, merchantId: merchantId, currency: currency, amount: amount)
        return await withCheckedContinuation { cont in
            self.continuation = cont
            let controller = PKPaymentAuthorizationController(paymentRequest: request)
            controller.delegate = self
            self.controller = controller
            self.presentationRetain = self
            controller.present { presented in
                if !presented {
                    self.resolve(.init(status: .canceled, transaction: nil, errorCode: nil, errorMessage: nil))
                    self.releasePresentation()
                }
            }
        }
    }

    /// Dismisses the authorization controller before the user authorizes.
    /// No-op after authorize (token submit / 3DS), matching Payment Sheet.
    package func dismiss() {
        guard !didAuthorizePayment else { return }
        controller?.dismiss { [self] in
            // PassKit does not always follow a programmatic dismiss with
            // didFinish; resolve here so the caller isn't left waiting.
            if !didAuthorizePayment {
                resolve(.init(status: .canceled, transaction: nil, errorCode: nil, errorMessage: nil))
            }
            releasePresentation()
        }
    }

    private func releasePresentation() {
        DispatchQueue.main.async { [self] in
            controller = nil
            presentationRetain = nil
        }
    }

    private func buildRequest(
        params: WalletParams,
        merchantId: String,
        currency: String,
        amount: Double
    ) -> PKPaymentRequest {
        let request = PKPaymentRequest()
        request.merchantIdentifier = merchantId
        request.countryCode = params.merchantCountry ?? "US"
        request.currencyCode = currency
        request.merchantCapabilities = [.threeDSecure]
        request.supportedNetworks = ApplePayCapabilities.mapNetworks(params.supportedNetworks)
        request.paymentSummaryItems = [
            PKPaymentSummaryItem(
                label: params.merchantName ?? "Total",
                amount: NSDecimalNumber(value: amount),
                type: .final
            ),
        ]
        applyCustomerDetailContactFields(request)
        return request
    }

    private var collectsCustomerDetails: Bool {
        engine.configuration.customerDetails.applePay && customerDetailsVisibility.isActive
    }

    private func applyCustomerDetailContactFields(_ request: PKPaymentRequest) {
        let fields = Self.contactFields(collects: collectsCustomerDetails, visibility: customerDetailsVisibility)
        request.requiredBillingContactFields = fields.billing
        request.requiredShippingContactFields = fields.shipping
    }

    package static func contactFields(
        collects: Bool,
        visibility: CustomerDetailsVisibility
    ) -> (billing: Set<PKContactField>, shipping: Set<PKContactField>) {
        guard collects else { return ([], []) }
        var billing = Set<PKContactField>()
        if visibility.showFullName { billing.insert(.name) }
        if visibility.showAddressSection { billing.insert(.postalAddress) }
        var shipping = Set<PKContactField>()
        if visibility.showEmail { shipping.insert(.emailAddress) }
        if visibility.showPhone { shipping.insert(.phoneNumber) }
        return (billing, shipping)
    }

    /// PassKit errors for required contact fields that are missing. Formats are not checked here.
    /// Name, email, and phone use the contact error. The postal address was requested as a billing field, so its
    /// errors use the billing-address error. Both keep the sheet open on the offending field.
    package static func contactErrors(
        for details: CustomerDetails?,
        collects: Bool,
        visibility: CustomerDetailsVisibility,
        locale: String
    ) -> [Error] {
        guard collects else { return [] }
        let errors = CustomerDetailsResolver.missingFieldErrors(for: details, visibility: visibility)
        var result: [Error] = []
        var seen = Set<String>()
        for field in PersonalDetailsField.allCases {
            guard let error = errors[field] else { continue }
            let message = error.localizedMessage(locale: locale)
            switch field {
            case .fullName, .email, .phone, .phoneCountry:
                let contactField: PKContactField
                switch field {
                case .fullName: contactField = .name
                case .email: contactField = .emailAddress
                default: contactField = .phoneNumber
                }
                guard seen.insert(contactField.rawValue).inserted else { continue }
                result.append(PKPaymentRequest.paymentContactInvalidError(
                    withContactField: contactField,
                    localizedDescription: message
                ))
            case .country, .region, .address, .city, .postalCode:
                let key: String
                switch field {
                case .address: key = CNPostalAddressStreetKey
                case .city: key = CNPostalAddressCityKey
                case .postalCode: key = CNPostalAddressPostalCodeKey
                case .region: key = CNPostalAddressStateKey
                default: key = CNPostalAddressCountryKey
                }
                guard seen.insert(key).inserted else { continue }
                result.append(PKPaymentRequest.paymentBillingAddressInvalidError(
                    withKey: key,
                    localizedDescription: message
                ))
            }
        }
        return result
    }

    private func customerDetails(from payment: PKPayment) -> CustomerDetails? {
        guard collectsCustomerDetails else { return nil }
        return CustomerDetails.mergingWallet(
            billing: payment.billingContact.map(WalletContactParts.init),
            shipping: payment.shippingContact.map(WalletContactParts.init)
        )?.pruned(to: customerDetailsVisibility)
    }

    private func failureResult(message: String) -> EngineResult {
        .failed(.applePay(message))
    }

    private func resolve(_ result: EngineResult) {
        guard !didProduceResult else { return }
        didProduceResult = true
        continuation?.resume(returning: result)
        continuation = nil
    }

    private func requestMerchantSessionUpdate() async -> PKPaymentRequestMerchantSessionUpdate {
        do {
            let response = try await engine.validateApplePayMerchant(
                validationURL: ApplePayMerchantSessionParser.gatewayValidationURL
            )
            guard let session = ApplePayMerchantSessionParser.merchantSession(from: response) else {
                resolve(failureResult(message: "Invalid Apple Pay merchant session response."))
                return .init(status: .failure, merchantSession: nil)
            }
            return .init(status: .success, merchantSession: session)
        } catch let error as PaymentError {
            resolve(.failed(error))
            return .init(status: .failure, merchantSession: nil)
        } catch {
            resolve(failureResult(message: error.localizedDescription))
            return .init(status: .failure, merchantSession: nil)
        }
    }

    // MARK: - PKPaymentAuthorizationControllerDelegate

    package func paymentAuthorizationController(
        _ controller: PKPaymentAuthorizationController,
        didAuthorizePayment payment: PKPayment,
        handler completion: @escaping (PKPaymentAuthorizationResult) -> Void
    ) {
        let details = customerDetails(from: payment)
        let invalid = Self.contactErrors(
            for: details,
            collects: collectsCustomerDetails,
            visibility: customerDetailsVisibility,
            locale: engine.configuration.options.locale
        )
        if !invalid.isEmpty {
            // Nothing is submitted, so the shopper can correct the contact inside the Apple Pay sheet and authorize again.
            completion(PKPaymentAuthorizationResult(status: .failure, errors: invalid))
            return
        }
        didAuthorizePayment = true
        authorizationCompletion = completion
        let tokenData = payment.token.paymentData
        let token = String(data: tokenData, encoding: .utf8) ?? ""

        Task { @MainActor in
            do {
                let result = try await self.engine.submitWallet(
                    walletType: "applePay",
                    token: token,
                    presenter: SheetHandoffPresenter(inner: self.presenter, handler: self),
                    customerDetails: details
                )
                self.completePassKit(with: result)
                self.resolve(result)
            } catch let error as PaymentError {
                let failed = EngineResult.failed(error)
                self.completePassKit(with: failed)
                self.resolve(failed)
            } catch {
                let failed = self.failureResult(message: error.localizedDescription)
                self.completePassKit(with: failed)
                self.resolve(failed)
            }
        }
    }

    /// Closes the Apple Pay sheet before the challenge is shown.
    ///
    /// PassKit has no "challenge required" status and draws above the app, so the
    /// sheet is closed with success. That checkmark is wallet authorization.
    /// The SDK result is still the charge result, delivered after the poll.
    func relinquishSheetForChallenge() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async {
                self.handingOffToThreeDS = true
                guard let completion = self.authorizationCompletion else {
                    cont.resume()
                    return
                }
                self.authorizationCompletion = nil
                self.challengeReady = { cont.resume() }
                completion(PKPaymentAuthorizationResult(status: .success, errors: nil))
            }
        }
    }

    private func completePassKit(with result: EngineResult) {
        guard let completion = authorizationCompletion else { return }
        authorizationCompletion = nil
        let status: PKPaymentAuthorizationStatus = result.status == .complete ? .success : .failure
        completion(PKPaymentAuthorizationResult(status: status, errors: nil))
    }

    package func paymentAuthorizationControllerDidRequestMerchantSessionUpdate(
        _ controller: PKPaymentAuthorizationController
    ) async -> PKPaymentRequestMerchantSessionUpdate {
        await requestMerchantSessionUpdate()
    }

    package func paymentAuthorizationControllerDidFinish(_ controller: PKPaymentAuthorizationController) {
        let ready = challengeReady
        challengeReady = nil
        controller.dismiss { [self] in
            releasePresentation()
            ready?()
        }
        if handingOffToThreeDS { return }
        guard !didProduceResult else { return }
        resolve(.init(status: .canceled, transaction: nil, errorCode: nil, errorMessage: nil))
    }
}

/// Closes the Apple Pay sheet before the surface's presenter shows the challenge.
/// PassKit draws above the app, so without this the challenge opens behind the sheet.
final class SheetHandoffPresenter: ThreeDSPresenter {
    private let inner: ThreeDSPresenter
    private weak var handler: ApplePayHandler?

    init(inner: ThreeDSPresenter, handler: ApplePayHandler?) {
        self.inner = inner
        self.handler = handler
    }

    func presentThreeDS(url: URL, isCrypto: Bool) async -> ThreeDSChallengeEnd {
        await handler?.relinquishSheetForChallenge()
        if Task.isCancelled { return .closedByPoll }
        return await inner.presentThreeDS(url: url, isCrypto: isCrypto)
    }

    func dismissThreeDS() {
        inner.dismissThreeDS()
    }
}

extension WalletContactParts {
    init(_ contact: PKContact) {
        let postal = contact.postalAddress
        let lines = postal?.street
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty } ?? []
        self.init(
            firstName: contact.name?.givenName ?? "",
            lastName: contact.name?.familyName ?? "",
            email: contact.emailAddress ?? "",
            phone: contact.phoneNumber?.stringValue ?? "",
            line1: lines.first ?? "",
            line2: lines.dropFirst().joined(separator: ", "),
            city: postal?.city ?? "",
            state: postal?.state ?? "",
            postalCode: postal?.postalCode ?? "",
            countryCode: (postal?.isoCountryCode ?? "").uppercased()
        )
    }
}
