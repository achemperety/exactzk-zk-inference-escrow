// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// The fields of a request document that a payload-binding validator reads. The document is the
/// bytes whose keccak256 is the `requestHash`; the harness parses it, as a validator would after
/// fetching it from the request URI.
struct RequestDocument {
    bool hasAgentId;
    uint256 agentId;
    bool hasChainId;
    uint256 chainId;
    bool hasValidator;
    address validator;
}

/// WRITTEN FOR THIS TEST CORPUS ONLY (docs/test-vectors/erc8004-request-binding/).
///
/// Approach (a) of the corpus: the validator-side check that ethereum/ERCs pull request 2314 (head
/// 9880bf4e) adds to ERC-8004's Validation Response section:
///
///   "Before responding, the validator SHOULD check that the *agentId* named in the request payload
///   equals the *agentId* stored for *requestHash* (as returned by `getValidationStatus`), and that
///   the chain ID and *validatorAddress*, where the payload includes them, match. If any of these
///   differs, or the payload names no *agentId*, the validator SHOULD NOT respond."
library PayloadBindingCheck {
    /// The empty string if the validator may respond; otherwise why it does not. Checked in this
    /// order, so a document that fails several checks reports the first.
    function refusal(RequestDocument memory doc, uint256 storedAgentId, uint256 chainId, address self)
        internal
        pure
        returns (string memory)
    {
        if (!doc.hasAgentId) return "no-agent-id";
        if (doc.agentId != storedAgentId) return "agent-mismatch";
        if (doc.hasChainId && doc.chainId != chainId) return "chain-mismatch";
        if (doc.hasValidator && doc.validator != self) return "validator-mismatch";
        return "";
    }
}
