// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {SoloSettlementBase} from "./SoloSettlementBase.sol";
import {ChannelSettlementBase} from "./ChannelSettlementBase.sol";
import {StandardsBase} from "./StandardsBase.sol";
import {AuthCaptureBase} from "./AuthCaptureBase.sol";
import {ProofCapturePolicyBase} from "./ProofCapturePolicyBase.sol";
import {AgenticCommerce} from "./external/erc8183/AgenticCommerce.sol";
import {AlwaysTrueAdapter, AcceptAllTarget} from "./mocks/Mocks.sol";
import {SoloSettlement, Terms} from "../src/SoloSettlement.sol";
import {ChannelSettlement, ChannelConfig} from "../src/ChannelSettlement.sol";
import {ProofEvaluator8183} from "../src/ProofEvaluator8183.sol";
import {ProofValidator8004} from "../src/ProofValidator8004.sol";
import {AuthCaptureProofOperator} from "../src/AuthCaptureProofOperator.sol";
import {PolicyCaptureOperator} from "../src/PolicyCaptureOperator.sol";
import {IAuthCaptureEscrow} from "../src/IAuthCaptureEscrow.sol";
import {PolicyStatus} from "../src/ICapturePolicyStatus.sol";
import {ProofCheck} from "../src/ProofCheck.sol";
import {Halo2EzklAdapterV4} from "../src/Halo2EzklAdapterV4.sol";

// Every consumer takes the copies of the entry's code and the gas from whoever presents the proof,
// never from the signed terms, and lets anyone present. For each one: a third party presents with
// copies of its own and more gas than the floor, and the payment settles; copies without the
// registered code decide nothing, even behind code that accepts anything; gas below the floor
// reverts. The reference copies are `adapterV4`, `SOLO` and `K8`, as everywhere else in the tests.

uint256 constant MORE_GAS = 1_500_000;

contract SoloSettlementPresenterTest is SoloSettlementBase {
    address internal presenter = makeAddr("presenter");

    function test_settle_with_other_copies_and_more_gas_by_anyone() public {
        address adapterCopy = address(new Halo2EzklAdapterV4());
        address soloCopy = _copy(SOLO.code);
        Terms memory t = _terms("other copies");
        bytes memory sig = _signPayment(t);
        uint256 before = token.balanceOf(provider);
        vm.prank(presenter);
        settlement.settle(t, soloEntry, adapterCopy, soloCopy, MORE_GAS, VALID_BEFORE, sig, output, proof);
        assertEq(token.balanceOf(provider), before + AMOUNT, "settled");
    }

    function test_release_with_other_copies_and_more_gas_by_anyone() public {
        address adapterCopy = address(new Halo2EzklAdapterV4());
        address soloCopy = _copy(SOLO.code);
        Terms memory t = _terms("other copies, escrow");
        bytes32 id = _open(t);
        vm.prank(presenter);
        settlement.release(t, soloEntry, adapterCopy, soloCopy, MORE_GAS, output, proof);
        _assertState(id, SoloSettlement.EscrowState.Released);
    }

    function test_copies_without_the_registered_code_are_unavailable() public {
        address yes = address(new AlwaysTrueAdapter());
        address acceptAll = address(new AcceptAllTarget());
        bytes memory wrong = _changedOutput(0);
        Terms memory t = _terms("not copies");
        bytes memory sig = _signPayment(t);
        vm.expectRevert(abi.encodeWithSelector(SoloSettlement.VerifierUnavailable.selector, soloId));
        settlement.settle(t, soloEntry, yes, SOLO, SOLO_VERIFY_GAS_V2, VALID_BEFORE, sig, wrong, proof);
        vm.expectRevert(abi.encodeWithSelector(SoloSettlement.VerifierUnavailable.selector, soloId));
        settlement.settle(
            t, soloEntry, address(adapterV4), acceptAll, SOLO_VERIFY_GAS_V2, VALID_BEFORE, sig, wrong, proof
        );
        // Nothing was used up: the same payment settles with a real copy.
        _settle(t, sig);
        assertEq(token.balanceOf(provider), AMOUNT, "settled afterwards");
    }

    function test_gas_below_the_floor_reverts() public {
        Terms memory t = _terms("low gas");
        bytes memory sig = _signPayment(t);
        uint256 low = SOLO_VERIFY_GAS_V2 - 1;
        vm.expectRevert(abi.encodeWithSelector(ProofCheck.GasBelowMinimum.selector, SOLO_VERIFY_GAS_V2, low));
        settlement.settle(t, soloEntry, address(adapterV4), SOLO, low, VALID_BEFORE, sig, output, proof);
    }
}

