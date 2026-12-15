// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// A receipt as issued (`receipt` in a vector).
struct SettlementReceipt {
    bytes32 receiptId;
    address consumer;
    uint256 chainId;
    address registry;
    address validator;
    uint256 agentId;
    address asset;
    uint256 amount;
    uint256 issuedAt;
    uint256 expiresAt;
    /// Vector 08 only. Without one, the authorization is not checked, as in the reference checker.
    bool hasAuthorizationId;
    bytes32 authorizationId;
}

/// The receipt as presented to a consumer (`presentation` in a vector).
struct Presentation {
    address consumer;
    uint256 chainId;
    address registry;
    address validator;
    uint256 agentId;
    address asset;
    uint256 amount;
    uint256 presentedAt;
}

/// The decision of the `settlementReplay` column: the profile erc8004-settlement-replay, draft v1, by
/// Asin-hhc.org (github.com/dbottrader/asin-hhc-recovered-data at 3811ced, erc8004-settlement-replay/,
/// MIT; vector 08 and the authorization check from commit 3811ced). The check order and the reasons are the profile's. The Solidity is ours, written from its
/// README and its reference checker.
///
/// WRITTEN FOR THIS TEST CORPUS ONLY (docs/test-vectors/erc8004-settlement-replay/). Not audited and
/// not deployed. It assumes, as the profile does, that the receipt itself has been verified.
library SettlementReplayCheck {
    /// The reason to refuse, or an empty string to accept. The first check that fails gives the reason.
    /// `receiptConsumed`: the receipt's id is in the consumer's consumed set. `authorizationConsumed`: the
    /// receipt names an authorization id, and it is in the consumer's consumed set.
    function refusal(
        SettlementReceipt memory r,
        Presentation memory p,
        bool receiptConsumed,
        bool authorizationConsumed
    ) internal pure returns (string memory) {
        if (r.consumer != p.consumer) return "consumer-mismatch";
        if (r.chainId != p.chainId) return "chain-mismatch";
        if (r.registry != p.registry) return "registry-mismatch";
        if (r.validator != p.validator) return "validator-mismatch";
        if (r.agentId != p.agentId) return "agent-mismatch";
        if (r.asset != p.asset) return "asset-mismatch";
        if (r.amount != p.amount) return "amount-mismatch";
        // Inclusive: a presentation at exactly expiresAt is still in time.
        if (p.presentedAt > r.expiresAt) return "expired";
        if (receiptConsumed) return "already-consumed";
        if (authorizationConsumed) return "authorization-consumed";
        return "";
    }
}
