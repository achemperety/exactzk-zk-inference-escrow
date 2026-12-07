// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {RequestDocument} from "./PayloadBindingCheck.sol";

/// WRITTEN FOR THIS TEST CORPUS ONLY (docs/test-vectors/erc8004-request-binding/combined-v0/). Not
/// ERC-8004 text, not audited, never deployed.
///
/// The validator side of the combined profile `erc8004.request-binding.combined-v0`, proposed in an
/// independent review of this corpus (pipavlo82/erc8373-independent-review at 5b9f3b41,
/// erc8004-request-binding-independent-review-20261206/original/PROPOSED_COMBINED_PROFILE.md):
///
/// - rule 2: the request document MUST contain `agentId`, `chainId` and the validator's address (the
///   JSON key is `validator`, as in the corpus documents);
/// - rule 3: before responding, the validator MUST compare all three with the registry key, the
///   execution chain ID and its own address; on any absence, parse failure or mismatch it sends no
///   response transaction, never a response of 0.
///
/// The registry side (rules 1, 4 and 5) is `KeyedValidationRegistry`. Unlike `PayloadBindingCheck`
/// (pull request 2314), the chain ID and the validator are required, and the agent is compared with
/// the key the request was stored under rather than with a record looked up by hash.
library CombinedProfileCheck {
    /// The empty string if the validator may respond; otherwise why it sends nothing. `parsed` is false
    /// if the document is not JSON, if a required field does not read as its type, or if a required
    /// field appears more than once. Checked in this order: parsing, presence (agentId, chainId,
    /// validator), then equality in the same order.
    function refusal(bool parsed, RequestDocument memory doc, uint256 keyAgentId, uint256 chainId, address self)
        internal
        pure
        returns (string memory)
    {
        if (!parsed) return "parse-failure";
        if (!doc.hasAgentId) return "no-agent-id";
        if (!doc.hasChainId) return "no-chain-id";
        if (!doc.hasValidator) return "no-validator";
        if (doc.agentId != keyAgentId) return "agent-mismatch";
        if (doc.chainId != chainId) return "chain-mismatch";
        if (doc.validator != self) return "validator-mismatch";
        return "";
    }
}
