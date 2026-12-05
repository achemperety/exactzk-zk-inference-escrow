// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ProofCoreBase} from "./ProofCoreBase.sol";
import {Halo2EzklAdapterV4} from "../src/Halo2EzklAdapterV4.sol";

/// ERC-8535's two reference entries, from the real verifiers and adapter V4 compiled with this
/// repository's foundry.toml, and the ids of the entries deployed before v3.2, which the address-free
/// registry computes unchanged: an id never depended on the addresses.
contract ReferenceIdsTest is ProofCoreBase {
    bytes32 internal constant EZKL = keccak256("halo2-kzg-bn254/ezkl");
    bytes32 internal constant SOLO_CODE_HASH = 0x8cd0b80f6b67e187a9ee98478fdd1278b8e1b666d666d442920aaf911f485f49;
    bytes32 internal constant K8_CODE_HASH = 0x471c8109f1a03375b17ae6afd421f5857346edf92bf37fce1c7b90a3e02d7ef1;

    function test_the_reference_entries_have_the_ercs_ids() public view {
        assertEq(Halo2EzklAdapterV4(address(adapterV4)).proofSystem(), EZKL, "proof system");
        assertEq(SOLO.codehash, SOLO_CODE_HASH, "solo verifier");
        assertEq(K8.codehash, K8_CODE_HASH, "K=8 verifier");
        assertEq(soloEntry.minVerifyGas, 645_000, "solo floor");
        assertEq(k8Entry.minVerifyGas, 712_000, "K=8 floor");
        assertEq(soloId, SOLO_ID_V4, "solo");
        assertEq(k8Id, K8_ID_V4, "K=8");
        assertEq(registry.computeId(EZKL, soloEntry), SOLO_ID_V4, "computeId, solo");
        assertEq(registry.computeId(EZKL, k8Entry), K8_ID_V4, "computeId, K=8");
    }

    function test_the_v3_2_deployment_registered_the_reference_entries() public view {
        string memory v32 = vm.readFile("deployments/base-sepolia-v3.2.json");
        assertEq(vm.parseJsonBytes32(v32, ".verifierIds.solo"), SOLO_ID_V4, "v3.2 solo");
        assertEq(vm.parseJsonBytes32(v32, ".verifierIds.k8"), K8_ID_V4, "v3.2 K=8");
        assertEq(vm.parseJsonBytes32(v32, ".entries.solo.adapterCodeHash"), address(adapterV4).codehash, "v3.2 adapter");
        assertEq(vm.parseJsonUint(v32, ".entries.solo.minVerifyGas"), soloEntry.minVerifyGas, "v3.2 solo floor");
        assertEq(vm.parseJsonUint(v32, ".entries.k8.minVerifyGas"), k8Entry.minVerifyGas, "v3.2 K=8 floor");
    }

    function test_the_ids_deployed_before_v3_2_are_unchanged() public view {
        string memory v30 = vm.readFile("deployments/base-sepolia.json");
        string memory v31 = vm.readFile("deployments/base-sepolia-v3.1.json");
        assertEq(soloIdV1, vm.parseJsonBytes32(v30, ".verifierIds.solo"), "v3.0 solo");
        assertEq(k8IdV1, vm.parseJsonBytes32(v30, ".verifierIds.k8"), "v3.0 K=8");
        assertEq(soloIdV2, vm.parseJsonBytes32(v31, ".verifierIds.solo"), "v3.1 solo");
        assertEq(k8IdV2, vm.parseJsonBytes32(v31, ".verifierIds.k8"), "v3.1 K=8");
    }
}
