# Changelog

All notable changes to the xMoney iOS SDK are documented here.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versioning follows [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.2.0] - 2026-12-02

### Breaking changes

- The appearance type is now `PaymentConfig.Appearance` (it was `AppearanceConfig`). `colors`, `colorsLight`, `colorsDark`, `shapes`, `primaryButton`, `font.scale`, `options.style`, and `updateStyle` are removed.
- The save-card checkbox starts unchecked. Shoppers opt in.
- `PaymentConfig.paymentMethods.crypto` and `PaymentConfig.customerDetails` are new configuration. `PaymentError` has a new `.customerDetailsInvalid` case with its own code, `CUSTOMER_DETAILS_INVALID`. Add it to any exhaustive `switch` over `PaymentError`, and match on the case or the code rather than `== .invalidCustomerDetails`, which does not cover every message.
- Card, saved-card, and crypto Pay stay blocked until the details are valid when `customerDetails.card` is on.
- New `PaymentResult.processing(Transaction)` case. Add it to any exhaustive `switch` over `PaymentResult`.

### Migration

- Move appearance to `PaymentConfig.Appearance`:
  - `colors` / `colorsLight` / `colorsDark` become `brandColor`, `accentColor`, `backgroundColor`, `neutralTint`, and `overrides`, with `colorScheme` choosing light, dark, or system.
  - `shapes` and `primaryButton` become `shape` (`corners`, `pillButtons`) and `borders.width`.
  - `font.scale` is removed; set `typography.fontFamily` for a custom font.
  - Replace `options.style` and `updateStyle(_:)` with `options.appearance` and `updateAppearance(_:)`.
- An empty appearance is the built-in light and dark themes. Overrides are painted as sent; a debug build logs a contrast problem and does not change the color.
- If you relied on the save-card checkbox starting checked, tell shoppers to tick it. Nothing is saved unless they do.
- Match on `error.code == "CUSTOMER_DETAILS_INVALID"` (or `PaymentError.invalidCustomerDetails`) instead of `PAYMENT_ERROR` for missing or invalid shopper details. The order is not consumed by that error, so the shopper can correct the details and pay again.
- Handle `.processing(Transaction)`: the shopper's crypto transfer is on-chain and waiting for confirmation. The order is consumed. Do not offer a retry; poll the transaction from your backend (or wait for the webhook) for the final result.
- To offer crypto, enable `paymentMethods.crypto` and handle the results described under "Crypto results" below.

### Changed

- Appearance is now `PaymentConfig.Appearance`: `brandColor`, `accentColor`, `backgroundColor`, `neutralTint`, `overrides`, `typography.fontFamily`, `borders.width`, `shape` (`corners`, `pillButtons`), and `colorScheme`. The methods container radius defaults to 24.
- The save-card checkbox starts unchecked.
- The `/fields` request retries once after a short pause. When it still fails, the sheet loads instead of failing: Apple Pay stays usable, card, saved-card, and crypto Pay are disabled, and an inline message says so.
- Local validation errors (`CUSTOMER_DETAILS_INVALID`, a request field that cannot be encoded, or crypto refused for the order) no longer consume the order.
- The phone field accepts an international number from autofill or paste (`+40 722 123 456`). The country picker follows the number and the field keeps the national digits.
- Phone country codes for `UM`, `VA`, and `EH` use the plain calling code. The phone country the shopper picked travels with the details, so `FI`/`AX` and `NO`/`SJ` validate against the same country the form used. Italian, San Marino, and Vatican numbers keep their leading 0.
- Apple Pay contacts: country codes are uppercased and phone numbers are normalized to E.164 when the country is known. Only missing required fields block the payment, and they are reported inside the Apple Pay sheet (contact fields as contact errors, address fields as billing-address errors).
- Text fields on the details page are length-limited (name 100, email 254, address, city, and postal code 255).
- Entered shopper details are cleared after a completed or processing payment and when the sheet closes. Dismissing only the details page keeps the draft.
- Debug logs use `.debug` or stay behind `HTTPClient.isDebugLoggingEnabled`. The remaining error logs carry only the method, status, and error domain. Transaction ids and error descriptions are private. Response redaction also covers `customerData`, `state`, and `identifier`.

### Added

