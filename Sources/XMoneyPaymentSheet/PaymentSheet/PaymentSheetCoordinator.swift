import UIKit
#if canImport(XMoneyCore)
import XMoneyCore
import XMoneyPaymentElement
import XMoneyApplePay
#endif

@MainActor
package final class PaymentSheetCoordinator: NSObject, PaymentSheetViewControllerDelegate, ThreeDSPresenter {
    private let session: PaymentSession
    private let config: PaymentConfig
    private let onEvent: (PaymentSheetEvent) -> Void
    private let completion: (EngineResult) -> Void

    private weak var presenter: UIViewController?
    private weak var sheetVC: PaymentSheetViewController?
    private weak var presentedNav: UINavigationController?
    private var threeDSSession: ThreeDSSafariController?
    private var didComplete = false
    private var isClosing = false
    private var sheetTransitioningDelegate: PaymentSheetTransitioningDelegate?
    private var loadTask: Task<Void, Never>?
    private var paymentTask: Task<Void, Never>?

    package var isProcessing: Bool { session.isProcessing }

    package init(
        configuration: PaymentConfig,
        intent: PaymentIntent,
        onEvent: @escaping (PaymentSheetEvent) -> Void,
        completion: @escaping (EngineResult) -> Void
    ) throws {
        ApplePay.register()
        self.config = configuration
        self.session = try PaymentSession(configuration: configuration, intent: intent)
        self.onEvent = onEvent
        self.completion = completion
    }

    package func present(from presenter: UIViewController) {
        self.presenter = presenter

        let loading = PaymentSheetLoadingViewController(config: config)

        let nav = UINavigationController(rootViewController: loading)
        nav.setNavigationBarHidden(true, animated: false)
        nav.overrideUserInterfaceStyle = UIHelpers.overrideStyle(for: config)

        let theme = CheckoutTheme.resolve(
            config: config,
            isDark: UIHelpers.isDarkMode(config: config, traitCollection: presenter.traitCollection)
        )
        let transitioning = PaymentSheetTransitioningDelegate()
        transitioning.heightProvider = loading
        transitioning.cornerRadius = theme.sheetCornerRadius
        transitioning.dimmingColor = theme.scrim
        transitioning.canDismiss = { [weak self] in
            guard let self else { return false }
            // An open details page does not block dismissal; the draft is cleared with the sheet.
            return !self.session.isProcessing
        }
        transitioning.onRequestClose = { [weak self] in
            self?.requestClose()
        }
        self.sheetTransitioningDelegate = transitioning

        loading.onContentSizeChange = { [weak transitioning] in
            transitioning?.presentationController?.updateLayout(animated: true)
        }

        nav.view.backgroundColor = theme.background
        nav.modalPresentationStyle = .custom
        nav.transitioningDelegate = transitioning
        nav.delegate = self
        self.presentedNav = nav
        presenter.present(nav, animated: true)
        nav.presentationController?.delegate = self

        loadTask?.cancel()
        loadTask = Task { @MainActor in
            do {
                let state = try await session.bind(intent: session.intent)
                guard self.presentedNav === nav, nav.presentingViewController != nil else { return }
                let sheet = PaymentSheetViewController(config: config, state: state)
                sheet.delegate = self
                self.sheetVC = sheet
                // Stay on the coin height until the form and Apple Pay mark have painted.
                // Layout callbacks during that wait must not grow the sheet.
                var surfaceRevealed = false
                sheet.onContentSizeChange = { [weak transitioning] in
                    guard surfaceRevealed else { return }
                    transitioning?.presentationController?.updateLayout(animated: true)
                }
                nav.setViewControllers([sheet], animated: false)
                sheet.view.accessibilityElementsHidden = true
                let cover = UIView()
                cover.translatesAutoresizingMaskIntoConstraints = false
                cover.backgroundColor = theme.background
                let coverLoader = XCoinFlipLoaderView(color: CheckoutTheme.brandPrimary, size: 72)
                coverLoader.translatesAutoresizingMaskIntoConstraints = false
                cover.addSubview(coverLoader)
                nav.view.addSubview(cover)
                let coverPins = [
                    cover.topAnchor.constraint(equalTo: nav.view.topAnchor),
                    cover.leadingAnchor.constraint(equalTo: nav.view.leadingAnchor),
                    cover.trailingAnchor.constraint(equalTo: nav.view.trailingAnchor),
                    cover.bottomAnchor.constraint(equalTo: nav.view.bottomAnchor),
                ]
                NSLayoutConstraint.activate(coverPins)
                NSLayoutConstraint.activate([
                    coverLoader.centerXAnchor.constraint(equalTo: cover.centerXAnchor),
                    coverLoader.centerYAnchor.constraint(equalTo: cover.safeAreaLayoutGuide.centerYAnchor),
                ])
                // Full width at the loader height is enough for PassKit to paint.
                nav.view.layoutIfNeeded()
                sheet.view.layoutIfNeeded()
                await sheet.waitUntilSurfaceDrawn()
                guard self.presentedNav === nav, nav.presentingViewController != nil, !Task.isCancelled else {
                    return
                }
                surfaceRevealed = true
                sheet.view.accessibilityElementsHidden = false
                transitioning.heightProvider = sheet
                NSLayoutConstraint.deactivate(coverPins)
                cover.removeFromSuperview()
                guard let presentation = transitioning.presentationController else {
                    self.onEvent(.ready)
                    return
                }
                presentation.updateLayout(animated: true) { [weak self, weak nav] in
                    guard let self, let nav, self.presentedNav === nav else { return }
                    self.onEvent(.ready)
                }
            } catch is CancellationError {
                return
            } catch let error as PaymentError {
                nav.dismiss(animated: true) {
                    self.finish(.failed(error))
                }
            } catch {
                nav.dismiss(animated: true) {
                    self.finish(.failed(.load(error.localizedDescription)))
                }
            }
        }
    }

    package func dismiss() {
        requestClose()
    }

    package func requestClose() {
        if session.isProcessing || didComplete || isClosing {
            return
        }
        isClosing = true
        loadTask?.cancel()
        dismissSheet(
            animated: true,
            result: .init(status: .canceled, transaction: nil, errorCode: nil, errorMessage: nil)
        )
    }

    private func dismissSheet(animated: Bool, result: EngineResult?, completion: (() -> Void)? = nil) {
        let finishAfter: () -> Void = { [weak self] in
            self?.presentedNav = nil
            self?.sheetVC = nil
            self?.sheetTransitioningDelegate = nil
            self?.session.clearPersonalDetails()
            if let result {
                self?.finish(result)
            }
            completion?()
        }
        let host = presentedNav ?? sheetVC?.navigationController ?? sheetVC
        guard let host, host.presentingViewController != nil else {
            finishAfter()
            return
        }
        host.dismiss(animated: animated, completion: finishAfter)
    }

    private func finish(_ result: EngineResult) {
        guard !didComplete else { return }
        didComplete = true
        Task { @MainActor in
            self.completion(result)
        }
    }

    private func run(_ operation: @escaping () async -> EngineResult) {
        guard !didComplete, session.isInteractionEnabled else { return }
        onEvent(.processing(true))
        sheetVC?.setProcessing(true)
        presentedNav?.isModalInPresentation = true
        paymentTask?.cancel()
        paymentTask = Task { @MainActor in
            let result = await operation()
            // A cancel before authorization, or a failure raised before anything was sent, leaves the order usable.
            if (result.status == .canceled || result.status == .failed) && !session.isOrderConsumed {
                self.onEvent(.processing(false))
                self.sheetVC?.setProcessing(false)
                self.presentedNav?.isModalInPresentation = false
                if result.status == .failed {
                    self.sheetVC?.showNotice(result.errorMessage)
                }
                return
            }
            self.dismissSheet(animated: true, result: result)
        }
    }

    // MARK: - PaymentSheetViewControllerDelegate

    package func sheetDidTapPayWithCard(_ input: CardInput, customerDetails: CustomerDetails?) {
        run { await self.session.submitNewCard(input, presenter: self, customerDetails: customerDetails) }
    }

    package func sheetDidSelectSavedCard(_ card: SavedCard, customerDetails: CustomerDetails?) {
        run { await self.session.submitSavedCard(cardId: card.id, presenter: self, customerDetails: customerDetails) }
    }

    package func sheetDidTapPayWithCrypto(customerDetails: CustomerDetails?) {
        run { await self.session.submitCrypto(presenter: self, customerDetails: customerDetails) }
    }

    package func sheetDidTapPersonalDetails() {
        guard let sheetVC else { return }
        let details = PersonalDetailsFlow.make(
            config: config,
            visibility: sheetVC.customerDetailsVisibility,
            progress: sheetVC.personalDetailsProgress,
            onFinished: { [weak sheetVC] in
                sheetVC?.hidePersonalDetails(refreshRow: true)
            }
        )
        details.showsFooterHairline = true
        let width = sheetVC.view.bounds.width > 0 ? sheetVC.view.bounds.width : UIScreen.main.bounds.width
        details.prepareForPresentation(width: width)
        sheetVC.showPersonalDetails(details)
    }

    package func sheetDidTapApplePay() {
        guard let authorizer = session.makeWalletAuthorizer(presenter: self) else { return }
        run { await self.session.startWallet(authorizer) }
    }

    package func sheetDidTapDeleteSavedCard(_ card: SavedCard) async throws {
        guard session.isInteractionEnabled else { return }
        let state = try await session.deleteSavedCard(cardId: card.id)
        self.sheetVC?.update(state: state)
    }

    package func sheetDidCancel() {
        requestClose()
    }

    // MARK: - ThreeDSPresenter

    package func presentThreeDS(url: URL, isCrypto: Bool) async -> ThreeDSChallengeEnd {
        let session = ThreeDSSafariController(locale: config.options.locale, isCrypto: isCrypto)
        threeDSSession = session
        let end = await session.present(url: url, from: sheetVC)
        if case .userCanceled = end {
            sheetVC?.setAwaitingCancelCheck(true)
        }
        return end
    }

    package func dismissThreeDS() {
        Task { @MainActor in
            self.threeDSSession?.dismiss()
            self.threeDSSession = nil
        }
    }
}

extension PaymentSheetCoordinator: UINavigationControllerDelegate {
    package func navigationController(
        _ navigationController: UINavigationController,
        willShow viewController: UIViewController,
        animated: Bool
    ) {
        guard !animated, let provider = viewController as? PaymentSheetHeightProviding else { return }
        sheetTransitioningDelegate?.heightProvider = provider
        sheetTransitioningDelegate?.presentationController?.updateLayout(animated: false)
    }
}

extension PaymentSheetCoordinator: UIAdaptivePresentationControllerDelegate {
    package func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        requestClose()
    }

    package func presentationControllerShouldDismiss(_ presentationController: UIPresentationController) -> Bool {
        !session.isProcessing
    }
}
