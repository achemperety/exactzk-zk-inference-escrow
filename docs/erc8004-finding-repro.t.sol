// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

// A self-contained reproduction for erc-8004/erc-8004-contracts at commit b9e466c. It depends only on
// that repository's own contracts and its forge-std dev dependency.
//
//     cp ERC8004RequestHashFinding.t.sol <erc-8004-contracts>/test/
//     cd <erc-8004-contracts> && npm ci
//     npx hardhat test solidity test/ERC8004RequestHashFinding.t.sol
//
// What it shows: the Validation Registry keys a request by `requestHash` alone
// (contracts/ValidationRegistryUpgradeable.sol:86) and checks only that the caller may act for the
// agent named in the same call (:90-96). It records that agent with the request (:98-110). A response
// is accepted by hash and attributed to the recorded agent (:123-132), and `getSummary` counts it for
// that agent. So whoever controls some agent B and learns a hash that agent A's owner means to use can
// open it first for B. The validators below are plain accounts that answer by hash, as the registry
// allows.

import {Test} from "forge-std/Test.sol";
import {ERC1967Proxy} from "../contracts/ERC1967Proxy.sol";
import {HardhatMinimalUUPS} from "../contracts/HardhatMinimalUUPS.sol";
import {IdentityRegistryUpgradeable} from "../contracts/IdentityRegistryUpgradeable.sol";
import {ValidationRegistryUpgradeable} from "../contracts/ValidationRegistryUpgradeable.sol";

contract ERC8004RequestHashFindingTest is Test {
    IdentityRegistryUpgradeable internal identity;
    ValidationRegistryUpgradeable internal validation;

    address internal ownerA = makeAddr("owner of agent A");
    address internal ownerB = makeAddr("owner of agent B, the copier");
    address internal validator = makeAddr("validator A chose");
    address internal copiersValidator = makeAddr("validator the copier controls");

    uint256 internal agentA;
    uint256 internal agentB;

    /// The registries deployed as test/core.ts does: a proxy to HardhatMinimalUUPS, which makes the
    /// deployer the owner, then an upgrade to the real implementation with its initialiser.
    function setUp() public {
        identity = IdentityRegistryUpgradeable(_minimalProxy(address(0)));
        HardhatMinimalUUPS(address(identity))
            .upgradeToAndCall(
                address(new IdentityRegistryUpgradeable()), abi.encodeCall(IdentityRegistryUpgradeable.initialize, ())
            );
        validation = ValidationRegistryUpgradeable(_minimalProxy(address(identity)));
        HardhatMinimalUUPS(address(validation))
            .upgradeToAndCall(
                address(new ValidationRegistryUpgradeable()),
                abi.encodeCall(ValidationRegistryUpgradeable.initialize, (address(identity)))
            );

        vm.prank(ownerB);
        agentB = identity.register("ipfs://agent-b"); // any address can register an agent
        vm.prank(ownerA);
        agentA = identity.register("ipfs://agent-a");
    }

    function _minimalProxy(address identityRegistry) private returns (address) {
        HardhatMinimalUUPS minimal = new HardhatMinimalUUPS();
        return
            address(
                new ERC1967Proxy(address(minimal), abi.encodeCall(HardhatMinimalUUPS.initialize, (identityRegistry)))
            );
    }

    function _only(address a) internal pure returns (address[] memory v) {
        v = new address[](1);
        v[0] = a;
    }

    /// A request hash that names agent A in its own preimage, as a careful requester would build it.
    function _hashForA(bytes32 salt) internal view returns (bytes32) {
        return keccak256(abi.encode("request payload", agentA, salt));
    }

    function test_a_copied_hash_blocks_the_owner_and_the_answer_is_recorded_under_the_copier() public {
        bytes32 h = _hashForA("1");

        // B's owner opens A's hash first, for agent B and with the validator A intended.
        vm.prank(ownerB);
        validation.validationRequest(validator, agentB, "ipfs://copied", h);

        // A's request with the same hash then reverts: line 86. It neither overwrites nor coexists.
        vm.prank(ownerA);
        vm.expectRevert(bytes("exists"));
        validation.validationRequest(validator, agentA, "ipfs://a", h);

        (address v, uint256 recorded,,,,) = validation.getValidationStatus(h);
        assertEq(v, validator, "the validator A intended");
        assertEq(recorded, agentB, "recorded for the copier's agent");

        // The validator answers by hash; the registry attributes the answer to agent B (line 132).
        vm.expectEmit(address(validation));
        emit ValidationRegistryUpgradeable.ValidationResponse(validator, agentB, h, 100, "", bytes32(0), "passed");
        vm.prank(validator);
        validation.validationResponse(h, 100, "", bytes32(0), "passed");

        (uint64 countB, uint8 avgB) = validation.getSummary(agentB, _only(validator), "");
        (uint64 countA,) = validation.getSummary(agentA, _only(validator), "");
        assertEq(countB, 1, "counted for agent B");
        assertEq(avgB, 100, "agent B's average");
        assertEq(countA, 0, "nothing for agent A");
        assertEq(validation.getAgentValidations(agentA).length, 0, "agent A has no request");
        assertEq(validation.getAgentValidations(agentB)[0], h, "the request is listed under agent B");
    }

    function test_a_copier_naming_its_own_validator_makes_the_hash_unanswerable_for_A() public {
        bytes32 h = _hashForA("2");
        vm.prank(ownerB);
        validation.validationRequest(copiersValidator, agentB, "ipfs://copied", h);

        vm.prank(ownerA);
        vm.expectRevert(bytes("exists"));
        validation.validationRequest(validator, agentA, "ipfs://a", h);

        // The validator A chose cannot answer this hash (line 125); only the copier's can, and only
        // under agent B.
        vm.prank(validator);
        vm.expectRevert(bytes("not validator"));
        validation.validationResponse(h, 100, "", bytes32(0), "passed");
        vm.prank(copiersValidator);
        validation.validationResponse(h, 0, "", bytes32(0), "failed");

        (uint64 countA,) = validation.getSummary(agentA, new address[](0), "");
        (uint64 countB, uint8 avgB) = validation.getSummary(agentB, new address[](0), "");
        assertEq(countA, 0, "agent A's summary is untouched");
        assertEq(countB, 1, "the copier's answer counts for its own agent only");
        assertEq(avgB, 0, "whatever it chose to write");
    }

    function test_the_owner_recovers_with_another_hash() public {
        bytes32 h = _hashForA("3");
        vm.prank(ownerB);
        validation.validationRequest(validator, agentB, "ipfs://copied", h);

        bytes32 h2 = _hashForA("3, again");
        vm.prank(ownerA);
        validation.validationRequest(validator, agentA, "ipfs://a", h2);
        vm.prank(validator);
        validation.validationResponse(h2, 100, "", bytes32(0), "passed");
        (uint64 countA, uint8 avgA) = validation.getSummary(agentA, _only(validator), "");
        assertEq(countA, 1, "answered under agent A");
        assertEq(avgA, 100, "agent A's average");
    }

    function test_copying_needs_some_agent_but_anyone_can_register_one() public {
        bytes32 h = _hashForA("4");
        address noAgent = makeAddr("no agent");
        vm.prank(noAgent);
        vm.expectRevert(bytes("Not authorized"));
        validation.validationRequest(validator, agentA, "ipfs://copied", h);

        vm.prank(noAgent);
        uint256 own = identity.register();
        vm.prank(noAgent);
        validation.validationRequest(validator, own, "ipfs://copied", h);
        (, uint256 recorded,,,,) = validation.getValidationStatus(h);
        assertEq(recorded, own, "a freshly registered agent is enough");
    }
}
