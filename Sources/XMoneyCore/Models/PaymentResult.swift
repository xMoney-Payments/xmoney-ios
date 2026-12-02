import Foundation

/// A 3DS or gateway redirect the shopper must complete.
/// GET challenges carry their parameters in `url`. POST challenges keep them in `formParams`.
package struct ThreeDSChallenge: Equatable, Sendable {
    package let url: URL
    package let formMethod: String
    package let formParams: [String: String]

    package init(url: URL, formMethod: String = "GET", formParams: [String: String] = [:]) {
        self.url = url
        self.formMethod = formMethod.uppercased()
        self.formParams = formParams
    }

    package var isPost: Bool { formMethod == "POST" }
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
}
