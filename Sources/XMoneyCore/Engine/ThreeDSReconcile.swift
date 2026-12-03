import Foundation

/// Soft-cancel grace after the user closes the ACS page (~1–2 poll intervals).
let threeDSCancelReconcileGraceNanoseconds: UInt64 = 4_000_000_000

/// Soft-cancel grace after the shopper cancels the bank-app waiting screen.
/// Long enough for an approval that just landed, short of the 10 minute ACS poll.
let threeDSBankHandoffCancelGraceNanoseconds: UInt64 = 30_000_000_000

package enum ThreeDSChallengeFollowUp: Equatable {
    case waitForPoll
    case reconcileCancel(graceNanoseconds: UInt64)
    case throwThreeDS(String)
    case throwThreeDSUnlessComplete(String)
}

func threeDSChallengeFollowUp(_ end: ThreeDSChallengeEnd) -> ThreeDSChallengeFollowUp {
    switch end {
    case .closedByPoll:
        return .waitForPoll
    case .userCanceled(let bankHandoff):
        let grace = bankHandoff
            ? threeDSBankHandoffCancelGraceNanoseconds
            : threeDSCancelReconcileGraceNanoseconds
        return .reconcileCancel(graceNanoseconds: grace)
    case .unavailable:
        return .throwThreeDS("Unable to present the authentication challenge")
    case .rejectedRedirect:
        return .throwThreeDSUnlessComplete("Insecure authentication redirect")
    }
}

private struct ThreeDSGraceTimeout: Error {}

func requireTransactionIdForThreeDS(_ transactionId: String?) throws -> String {
    guard let transactionId else {
        throw PaymentError.threeDS("Missing transaction id")
    }
    return transactionId
}

func resultFromTransaction(_ tx: Transaction) -> EngineResult {
    let status = tx.status ?? ""
    let succeeded = tx.isSuccessfulComplete
    return EngineResult(
        status: succeeded ? .complete : .failed,
        transaction: tx,
        errorCode: succeeded ? nil : "PAYMENT_ERROR",
        errorMessage: succeeded ? nil : "Transaction \(status)"
    )
}

func isTransactionComplete(_ tx: Transaction) -> Bool {
    tx.isComplete
}

/// After the user cancels the 3DS UI: one immediate status check, then a short
/// wait on the in-flight poll so a just-completed auth is not reported as canceled.
func reconcileCanceledThreeDS(
    fetchTransaction: @escaping () async throws -> Transaction,
    pollTask: Task<EngineResult, Error>,
    graceNanoseconds: UInt64 = threeDSCancelReconcileGraceNanoseconds,
    fetchTimeoutNanoseconds: UInt64 = reconcileFetchTimeoutNanoseconds
) async -> EngineResult {
    let immediate = await fetchTransactionBounded(fetchTransaction, timeoutNanoseconds: fetchTimeoutNanoseconds)
    if let immediate, let result = terminalCancelResult(immediate) {
        pollTask.cancel()
        return result
    }

    if let polled = await awaitPoll(pollTask, graceNanoseconds: graceNanoseconds) {
        return polled
    }

    // Grace ran out. Read once more so a crypto transfer that went on-chain meanwhile is not reported as canceled.
    let latest = await fetchTransactionBounded(fetchTransaction, timeoutNanoseconds: fetchTimeoutNanoseconds) ?? immediate
    if let latest, let result = terminalCancelResult(latest) {
        return result
    }
    return EngineResult(status: .canceled, transaction: nil, errorCode: nil, errorMessage: nil)
}

/// A finished payment wins over a crypto transfer that is still confirming.
private func terminalCancelResult(_ tx: Transaction) -> EngineResult? {
    cryptoFallbackResult(tx)
}

/// What a crypto payment is, from its transaction, when the SDK cannot wait any longer (page closed, poll ended).
/// `nil` means nothing on-chain was seen, so the caller keeps its own result. `succeeded` can be seen before the
/// xMoney status catches up, so it is reported as `processing` and the merchant confirms the final state.
func cryptoFallbackResult(_ tx: Transaction) -> EngineResult? {
    if isTransactionComplete(tx) {
        return resultFromTransaction(tx)
    }
    switch tx.cryptoTransactionStatus {
    case .processing, .succeeded:
        return EngineResult(status: .processing, transaction: tx, errorCode: nil, errorMessage: nil)
    default:
        return nil
    }
}

/// Seconds the last status read may take before the SDK gives up on it.
private let reconcileFetchTimeoutNanoseconds: UInt64 = 5_000_000_000

/// One status read that cannot hold the screen on a bad network. `nil` on error or timeout.
func fetchTransactionBounded(
    _ fetchTransaction: @escaping () async throws -> Transaction,
    timeoutNanoseconds: UInt64 = reconcileFetchTimeoutNanoseconds
) async -> Transaction? {
    await withTaskGroup(of: Transaction?.self) { group in
        group.addTask { try? await fetchTransaction() }
        group.addTask {
            try? await Task.sleep(nanoseconds: timeoutNanoseconds)
            return nil
        }
        let first = await group.next() ?? nil
        group.cancelAll()
        return first
    }
}

/// Waits for the in-flight poll. `nil` when the grace ran out or the poll failed.
private func awaitPoll(
    _ pollTask: Task<EngineResult, Error>,
    graceNanoseconds: UInt64
) async -> EngineResult? {
    do {
        return try await withThrowingTaskGroup(of: EngineResult.self) { group in
            group.addTask {
                try await pollTask.value
            }
            group.addTask {
                try await Task.sleep(nanoseconds: graceNanoseconds)
                throw ThreeDSGraceTimeout()
            }
            defer {
                group.cancelAll()
                pollTask.cancel()
            }
            return try await group.next()
        }
    } catch {
        pollTask.cancel()
        return nil
    }
}
