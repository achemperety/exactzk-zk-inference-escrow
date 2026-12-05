// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {IVerifierRegistry, VerifierEntry} from "erc8535/IVerifierRegistry.sol";
import {ProofCheck, ProofStatus} from "erc8535/ProofCheck.sol";

/// ERC-8535's check, with the entry, the copies and the gas from the caller.
contract CheckHarness {
    IVerifierRegistry public immutable registry;

    constructor(IVerifierRegistry r) {
        registry = r;
    }

    function check(
        bytes32 id,
        VerifierEntry calldata e,
        address adapter,
        address target,
        uint256 verifyGas,
        bytes32[] calldata c,
        bytes calldata o,
        bytes calldata p
    ) external view returns (ProofStatus) {
        return ProofCheck.check(registry, id, e, adapter, target, verifyGas, c, o, p);
    }
}