contract ChannelSettlementPresenterTest is ChannelSettlementBase {
    function test_settle_batch_with_other_copies_and_more_gas_by_anyone() public {
        address adapterCopy = address(new Halo2EzklAdapterV4());
        address k8Copy = _copy(K8.code);
        ChannelConfig[] memory cs = _openEight("other copies");
        bytes memory frames = _k8Frames(cs, 1);
        vm.prank(stranger);
        settlement.settleBatch(
            k8Entry, adapterCopy, k8Copy, MORE_GAS, set, K8_INDEX, cs, frames, k8Commitments, k8Outputs, k8Proof
        );
        assertEq(settlement.accrued(provider, address(token)), 8 * AMOUNT, "every lane settled");
    }

    function test_copies_without_the_registered_code_are_unavailable() public {
        address yes = address(new AlwaysTrueAdapter());
        ChannelConfig[] memory cs = _openEight("not copies");
        bytes memory frames = _k8Frames(cs, 1);
        bytes memory wrong = bytes.concat(k8Outputs);
        _setWord(wrong, 0, _word(wrong, 0) + 1);
        vm.expectRevert(abi.encodeWithSelector(ChannelSettlement.VerifierUnavailable.selector, k8Id));
        settlement.settleBatch(
            k8Entry, yes, K8, K8_VERIFY_GAS_V2, set, K8_INDEX, cs, frames, k8Commitments, wrong, k8Proof
        );
        _settleK8(cs, frames);
        assertEq(settlement.accrued(provider, address(token)), 8 * AMOUNT, "settled afterwards");
    }

    function test_gas_below_the_floor_reverts() public {
        ChannelConfig[] memory cs = _openEight("low gas");
        bytes memory frames = _k8Frames(cs, 1);
        uint256 low = K8_VERIFY_GAS_V2 - 1;
        vm.expectRevert(abi.encodeWithSelector(ProofCheck.GasBelowMinimum.selector, K8_VERIFY_GAS_V2, low));
        settlement.settleBatch(
            k8Entry, address(adapterV4), K8, low, set, K8_INDEX, cs, frames, k8Commitments, k8Outputs, k8Proof
        );
    }
}

contract ProofEvaluator8183PresenterTest is StandardsBase {
    function test_evaluate_with_other_copies_and_more_gas_by_anyone() public {
        address adapterCopy = address(new Halo2EzklAdapterV4());
        address soloCopy = _copy(SOLO.code);
        uint256 jobId = _submittedJob();
        vm.prank(stranger);
        evaluator.evaluate(address(acp), jobId, soloEntry, adapterCopy, soloCopy, MORE_GAS, output, proof);
        _assertJob(jobId, AgenticCommerce.JobStatus.Completed);
    }

    function test_copies_without_the_registered_code_are_unavailable() public {
        address yes = address(new AlwaysTrueAdapter());
        uint256 jobId = _submittedJob();
        bytes memory wrong = bytes.concat(output);
        _setWord(wrong, 0, _word(wrong, 0) + 1);
        vm.expectRevert(abi.encodeWithSelector(ProofEvaluator8183.VerifierUnavailable.selector, soloId));
        evaluator.evaluate(address(acp), jobId, soloEntry, yes, SOLO, SOLO_VERIFY_GAS_V2, wrong, proof);
        _assertJob(jobId, AgenticCommerce.JobStatus.Submitted);
    }

    function test_gas_below_the_floor_reverts() public {
        uint256 jobId = _submittedJob();
        uint256 low = SOLO_VERIFY_GAS_V2 - 1;
        vm.expectRevert(abi.encodeWithSelector(ProofCheck.GasBelowMinimum.selector, SOLO_VERIFY_GAS_V2, low));
        evaluator.evaluate(address(acp), jobId, soloEntry, address(adapterV4), SOLO, low, output, proof);
        _assertJob(jobId, AgenticCommerce.JobStatus.Submitted);
    }
}

