import UIKit
#if canImport(XMoneyCore)
import XMoneyCore
import XMoneyPaymentElement
#endif

package protocol PaymentSheetViewControllerDelegate: AnyObject {
    func sheetDidTapPayWithCard(_ input: CardInput, customerDetails: CustomerDetails?)
    func sheetDidSelectSavedCard(_ card: SavedCard, customerDetails: CustomerDetails?)
    func sheetDidTapPayWithCrypto(customerDetails: CustomerDetails?)
    func sheetDidTapApplePay()
    func sheetDidTapPersonalDetails()
    func sheetDidTapDeleteSavedCard(_ card: SavedCard) async throws
    func sheetDidCancel()
}

package final class PaymentSheetViewController: UIViewController, PaymentSheetHeightProviding {
    package weak var delegate: PaymentSheetViewControllerDelegate?

    private let config: PaymentConfig
    private var state: SheetState
    private let chromeStack = UIStackView()
    private var headerRow: UIView!
    private var formView: PaymentFormView!
    private var personalDetails: PersonalDetailsViewController?
    private var closeButton: UIButton!
    private var grabberView: GrabberView?
    private var savedCardsBackIcon: UIImageView?
    private var savedCardsBackButton: UIButton!
    private var savedCardsTitleLabel: UILabel!
    private var lastReportedHeight: CGFloat = 0
    private var isInvalidatingHeight = false
    private var keyboardObservers: [NSObjectProtocol] = []

    package var onContentSizeChange: (() -> Void)?

    private var theme: CheckoutTheme {
        CheckoutTheme.resolve(
            config: config,
            isDark: UIHelpers.isDarkMode(config: config, traitCollection: traitCollection)
        )
    }

    package init(config: PaymentConfig, state: SheetState) {
        self.config = config
        self.state = state
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    package override func viewDidLoad() {
        super.viewDidLoad()
        applyTheme()
        buildLayout()
        observeKeyboardForScrolling()
    }

    deinit {
        keyboardObservers.forEach(NotificationCenter.default.removeObserver)
    }

    package override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if UIHelpers.traitsAffectingThemeChanged(traitCollection, from: previousTraitCollection) {
            applyTheme()
        }
    }

    package func setProcessing(_ processing: Bool) {
        formView.setProcessing(processing)
        closeButton?.isEnabled = !processing
        closeButton?.alpha = processing ? 0.4 : 1
        savedCardsBackButton?.isEnabled = !processing
        savedCardsBackButton?.alpha = processing ? 0.4 : 1
        isModalInPresentation = processing
        navigationController?.isModalInPresentation = processing
    }

    /// Shows `message` above the payment methods. Used when a submit failed before anything was sent.
    package func showNotice(_ message: String?) {
        formView?.showNotice(message)
    }

    /// Pay stays locked. The title changes for the status check after the shopper leaves 3DS.
    package func setAwaitingCancelCheck(_ waiting: Bool) {
        formView.setAwaitingCancelCheck(waiting)
    }

    package var customerDetailsVisibility: CustomerDetailsVisibility { state.customerDetailsVisibility }

    package var personalDetailsProgress: PersonalDetailsProgress { state.personalDetails }

    package var isShowingPersonalDetails: Bool { personalDetails != nil }

    package func showPersonalDetails(_ details: PersonalDetailsViewController) {
        view.endEditing(true)
        guard personalDetails == nil else { return }
        addChild(details)
        details.view.translatesAutoresizingMaskIntoConstraints = false
        chromeStack.addArrangedSubview(details.view)
        details.didMove(toParent: self)
        headerRow.isHidden = true
        formView.isHidden = true
        personalDetails = details
        details.onContentSizeChange = { [weak self] in
            self?.invalidateSheetHeight()
        }
        // Lay the page out in the sheet so its safe-area inset is part of the height
        // before the sheet resizes. Otherwise a short form opens a bit too small and scrolls.
        view.layoutIfNeeded()
        invalidateSheetHeight()
    }

    package func hidePersonalDetails(refreshRow: Bool = false) {
        guard let details = personalDetails else { return }
        view.endEditing(true)
        details.willMove(toParent: nil)
        chromeStack.removeArrangedSubview(details.view)
        details.view.removeFromSuperview()
        details.removeFromParent()
        personalDetails = nil
        headerRow.isHidden = false
        formView.isHidden = false
        if refreshRow {
            formView?.refreshPersonalDetailsRow()
        }
        invalidateSheetHeight()
    }

    package func update(state: SheetState) {
        self.state = state
        formView?.update(state: state)
        invalidateSheetHeight()
    }

    package var preferredSheetHeight: CGFloat {
        if let personalDetails {
            // Grabber is 8 + 4 + 2. The details view already includes its top safe area and 16pt footer inset.
            return ceil(14 + personalDetails.contentHeight)
        }
        // Grabber 14 (8+4+2) plus the close / back row's compressed height.
        // bounds.height includes stretch from a too-tall sheet and would lock that height in.
        // The form height already includes the 16pt footer inset.
        let headerChrome: CGFloat = 14 + headerFittingHeight()
        return ceil(headerChrome + (formView?.contentHeight ?? 280))
    }

    /// Compressed header height, at least the 52 pt close row. Ignores a stretched frame.
    private func headerFittingHeight() -> CGFloat {
        guard isViewLoaded, !savedCardsTitleLabel.isHidden else { return 52 }
        let width = max((view.bounds.width > 1 ? view.bounds.width : 320) - 80, 1)
        let titleHeight = savedCardsTitleLabel.sizeThatFits(
            CGSize(width: width, height: .greatestFiniteMagnitude)
        ).height
        return max(ceil(titleHeight + 8), 52)
    }

    /// Card form and Apple Pay button (when offered) have drawn under the loading cover.
    package func waitUntilSurfaceDrawn() async {
        loadViewIfNeeded()
        view.layoutIfNeeded()
        await formView.waitUntilSurfaceDrawn()
    }

    package func invalidateSheetHeight() {
        guard !isInvalidatingHeight else { return }
        isInvalidatingHeight = true
        defer { isInvalidatingHeight = false }

        let height = preferredSheetHeight
        guard abs(height - lastReportedHeight) > 1 else { return }
        lastReportedHeight = height
        onContentSizeChange?()
    }

    private func applyTheme() {
        let t = theme
        view.backgroundColor = t.background
        view.layer.cornerRadius = t.sheetCornerRadius
        view.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        view.clipsToBounds = true
        grabberView?.apply(theme: t)
        (closeButton as? CircleCloseButton)?.apply(theme: t)
        savedCardsBackIcon?.tintColor = t.sheetChromeText
        savedCardsTitleLabel?.attributedText = savedCardsTitle(theme: t)
    }

    private func savedCardsTitle(theme t: CheckoutTheme) -> NSAttributedString {
        NSAttributedString(
            string: Strings.text("sheet.savedCards", locale: config.options.locale),
            attributes: [
                .font: t.font(ofSize: 21, weight: .semibold),
                .foregroundColor: t.primaryText,
                .kern: -0.63,
            ]
        )
    }

    private func buildLayout() {
        let t = theme

        let grabber = GrabberView(theme: t)
        grabberView = grabber

        let close = CircleCloseButton(theme: t, locale: config.options.locale)
        close.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        closeButton = close

        let back = UIButton(type: .system)
        back.accessibilityLabel = Strings.text("personalDetails.back", locale: config.options.locale)
        back.addTarget(self, action: #selector(savedCardsBackTapped), for: .touchUpInside)
        back.translatesAutoresizingMaskIntoConstraints = false
        back.isHidden = true
        let backIcon = UIImageView(
            image: EmbeddedAssets.image(named: "chevron-left")?.withRenderingMode(.alwaysTemplate)
        )
        backIcon.tintColor = t.sheetChromeText
        backIcon.contentMode = .scaleAspectFit
        backIcon.isUserInteractionEnabled = false
        backIcon.translatesAutoresizingMaskIntoConstraints = false
        back.addSubview(backIcon)
        savedCardsBackIcon = backIcon
        savedCardsBackButton = back

        let titleLabel = UILabel()
        titleLabel.attributedText = savedCardsTitle(theme: t)
        titleLabel.numberOfLines = 2
        titleLabel.isHidden = true
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        savedCardsTitleLabel = titleLabel

        let header = UIView()
        header.translatesAutoresizingMaskIntoConstraints = false
        headerRow = header
        header.addSubview(close)
        header.addSubview(back)
        header.addSubview(titleLabel)
        let headerHeight = header.heightAnchor.constraint(equalToConstant: 52)
        headerHeight.priority = .defaultHigh
        let titleCenter = titleLabel.centerYAnchor.constraint(equalTo: back.centerYAnchor)
        titleCenter.priority = .defaultHigh
        NSLayoutConstraint.activate([
            header.heightAnchor.constraint(greaterThanOrEqualToConstant: 52),
            headerHeight,
            close.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 8),
            close.topAnchor.constraint(equalTo: header.topAnchor, constant: 8),
            back.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 8),
            back.topAnchor.constraint(equalTo: header.topAnchor, constant: 8),
            back.widthAnchor.constraint(equalToConstant: 44),
            back.heightAnchor.constraint(equalToConstant: 44),
            backIcon.centerXAnchor.constraint(equalTo: back.centerXAnchor),
            backIcon.centerYAnchor.constraint(equalTo: back.centerYAnchor),
            backIcon.widthAnchor.constraint(equalToConstant: 20),
            backIcon.heightAnchor.constraint(equalToConstant: 20),
            titleLabel.leadingAnchor.constraint(equalTo: back.trailingAnchor, constant: 12),
            titleLabel.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -16),
            titleCenter,
            titleLabel.topAnchor.constraint(greaterThanOrEqualTo: header.topAnchor, constant: 8),
            header.bottomAnchor.constraint(greaterThanOrEqualTo: titleLabel.bottomAnchor),
        ])

        formView = PaymentFormView(config: config, state: state, contentInsets: .sheet)
        formView.onPayCard = { [weak self] input, details in
            self?.delegate?.sheetDidTapPayWithCard(input, customerDetails: details)
        }
        formView.onSelectSaved = { [weak self] card, details in
            self?.delegate?.sheetDidSelectSavedCard(card, customerDetails: details)
        }
        formView.onPayCrypto = { [weak self] details in
            self?.delegate?.sheetDidTapPayWithCrypto(customerDetails: details)
        }
        formView.onOpenPersonalDetails = { [weak self] in
            self?.delegate?.sheetDidTapPersonalDetails()
        }
        formView.onDeleteSaved = { [weak self] card in
            try await self?.delegate?.sheetDidTapDeleteSavedCard(card)
        }
        formView.onApplePay = { [weak self] in self?.delegate?.sheetDidTapApplePay() }
        formView.onContentSizeChange = { [weak self] in
            self?.invalidateSheetHeight()
        }
        formView.onEditingSavedCardsChange = { [weak self] editing in
            self?.setEditingSavedCards(editing)
        }
        formView.translatesAutoresizingMaskIntoConstraints = false
        // Shrink the form before the grabber or the close row when the sheet is capped.
        formView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        formView.setContentHuggingPriority(.defaultHigh, for: .vertical)

        chromeStack.axis = .vertical
        chromeStack.spacing = 0
        chromeStack.addArrangedSubview(grabber)
        chromeStack.setCustomSpacing(0, after: grabber)
        chromeStack.addArrangedSubview(header)
        chromeStack.addArrangedSubview(formView)
        header.setContentCompressionResistancePriority(.required, for: .vertical)
        grabber.setContentCompressionResistancePriority(.required, for: .vertical)
        chromeStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(chromeStack)
        NSLayoutConstraint.activate([
            chromeStack.topAnchor.constraint(equalTo: view.topAnchor),
            chromeStack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            chromeStack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            chromeStack.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    package override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        formView?.applyBottomSafeArea()

        guard !isInvalidatingHeight else { return }
        // Prefer cached content height; avoid nested systemLayoutSizeFitting mid-layout.
        let height = preferredSheetHeight
        guard abs(height - lastReportedHeight) > 1 else { return }
        lastReportedHeight = height
        // Defer detent updates off the layout pass.
        DispatchQueue.main.async { [weak self] in
            self?.onContentSizeChange?()
        }
    }

    @objc private func closeTapped() {
        delegate?.sheetDidCancel()
    }

    @objc private func savedCardsBackTapped() {
        formView.exitSavedCardEditing()
    }

    private func setEditingSavedCards(_ editing: Bool) {
        closeButton.isHidden = editing
        savedCardsBackButton.isHidden = !editing
        savedCardsTitleLabel.isHidden = !editing
        invalidateSheetHeight()
    }

    private func observeKeyboardForScrolling() {
        let center = NotificationCenter.default
        keyboardObservers = [
            center.addObserver(
                forName: UIResponder.keyboardWillChangeFrameNotification,
                object: nil,
                queue: .main
            ) { [weak self] note in
                self?.scheduleFieldScroll(note)
            },
            center.addObserver(
                forName: UITextField.textDidBeginEditingNotification,
                object: nil,
                queue: .main
            ) { [weak self] note in
                guard let self,
                      let field = note.object as? UIView,
                      field.isDescendant(of: self.view) else { return }
                self.scrollFocusedField(animated: true)
            },
        ]
    }

    private func scheduleFieldScroll(_ note: Notification) {
        guard personalDetails == nil else { return }
        let duration = note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25
        let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
        let hiding: Bool
        if let end, let window = view.window {
            let frame = window.convert(end, from: window.screen.coordinateSpace)
            hiding = frame.minY >= window.bounds.maxY - 1
        } else {
            hiding = false
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
            guard let self else { return }
            if hiding {
                self.formView?.contentScrollView?.setContentOffset(.zero, animated: true)
            } else {
                self.scrollFocusedField(animated: true)
            }
        }
    }

    private func scrollFocusedField(animated: Bool) {
        guard personalDetails == nil else { return }
        view.layoutIfNeeded()
        guard let scrollView = formView?.contentScrollView else { return }
        let overflows = scrollView.contentSize.height > scrollView.bounds.height + 1
        scrollView.isScrollEnabled = overflows
        scrollView.bounces = overflows
        scrollView.alwaysBounceVertical = overflows
        guard overflows, let field = view.deepestFirstResponder else { return }
        let rect = field.convert(field.bounds, to: scrollView).insetBy(dx: 0, dy: -20)
        scrollView.scrollRectToVisible(rect, animated: animated)
    }
}

private extension UIView {
    var deepestFirstResponder: UIView? {
        if isFirstResponder { return self }
        for subview in subviews {
            if let found = subview.deepestFirstResponder { return found }
        }
        return nil
    }
}
