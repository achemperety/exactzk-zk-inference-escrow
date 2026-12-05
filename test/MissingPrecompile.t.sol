// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ProofCoreBase} from "./ProofCoreBase.sol";
import {VerifierEntry} from "../src/IVerifierRegistry.sol";
import {ProofStatus} from "../src/ProofCheck.sol";
import {Halo2EzklAdapterV4} from "../src/Halo2EzklAdapterV4.sol";

/// `Halo2EzklAdapterV4` with an account without code in place of the `missing`-th precompile it
/// probes, as on a chain that lacks it. `missing` past the last index leaves all four in place.
contract AdapterOnAChainWithout is Halo2EzklAdapterV4 {
    uint256 internal immutable missing;
    address internal immutable standIn;

    constructor(uint256 missing_, address standIn_) {
        missing = missing_;
        standIn = standIn_;
    }

    function _precompile(uint256 i) internal view override returns (address) {
        return i == missing ? standIn : super._precompile(i);
    }
}

/// ERC-8535's Adapter rule: if a precompile the adapter or its target depends on is absent, the
/// adapter reverts, so the check is Unverifiable whatever the proof.
contract MissingPrecompileTest is ProofCoreBase {
    function _checkBoth(address a) internal returns (ProofStatus right, ProofStatus wrong) {
        uint32 floor = SOLO_VERIFY_GAS_V2 + 10_000;
        (VerifierEntry memory e, bytes32 id) = _register(a, SOLO, 1, OUTPUT_SIZE, floor, SOLO_VK_HASH);
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        right = harness.checkWithEntry(id, e, a, SOLO, floor, c, o, p);
        _setWord(o, 0, _word(o, 0) + 1);
        wrong = harness.checkWithEntry(id, e, a, SOLO, floor, c, o, p);
    }

    function test_with_every_precompile_present_the_answers_are_definite() public {
        (ProofStatus right, ProofStatus wrong) = _checkBoth(address(new AdapterOnAChainWithout(4, address(0))));
        _assertStatus(right, ProofStatus.Valid);
        _assertStatus(wrong, ProofStatus.Invalid);
    }

    function test_an_absent_precompile_makes_the_check_unverifiable() public {
        address absent = makeAddr("no precompile here");
        for (uint256 i = 0; i < 4; i++) {
            (ProofStatus right, ProofStatus wrong) = _checkBoth(address(new AdapterOnAChainWithout(i, absent)));
            _assertStatus(right, ProofStatus.Unverifiable);
            _assertStatus(wrong, ProofStatus.Unverifiable);
        }
    }
}