contract ProofValidator8004PresenterTest is StandardsBase {
    function test_respond_with_other_copies_and_more_gas_by_anyone() public {
        address adapterCopy = address(new Halo2EzklAdapterV4());
        address soloCopy = _copy(SOLO.code);
        uint256 agentId = _agent(agentOwner);
        bytes32 h = _request(agentOwner, agentId, keccak256(output), "other copies");
        vm.prank(stranger);
        validator.respond(
            agentId,
            soloId,
            commitment,
            keccak256(output),
            "other copies",
            soloEntry,
            adapterCopy,
            soloCopy,
            MORE_GAS,
            output,
            proof
        );
        (,, uint8 response,,,) = validation.getValidationStatus(h);
        assertEq(response, 100, "passed");
    }

    function test_copies_without_the_registered_code_are_unavailable() public {
        address acceptAll = address(new AcceptAllTarget());
        uint256 agentId = _agent(agentOwner);
        bytes memory wrong = bytes.concat(output);
        _setWord(wrong, 0, _word(wrong, 0) + 1);
        bytes32 h = _request(agentOwner, agentId, keccak256(wrong), "not copies");
        vm.expectRevert(abi.encodeWithSelector(ProofValidator8004.VerifierUnavailable.selector, soloId));
        validator.respond(
            agentId,
            soloId,
            commitment,
            keccak256(wrong),
            "not copies",
            soloEntry,
            address(adapterV4),
            acceptAll,
            SOLO_VERIFY_GAS_V2,
            wrong,
            proof
        );
        (,, uint8 response,, string memory tag,) = validation.getValidationStatus(h);
        assertEq(response, 0, "no response");
        assertEq(tag, "", "nothing written");
    }

    function test_gas_below_the_floor_reverts() public {
        uint256 agentId = _agent(agentOwner);
        _request(agentOwner, agentId, keccak256(output), "low gas");
        uint256 low = SOLO_VERIFY_GAS_V2 - 1;
        vm.expectRevert(abi.encodeWithSelector(ProofCheck.GasBelowMinimum.selector, SOLO_VERIFY_GAS_V2, low));
        validator.respond(
            agentId,
            soloId,
            commitment,
            keccak256(output),
            "low gas",
            soloEntry,
            address(adapterV4),
            SOLO,
            low,
            output,
            proof
        );
    }
}

