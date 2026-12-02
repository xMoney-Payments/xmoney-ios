import Foundation
import OSLog

package protocol ThreeDSPresenter: AnyObject {
    func presentThreeDS(url: URL) async -> ThreeDSChallengeEnd
    /// `isCrypto` asks for a close confirmation, because closing the page does not stop a transfer the shopper started.
    /// Conformers implement one of the two presentation methods. Each default forwards to the other.
    func presentThreeDS(url: URL, isCrypto: Bool) async -> ThreeDSChallengeEnd
    /// The engine calls this one. A POST challenge carries form fields that Safari cannot send, so presenters that
    /// own a window override it. The default opens `challenge.url` through `presentThreeDS(url:isCrypto:)`.
    func presentThreeDS(challenge: ThreeDSChallenge, isCrypto: Bool) async -> ThreeDSChallengeEnd
    func dismissThreeDS()
}

extension ThreeDSPresenter {
    package func presentThreeDS(url: URL) async -> ThreeDSChallengeEnd {
        await presentThreeDS(url: url, isCrypto: false)
    }

    package func presentThreeDS(url: URL, isCrypto: Bool) async -> ThreeDSChallengeEnd {
        await presentThreeDS(url: url)
    }

    package func presentThreeDS(challenge: ThreeDSChallenge, isCrypto: Bool) async -> ThreeDSChallengeEnd {
        await presentThreeDS(url: challenge.url, isCrypto: isCrypto)
    }
}

package struct SheetState {
    package let sessionToken: String
    package let orderInfo: OrderPayloadInfo
    package let savedCards: [SavedCard]
    /// Site/config returned a usable Apple Pay merchant ID for this order.
    package let applePayAvailable: Bool
    /// PassKit reports this device can make Apple Pay payments.
    package let applePayReady: Bool
    package let nameCheckValidationEnabled: Bool
    /// Site `/config` returned `cryptoEnabled`. Combined with the merchant crypto flag before showing Pay with crypto.
    package let cryptoEnabled: Bool
    /// The account's customer-detail fields could not be loaded and the merchant collects details for card payments.
    /// Card, saved-card, and crypto Pay stay disabled. Apple Pay does not need the fields.
    package let fieldsUnavailable: Bool
    package let customerDetailsVisibility: CustomerDetailsVisibility
    /// Resolved prefill. Applied to ``personalDetails`` on the main actor after load.
    package let customerDetailsDefaults: PersonalDetailsValues
    /// Shared with the form so entered details survive rebuilds.
    package let personalDetails: PersonalDetailsProgress

    package init(
        sessionToken: String,
        orderInfo: OrderPayloadInfo,
        savedCards: [SavedCard],
        applePayAvailable: Bool,
        applePayReady: Bool = false,
        nameCheckValidationEnabled: Bool = false,
        cryptoEnabled: Bool = false,
        fieldsUnavailable: Bool = false,
        customerDetailsVisibility: CustomerDetailsVisibility = .inactive,
        customerDetailsDefaults: PersonalDetailsValues = PersonalDetailsValues(),
        personalDetails: PersonalDetailsProgress = PersonalDetailsProgress()
    ) {
        self.sessionToken = sessionToken
        self.orderInfo = orderInfo
        self.savedCards = savedCards
        self.applePayAvailable = applePayAvailable
        self.applePayReady = applePayReady
        self.nameCheckValidationEnabled = nameCheckValidationEnabled
        self.cryptoEnabled = cryptoEnabled
        self.fieldsUnavailable = fieldsUnavailable
        self.customerDetailsVisibility = customerDetailsVisibility
        self.customerDetailsDefaults = customerDetailsDefaults
        self.personalDetails = personalDetails
    }

    /// Crypto is offered when the site enables it and the order is one the backend accepts for crypto.
    /// Verify-card and recurring orders are rejected, so the option is hidden for them.
    package var isCryptoAvailable: Bool {
        Self.cryptoSupported(site: cryptoEnabled, orderInfo: orderInfo) && !fieldsUnavailable
    }

    package static func cryptoSupported(site cryptoEnabled: Bool, orderInfo: OrderPayloadInfo) -> Bool {
        cryptoEnabled && !orderInfo.isVerifyCard && !orderInfo.isRecurring
    }

    package func withSavedCards(_ cards: [SavedCard]) -> SheetState {
        SheetState(
            sessionToken: sessionToken,
            orderInfo: orderInfo,
            savedCards: cards,
            applePayAvailable: applePayAvailable,
            applePayReady: applePayReady,
            nameCheckValidationEnabled: nameCheckValidationEnabled,
            cryptoEnabled: cryptoEnabled,
            fieldsUnavailable: fieldsUnavailable,
            customerDetailsVisibility: customerDetailsVisibility,
            customerDetailsDefaults: customerDetailsDefaults,
            personalDetails: personalDetails
        )
    }

    package func withPersonalDetails(_ progress: PersonalDetailsProgress) -> SheetState {
        SheetState(
            sessionToken: sessionToken,
            orderInfo: orderInfo,
            savedCards: savedCards,
            applePayAvailable: applePayAvailable,
            applePayReady: applePayReady,
            nameCheckValidationEnabled: nameCheckValidationEnabled,
            cryptoEnabled: cryptoEnabled,
            fieldsUnavailable: fieldsUnavailable,
            customerDetailsVisibility: customerDetailsVisibility,
            customerDetailsDefaults: customerDetailsDefaults,
            personalDetails: progress
        )
    }
}