- `PaymentConfig.customerDetails` collects shopper details for card and Apple Pay. The field list comes from the account, or from `fields` when set. `defaultValues` prefills the card form. A new order rechecks an open details page. Apple Pay requests the matching contact fields. A missing required field fails with `PaymentError.invalidCustomerDetails`. Embedded `PaymentElement` shows the page in place and reports the new height through `onContentSizeChange`.
- `PaymentConfig.paymentMethods.crypto`. Off unless enabled. Continue opens the hosted crypto page. See "Crypto results".
- `PaymentResult.processing(Transaction)`. When a crypto payment is on-chain and waiting for confirmation, the SDK returns this instead of `.canceled` or a failure. The order is consumed.
- `Transaction.cryptoTransactionStatus` (`TransactionCryptoStatus?`): `requiresPaymentMethod`, `requiresConfirmation`, `requiresAction`, `processing`, `succeeded`, `canceled`. `nil` when the API omits it or sends an unknown value.
- `threeds.openWallet.*` copy: the crypto page asks "Open your wallet app?" instead of "Open your bank app?".

### Crypto results

- The hosted page keeps the shopper until the payment is final, which takes about 30 seconds to 5 minutes. The payment webhook is the source of truth for the result.
- If the shopper closes the page, the SDK checks the payment (about 4 seconds after Close, 30 seconds after a wallet app took over). If `cryptoTransactionStatus` is `processing` or `succeeded` and the transaction is not final yet, the result is `.processing(Transaction)`; otherwise it is `canceled`. A `canceled` result can still settle later when the shopper had already started the transfer from their wallet. Confirm the order from your backend, not from the SDK result alone.
- If waiting for the result times out or the status request fails while the transfer is `processing`, the result is `.processing` too, not a failure.
- Crypto is offered only for purchase orders in auth-and-capture mode. Verify-card, recurring, and auth-only orders hide the option, because the backend rejects them. A direct crypto confirm for another order is refused without consuming the order.

### Fixed

- In dark mode, the remove-card prompt's "Keep it" button shows its label again.
- A `3D`/redirect response that carries no redirect URL falls back to the back URL and then to transaction polling, as before, instead of failing with "Missing 3DS URL".
- A missing or unreadable regions table no longer blocks Pay: region is not collected and a debug build asserts.
- `PaymentElementView` rebinds when SwiftUI hands it a new `EmbeddedPayment` instead of asserting.
- The embedded details page detaches from its parent view controller when the Element leaves its window and reattaches on return.
- The payment sheet re-themes its grabber, close button, back chevron, and saved-cards title when the appearance or Dynamic Type changes.
- Keyboard scrolling respects the scroll view's adjusted content inset.

## [1.1.1] - 2026-11-18

### Fixed

- Release builds no longer crash with `SIGABRT` in the Swift concurrency runtime while the payment sheet loads (`PaymentEngine.load()`). Site config, saved cards, and Apple Pay params still load in parallel, now through a task group instead of `async let`.
- CocoaPods: the `Core` and `PaymentElement` subspecs ship their asset catalogs, localizations, and fonts in the `XMoneyCore` and `XMoneyPaymentElement` resource bundles instead of copying them into the app target. Apps with their own asset catalog no longer fail with "Multiple commands produce Assets.car" under static linkage (React Native, Expo prebuild).
- In the "Use other card" row, the Mastercard logo keeps its own height instead of shrinking to match the Visa logo.
- The payment form no longer logs Auto Layout conflicts ("Unable to simultaneously satisfy constraints") while the sheet lays out for the first time.
- The Roobert fonts are registered only once, even if the host app also registers them. This removes the "GSFont: file already registered" console warnings.

## [1.1.0] - 2026-10-16

### Added

- `ApplePayButton.onFirstDraw` and `ApplePayButtonView.onFirstDraw` run once the PassKit button has painted, or after a short wait if it never does. They run again after an appearance change rebuilds the button, or when the button moves to a new window.
- `EmbeddedPayment.updateOrder { }`, `PaymentElement.updateOrder { }`, and `ApplePay.updateOrder { }` lock Pay while the closure creates the next order and until that order is bound. They return the bound `PaymentIntent` (`@discardableResult`), run the closure on the main actor, and cancel it when the calling task is cancelled.
- `EmbeddedEvent.updateFailed(PaymentError)`: binding a new order failed after an order was already bound.
- `EmbeddedPayment.boundIntent`, the order Pay charges. A custom host can skip re-binding an intent that is already bound.
- `PaymentError.paymentInProgress`, thrown when a different order is requested during a charge. Compare with `==`.
- A "Surface lifecycle contract" section in the README, shared with the Android SDK.

### Changed

