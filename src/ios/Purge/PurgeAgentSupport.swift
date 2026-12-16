//
//  PurgeAgentSupport.swift
//  Minis - Purge
//
//  AIChatViewModel hooks for dsh-purge's continue-retry behaviour. Refusal
//  retry lives inline in AgentLoop (it needs the loop's local state); this
//  file owns the post-turn auto-continue bridge that reuses the proven resume()
//  path instead of duplicating the loop's bookkeeping.
//

import Foundation

extension AIChatViewModel {
    /// Called at the end of send()/resume() epilogues, after isProcessing was
    /// cleared. If the last turn ended in a dropped stream or max_tokens and
    /// Purge's autoContinue is enabled, tap Resume for the user (up to
    /// continueMax times per user message).
    func purgeMaybeAutoContinue() {
        let store = PurgeStore.shared
        let cfg = store.config
        guard cfg.enabled, cfg.autoContinue else {
            purgeContinueEligible = false
            return
        }
        guard canResume, !userDidCancel, purgeContinueEligible else { return }
        guard purgeContinueCount < cfg.continueMax else {
            purgeContinueEligible = false
            store.audit("continue_give_up", "attempts=\(purgeContinueCount) max=\(cfg.continueMax)")
            return
        }
        purgeContinueEligible = false
        purgeContinueCount += 1
        let attempt = purgeContinueCount
        store.audit("continue_retry", "attempt=\(attempt)/\(cfg.continueMax)")
        Task { @MainActor [weak self] in
            // A short pause lets the epilogue settle (and a user Stop win the race).
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard let self, !Task.isCancelled else { return }
            guard self.canResume, !self.isProcessing, !self.userDidCancel else { return }
            self.resume()
        }
    }
}