package final class PaymentEngine {
    private static let logger = Logger(subsystem: "com.xmoney.paymentsheet", category: "customer-details")
    private static let paymentLogger = Logger(subsystem: "com.xmoney.paymentsheet", category: "payment")

    package let configuration: PaymentConfig
    package let intent: PaymentIntent
    let env: PaymentEnvironment

    private let http: HTTPClient
    private let account: AccountService
    private let configService: ConfigService
    private let cards: CardsService
    private let wallets: DigitalWalletsService
    private let payment: PaymentService
    private let transactions: TransactionService
    private let inlineFields: InlineCheckoutFieldsService

    private var sessionToken: String = ""
    private var nameCheckValidationEnabled: Bool = false
    private var cryptoEnabled: Bool = false
    private var fieldsUnavailable: Bool = false
    private var cachedWalletParams: [String: WalletParams] = [:]
    package var customerDetailsVisibility: CustomerDetailsVisibility = .inactive

    package var onCardHolderVerification: ((CardHolderVerificationResult) -> Bool)?

    package convenience init(configuration: PaymentConfig, intent: PaymentIntent) throws {
        try self.init(configuration: configuration, intent: intent, http: HTTPClient())
    }

    init(configuration: PaymentConfig, intent: PaymentIntent, http: HTTPClient) throws {
        guard let env = PaymentEnvironment(publicKey: configuration.publicKey) else {
            throw PaymentError.invalidKey("Invalid public key")
        }
        self.configuration = configuration
        self.intent = intent
        self.env = env
        self.http = http
        self.account = AccountService(http: http, env: env)
        self.configService = ConfigService(http: http, env: env)
        self.cards = CardsService(http: http, env: env)
        self.wallets = DigitalWalletsService(http: http, env: env)
        self.payment = PaymentService(http: http, env: env)
        self.transactions = TransactionService(http: http, env: env)
        self.inlineFields = InlineCheckoutFieldsService(http: http, env: env)
        self.onCardHolderVerification = configuration.card.cardHolderVerification?.onCardHolderVerification
    }

    package func load() async throws -> SheetState {
        sessionToken = try await account.getSessionToken(
            orderPayload: intent.orderPayload,
            orderChecksum: intent.orderChecksum
        )

        let orderInfo = OrderPayloadDecoder.info(from: intent.orderPayload)

        let token = sessionToken
        let showSavedCards = configuration.card.savedCards.enabled
            && !orderInfo.isVerifyCard
            && !orderInfo.isRecurring
        let applePayEnabled = configuration.paymentMethods.applePay.enabled
        let configService = configService
        let cards = cards
        let wallets = wallets

        let customerFieldsSource = customerDetailFieldsSource()
        let inlineFields = inlineFields

        // No `async let` here: optimized builds abort in the runtime's task
        // allocator when these bindings finish (Xcode 16 and Xcode 26).
        var siteConfig = SiteConfig()
        var savedCards: [SavedCard] = []
        var applePayParams: WalletParams?
        var customerFields: [String] = []
        var fieldsFetchFailed = false
        await withTaskGroup(of: LoadPart.self) { group in
            group.addTask {
                do {
                    return .siteConfig(try await configService.getSiteConfig(sessionToken: token))
                } catch {
                    return .siteConfig(SiteConfig())
                }
            }
            group.addTask {
                guard showSavedCards else { return .savedCards([]) }
                do {
                    return .savedCards(try await cards.getCards(sessionToken: token))
                } catch {
                    return .savedCards([])
                }
            }
            group.addTask {
                guard applePayEnabled else { return .applePayParams(nil) }
                do {
                    return .applePayParams(
                        try await wallets.getParams(walletType: "applePay", sessionToken: token)
                    )
                } catch {
                    return .applePayParams(nil)
                }
            }
            group.addTask {
                switch customerFieldsSource {
                case .resolved(let fields):
                    return .customerFields(InlineFieldsResult(fields: fields, unavailable: false))
                case .inlineCheckout:
                    return .customerFields(await inlineFields.getFields(sessionToken: token))
                }
            }
            group.addTask {
                Subdivisions.warmUp()
                return .warmed
            }
            for await part in group {
                switch part {
                case .warmed: break
                case .siteConfig(let config): siteConfig = config
                case .savedCards(let list): savedCards = list
                case .applePayParams(let params): applePayParams = params
                case .customerFields(let result):
                    customerFields = result.fields
                    fieldsFetchFailed = result.unavailable
                }
            }
        }
        // Apple Pay does not need the fields, so a failed fetch still loads the sheet. Card, saved-card, and
        // crypto Pay stay disabled because the required details cannot be collected.
        let blocksCardPayments = fieldsFetchFailed && configuration.customerDetails.card
        nameCheckValidationEnabled = siteConfig.nameCheckValidationEnabled
        cryptoEnabled = siteConfig.cryptoEnabled
        self.fieldsUnavailable = blocksCardPayments
        #if DEBUG
        if configuration.paymentMethods.crypto.enabled, !siteConfig.cryptoEnabled {
            Self.paymentLogger.error(
                "Crypto is enabled in PaymentConfig but /config did not return cryptoEnabled. Hiding Pay with crypto."
            )
        }
        #endif
        let visibility = CustomerDetailsVisibility.resolve(fields: customerFields)
        customerDetailsVisibility = visibility
        let defaults = CustomerDetailsResolver.resolve(
            configuration.customerDetails.defaultValues,
            visibility: visibility
        )

        var applePayAvailable = false
        if let params = applePayParams, let merchantId = params.merchantId, !merchantId.isEmpty {
            cachedWalletParams["applePay"] = params
            applePayAvailable = true
        }
        let applePayReady = applePayAvailable && DigitalWalletFactory.canMakePayments()

        return SheetState(
            sessionToken: sessionToken,
            orderInfo: orderInfo,
            savedCards: savedCards,
            applePayAvailable: applePayAvailable,
            applePayReady: applePayReady,
            nameCheckValidationEnabled: nameCheckValidationEnabled,
            cryptoEnabled: cryptoEnabled,
            fieldsUnavailable: blocksCardPayments,
            customerDetailsVisibility: visibility,
            customerDetailsDefaults: defaults
        )
    }

    package func submitNewCard(
        _ card: CardInput,
        presenter: ThreeDSPresenter,
        customerDetails: CustomerDetails? = nil
    ) async throws -> EngineResult {
        try requireCustomerDetails(customerDetails)
        if let verification = configuration.card.cardHolderVerification {
            if !nameCheckValidationEnabled {
                throw PaymentError.cardHolderVerification(PaymentError.nameCheckNotEnabled)
            }
            guard let currency = OrderPayloadDecoder.info(from: intent.orderPayload).currency else {
                throw PaymentError.payment("Missing currency for card holder verification")
            }
            let result = try await account.validateAccount(
                card: card,
                name: verification.name,
                currency: currency,
                sessionToken: sessionToken
            )
            let callback = onCardHolderVerification ?? verification.onCardHolderVerification
            let accepted = await MainActor.run { callback(result) }
            if !accepted {
                return EngineResult(
                    status: .failed,
                    transaction: nil,
                    errorCode: "CARD_HOLDER_VERIFICATION",
                    errorMessage: PaymentError.verificationRejected
                )
            }
        }
        let fields = payment.cardFields(
            card: card,
            orderPayload: intent.orderPayload,
            orderChecksum: intent.orderChecksum,
            customerDetails: customerDetails
        )
        return try await submit(fields: fields, presenter: presenter)
    }

    package func submitSavedCard(
        cardId: String,
        presenter: ThreeDSPresenter,
        customerDetails: CustomerDetails? = nil
    ) async throws -> EngineResult {
        try requireCustomerDetails(customerDetails)
        let fields = payment.savedCardFields(
            cardId: cardId,
            orderPayload: intent.orderPayload,
            orderChecksum: intent.orderChecksum,
            customerDetails: customerDetails
        )
        return try await submit(fields: fields, presenter: presenter)
    }

    package func submitWallet(
        walletType: String,
        token: String,
        presenter: ThreeDSPresenter,
        customerDetails: CustomerDetails? = nil
    ) async throws -> EngineResult {
        if configuration.customerDetails.applePay, customerDetailsVisibility.isActive,
           !CustomerDetailsResolver.validationErrors(for: customerDetails, visibility: customerDetailsVisibility).isEmpty {
            throw PaymentError.invalidCustomerDetails
        }
        let fields = payment.walletFields(
            walletType: walletType,
            token: token,
            orderPayload: intent.orderPayload,
            orderChecksum: intent.orderChecksum,
            customerDetails: customerDetails
        )
        return try await submit(fields: fields, presenter: presenter)
    }

    package func submitCrypto(
        presenter: ThreeDSPresenter,
        customerDetails: CustomerDetails? = nil
    ) async throws -> EngineResult {
        let orderInfo = OrderPayloadDecoder.info(from: intent.orderPayload)
        guard configuration.paymentMethods.crypto.enabled,
              SheetState.cryptoSupported(site: cryptoEnabled, orderInfo: orderInfo),
              !fieldsUnavailable else {
            throw PaymentError.payment(PaymentError.cryptoNotEnabled)
        }
        try requireCustomerDetails(customerDetails)
        let fields = payment.cryptoFields(
            orderPayload: intent.orderPayload,
            orderChecksum: intent.orderChecksum,
            customerDetails: customerDetails
        )
        return try await submit(fields: fields, presenter: presenter)
    }

    package func walletParams(walletType: String) async throws -> WalletParams {
        if let cached = cachedWalletParams[walletType] {
            return cached
        }
        let params = try await wallets.getParams(walletType: walletType, sessionToken: sessionToken)
        cachedWalletParams[walletType] = params
        return params
    }

    package func deleteSavedCard(cardId: String) async throws {
        try await cards.deleteCard(cardId: cardId, sessionToken: sessionToken)
    }

    package func refreshSavedCards() async throws -> [SavedCard] {
        let orderInfo = OrderPayloadDecoder.info(from: intent.orderPayload)
        let showSavedCards = configuration.card.savedCards.enabled
            && !orderInfo.isVerifyCard
            && !orderInfo.isRecurring
        guard showSavedCards else { return [] }
        return try await cards.getCards(sessionToken: sessionToken)
    }

    private func requireCustomerDetails(_ details: CustomerDetails?) throws {
        guard configuration.customerDetails.card else { return }
        // The account's field list could not be loaded, so what to collect is unknown. Nothing is sent.
        if fieldsUnavailable { throw PaymentError.customerDetailsInvalid("Customer details are unavailable") }
        guard customerDetailsVisibility.isActive else { return }
        guard let details else { throw PaymentError.invalidCustomerDetails }
        let visibility = customerDetailsVisibility
        let values = CustomerDetailsResolver.formValues(from: details, visibility: visibility)
        guard CustomerDetailsValidator.validate(values, visibility: visibility).isEmpty else {
            throw PaymentError.invalidCustomerDetails
        }
    }

    private func customerDetailFieldsSource() -> CustomerFieldsSource {
        guard configuration.customerDetails.isAnyEnabled else { return .resolved([]) }
        if let fields = configuration.customerDetails.fields {
            let resolved = CustomerDetailsResolver.inlineCheckoutFields(fields)
            if resolved.isEmpty {
                Self.logger.debug("[customer-details] customerDetails.fields has every field disabled.")
            }
            return .resolved(resolved)
        }
        return .inlineCheckout
    }

    package func validateApplePayMerchant(validationURL: String) async throws -> [String: Any] {
        try await wallets.validateMerchant(validationURL: validationURL, sessionToken: sessionToken)
    }

    private func submit(fields: [String: String], presenter: ThreeDSPresenter) async throws -> EngineResult {
        let kind = PaymentKind.kind(fields: fields)
        Self.paymentLogger.debug("submit \(kind, privacy: .public)")
        let response: ConfirmPaymentResponse
        do {
            response = try await payment.confirmPayment(fields: fields)
        } catch {
            Self.paymentLogger.error(
                "submit \(kind, privacy: .public) failed before a payment result: \(String(describing: error), privacy: .private)"
            )
            throw error
        }
        let parsed: PaymentService.ParsedResponse
        do {
            parsed = try payment.parse(response)
        } catch {
            Self.paymentLogger.error(
                "submit \(kind, privacy: .public) response parse failed code=\(response.code ?? -1) status=\(response.status ?? "", privacy: .public) error=\(String(describing: error), privacy: .private)"
            )
            throw error
        }
        Self.paymentLogger.debug(
            "submit \(kind, privacy: .public) accepted transaction=\(parsed.transactionId ?? "", privacy: .private)"
        )

        switch parsed.submission {
        case let .needs3DS(challenge):
            let transactionId = try requireTransactionIdForThreeDS(parsed.transactionId)
            return try await handleThreeDSWithBackgroundRefresh(
                challenge: challenge,
                transactionId: transactionId,
                presenter: presenter,
                isCrypto: kind == "crypto"
            )

        case .redirect:
            return try await resolveByPolling(transactionId: parsed.transactionId)

        case let .transaction(id):
            return try await resolveByPolling(transactionId: id)
        }
    }

    private func resolveByPolling(transactionId: String?) async throws -> EngineResult {
        guard let transactionId else {
            throw PaymentError.payment("Missing transaction id")
        }
        let tx = try await transactions.poll(transactionId: transactionId, sessionToken: sessionToken)
        return resultFromTransaction(tx)
    }

    private enum LoadPart {
        case siteConfig(SiteConfig)
        case savedCards([SavedCard])
        case applePayParams(WalletParams?)
        case customerFields(InlineFieldsResult)
        case warmed
    }

    private enum CustomerFieldsSource {
        case resolved([String])
        case inlineCheckout
    }

    private enum ThreeDSEvent {
        case pollResult(Result<EngineResult, Error>)
        case challengeFinished(ThreeDSChallengeEnd)
    }

    private func handleThreeDSWithBackgroundRefresh(
        challenge: ThreeDSChallenge,
        transactionId: String,
        presenter: ThreeDSPresenter,
        isCrypto: Bool = false
    ) async throws -> EngineResult {
        let pollTask = Task {
            try await self.resolveByPolling(transactionId: transactionId)
        }
        let challengeTask = Task {
            await presenter.presentThreeDS(challenge: challenge, isCrypto: isCrypto)
        }

        defer {
            pollTask.cancel()
            challengeTask.cancel()
        }

        return try await withThrowingTaskGroup(of: ThreeDSEvent.self) { group in
            group.addTask {
                do {
                    return .pollResult(.success(try await pollTask.value))
                } catch is CancellationError {
                    return .pollResult(.failure(CancellationError()))
                } catch {
                    return .pollResult(.failure(error))
                }
            }
            group.addTask {
                .challengeFinished(await challengeTask.value)
            }

            while let event = try await group.next() {
                switch event {
                case .pollResult(.success(let result)):
                    presenter.dismissThreeDS()
                    challengeTask.cancel()
                    group.cancelAll()
                    return result
                case .pollResult(.failure(let error)):
                    if error is CancellationError { continue }
                    presenter.dismissThreeDS()
                    challengeTask.cancel()
                    group.cancelAll()
                    throw error
                case .challengeFinished(let end):
                    switch threeDSChallengeFollowUp(end) {
                    case .waitForPoll:
                        break
                    case .reconcileCancel(let grace):
                        return await reconcileCanceledThreeDS(
                            fetchTransaction: {
                                try await self.transactions.getTransaction(
                                    id: transactionId,
                                    sessionToken: self.sessionToken
                                )
                            },
                            pollTask: pollTask,
                            graceNanoseconds: grace
                        )
                    case .throwThreeDS(let message):
                        presenter.dismissThreeDS()
                        challengeTask.cancel()
                        group.cancelAll()
                        throw PaymentError.threeDS(message)
                    case .throwThreeDSUnlessComplete(let message):
                        presenter.dismissThreeDS()
                        challengeTask.cancel()
                        group.cancelAll()
                        if let tx = try? await self.transactions.getTransaction(
                            id: transactionId,
                            sessionToken: self.sessionToken
                        ), isTransactionComplete(tx) {
                            pollTask.cancel()
                            return resultFromTransaction(tx)
                        }
                        pollTask.cancel()
                        throw PaymentError.threeDS(message)
                    }
                }
            }
            throw PaymentError.payment("3DS flow ended unexpectedly")
        }
    }
}
