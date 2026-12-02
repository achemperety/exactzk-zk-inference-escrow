// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {ReferenceDeploy} from "./external/ReferenceDeploy.sol";
import {IdentityRegistryUpgradeable} from "lib/erc-8004-contracts/contracts/IdentityRegistryUpgradeable.sol";
import {ValidationRegistryUpgradeable} from "lib/erc-8004-contracts/contracts/ValidationRegistryUpgradeable.sol";

/// What the ERC-8004 reference Validation Registry (erc-8004/erc-8004-contracts at b9e466c) does when
/// a request hash that one agent's owner intends to use is opened first for another agent.
///
/// The registry keys a request by its hash alone (`ValidationRegistryUpgradeable.sol:86`) and checks
/// only that the caller may act for the agent named in the same call (`:90-96`). It records that
/// agent with the request (`:98-110`). An answer is accepted by hash and attributed to the recorded
/// agent (`:123-132`), and `getSummary` counts it for that agent.
///
/// "Before A's request lands" covers both a hash the copier learned in advance and a request A has
/// sent but that is not yet in a block: in both cases the copier's request executes first.
/// The validators here are plain accounts that answer by hash, as the registry allows.
contract ERC8004RequestHashFindingTest is Test {
    IdentityRegistryUpgradeable internal identity;
    ValidationRegistryUpgradeable internal validation;

    address internal ownerA = makeAddr("owner of agent A");
    address internal ownerB = makeAddr("owner of agent B, the copier");
    address internal validator = makeAddr("validator A chose");
    address internal copiersValidator = makeAddr("validator the copier controls");

    uint256 internal agentA;
    uint256 internal agentB;

    function setUp() public {
        (identity, validation) = ReferenceDeploy.erc8004();
        vm.prank(ownerB);
        agentB = identity.register("ipfs://agent-b"); // any address can register an agent
        vm.prank(ownerA);
        agentA = identity.register("ipfs://agent-a");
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

        // The validator A chose cannot answer this hash (line 125); only the copier's can, and
        // only under agent B.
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
