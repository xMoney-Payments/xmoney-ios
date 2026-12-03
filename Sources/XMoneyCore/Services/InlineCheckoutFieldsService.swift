import Foundation
#if DEBUG
import OSLog
#endif

struct InlineCheckoutFieldsService {
    let http: HTTPClient
    let env: PaymentEnvironment
    /// Pause before the single retry. A short blip should not skip customer details for the whole session.
    let retryDelayNanoseconds: UInt64

    init(http: HTTPClient, env: PaymentEnvironment, retryDelayNanoseconds: UInt64 = 400_000_000) {
        self.http = http
        self.env = env
        self.retryDelayNanoseconds = retryDelayNanoseconds
    }

    #if DEBUG
    private static let logger = Logger(subsystem: "com.xmoney.paymentsheet", category: "customer-details")
    #endif

    /// `unavailable` is true when the request cannot be made or fails.
    /// A successful response may still list no fields.
    /// One retry after a short backoff, unless the task was cancelled.
    func getFields(sessionToken: String) async -> InlineFieldsResult {
        guard !sessionToken.isEmpty else { return InlineFieldsResult(fields: [], unavailable: true) }
        let first = await fetchFields(sessionToken: sessionToken)
        guard first.unavailable, !Task.isCancelled else { return first }
        try? await Task.sleep(nanoseconds: retryDelayNanoseconds)
        guard !Task.isCancelled else { return first }
        return await fetchFields(sessionToken: sessionToken)
    }

    private func fetchFields(sessionToken: String) async -> InlineFieldsResult {
        do {
            let url = APIURL.make(base: env.apiNextBaseURL, path: SdkConstants.inlineCheckoutFieldsPath)
            let result = try await http.getJSON(url: url, bearer: sessionToken)
            let fields = APIMap.stringList(result["data"])
            #if DEBUG
            Self.logger.debug("inline-checkout fields: \(fields.joined(separator: ","), privacy: .public)")
            #endif
            return InlineFieldsResult(fields: fields, unavailable: false)
        } catch {
            #if DEBUG
            Self.logger.debug("inline-checkout fields failed: \(String(describing: error), privacy: .public)")
            #endif
            return InlineFieldsResult(fields: [], unavailable: true)
        }
    }
}

struct InlineFieldsResult: Sendable {
    var fields: [String]
    var unavailable: Bool
}
