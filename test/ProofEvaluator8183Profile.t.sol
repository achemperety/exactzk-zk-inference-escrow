// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC8183EvaluatorProfile} from "./external/judge-protocol/ERC8183EvaluatorProfile.sol";
import {Fixtures} from "./fixtures/Fixtures.sol";
import {Halo2EzklAdapterV4} from "../src/Halo2EzklAdapterV4.sol";
import {ProofEvaluator8183} from "../src/ProofEvaluator8183.sol";
import {VerifierEntry} from "../src/IVerifierRegistry.sol";
import {VerifierRegistry} from "../src/VerifierRegistry.sol";

/// vijaygopalbalasa's ten checks for an ERC-8183 evaluator (test/external/judge-protocol/README.md)
/// against `ProofEvaluator8183` as it is in src/, deployed locally, with the stored solo proof. No fork
/// and no endpoint, so all ten run in every `forge test`. The checks look at the job and the balances,
/// never at whether a call reverted; the calls below therefore swallow reverts.
contract ProofEvaluator8183ProfileTest is ERC8183EvaluatorProfile {
    address internal constant SOLO = address(0x5010);
    bytes32 internal constant SOLO_VK_HASH = 0x13cff0426abe00c941934bdd6bb7757f2e703fb9f6862bf08a783eeca08b4ff2;
    /// The solo entry's id, on the testnet and in ERC-8535 (test/ReferenceIds.t.sol).
    bytes32 internal constant SOLO_ID = 0x40936d83e9f1a91879f4a738b1c0aceb68560c1a530bb28c2e2e17acedc00384;
    uint32 internal constant VERIFY_GAS = 645_000;

    ProofEvaluator8183 internal evaluator;
    Halo2EzklAdapterV4 internal adapter;
    VerifierEntry internal entry;
    bytes32 internal commitment;
    bytes internal output;

    function _setUpTarget() internal override returns (bool) {
        _deployEscrow();
        vm.etch(SOLO, Fixtures.verifierBytecode());
        adapter = new Halo2EzklAdapterV4();
        VerifierRegistry registry = new VerifierRegistry();
        entry = VerifierEntry({
            lanes: 1,
            outputSize: 320,
            minVerifyGas: VERIFY_GAS,
            adapterCodeHash: address(adapter).codehash,
            targetCodeHash: SOLO.codehash,
            vkHash: SOLO_VK_HASH,
            emptyLane: bytes32(0)
        });
        assertEq(registry.register(entry, address(adapter), SOLO), SOLO_ID, "the deployed solo entry");
        evaluator = new ProofEvaluator8183(registry);

        // The proof's public values: the input commitment, then the ten outputs.
        uint256[] memory instances = Fixtures.instances();
        commitment = bytes32(instances[0]);
        for (uint256 i = 1; i < instances.length; i++) {
            output = bytes.concat(output, bytes32(instances[i]));
        }
        return true;
    }

    function _evaluator() internal view override returns (address) {
        return address(evaluator);
    }

    function _agree(uint256 jobId) internal override {
        vm.prank(client);
        evaluator.setTerms(address(escrow), jobId, ProofEvaluator8183.JobTerms(SOLO_ID, commitment));
    }

    /// Anyone may present a proof.
    function _present(uint256 jobId, bytes memory proof) private {
        vm.prank(stranger);
        try evaluator.evaluate(address(escrow), jobId, entry, address(adapter), SOLO, VERIFY_GAS, output, proof) {}
            catch {}
    }

    function _yes(uint256 jobId) internal override {
        _present(jobId, Fixtures.proofBytes());
    }

    function _forgedYes(uint256 jobId) internal override {
        bytes memory proof = Fixtures.proofBytes();
        proof[proof.length - 1] ^= 0x01;
        _present(jobId, proof);
    }

    /// The evaluator never judges against the provider: its only "no" is the provider's own forfeit.
    function _no(uint256 jobId) internal override {
        vm.prank(provider);
        try evaluator.forfeit(address(escrow), jobId) {} catch {}
    }

    function _moveTheBar(uint256 jobId) internal override {
        vm.prank(client);
        try evaluator.setTerms(
            address(escrow), jobId, ProofEvaluator8183.JobTerms(SOLO_ID, keccak256("another input"))
        ) {}
            catch {}
    }
}