- `EmbeddedPayment.prepare` and `EmbeddedPayment.updateOrder` no longer emit `.ready`. A mounted `PaymentElement` emits it once, after the surface first draws; later order updates do not emit it again. `isInteractionEnabled` still unlocks when the bind finishes.
- The newest merchant `prepare` / `updateOrder` call always wins, including when it passes the order that is already bound. It cancels any in-flight order creation or bind. A superseded call throws `CancellationError`. `PaymentElementView` re-asserting the bound intent is a no-op that cancels nothing.
- Order binding is two-phase: a superseded bind never changes the order that Pay charges.
- A later bind failure locks Pay on the stale order until a later update succeeds, and Element emits `.updateFailed`. A `createOrder` closure failure still keeps the previous order payable.
- `.ready` is not emitted on the Element failure state. A later successful retry emits it.
- The Element failure label is themed, follows Dynamic Type, and is localized. `.failed` for an initial bind is delivered once per failure streak, and SwiftUI re-renders no longer retry a failed bind.
- The loading coin has a localized accessibility label and is announced to VoiceOver.
- Payment Sheet emits `.ready` when the sheet has settled at its form height, instead of when the height animation starts.
- Calling `EmbeddedPayment.updateOrder(intent:)` without an `onEvent` closure keeps the existing event handler instead of replacing it.
- Card 3DS now runs in an `SFSafariViewController` instead of an in-app web view, and stays open until the payment result is known, including when the bank app takes over.
- Apple Pay authentication stays in the Apple Pay sheet.
- The SDK asks the shopper before opening a bank app from the challenge. Redirects to the App Store, enterprise app installs, Settings, and other system links are blocked while the challenge loads.

### Fixed

- Payment Element and Payment Sheet keep their loading cover in place until the card form is in a window with a real size and, when Apple Pay is offered, the PassKit button has committed its backing store plus one display interval. The wait is capped at two seconds.
- In the example app, a fast Pay tap after an amount change could charge the previous order before the new order was bound.
- On iOS 26, Apple Pay buttons are created with card art disabled. The default button paints that art after the rest of the sheet, which left an empty slot above the divider.
- The example Apple Pay sample and `MerchantReadyGate` stay on the loader until the order is bound and the button has drawn. The button is laid out under the cover so PassKit can paint before the gate opens.
- 3DS browser data now reports Safari's user agent, matching the browser that shows the challenge.
- Payment status checks no longer fail on network errors iOS reports after the app returns from the background. Only real client errors (4xx) stop the check early.
- Apple Pay in Payment Sheet and Element now closes the Apple Pay sheet before a 3DS challenge, instead of leaving the challenge hidden and reporting a cancel.
- The payment sheet stays above the keyboard and scrolls the focused field into view.
- An approval in the bank app could be reported as a failure when iOS dropped the status check while the app was in the background. The SDK now retries and checks the payment once more before reporting an error or timeout.
- Closing the challenge after switching to the bank app now waits for the bank's answer instead of reporting a cancel after a few seconds.
- The bank-app waiting screen could be swiped away, leaving the payment stuck with nothing on screen.
- The challenge could fail to appear when the app was already showing another screen, leaving the payment waiting until timeout.
- Payment Element initial bind failures now replace the loading cover with an SDK-authored failure state. A later bind failure throws and does not call the result handler.
- Payment Element could charge an order other than the one on screen when the shopper reverted the cart while an update was in flight.
- `.processing(false)` could be dropped when `PaymentElement.updateOrder { }` was rejected during a charge, leaving the form on “Processing…”.
- A superseded initial `prepare` no longer shows “Failed to load” or emits `.ready`; the newer bind renders the form.
- `PaymentElement.updateOrder { }` before the form exists now locks Pay and supports supersession.
- A Payment Element that is not in a window no longer waits two seconds; the reveal resumes when it enters a window. Order updates on an already revealed form no longer wait for a redraw.
- The Payment Element loading cover could stay up, with no `.ready`, when the form rebuilt its Apple Pay button during the first draw: after an appearance, locale, style or wallet-appearance update, an order bind, or a light/dark switch. The reveal now waits on the new button, under the same two-second cap.
- `PaymentElementView` could not clear the stale-order lock. Switching the view back to the bound intent after a failed update now unlocks Pay; a remount with that intent keeps it locked.

### Breaking changes

- `.ready` is scoped to a mounted surface and is no longer an update-completion signal. It is not emitted on the failure state.
- `EmbeddedEvent` has a new case, `updateFailed`. Exhaustive `switch` statements must handle it.
- A later bind failure locks Pay on the stale order instead of leaving the previous order payable.
- A merchant call with the already-bound intent now supersedes an in-flight update instead of being ignored.
- The `createOrder` closures are `@MainActor` and the methods return `PaymentIntent`.