contract AuthCaptureProofOperatorPresenterTest is AuthCaptureBase {
    address internal presenter = makeAddr("presenter");

    function test_capture_with_other_copies_and_more_gas_by_anyone() public {
        address adapterCopy = address(new Halo2EzklAdapterV4());
        address soloCopy = _copy(SOLO.code);
        AuthCaptureProofOperator.Terms memory t = _terms(1);
        IAuthCaptureEscrow.PaymentInfo memory p = _payment(t);
        _authorize(p);
        vm.prank(presenter);
        op.captureWithProof(p, t, soloEntry, adapterCopy, soloCopy, MORE_GAS, output, proof);
        assertEq(token.balanceOf(receiver), AMOUNT, "captured");
    }

    function test_charge_with_other_copies_and_more_gas_by_anyone() public {
        address adapterCopy = address(new Halo2EzklAdapterV4());
        address soloCopy = _copy(SOLO.code);
        AuthCaptureProofOperator.Terms memory t = _terms(2);
        IAuthCaptureEscrow.PaymentInfo memory p = _payment(t);
        bytes memory sig = _sign(p, payerKey);
        vm.prank(presenter);
        op.chargeWithProof(p, COLLECTOR, sig, t, soloEntry, adapterCopy, soloCopy, MORE_GAS, output, proof);
        assertEq(token.balanceOf(receiver), AMOUNT, "charged");
    }

    function test_copies_without_the_registered_code_are_unavailable() public {
        address yes = address(new AlwaysTrueAdapter());
        AuthCaptureProofOperator.Terms memory t = _terms(3);
        IAuthCaptureEscrow.PaymentInfo memory p = _payment(t);
        _authorize(p);
        bytes memory wrong = bytes.concat(output);
        _setWord(wrong, 0, _word(wrong, 0) + 1);
        vm.expectRevert(abi.encodeWithSelector(AuthCaptureProofOperator.VerifierUnavailable.selector, soloId));
        op.captureWithProof(p, t, soloEntry, yes, SOLO, SOLO_VERIFY_GAS_V2, wrong, proof);
        (uint120 capturable,) = _held(p);
        assertEq(capturable, AMOUNT, "still held");
    }

    function test_gas_below_the_floor_reverts() public {
        AuthCaptureProofOperator.Terms memory t = _terms(4);
        IAuthCaptureEscrow.PaymentInfo memory p = _payment(t);
        _authorize(p);
        uint256 low = SOLO_VERIFY_GAS_V2 - 1;
        vm.expectRevert(abi.encodeWithSelector(ProofCheck.GasBelowMinimum.selector, SOLO_VERIFY_GAS_V2, low));
        op.captureWithProof(p, t, soloEntry, address(adapterV4), SOLO, low, output, proof);
    }
}

contract ProofCapturePolicyPresenterTest is ProofCapturePolicyBase {
    address internal presenter = makeAddr("presenter");

    function test_capture_with_other_copies_and_more_gas_by_anyone() public {
        address adapterCopy = address(new Halo2EzklAdapterV4());
        address soloCopy = _copy(SOLO.code);
        IAuthCaptureEscrow.PaymentInfo memory p = _policyPayment();
        _policyAuthorize(p);
        bytes memory data = _proofData(
            serverAuthorizer, address(0), soloId, commitment, soloEntry, adapterCopy, soloCopy, MORE_GAS, output, proof
        );
        vm.prank(presenter);
        pop.captureWithPolicy(p, data);
        assertEq(token.balanceOf(receiver), AMOUNT, "captured");
    }

    function test_copies_without_the_registered_code_are_unavailable() public {
        address yes = address(new AlwaysTrueAdapter());
        IAuthCaptureEscrow.PaymentInfo memory p = _policyPayment();
        _policyAuthorize(p);
        bytes memory wrong = bytes.concat(output);
        _setWord(wrong, 0, _word(wrong, 0) + 1);
        bytes memory data = _proofData(
            serverAuthorizer, address(0), soloId, commitment, soloEntry, yes, SOLO, SOLO_VERIFY_GAS_V2, wrong, proof
        );
        assertEq(policy.captureStatus(p, p.maxAmount, 0, p.feeReceiver, data), PolicyStatus.VERIFIER_UNAVAILABLE);
        vm.expectRevert(
            abi.encodeWithSelector(PolicyCaptureOperator.PolicyRefused.selector, PolicyStatus.VERIFIER_UNAVAILABLE)
        );
        pop.captureWithPolicy(p, data);
        (uint120 capturable,) = _held(p);
        assertEq(capturable, AMOUNT, "still held");
    }

    function test_gas_below_the_floor_reverts() public {
        IAuthCaptureEscrow.PaymentInfo memory p = _policyPayment();
        _policyAuthorize(p);
        uint256 low = SOLO_VERIFY_GAS_V2 - 1;
        bytes memory data = _proofData(
            serverAuthorizer, address(0), soloId, commitment, soloEntry, address(adapterV4), SOLO, low, output, proof
        );
        vm.expectRevert(abi.encodeWithSelector(ProofCheck.GasBelowMinimum.selector, SOLO_VERIFY_GAS_V2, low));
        pop.captureWithPolicy(p, data);
    }
}
