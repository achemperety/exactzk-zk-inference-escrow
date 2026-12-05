// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Vm} from "forge-std/Vm.sol";
import {ProofCoreBase} from "./ProofCoreBase.sol";
import {ProofCheckHarness} from "./mocks/Mocks.sol";
import {IVerifierRegistry, VerifierEntry} from "../src/IVerifierRegistry.sol";
import {VerifierRegistry} from "../src/VerifierRegistry.sol";
import {ProofStatus} from "../src/ProofCheck.sol";

// Regression test for the registration attack that ERC-8535's "Entries hold no addresses" describes,
// in the form the ERC states. EIP-6780 still removes an account that runs SELFDESTRUCT in the
// transaction that created it. So anyone can create a copy of registered code, show it to `register`
// and have it destroyed, all in one transaction. The copied code needs no SELFDESTRUCT of its own: the
// init code DELEGATECALLs a helper that runs it, then returns the honest runtime code unchanged, and
// the copy keeps that code and its hash until the transaction ends.
//
// Against v3.1's registry, whose entries held the two addresses, this left an id that existed but
// pointed at nothing: every check read Unverifiable, and AlreadyRegistered kept anyone from
// registering the same content at a live copy. Here the attacker registers the reference solo entry
// first, on a fresh registry, through a copy destroyed this way, and the entry is no worse for it.

/// Called with DELEGATECALL from the copy's init code: marks the copy for destruction.
contract Bomb {
    fallback() external {
        selfdestruct(payable(tx.origin));
    }
}

/// In one call: creates the copy with CREATE, registers the entry through it, and returns.
contract Attacker {
    function attack(
        bytes memory init,
        IVerifierRegistry registry,
        VerifierEntry memory e,
        bool copyIsAdapter,
        address other
    ) external returns (address copy) {
        assembly ("memory-safe") {
            copy := create(0, add(init, 0x20), mload(init))
        }
        require(copy != address(0), "create");
        if (copyIsAdapter) registry.register(e, copy, other);
        else registry.register(e, other, copy);
    }
}

/// The attack runs in `setUp`, which Forge commits as a transaction of its own, so the tests see the
/// state after it: the copy is gone.
abstract contract DestroyedCopyCase is ProofCoreBase {
    VerifierRegistry internal attacked;
    ProofCheckHarness internal check;
    address internal copy; // the attacker's copy, destroyed
    address internal live; // the honest copy of the same code
    bool internal copyIsAdapter;
    address internal hintAdapter; // the addresses `VerifierRegistered` names
    address internal hintTarget;

    function setUp() public override {
        super.setUp();
        attacked = new VerifierRegistry();
        check = new ProofCheckHarness(attacked);
        address bomb = address(new Bomb());
        copyIsAdapter = _copiesTheAdapter();
        live = copyIsAdapter ? address(adapterV4) : SOLO;
        bytes memory runtime = live.code;
        // DELEGATECALL(gas, bomb, 0, 0, 0, 0) POP, then CODECOPY and RETURN of the runtime code.
        bytes memory init = abi.encodePacked(
            hex"5f5f5f5f73", bomb, hex"5af45062", uint24(runtime.length), hex"8060275f395ff3", runtime
        );

        Attacker attacker = new Attacker();
        vm.recordLogs();
        copy = attacker.attack(init, attacked, soloEntry, copyIsAdapter, copyIsAdapter ? SOLO : address(adapterV4));
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 1, "one event");
        assertEq(logs[0].topics[1], SOLO_ID_V4, "the reference solo id");
        hintTarget = address(uint160(uint256(logs[0].topics[3])));
        hintAdapter = address(uint160(uint256(bytes32(logs[0].data))));
    }

    function _copiesTheAdapter() internal pure virtual returns (bool);

    function _checkWith(address x, bytes memory o) internal view returns (ProofStatus) {
        (bytes32[] memory c,, bytes memory p) = _solo();
        (address a, address t) = copyIsAdapter ? (x, SOLO) : (address(adapterV4), x);
        return check.checkById(SOLO_ID_V4, a, t, SOLO_VERIFY_GAS_V2, c, o, p);
    }

    function _outputs() internal pure returns (bytes memory right, bytes memory wrong) {
        (, right,) = _solo();
        wrong = bytes.concat(right);
        _setWord(wrong, 9, _word(wrong, 9) + 1);
    }

    function test_the_reference_id_is_registered_and_its_hint_is_dead() public view {
        assertTrue(attacked.exists(SOLO_ID_V4), "registered");
        assertEq(attacked.entryHash(SOLO_ID_V4), registry.entryHash(SOLO_ID_V4), "the reference entry");
        assertEq(copyIsAdapter ? hintAdapter : hintTarget, copy, "the hint names the copy");
        assertEq(copy.code.length, 0, "the copy is gone");
    }

    function test_a_live_copy_still_checks() public view {
        (bytes memory right, bytes memory wrong) = _outputs();
        _assertStatus(_checkWith(live, right), ProofStatus.Valid);
        _assertStatus(_checkWith(live, wrong), ProofStatus.Invalid);
    }

    function test_a_copy_deployed_after_the_attack_checks() public {
        address later = _copy(live.code);
        (bytes memory right, bytes memory wrong) = _outputs();
        _assertStatus(_checkWith(later, right), ProofStatus.Valid);
        _assertStatus(_checkWith(later, wrong), ProofStatus.Invalid);
    }

    /// Following the dead hint decides nothing about the proof.
    function test_the_destroyed_copy_is_unverifiable() public view {
        (bytes memory right, bytes memory wrong) = _outputs();
        _assertStatus(_checkWith(copy, right), ProofStatus.Unverifiable);
        _assertStatus(_checkWith(copy, wrong), ProofStatus.Unverifiable);
    }

    /// Nobody needs to register the entry again, and nobody can.
    function test_the_entry_cannot_be_registered_again() public {
        vm.expectRevert(abi.encodeWithSelector(IVerifierRegistry.AlreadyRegistered.selector, SOLO_ID_V4));
        attacked.register(soloEntry, address(adapterV4), SOLO);
    }
}

contract TargetCopyDestroyedInItsCreationTest is DestroyedCopyCase {
    function _copiesTheAdapter() internal pure override returns (bool) {
        return false;
    }
}

contract AdapterCopyDestroyedInItsCreationTest is DestroyedCopyCase {
    function _copiesTheAdapter() internal pure override returns (bool) {
        return true;
    }
}
