import Foundation

/// A 3DS or gateway redirect the shopper must complete. Parameters are already folded into `url`.
package struct ThreeDSChallenge: Equatable, Sendable {
    package let url: URL

    package init(url: URL) {
        self.url = url
    }
}

package enum PaymentSubmissionResult {
    case needs3DS(ThreeDSChallenge)
    case redirect(url: URL)
    case transaction(id: String)
}

package struct EngineResult {
    package enum Status: String {
        case complete
        case failed
        case canceled
        /// Crypto transfer is on-chain and awaiting confirmation. The merchant polls for the final result.
        case processing
    }

    package let status: Status
    package let transaction: Transaction?
    package let errorCode: String?
    package let errorMessage: String?

    package init(
        status: Status,
        transaction: Transaction?,
        errorCode: String?,
        errorMessage: String?
    ) {
        self.status = status
        self.transaction = transaction
        self.errorCode = errorCode
        self.errorMessage = errorMessage
    }

    package static func failed(_ error: PaymentError) -> EngineResult {
        EngineResult(
            status: .failed,
            transaction: nil,
            errorCode: error.code,
            errorMessage: error.merchantMessage()
        )
    }
}

public enum PaymentResult: Equatable, Sendable {
    case complete(Transaction)
    case failed(PaymentError)
    case canceled
    /// The shopper left a crypto payment that is already on-chain. The order is consumed.
    /// Poll the transaction from your backend for the final result.
    case processing(Transaction)
}
