import UIKit
import PassKit
#if canImport(XMoneyCore)
import XMoneyCore
#endif

package final class PaymentFormView: UIView {
    package struct ContentInsets: Equatable {
        package var horizontal: CGFloat
        package var top: CGFloat
        package var bottom: CGFloat

        package init(horizontal: CGFloat, top: CGFloat, bottom: CGFloat) {
            self.horizontal = horizontal
            self.top = top
            self.bottom = bottom
        }

        package static let embedded = ContentInsets(horizontal: 0, top: 0, bottom: 0)
        package static let sheet = ContentInsets(horizontal: 16, top: 16, bottom: 16)
    }

    package enum MethodSelection: Equatable {
        case saved(String)
        case newCard
        case crypto
    }

    package var onPayCard: ((CardInput, CustomerDetails?) -> Void)?
    package var onSelectSaved: ((SavedCard, CustomerDetails?) -> Void)?
    package var onPayCrypto: ((CustomerDetails?) -> Void)?
    package var onDeleteSaved: ((SavedCard) async throws -> Void)?
    package var onApplePay: (() -> Void)?
    package var onOpenPersonalDetails: (() -> Void)?
    package var onContentSizeChange: (() -> Void)?
    package var onEditingSavedCardsChange: ((Bool) -> Void)?

    private var config: PaymentConfig
    private var state: SheetState
    private let contentInsets: ContentInsets
    private let contentStack = UIStackView()
    private let rootStack = UIStackView()
    private let payButton = PayCTAButton()
    private var cardForm: CardFormView?
    private var walletButton: PKPaymentButton?
    private var orDivider: UIView?
    private var savedCardsEditHeader: UIView?
    private var personalDetailsRow: PersonalDetailsEntryRow?
    private var methodContainer: PaymentMethodContainerView?
    private var cardPanel: PayWithCardPanelView?
    private var cryptoPanel: CryptoOptionPanel?
    private var selection: MethodSelection
    private var isProcessing = false
    /// Shopper left the challenge. The button stays locked while the status check runs.
    private var awaitingCancelCheck = false
    private var isUpdatingOrder = false
    private var isOrderConsumed = false
    private var isEditingSavedCards = false
    private var pendingDeleteId: String?
    private var isDeletingSavedCard = false
    private var poweredFooter: PoweredByFooterView?
    private var sheetScrollView: UIScrollView?
    private var rootBottomConstraint: NSLayoutConstraint?
    /// Cached content height — never measure via `systemLayoutSizeFitting` inside
    /// `intrinsicContentSize` (re-entrant Auto Layout → EXC_BAD_ACCESS).
    private var cachedContentHeight: CGFloat = 280
    private var isMeasuringHeight = false

    /// Hidden for verify-card and recurring orders: the backend rejects crypto for them.
    private var showsCrypto: Bool {
        config.paymentMethods.crypto.enabled && state.isCryptoAvailable
    }

    /// Message from the last failed submit that did not consume the order.
    private var submitNotice: String?
    private var noticeRow: ErrorRowView?

    private var inlineNotice: String? {
        if state.fieldsUnavailable {
            return Strings.text("sheet.fieldsUnavailable", locale: config.options.locale)
        }
        return submitNotice
    }

    /// Card, saved-card, and crypto Pay need the account's customer-detail fields. Apple Pay does not.
    private var blocksNonWalletPay: Bool { state.fieldsUnavailable }

    private var theme: CheckoutTheme {
        CheckoutTheme.resolve(
            config: config,
            isDark: UIHelpers.isDarkMode(config: config, traitCollection: traitCollection),
            contentSizeScale: UIHelpers.contentSizeScale(traitCollection),
            increasedContrast: UIHelpers.increasedContrast(traitCollection)
        )
    }

    package init(
        config: PaymentConfig,
        state: SheetState,
        contentInsets: ContentInsets = .embedded
    ) {
        self.config = config
        self.state = state
        self.contentInsets = contentInsets
        if let first = state.savedCards.first {
            selection = .saved(first.id)
        } else {
            selection = .newCard
        }
        super.init(frame: .zero)
        buildLayout()
        applySelection(animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    package override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if UIHelpers.traitsAffectingThemeChanged(traitCollection, from: previousTraitCollection) {
            rebuild()
        }
    }

    package func update(state: SheetState) {
        self.state = state
        if case let .saved(id) = selection, !state.savedCards.contains(where: { $0.id == id }) {
            if let first = state.savedCards.first {
                selection = .saved(first.id)
            } else {
                selection = .newCard
                isEditingSavedCards = false
            }
        }
        if state.savedCards.isEmpty {
            isEditingSavedCards = false
            pendingDeleteId = nil
        } else if let pending = pendingDeleteId, !state.savedCards.contains(where: { $0.id == pending }) {
            pendingDeleteId = nil
        }
        rebuild()
    }

    package func applyConfig(_ config: PaymentConfig) {
        self.config = config
        applyPageFill()
        poweredFooter?.apply(theme: theme, locale: config.options.locale)
        rebuild()
        updatePayButtonAppearance()
    }

    package func setProcessing(_ processing: Bool) {
        let starting = processing && !isProcessing
        isProcessing = processing
        if !processing || starting {
            awaitingCancelCheck = false
        }
        if starting, submitNotice != nil {
            submitNotice = nil
            if let row = noticeRow {
                contentStack.removeArrangedSubview(row)
                row.removeFromSuperview()
                noticeRow = nil
                publishHeightChange()
            }
        }
        syncInteractionEnabled()
        updatePayButtonAppearance()
    }

    /// Switches the locked pay button from “Processing...” to “Please wait...”.
    package func setAwaitingCancelCheck(_ waiting: Bool) {
        awaitingCancelCheck = waiting
        updatePayButtonAppearance()
    }

    /// Locks Pay / wallet without swapping the title to “Processing...”.
    /// Charge in flight uses ``setProcessing(_:)`` instead.
    package func setUpdatingOrder(_ updating: Bool) {
        isUpdatingOrder = updating
        syncInteractionEnabled()
        updatePayButtonAppearance()
    }

    /// Shows `message` above the payment methods, or clears it when nil.
    /// Used when a submit failed before anything was sent and the order is still usable.
    package func showNotice(_ message: String?) {
        guard submitNotice != message else { return }
        submitNotice = message
        rebuild()
    }

    package func setOrderConsumed(_ consumed: Bool) {
        isOrderConsumed = consumed
        syncInteractionEnabled()
        updatePayButtonAppearance()
    }

    private var interactionEnabled: Bool {
        !isProcessing && !isUpdatingOrder && !isOrderConsumed
    }

    private var payEnabled: Bool { interactionEnabled && !blocksNonWalletPay }

    private func syncInteractionEnabled() {
        isUserInteractionEnabled = interactionEnabled
    }

    package func preferredHeight(forWidth width: CGFloat) -> CGFloat {
        refreshCachedHeight(forWidth: width)
        return cachedContentHeight
    }

    package var contentHeight: CGFloat { cachedContentHeight }

    /// Fields scroller used by the payment sheet. Nil for the embedded element.
    package var contentScrollView: UIScrollView? { sheetScrollView }

    /// Card form has a real size, and the Apple Pay button has drawn when the
    /// order offers it. Returns after a short cap if PassKit never paints.
    /// Returns `false` when the form or the wallet button is not in a window,
    /// including when a rebuild replaced the button during the wait.
    @discardableResult
    package func waitUntilSurfaceDrawn(timeout: TimeInterval = 2) async -> Bool {
        layoutIfNeeded()
        if let walletButton {
            return await SurfacePaint.waitUntilButtonDrawn(walletButton, timeout: timeout)
        }
        return await SurfacePaint.waitUntilLaidOut(self, timeout: timeout)
    }

    var isLockedForTesting: Bool { !interactionEnabled }
    var walletButtonForTesting: UIView? { walletButton }

    package override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: cachedContentHeight)
    }

    package override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0 else { return }
        let previous = cachedContentHeight
        refreshCachedHeight(forWidth: bounds.width)
        if abs(cachedContentHeight - previous) > 1 {
            // Defer invalidation — never invalidate during an active layout pass.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.invalidateIntrinsicContentSize()
                self.onContentSizeChange?()
            }
        }
    }

    private func refreshCachedHeight(forWidth width: CGFloat) {
        guard !isMeasuringHeight else { return }
        isMeasuringHeight = true
        defer { isMeasuringHeight = false }

        // Fit the content stack and the footer on their own. Fitting rootStack follows
        // the scroll view, and that view's height is the current sheet frame, so a tall
        // pass would cache the cap and the sheet would never shrink back to the content.
        let targetWidth = max(width, 1)
        let fieldsWidth = max(width - contentInsets.horizontal * 2, 1)
        let fieldsHeight = contentStack.systemLayoutSizeFitting(
            CGSize(width: fieldsWidth, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        ).height
        let footer = rootStack.arrangedSubviews.last
        let footerHeight = footer?.systemLayoutSizeFitting(
            CGSize(width: targetWidth, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        ).height ?? 0
        cachedContentHeight = max(ceil(fieldsHeight + footerHeight + contentInsets.top + contentInsets.bottom), 160)
    }

    private func rebuild() {
        let draft = cardForm?.draft
        let showingErrors = cardForm?.hasVisibleErrors ?? false
        contentStack.arrangedSubviews.forEach {
            contentStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        cardForm = nil
        walletButton = nil
        personalDetailsRow = nil
        methodContainer = nil
        cardPanel = nil
        cryptoPanel = nil
        noticeRow = nil
        if selection == .crypto, !showsCrypto {
            selection = state.savedCards.first.map { .saved($0.id) } ?? .newCard
        }
        buildContent()
        if let draft {
            cardForm?.restore(draft)
        }
        if showingErrors {
            cardForm?.relocalizeVisibleErrors()
        }
        applySelection(animated: false)
    }

    private var isEmbedded: Bool { contentInsets == .embedded }

    private func applyPageFill() {
        if isEmbedded {
            backgroundColor = .clear
            isOpaque = false
        } else {
            backgroundColor = theme.background
            isOpaque = true
        }
    }

    private func buildLayout() {
        let t = theme
        applyPageFill()

        contentStack.axis = .vertical
        contentStack.spacing = 12
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        payButton.translatesAutoresizingMaskIntoConstraints = false
        payButton.onTap = { [weak self] in self?.payTapped() }
        payButton.isHidden = hidesPayButton
        payButton.apply(theme: t, title: "", processing: false, enabled: true)

        let powered = PoweredByFooterView(theme: t, locale: config.options.locale)
        poweredFooter = powered

        let contentWrap = UIView()
        contentWrap.translatesAutoresizingMaskIntoConstraints = false
        contentWrap.addSubview(contentStack)
        NSLayoutConstraint.activate([
            contentStack.topAnchor.constraint(equalTo: contentWrap.topAnchor),
            contentStack.leadingAnchor.constraint(equalTo: contentWrap.leadingAnchor, constant: contentInsets.horizontal),
            contentStack.trailingAnchor.constraint(equalTo: contentWrap.trailingAnchor, constant: -contentInsets.horizontal),
            contentStack.bottomAnchor.constraint(equalTo: contentWrap.bottomAnchor),
        ])

        let footerInner = UIStackView(arrangedSubviews: [payButton, powered])
        footerInner.axis = .vertical
        footerInner.spacing = 12
        footerInner.translatesAutoresizingMaskIntoConstraints = false

        let footerWrap = UIView()
        footerWrap.translatesAutoresizingMaskIntoConstraints = false
        footerWrap.addSubview(footerInner)

        var footerConstraints: [NSLayoutConstraint] = [
            footerInner.leadingAnchor.constraint(equalTo: footerWrap.leadingAnchor, constant: contentInsets.horizontal),
            footerInner.trailingAnchor.constraint(equalTo: footerWrap.trailingAnchor, constant: -contentInsets.horizontal),
            footerInner.bottomAnchor.constraint(equalTo: footerWrap.bottomAnchor),
        ]
        footerConstraints.append(
            footerInner.topAnchor.constraint(equalTo: footerWrap.topAnchor, constant: 12)
        )
        NSLayoutConstraint.activate(footerConstraints)

        if !isEmbedded {
            footerWrap.backgroundColor = t.background
            footerWrap.setContentCompressionResistancePriority(.required, for: .vertical)
            footerWrap.setContentHuggingPriority(.required, for: .vertical)
            let scroll = SheetFieldScrollView()
            scroll.alwaysBounceVertical = false
            scroll.bounces = false
            scroll.isScrollEnabled = false
            scroll.showsVerticalScrollIndicator = false
            scroll.showsHorizontalScrollIndicator = false
            scroll.contentInsetAdjustmentBehavior = .never
            scroll.translatesAutoresizingMaskIntoConstraints = false
            scroll.onLayout = { [weak self] in
                self?.updateSheetScrollability()
            }
            scroll.addSubview(contentWrap)
            let heightMatch = scroll.heightAnchor.constraint(equalTo: contentWrap.heightAnchor)
            // Below the footer's required resistance, so a capped sheet shrinks the fields
            // and leaves the pay button pinned. Still above fittingSizeLevel, so the
            // uncapped sheet reports the full content height.
            heightMatch.priority = .defaultHigh
            NSLayoutConstraint.activate([
                contentWrap.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
                contentWrap.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
                contentWrap.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
                contentWrap.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
                contentWrap.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
                heightMatch,
            ])
            scroll.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
            scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
            sheetScrollView = scroll
        }

        rootStack.axis = .vertical
        rootStack.spacing = 0
        rootStack.alignment = .fill
        rootStack.addArrangedSubview(sheetScrollView ?? contentWrap)
        rootStack.addArrangedSubview(footerWrap)
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rootStack)

        // Below required so UIKit's transient 0x0 layout pass doesn't log conflicts.
        let bottom = rootStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -contentInsets.bottom)
        // Embedded hosts own the height and apply it a frame later. A high-priority bottom pin
        // squeezes the details row while that height is still the previous one.
        bottom.priority = isEmbedded ? .defaultLow - 1 : UILayoutPriority(999)
        rootBottomConstraint = bottom
        let trailing = rootStack.trailingAnchor.constraint(equalTo: trailingAnchor)
        trailing.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: topAnchor, constant: contentInsets.top),
            rootStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            trailing,
            bottom,
        ])

        buildContent()
    }

    /// Pins the footer 16pt above the sheet edge. The home indicator is not added on top.
    package func applyBottomSafeArea() {
        let constant = -contentInsets.bottom
        guard rootBottomConstraint?.constant != constant else { return }
        rootBottomConstraint?.constant = constant
        setNeedsLayout()
    }

    private func updateSheetScrollability() {
        guard let scroll = sheetScrollView else { return }
        let overflows = scroll.contentSize.height > scroll.bounds.height + 1
        guard scroll.isScrollEnabled != overflows else { return }
        scroll.isScrollEnabled = overflows
        scroll.bounces = overflows
        scroll.alwaysBounceVertical = overflows
    }

    private func buildContent() {
        let t = theme
        walletButton = nil
        orDivider = nil
        savedCardsEditHeader = nil

        if state.applePayAvailable, state.applePayReady {
            #if DEBUG
            if config.paymentMethods.applePay.enabled, DigitalWalletFactory.makeApplePay == nil {
                assertionFailure(
                    "Apple Pay is enabled but XMoneyApplePay is not linked. Link the XMoneyApplePay module so Apple Pay installs on load."
                )
            }
            #endif
            let isDark = theme.isDarkSurface
            let style = ApplePayButtonFactory.style(
                appearance: config.paymentMethods.applePay.appearance,
                isDarkBackground: isDark
            )
            let type = ApplePayButtonFactory.type(from: config.paymentMethods.applePay.appearance.type)
            let applePayButton = ApplePayButtonFactory.make(type: type, style: style)
            applePayButton.addTarget(self, action: #selector(applePayTapped), for: .touchUpInside)
            applePayButton.translatesAutoresizingMaskIntoConstraints = false
            applePayButton.heightAnchor.constraint(equalToConstant: t.walletButtonHeight).isActive = true
            if let radius = config.paymentMethods.applePay.appearance.radius {
                applePayButton.cornerRadius = CGFloat(radius)
            } else {
                applePayButton.cornerRadius = t.buttonRadius(forHeight: t.walletButtonHeight)
            }
            if t.isDark {
                applePayButton.layer.shadowOpacity = 0
            } else {
                applePayButton.layer.shadowColor = UIColor(red: 22 / 255, green: 20 / 255, blue: 26 / 255, alpha: 1).cgColor
                applePayButton.layer.shadowOpacity = 0.18
                applePayButton.layer.shadowOffset = CGSize(width: 0, height: 6)
                applePayButton.layer.shadowRadius = 9
                applePayButton.layer.masksToBounds = false
            }
            walletButton = applePayButton
            contentStack.addArrangedSubview(applePayButton)
            contentStack.setCustomSpacing(24, after: applePayButton)
            if !blocksNonWalletPay {
                let divider = OrDividerView(theme: t, label: Strings.text("sheet.or", locale: config.options.locale))
                orDivider = divider
                contentStack.addArrangedSubview(divider)
            }
        }

        if let message = inlineNotice {
            let row = ErrorRowView(message: message, theme: t, topInset: 0, leadingInset: 0, messageSize: 14)
            noticeRow = row
            contentStack.addArrangedSubview(row)
        }
        if blocksNonWalletPay {
            updatePayButtonAppearance()
            return
        }

        if collectsPersonalDetails {
            let row = PersonalDetailsEntryRow(theme: t, locale: config.options.locale)
            row.onTap = { [weak self] in self?.onOpenPersonalDetails?() }
            row.apply(
                completed: state.personalDetails.isComplete,
                showsError: state.personalDetails.showsIncompleteError && !state.personalDetails.isComplete
            )
            personalDetailsRow = row
            if let previous = contentStack.arrangedSubviews.last {
                contentStack.setCustomSpacing(12, after: previous)
            }
            contentStack.addArrangedSubview(row)
            contentStack.setCustomSpacing(12, after: row)
        }

        let formConfig = CardFormView.Configuration(
            showSaveOptIn: config.card.savedCards.optInVisible && !state.orderInfo.isVerifyCard,
            showCardDetailsCaption: !config.card.inputs.isSpaced,
            validationMode: config.card.validationMode,
            locale: config.options.locale,
            grouping: config.card.inputs.grouping
        )
        let form = CardFormView(theme: t, config: formConfig)
        form.onContentSizeChange = { [weak self] in
            guard let self else { return }
            let width = self.bounds.width > 0 ? self.bounds.width : UIScreen.main.bounds.width
            self.refreshCachedHeight(forWidth: width)
            self.invalidateIntrinsicContentSize()
            self.onContentSizeChange?()
        }
        cardForm = form

        if !state.savedCards.isEmpty {
            let container = PaymentMethodContainerView(theme: t, cards: state.savedCards, locale: config.options.locale)
            container.onSelectSaved = { [weak self] card in
                self?.setSelection(.saved(card.id), animated: true)
            }
            container.onUseOtherCard = { [weak self] in
                self?.setSelection(.newCard, animated: true)
            }
            container.onExpandSaved = { [weak self] in
                guard let self, let first = self.state.savedCards.first else { return }
                self.setSelection(.saved(first.id), animated: true)
            }
            container.onToggleEdit = { [weak self] in
                guard let self else { return }
                self.isEditingSavedCards.toggle()
                self.pendingDeleteId = nil
                self.applySelection(animated: true)
            }
            container.onAskDelete = { [weak self] card in
                self?.pendingDeleteId = card.id
                self?.applySelection(animated: true)
            }
            container.onCancelDelete = { [weak self] in
                self?.pendingDeleteId = nil
                self?.applySelection(animated: true)
            }
            container.onConfirmDelete = { [weak self] card in
                self?.confirmDelete(card)
            }
            methodContainer = container
            contentStack.addArrangedSubview(container)
        } else if showsCrypto {
            let panel = PayWithCardPanelView(theme: t, locale: config.options.locale, form: form)
            panel.onSelect = { [weak self] in self?.setSelection(.newCard, animated: true) }
            cardPanel = panel
            contentStack.addArrangedSubview(panel)
        } else {
            contentStack.addArrangedSubview(form)
        }

        if showsCrypto {
            let panel = CryptoOptionPanel(theme: t, locale: config.options.locale)
            panel.onSelect = { [weak self] in self?.setSelection(.crypto, animated: true) }
            cryptoPanel = panel
            contentStack.addArrangedSubview(panel)
        }

        updatePayButtonAppearance()
    }

    private func applySelection(animated: Bool, reportHeightImmediately: Bool = false) {
        personalDetailsRow?.isHidden = isEditingSavedCards
        walletButton?.isHidden = isEditingSavedCards
        orDivider?.isHidden = isEditingSavedCards
        cardPanel?.applySelected(selection == .newCard)
        cryptoPanel?.applySelected(selection == .crypto)
        cryptoPanel?.isHidden = isEditingSavedCards
        updateSavedCardsEditHeader()
        onEditingSavedCardsChange?(isEditingSavedCards)
        if let container = methodContainer, let form = cardForm {
            container.apply(
                selection: mapSelection(),
                formView: selection == .newCard ? form : nil,
                isEditing: isEditingSavedCards,
                pendingDeleteId: pendingDeleteId,
                isDeleting: isDeletingSavedCard,
                animated: animated
            )
        }
        updatePayButtonAppearance()
        if reportHeightImmediately {
            layoutIfNeeded()
            let width = bounds.width > 0 ? bounds.width : UIScreen.main.bounds.width
            refreshCachedHeight(forWidth: width)
            invalidateIntrinsicContentSize()
            onContentSizeChange?()
            return
        }
        setNeedsLayout()
        // Defer measurement + callbacks until after the current layout pass.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.layoutIfNeeded()
            let width = self.bounds.width > 0 ? self.bounds.width : UIScreen.main.bounds.width
            self.refreshCachedHeight(forWidth: width)
            self.invalidateIntrinsicContentSize()
            self.onContentSizeChange?()
        }
    }

    private func mapSelection() -> PaymentMethodContainerView.Selection {
        switch selection {
        case let .saved(id): return .saved(id)
        case .newCard: return .newCard
        case .crypto: return .none
        }
    }

    private func setSelection(_ newSelection: MethodSelection, animated: Bool) {
        guard selection != newSelection else { return }
        if newSelection == .newCard {
            cardForm?.resetErrors()
        }
        if newSelection == .newCard || newSelection == .crypto {
            isEditingSavedCards = false
            pendingDeleteId = nil
        }
        selection = newSelection
        applySelection(animated: animated, reportHeightImmediately: true)
    }

    private func confirmDelete(_ card: SavedCard) {
        isDeletingSavedCard = true
        applySelection(animated: false)
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.onDeleteSaved?(card)
            } catch {
                // Keep the confirm open; the card is still present.
            }
            self.isDeletingSavedCard = false
            self.applySelection(animated: false)
        }
    }

    private var hidesPayButton: Bool {
        // Sheet always shows Pay. `submitButton.visible` is Embedded-only.
        isEmbedded && !config.card.submitButton.visible
    }

    private func updatePayButtonAppearance() {
        let t = theme
        payButton.isHidden = isEditingSavedCards ? false : hidesPayButton
        if isEditingSavedCards {
            let title = Strings.text("button.continue", locale: config.options.locale)
            payButton.apply(theme: t, title: title, processing: false, enabled: payEnabled)
            return
        }
        if isProcessing {
            let key = awaitingCancelCheck ? "button.pleaseWait" : "button.processing"
            let processing = Strings.text(key, locale: config.options.locale)
            payButton.apply(theme: t, title: processing, processing: true, enabled: false)
            return
        }
        let amount = Strings.formatAmount(
            state.orderInfo.amount,
            currency: state.orderInfo.currency,
            locale: config.options.locale
        )
        if selection == .crypto {
            let title = Strings.text("button.continue", locale: config.options.locale)
            payButton.apply(theme: t, title: title, processing: false, enabled: payEnabled)
            return
        }
        let title = Strings.submitButtonTitle(
            type: config.card.submitButton.type.rawValue,
            locale: config.options.locale,
            amount: amount
        )
        payButton.apply(theme: t, title: title, processing: false, enabled: payEnabled)
    }

    package func confirm() {
        payTapped()
    }

    package func refreshPersonalDetailsRow() {
        personalDetailsRow?.apply(
            completed: state.personalDetails.isComplete,
            showsError: state.personalDetails.showsIncompleteError && !state.personalDetails.isComplete
        )
        publishHeightChange()
    }

    private var collectsPersonalDetails: Bool {
        config.customerDetails.card && state.customerDetailsVisibility.isActive
    }

    private func personalDetailsPayload() -> CustomerDetails? {
        guard collectsPersonalDetails else { return nil }
        return state.personalDetails.committed?.makeCustomerDetails(visibility: state.customerDetailsVisibility)
    }

    private func ensurePersonalDetails() -> Bool {
        guard collectsPersonalDetails else { return true }
        if state.personalDetails.isComplete {
            if state.personalDetails.showsIncompleteError {
                state.personalDetails.showsIncompleteError = false
                refreshPersonalDetailsRow()
            }
            return true
        }
        if isEditingSavedCards {
            isEditingSavedCards = false
            applySelection(animated: true, reportHeightImmediately: true)
        }
        state.personalDetails.showsIncompleteError = true
        refreshPersonalDetailsRow()
        scrollIncompletePersonalDetailsIntoView()
        return false
    }

    /// The entry row sits at the top. A Pay tap lower on the sheet can leave the error off screen.
    private func scrollIncompletePersonalDetailsIntoView() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let row = self.personalDetailsRow else { return }
            self.layoutIfNeeded()
            guard let scrollView = Self.ancestorScrollView(from: row) else { return }
            scrollView.layoutIfNeeded()
            let fieldRect = row.convert(row.bounds, to: scrollView)
            let visibleBottom = CGRect(
                x: scrollView.bounds.minX,
                y: scrollView.bounds.maxY,
                width: scrollView.bounds.width,
                height: 0
            )
            guard let target = KeyboardScroll.targetOffset(
                fieldRect: fieldRect,
                bounds: scrollView.bounds,
                contentSize: scrollView.contentSize,
                contentOffset: scrollView.contentOffset,
                keyboardFrame: visibleBottom,
                padding: 16,
                contentInset: scrollView.adjustedContentInset
            ) else { return }
            scrollView.setContentOffset(target, animated: true)
        }
    }

    private static func ancestorScrollView(from view: UIView) -> UIScrollView? {
        var current = view.superview
        while let candidate = current {
            if let scroll = candidate as? UIScrollView { return scroll }
            current = candidate.superview
        }
        return nil
    }

    private func publishHeightChange() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.layoutIfNeeded()
            let width = self.bounds.width > 0 ? self.bounds.width : UIScreen.main.bounds.width
            self.refreshCachedHeight(forWidth: width)
            self.invalidateIntrinsicContentSize()
            self.onContentSizeChange?()
        }
    }

    package func exitSavedCardEditing() {
        guard isEditingSavedCards else { return }
        isEditingSavedCards = false
        pendingDeleteId = nil
        applySelection(animated: true)
    }

    private func updateSavedCardsEditHeader() {
        let show = isEditingSavedCards && isEmbedded
        if show {
            if savedCardsEditHeader == nil {
                let header = makeSavedCardsEditHeader()
                savedCardsEditHeader = header
                contentStack.insertArrangedSubview(header, at: 0)
            }
            return
        }
        guard let header = savedCardsEditHeader else { return }
        contentStack.removeArrangedSubview(header)
        header.removeFromSuperview()
        savedCardsEditHeader = nil
    }

    private func makeSavedCardsEditHeader() -> UIView {
        let t = theme
        let header = UIView()
        header.translatesAutoresizingMaskIntoConstraints = false

        let back = UIButton(type: .system)
        back.accessibilityLabel = Strings.text("personalDetails.back", locale: config.options.locale)
        back.addAction(UIAction { [weak self] _ in
            self?.exitSavedCardEditing()
        }, for: .touchUpInside)
        back.translatesAutoresizingMaskIntoConstraints = false
        let backIcon = UIImageView(
            image: EmbeddedAssets.image(named: "chevron-left")?.withRenderingMode(.alwaysTemplate)
        )
        backIcon.tintColor = t.sheetChromeText
        backIcon.contentMode = .scaleAspectFit
        backIcon.isUserInteractionEnabled = false
        backIcon.translatesAutoresizingMaskIntoConstraints = false
        back.addSubview(backIcon)

        let titleLabel = UILabel()
        titleLabel.attributedText = NSAttributedString(
            string: Strings.text("sheet.savedCards", locale: config.options.locale),
            attributes: [
                .font: t.font(ofSize: 21, weight: .semibold),
                .foregroundColor: t.primaryText,
                .kern: -0.63,
            ]
        )
        titleLabel.numberOfLines = 2
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        header.addSubview(back)
        header.addSubview(titleLabel)
        let headerFit = header.heightAnchor.constraint(equalToConstant: 44)
        headerFit.priority = .defaultHigh
        NSLayoutConstraint.activate([
            header.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            headerFit,
            back.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            back.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            back.widthAnchor.constraint(equalToConstant: 44),
            back.heightAnchor.constraint(equalToConstant: 44),
            backIcon.centerXAnchor.constraint(equalTo: back.centerXAnchor),
            backIcon.centerYAnchor.constraint(equalTo: back.centerYAnchor),
            backIcon.widthAnchor.constraint(equalToConstant: 20),
            backIcon.heightAnchor.constraint(equalToConstant: 20),
            titleLabel.leadingAnchor.constraint(equalTo: back.trailingAnchor, constant: 12),
            titleLabel.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: back.centerYAnchor),
            titleLabel.topAnchor.constraint(greaterThanOrEqualTo: header.topAnchor),
            titleLabel.bottomAnchor.constraint(lessThanOrEqualTo: header.bottomAnchor),
        ])
        return header
    }

    @objc private func payTapped() {
        guard !isProcessing, !isOrderConsumed, isUserInteractionEnabled, !blocksNonWalletPay else { return }
        if isEditingSavedCards {
            exitSavedCardEditing()
            return
        }
        switch selection {
        case let .saved(id):
            guard let card = state.savedCards.first(where: { $0.id == id }) else { return }
            guard ensurePersonalDetails() else { return }
            onSelectSaved?(card, personalDetailsPayload())
        case .newCard:
            guard let form = cardForm else { return }
            let cardOK = form.validateAndShowErrors()
            let detailsOK = ensurePersonalDetails()
            guard cardOK, detailsOK else { return }
            onPayCard?(form.currentInput, personalDetailsPayload())
        case .crypto:
            guard ensurePersonalDetails() else { return }
            onPayCrypto?(personalDetailsPayload())
        }
    }

    @objc private func applePayTapped() {
        guard !isProcessing, !isOrderConsumed, isUserInteractionEnabled else { return }
        onApplePay?()
    }

}

/// Enables scrolling only after `contentSize` has been resolved from the content layout guide.
private final class SheetFieldScrollView: UIScrollView {
    var onLayout: (() -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }
}
