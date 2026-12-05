// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ProofCoreBase} from "./ProofCoreBase.sol";
import {Fixtures} from "./fixtures/Fixtures.sol";
import {VerifierEntry} from "../src/IVerifierRegistry.sol";
import {ProofCheck, ProofStatus} from "../src/ProofCheck.sol";
import {Halo2EzklAdapterV4} from "../src/Halo2EzklAdapterV4.sol";
import {LeaveGasAdapter} from "./OutOfGasClassification.t.sol";
import {
    AcceptAllTarget,
    RevertingTarget,
    RevertsWithTrueTarget,
    GasBurnerTarget,
    ReturnsTwoTarget,
    ReturnsTwoWordsTarget,
    ReturnsNothingTarget,
    AlwaysTrueAdapter,
    VkHashEchoAdapter,
    AlwaysFalseAdapter,
    RevertingAdapter,
    RevertsWithTrueAdapter,
    GasBurnerAdapter,
    ReturnsTwoAdapter,
    ReturnsTwoWordsAdapter,
    ReturnsNothingAdapter,
    GasGaugeAdapter,
    ProofCheckHarness
} from "./mocks/Mocks.sol";

/// A target that reads its own storage: the kind of code ERC-8535 rules out, because whoever presents
/// a proof chooses the copy, and with it the storage.
contract StorageReadingTarget {
    bool public accept;

    function set(bool a) external {
        accept = a;
    }

    fallback(bytes calldata) external returns (bytes memory) {
        return abi.encode(accept);
    }
}

