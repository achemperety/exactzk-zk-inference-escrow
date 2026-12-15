// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Presentation, SettlementReceipt, SettlementReplayCheck} from "./SettlementReplayCheck.sol";

/// A consumer of settlement receipts, in either column of the corpus. It books what it would pay
/// instead of moving a token.
///
/// WRITTEN FOR THIS TEST CORPUS ONLY (docs/test-vectors/erc8004-settlement-replay/). Not audited and
/// not deployed. It does not verify the receipt: both columns assume that is done.
contract SettlementConsumer {
    /// False for `control`, which checks none of the bindings, the expiry or the consumption.
    bool public immutable applyProfile;

    mapping(bytes32 receiptId => bool) public consumed;
    mapping(bytes32 authorizationId => bool) public authorizationConsumed;
    mapping(address asset => uint256) public paid;
    uint256 public payments;

    constructor(bool applyProfile_) {
        applyProfile = applyProfile_;
    }

    /// The consumer, the chain and the time come from where the call runs; the caller claims the rest.
    /// Accepting consumes the receipt, and the authorization it names, and books the payment in one call.
    /// Refusing changes nothing.
    function present(
        SettlementReceipt calldata r,
        address registry,
        address validator,
        uint256 agentId,
        address asset,
        uint256 amount
    ) external returns (string memory reason) {
        if (applyProfile) {
            Presentation memory p = Presentation({
                consumer: address(this),
                chainId: block.chainid,
                registry: registry,
                validator: validator,
                agentId: agentId,
                asset: asset,
                amount: amount,
                presentedAt: block.timestamp
            });
            reason = SettlementReplayCheck.refusal(
                r, p, consumed[r.receiptId], r.hasAuthorizationId && authorizationConsumed[r.authorizationId]
            );
            if (bytes(reason).length != 0) return reason;
        }
        consumed[r.receiptId] = true;
        if (r.hasAuthorizationId) authorizationConsumed[r.authorizationId] = true;
        paid[asset] += amount;
        payments++;
    }

    /// Puts a vector's `priorState` in place.
    function seedConsumed(bytes32 receiptId) external {
        consumed[receiptId] = true;
    }

    /// Puts a vector's `priorState.consumedAuthorizationIds` in place.
    function seedAuthorizationConsumed(bytes32 authorizationId) external {
        authorizationConsumed[authorizationId] = true;
    }
}