### Migration

- End merchant loading on `.failed` as well as `.ready`; a failed first load no longer emits `.ready`.
- Keep Element and Apple Pay views mounted at their real size until `.ready`; a remount emits `.ready` again. Handle `.failed` for the initial failure state instead of waiting for `.ready`.
- Treat the async return as update completion and gate controls with `isInteractionEnabled`.
- Handle `CancellationError` when a newer update supersedes an older one, and keep order-creation endpoints idempotent.
- Handle `.updateFailed`: tell the shopper, then call `updateOrder` again. Pay stays locked until a bind succeeds.
- Replace `error.message == "Payment in progress"` checks with `error == .paymentInProgress`.
- Use the intent returned by `updateOrder { }` instead of capturing it from inside the closure.

## [1.0.1] - 2026-09-24

### Fixed

- The Apple Pay sheet could not be closed after a payment result (success or failure), including via its close button: the SDK released the PassKit delegate before `paymentAuthorizationControllerDidFinish` arrived. The handler now stays alive until PassKit has dismissed the sheet.

## [1.0.0] - 2026-09-08

### Changed

- First stable 1.0 release.

## [0.0.3] - 2026-09-02

### Added

- `EmbeddedPayment.updateStyle` / `updateWalletAppearance` (and the same on `PaymentElement`) restyle a mounted Element without remounting
- `ApplePay.availability()` and `isAvailable` / `isReady` to gate the wallet without presenting PassKit

### Changed

- `appearance.borderRadius` / `borderWidth` now apply to card fields and the methods container (omit-defaults 16 / 20); field chrome uses `componentBorder` / `error`.
- Checkout copy and default chrome colors match Android (`sheet.useOtherCard`, dark text `#F7F6F9`, field/container ink alphas).

### Fixed

- VoiceOver labels on condensed card fields, the sheet close button, and the 3DS close button (`sheet.cancel`).

## [0.0.2] - 2026-08-24

### Breaking

- Removed `WalletButtonStyle` and `WalletAppearance.style`

### Added

- `EmbeddedPayment.confirm()` / `PaymentElement.confirm()` for a merchant-owned Pay button
- `EmbeddedPayment.updateOrder` / `PaymentElement.updateOrder` rebinds a new signed order in place
- `EmbeddedPayment.updateAppearance` / `updateLocale` (and the same on `PaymentElement`)
- `PaymentElement.onContentSizeChange` when the embedded form’s measured height changes
- `EmbeddedPayment.isInteractionEnabled` to gate a merchant CTA during `updateOrder` or an in-flight charge
- `ApplePay.updateOrder` stores the next payable intent; Pay stays locked until it returns
- `ApplePay.dismiss()` closes the PassKit sheet before authorize
- Bulgarian, Hungarian, and Polish checkout copy (`bg`, `hu`, `pl`; region tags like `pl-PL` work)

### Changed

- Default Pay button is a pill (`appearance.primaryButton.borderRadius` 9999)
- Default card validation is `onTouched`
- Payment Sheet always shows the SDK Pay button (`SubmitButtonConfig.visible` is Embedded-only)
- `options.locale` selects UI language by language prefix (`pl` and `pl-PL` use the same catalog) and drives Pay-button amount punctuation
- `updateOrder` keeps the mounted Element visible. Pay stays locked until `.ready`; gate a merchant CTA with `isInteractionEnabled`
- `EmbeddedEvent.processing` is an in-flight charge only — `updateOrder` does not emit it
- `ApplePay` is `@MainActor` (same as `PaymentSheet` / `EmbeddedPayment`)
- Saved cards label the issuer from `bankName`
- Example app is a single Xcode project (`Examples/Example`) with Sheet / Element / Apple Pay samples, store scenarios, and a playground

### Fixed

- SwiftUI `.paymentSheet` and `PaymentSheet.present(from:)` present from a controller that is in a window
- 8-digit appearance hex is AARRGGBB (same as Android)
- Cancelled HTTP (overlapping `updateOrder` / SwiftUI `.task` teardown) is not reported as a payment failure

## [0.0.1] - 2026-08-17

First public release (SPM + CocoaPods `XMoneyPaymentSheet`).

Payment Sheet, Payment Element, and Apple Pay. Products: `XMoneyCore`, `XMoneyApplePay`, `XMoneyPaymentElement`, `XMoneyPaymentSheet`.