contract ProofCheckTest is ProofCoreBase {
    /// Both forms of the check, presenting `a` and `t` with `g` gas. Both must agree; the common
    /// answer is returned.
    function _both(
        bytes32 id,
        VerifierEntry memory e,
        address a,
        address t,
        uint256 g,
        bytes32[] memory c,
        bytes memory o,
        bytes memory p
    ) internal view returns (ProofStatus status) {
        status = harness.checkWithEntry(id, e, a, t, g, c, o, p);
        _assertStatus(harness.checkById(id, a, t, g, c, o, p), status);
    }

    /// The solo statement through the reference solo entry, presenting `a` and `t` with its floor.
    function _soloWith(address a, address t, bytes memory o) internal view returns (ProofStatus) {
        (bytes32[] memory c,, bytes memory p) = _solo();
        return _both(soloId, soloEntry, a, t, SOLO_VERIFY_GAS_V2, c, o, p);
    }

    /// Register an entry for `a` and `t` and run the solo statement against it with `g` gas.
    function _registerAndCheck(address a, address t, uint32 g, bytes32 vk) internal returns (ProofStatus) {
        (VerifierEntry memory e, bytes32 id) = _register(a, t, 1, OUTPUT_SIZE, g, vk);
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        return _both(id, e, a, t, g, c, o, p);
    }

    function _wrongSoloOutput() internal pure returns (bytes memory o) {
        (, o,) = _solo();
        _setWord(o, 0, _word(o, 0) + 1);
    }

    // ── Real proofs ─────────────────────────────────────────────────────────────────────────────

    function test_solo_fixture_is_valid() public view {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        _assertStatus(
            _both(soloId, soloEntry, address(adapterV4), SOLO, SOLO_VERIFY_GAS_V2, c, o, p), ProofStatus.Valid
        );
    }

    function test_k8_fixture_is_valid() public view {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _k8();
        _assertStatus(_both(k8Id, k8Entry, address(adapterV4), K8, K8_VERIFY_GAS_V2, c, o, p), ProofStatus.Valid);
    }

    function test_wrong_output_is_invalid_and_does_not_revert() public view {
        _assertStatus(_soloWith(address(adapterV4), SOLO, _wrongSoloOutput()), ProofStatus.Invalid);
    }

    function test_tampered_proof_is_invalid_and_does_not_revert() public view {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _k8();
        p[7] = bytes1(uint8(p[7]) ^ 0x80);
        _assertStatus(_both(k8Id, k8Entry, address(adapterV4), K8, K8_VERIFY_GAS_V2, c, o, p), ProofStatus.Invalid);
    }

    function test_proof_checked_against_the_other_circuit_is_invalid() public view {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        (,, bytes memory k8Proof) = _k8();
        _assertStatus(
            _both(soloId, soloEntry, address(adapterV4), SOLO, SOLO_VERIFY_GAS_V2, c, o, k8Proof), ProofStatus.Invalid
        );
        (c, o,) = _k8();
        _assertStatus(_both(k8Id, k8Entry, address(adapterV4), K8, K8_VERIFY_GAS_V2, c, o, p), ProofStatus.Invalid);
    }

    /// The zero value is Unverifiable: a status nobody set means "nothing was decided", never
    /// acceptance and never a rejection. Valid is 1, the adapter's success word.
    function test_zero_value_of_the_status_is_unverifiable() public pure {
        ProofStatus unset;
        assertEq(uint8(unset), uint8(ProofStatus.Unverifiable));
        assertEq(uint8(ProofStatus.Unverifiable), 0);
        assertEq(uint8(ProofStatus.Valid), 1);
        assertEq(uint8(ProofStatus.Invalid), 2);
    }

    // ── The copies are the presenter's choice ───────────────────────────────────────────────────

    /// Any account that holds the registered code serves, whoever deployed it and wherever.
    function test_any_copy_of_the_registered_code_gives_the_same_answer() public {
        address adapterCopy = address(new Halo2EzklAdapterV4());
        address targetCopy = _copy(Fixtures.verifierBytecode());
        assertTrue(adapterCopy != address(adapterV4) && targetCopy != SOLO, "other addresses");
        (, bytes memory right,) = _solo();
        bytes memory wrong = _wrongSoloOutput();
        address[2] memory adapters = [address(adapterV4), adapterCopy];
        address[2] memory targets = [SOLO, targetCopy];
        for (uint256 i = 0; i < 2; i++) {
            for (uint256 j = 0; j < 2; j++) {
                _assertStatus(_soloWith(adapters[i], targets[j], right), ProofStatus.Valid);
                _assertStatus(_soloWith(adapters[i], targets[j], wrong), ProofStatus.Invalid);
            }
        }
    }

    /// Accounts without the registered code decide nothing, whatever they would answer.
    function test_addresses_without_the_registered_code_are_unverifiable() public {
        bytes memory wrong = _wrongSoloOutput();
        address yes = address(new AlwaysTrueAdapter());
        address acceptAll = address(new AcceptAllTarget());
        address[5] memory adapters = [yes, address(adapterV2), address(adapter), address(0xBEEF), address(0)];
        for (uint256 i = 0; i < adapters.length; i++) {
            _assertStatus(_soloWith(adapters[i], SOLO, wrong), ProofStatus.Unverifiable);
        }
        address[4] memory targets = [acceptAll, K8, address(0xBEEF), address(0)];
        for (uint256 i = 0; i < targets.length; i++) {
            _assertStatus(_soloWith(address(adapterV4), targets[i], wrong), ProofStatus.Unverifiable);
        }
    }

    /// An entry without a target takes `address(0)` and nothing else: an account that does not exist
    /// also has code hash 0, but an account with code is not "no target".
    function test_an_entry_without_a_target_takes_address_zero_only() public {
        address yes = address(new AlwaysTrueAdapter());
        (VerifierEntry memory e, bytes32 id) = _register(yes, address(0), 1, OUTPUT_SIZE, 100_000, bytes32("none"));
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        _assertStatus(_both(id, e, yes, address(0), 100_000, c, o, p), ProofStatus.Valid);
        _assertStatus(_both(id, e, yes, SOLO, 100_000, c, o, p), ProofStatus.Unverifiable);
        _assertStatus(_both(id, e, yes, address(0xBEEF), 100_000, c, o, p), ProofStatus.Unverifiable);
    }

    /// The check hands the adapter the entry's `vkHash`, so an adapter whose verifier serves many keys
    /// can pass it on as the key, and the identifier binds that key. (ERC-8535's assets.)
    function test_the_adapter_receives_the_entry_vk_hash() public {
        address a = address(new VkHashEchoAdapter());
        bytes32 key = keccak256("a program key");
        (VerifierEntry memory e, bytes32 id) = _register(a, address(0), 1, OUTPUT_SIZE, 100_000, key);
        (VerifierEntry memory other, bytes32 otherId) =
            _register(a, address(0), 1, OUTPUT_SIZE, 100_000, keccak256("another program key"));
        assertTrue(id != otherId);
        (bytes32[] memory c, bytes memory o,) = _solo();
        _assertStatus(_both(id, e, a, address(0), 100_000, c, o, abi.encode(key)), ProofStatus.Valid);
        _assertStatus(_both(otherId, other, a, address(0), 100_000, c, o, abi.encode(key)), ProofStatus.Invalid);
    }

    /// Why ERC-8535 rules out code that reads state: the presenter chooses the copy, and so its
    /// storage. A target that reads its storage can be made to accept a false statement.
    function test_a_target_that_reads_storage_can_be_forged_which_is_why_it_must_not_be_registered() public {
        StorageReadingTarget honest = new StorageReadingTarget();
        (VerifierEntry memory e, bytes32 id) =
            _register(address(adapterV4), address(honest), 1, OUTPUT_SIZE, SOLO_VERIFY_GAS_V2, bytes32("state"));
        StorageReadingTarget forged = new StorageReadingTarget();
        forged.set(true);
        (bytes32[] memory c,, bytes memory p) = _solo();
        bytes memory wrong = _wrongSoloOutput();
        _assertStatus(
            _both(id, e, address(adapterV4), address(honest), SOLO_VERIFY_GAS_V2, c, wrong, p), ProofStatus.Invalid
        );
        _assertStatus(
            _both(id, e, address(adapterV4), address(forged), SOLO_VERIFY_GAS_V2, c, wrong, p), ProofStatus.Valid
        );
    }

    // ── Unverifiable ────────────────────────────────────────────────────────────────────────────

    function test_unknown_id_is_unverifiable() public view {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        bytes32 unknown = keccak256("unknown");
        _assertStatus(
            _both(unknown, soloEntry, address(adapterV4), SOLO, SOLO_VERIFY_GAS_V2, c, o, p), ProofStatus.Unverifiable
        );
    }

    /// The caller supplies the entry on the cheap path. Anything other than the registered entry
    /// must be refused, in particular the registered id paired with code that says yes.
    function test_supplied_entry_that_is_not_the_registered_one_is_unverifiable() public {
        (bytes32[] memory c,, bytes memory p) = _solo();
        bytes memory o = _wrongSoloOutput(); // a statement the real verifier rejects

        address yes = address(new AlwaysTrueAdapter());
        VerifierEntry memory forged = soloEntry;
        forged.adapterCodeHash = yes.codehash;
        _assertStatus(
            harness.checkWithEntry(soloId, forged, yes, SOLO, SOLO_VERIFY_GAS_V2, c, o, p), ProofStatus.Unverifiable
        );

        address acceptAll = address(new AcceptAllTarget());
        forged = soloEntry;
        forged.targetCodeHash = acceptAll.codehash;
        _assertStatus(
            harness.checkWithEntry(soloId, forged, address(adapterV4), acceptAll, SOLO_VERIFY_GAS_V2, c, o, p),
            ProofStatus.Unverifiable
        );

        forged = soloEntry;
        forged.minVerifyGas = 1;
        _assertStatus(
            harness.checkWithEntry(soloId, forged, address(adapterV4), SOLO, 1, c, o, p), ProofStatus.Unverifiable
        );

        // A registered entry presented under another registered id.
        (, o,) = _solo();
        _assertStatus(
            harness.checkWithEntry(k8Id, soloEntry, address(adapterV4), SOLO, SOLO_VERIFY_GAS_V2, c, o, p),
            ProofStatus.Unverifiable
        );
    }

    function test_target_whose_code_changed_is_unverifiable() public {
        bytes memory o = _wrongSoloOutput();
        vm.etch(SOLO, address(new AcceptAllTarget()).code);
        _assertStatus(_soloWith(address(adapterV4), SOLO, o), ProofStatus.Unverifiable);
    }

    function test_adapter_whose_code_changed_is_unverifiable() public {
        bytes memory o = _wrongSoloOutput();
        vm.etch(address(adapterV4), address(new AlwaysTrueAdapter()).code);
        _assertStatus(_soloWith(address(adapterV4), SOLO, o), ProofStatus.Unverifiable);
    }

    /// A copy that is gone decides nothing, and any other copy of the same code still serves.
    function test_target_whose_code_was_removed_is_unverifiable_and_another_copy_serves() public {
        (, bytes memory o,) = _solo();
        address other = _copy(Fixtures.verifierBytecode());
        vm.etch(SOLO, "");
        _assertStatus(_soloWith(address(adapterV4), SOLO, o), ProofStatus.Unverifiable);
        _assertStatus(_soloWith(address(adapterV4), other, o), ProofStatus.Valid);
    }

    // ── Shape, checked before any adapter is asked ──────────────────────────────────────────────

    function test_arguments_that_do_not_fit_the_entry_are_invalid() public {
        // An adapter that accepts anything: only the library's own check can refuse.
        address yes = address(new AlwaysTrueAdapter());
        (VerifierEntry memory e, bytes32 id) = _register(yes, address(0), 8, OUTPUT_SIZE, 100_000, bytes32(0));

        (bytes32[] memory c8, bytes memory o8, bytes memory p) = _k8();
        _assertStatus(_both(id, e, yes, address(0), 100_000, c8, o8, p), ProofStatus.Valid);

        (bytes32[] memory c1, bytes memory o1,) = _solo();
        _assertStatus(_both(id, e, yes, address(0), 100_000, c1, o1, p), ProofStatus.Invalid);
        _assertStatus(_both(id, e, yes, address(0), 100_000, c8, o1, p), ProofStatus.Invalid);
        _assertStatus(_both(id, e, yes, address(0), 100_000, c1, o8, p), ProofStatus.Invalid);
        _assertStatus(_both(id, e, yes, address(0), 100_000, c8, new bytes(o8.length + 32), p), ProofStatus.Invalid);
    }

    // ── Adapters and targets that misbehave ─────────────────────────────────────────────────────

    function test_always_true_adapter_is_valid_and_always_false_is_invalid() public {
        _assertStatus(_registerAndCheck(address(new AlwaysTrueAdapter()), SOLO, 100_000, bytes32(0)), ProofStatus.Valid);
        _assertStatus(
            _registerAndCheck(address(new AlwaysFalseAdapter()), SOLO, 100_000, bytes32(0)), ProofStatus.Invalid
        );
    }

    /// None of these answers is a definite rejection, so all are Unverifiable.
    function test_misbehaving_adapters_never_give_valid() public {
        address[6] memory bad = [
            address(new RevertingAdapter()),
            address(new RevertsWithTrueAdapter()),
            address(new GasBurnerAdapter()),
            address(new ReturnsTwoAdapter()),
            address(new ReturnsTwoWordsAdapter()),
            address(new ReturnsNothingAdapter())
        ];
        for (uint256 i = 0; i < bad.length; i++) {
            _assertStatus(_registerAndCheck(bad[i], SOLO, 100_000, bytes32(uint256(i))), ProofStatus.Unverifiable);
        }
    }

    /// The deployed v3.0 adapter turns each of these into `false`. A cheap failure leaves gas to
    /// spare and is a rejection; the burner exhausts the gas and is Unverifiable.
    function test_misbehaving_targets_behind_the_ezkl_adapter_never_give_valid() public {
        address[6] memory bad = [
            address(new RevertingTarget()),
            address(new RevertsWithTrueTarget()),
            address(new GasBurnerTarget()),
            address(new ReturnsTwoTarget()),
            address(new ReturnsTwoWordsTarget()),
            address(new ReturnsNothingTarget())
        ];
        for (uint256 i = 0; i < bad.length; i++) {
            _assertStatus(
                _registerAndCheck(address(adapterV4), bad[i], 100_000, bytes32(uint256(i))),
                i == 2 ? ProofStatus.Unverifiable : ProofStatus.Invalid
            );
        }
    }

    /// An adapter is given the gas the caller names and no more, however much the transaction carries.
    function test_adapter_cannot_spend_more_than_the_supplied_gas() public {
        address burner = address(new GasBurnerAdapter());
        (VerifierEntry memory e, bytes32 id) = _register(burner, SOLO, 1, OUTPUT_SIZE, 100_000, bytes32(0));
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();

        _assertStatus(
            harness.checkWithEntry{gas: 5_000_000}(id, e, burner, SOLO, 100_000, c, o, p), ProofStatus.Unverifiable
        );
        uint256 used = vm.lastCallGas().gasTotalUsed;
        emit log_named_uint("gas used with 100,000 supplied and an adapter that burns everything", used);
        assertLt(used, 150_000);
    }

    // ── Gas: the presenter names it, at or above the floor ──────────────────────────────────────

    function test_gas_below_the_floor_reverts() public {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        uint256 below = SOLO_VERIFY_GAS_V2 - 1;
        vm.expectRevert(abi.encodeWithSelector(ProofCheck.GasBelowMinimum.selector, SOLO_VERIFY_GAS_V2, below));
        harness.checkWithEntry(soloId, soloEntry, address(adapterV4), SOLO, below, c, o, p);
        vm.expectRevert(abi.encodeWithSelector(ProofCheck.GasBelowMinimum.selector, SOLO_VERIFY_GAS_V2, below));
        harness.checkById(soloId, address(adapterV4), SOLO, below, c, o, p);
    }

    /// More gas than the floor changes nothing about the answer: after a repricing, the same proof is
    /// checked under the same id with more.
    function test_more_gas_than_the_floor_gives_the_same_answers() public view {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        bytes memory wrong = _wrongSoloOutput();
        uint256[3] memory amounts = [uint256(SOLO_VERIFY_GAS_V2), 1_000_000, 5_000_000];
        for (uint256 i = 0; i < amounts.length; i++) {
            _assertStatus(_both(soloId, soloEntry, address(adapterV4), SOLO, amounts[i], c, o, p), ProofStatus.Valid);
            _assertStatus(
                _both(soloId, soloEntry, address(adapterV4), SOLO, amounts[i], c, wrong, p), ProofStatus.Invalid
            );
        }
    }

    /// Step 6 measures a rejection against the gas supplied, not the floor: `false` with 40,000 left
    /// is a rejection out of 400,000 (more than 1/16 unspent) and not out of 800,000 or more.
    function test_a_rejection_must_leave_a_sixteenth_of_the_supplied_gas() public {
        address leave = address(new LeaveGasAdapter(40_000));
        (VerifierEntry memory e, bytes32 id) = _register(leave, address(0), 1, OUTPUT_SIZE, 400_000, bytes32(0));
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        _assertStatus(_both(id, e, leave, address(0), 400_000, c, o, p), ProofStatus.Invalid);
        _assertStatus(_both(id, e, leave, address(0), 800_000, c, o, p), ProofStatus.Unverifiable);
        _assertStatus(_both(id, e, leave, address(0), 1_200_000, c, o, p), ProofStatus.Unverifiable);
    }

    function test_insufficient_gas_reverts_with_a_typed_error() public view {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        bytes memory call = abi.encodeCall(
            ProofCheckHarness.checkWithEntry, (soloId, soloEntry, address(adapterV4), SOLO, SOLO_VERIFY_GAS_V2, c, o, p)
        );

        // Enough to reach the check, not enough to hand over the full amount.
        (bool ok, bytes memory ret) = address(harness).staticcall{gas: SOLO_VERIFY_GAS}(call);
        assertFalse(ok, "ran the verifier short of gas");
        assertEq(bytes4(ret), ProofCheck.InsufficientGasForVerifier.selector);

        call = abi.encodeCall(
            ProofCheckHarness.checkById, (soloId, address(adapterV4), SOLO, SOLO_VERIFY_GAS_V2, c, o, p)
        );
        (ok, ret) = address(harness).staticcall{gas: SOLO_VERIFY_GAS}(call);
        assertFalse(ok, "ran the verifier short of gas");
        assertEq(bytes4(ret), ProofCheck.InsufficientGasForVerifier.selector);
    }

    /// No supplied amount can make the reservation wrap around: the largest values revert with the
    /// typed error, not with an arithmetic panic and not by running the check short.
    function test_gas_that_cannot_be_forwarded_reverts_up_to_the_largest_value() public view {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        uint256[4] memory amounts = [uint256(1) << 64, type(uint256).max / 63, type(uint256).max - 1, type(uint256).max];
        for (uint256 i = 0; i < amounts.length; i++) {
            bytes memory call = abi.encodeCall(
                ProofCheckHarness.checkWithEntry, (soloId, soloEntry, address(adapterV4), SOLO, amounts[i], c, o, p)
            );
            (bool ok, bytes memory ret) = address(harness).staticcall{gas: 2_000_000}(call);
            assertFalse(ok, "checked with gas it could not forward");
            assertEq(bytes4(ret), ProofCheck.InsufficientGasForVerifier.selector, "typed error");
        }
    }

    /// Sweep the gas given to a check of a valid real proof. Every attempt must end in one of two
    /// ways: the call reverts, or the status is Valid. `Invalid` must never appear.
    function test_no_gas_amount_turns_a_valid_real_proof_invalid() public view {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        bytes memory call = abi.encodeCall(
            ProofCheckHarness.checkWithEntry, (soloId, soloEntry, address(adapterV4), SOLO, SOLO_VERIFY_GAS_V2, c, o, p)
        );
        uint256 valid;
        uint256 typedReverts;
        for (uint256 g = 20_000; g <= 700_000; g += 9_973) {
            (bool ok, bytes memory ret) = address(harness).staticcall{gas: g}(call);
            if (ok) {
                _assertStatus(abi.decode(ret, (ProofStatus)), ProofStatus.Valid);
                valid++;
            } else {
                assertTrue(
                    ret.length == 0 || bytes4(ret) == ProofCheck.InsufficientGasForVerifier.selector,
                    "unexpected revert"
                );
                if (ret.length != 0) typedReverts++;
            }
        }
        assertGt(valid, 0, "sweep never reached a successful check");
        assertGt(typedReverts, 0, "sweep never hit the gas rule");
    }

    /// The same sweep, over both the supplied amount (at or above the floor) and the gas the
    /// transaction carries: a valid proof reverts or is Valid, never Invalid. An entry whose floor is
    /// below the proof's cost reads Unverifiable when the amount is too small.
    function test_no_supplied_amount_and_gas_limit_turn_a_valid_proof_invalid() public {
        (VerifierEntry memory e, bytes32 id) =
            _register(address(adapterV4), SOLO, 1, OUTPUT_SIZE, 300_000, bytes32("low floor"));
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        uint256 valid;
        uint256 unverifiable;
        for (uint256 g = 300_000; g <= 700_000; g += 19_993) {
            bytes memory call =
                abi.encodeCall(ProofCheckHarness.checkWithEntry, (id, e, address(adapterV4), SOLO, g, c, o, p));
            for (uint256 limit = g; limit <= g + g / 63 + 40_000; limit += 7_919) {
                (bool ok, bytes memory ret) = address(harness).staticcall{gas: limit}(call);
                if (!ok) continue;
                ProofStatus s = abi.decode(ret, (ProofStatus));
                assertTrue(s != ProofStatus.Invalid, "a valid proof read as Invalid");
                if (s == ProofStatus.Valid) valid++;
                else unverifiable++;
            }
        }
        assertGt(valid, 0, "never Valid");
        assertGt(unverifiable, 0, "never short of gas");
    }

    /// The same sweep with an adapter that accepts only if it was started with the whole supplied
    /// amount, to the unit of gas, in steps fine enough to land on the boundary. If the library
    /// ever hands over less than the amount without reverting, the status is Invalid.
    function test_adapter_always_receives_the_supplied_gas_in_full() public {
        // Large enough that the 64/63 term (amount / 63) is far bigger than the fixed margin, so
        // dropping either one is visible.
        uint32 amount = 3_000_000;
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();

        // Calibrate: how much gas does the gauge spend before it looks at its gas?
        uint256 probeThreshold = amount - 1_000;
        address probe = address(new GasGaugeAdapter(probeThreshold));
        uint256 g = probeThreshold;
        while (true) {
            (bool reached, bytes memory answer) = probe.staticcall{gas: g}(hex"00000000");
            if (reached && abi.decode(answer, (uint256)) == 1) break;
            g++;
        }
        uint256 spentBeforeLooking = g - probeThreshold;
        assertLt(spentBeforeLooking, 200, "calibration");

        // This gauge says yes if and only if it was started with at least `amount` gas.
        address gauge = address(new GasGaugeAdapter(amount - spentBeforeLooking));
        (bool ok, bytes memory ret) = gauge.staticcall{gas: amount}(hex"00000000");
        assertTrue(ok && abi.decode(ret, (uint256)) == 1, "gauge accepts the exact amount");
        (ok, ret) = gauge.staticcall{gas: amount - 1}(hex"00000000");
        assertTrue(ok && abi.decode(ret, (uint256)) == 0, "gauge refuses one unit less");

        (VerifierEntry memory e, bytes32 id) = _register(gauge, address(0), 1, OUTPUT_SIZE, amount, bytes32(0));
        bytes memory call =
            abi.encodeCall(ProofCheckHarness.checkWithEntry, (id, e, gauge, address(0), uint256(amount), c, o, p));

        uint256 valid;
        uint256 typedReverts;
        for (g = amount; g <= uint256(amount) + amount / 63 + 30_000; g += 23) {
            (ok, ret) = address(harness).staticcall{gas: g}(call);
            if (ok) {
                _assertStatus(abi.decode(ret, (ProofStatus)), ProofStatus.Valid);
                valid++;
            } else {
                assertEq(bytes4(ret), ProofCheck.InsufficientGasForVerifier.selector, "unexpected revert");
                typedReverts++;
            }
        }
        assertGt(valid, 0, "sweep never reached a successful check");
        assertGt(typedReverts, 0, "sweep never hit the gas rule");
    }

    // ── Cost, for the record ────────────────────────────────────────────────────────────────────
    // Gas used by the whole check (the harness call) minus gas used by verifyProof itself. Of
    // this, 9,900 is four first touches: the registry and one of its slots, the adapter, the
    // target; 524 is adapter V4's four precompile probes. The bounds are the measured figures
    // rounded up; they exist to catch regressions.

    function _checkOverhead(bool withEntry, bytes32 id, VerifierEntry memory e, uint256 direct, bool k8)
        internal
        view
        returns (uint256)
    {
        (bytes32[] memory c, bytes memory o, bytes memory p) = k8 ? _k8() : _solo();
        address t = k8 ? K8 : SOLO;
        uint256 g = k8 ? K8_VERIFY_GAS_V2 : SOLO_VERIFY_GAS_V2;
        ProofStatus status = withEntry
            ? harness.checkWithEntry(id, e, address(adapterV4), t, g, c, o, p)
            : harness.checkById(id, address(adapterV4), t, g, c, o, p);
        uint256 used = vm.lastCallGas().gasTotalUsed;
        _assertStatus(status, ProofStatus.Valid);
        return used - direct;
    }

    function test_check_overhead_solo() public {
        uint256 overhead = _checkOverhead(true, soloId, soloEntry, SOLO_DIRECT_GAS, false);
        emit log_named_uint("check overhead, solo, entry supplied by caller", overhead);
        assertLe(overhead, 18_300, "pin: measured 18,087");
    }

    function test_check_overhead_solo_by_id() public {
        uint256 overhead = _checkOverhead(false, soloId, soloEntry, SOLO_DIRECT_GAS, false);
        emit log_named_uint("check overhead, solo, entry read from registry", overhead);
        assertLe(overhead, 26_900, "pin: measured 26,687");
    }

    function test_check_overhead_k8() public {
        uint256 overhead = _checkOverhead(true, k8Id, k8Entry, K8_DIRECT_GAS, true);
        emit log_named_uint("check overhead, K=8, entry supplied by caller", overhead);
        assertLe(overhead, 21_300, "pin: measured 21,092");
    }

    function test_check_overhead_k8_by_id() public {
        uint256 overhead = _checkOverhead(false, k8Id, k8Entry, K8_DIRECT_GAS, true);
        emit log_named_uint("check overhead, K=8, entry read from registry", overhead);
        assertLe(overhead, 29_900, "pin: measured 29,691");
    }
}
