// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import "../erc8183/AgenticCommerce.sol";
import "./MockUSDC.sol";

/// @notice Checks for an ERC-8183 evaluator contract: when it may settle a job, and who ends up with the money.
///         test/conformance tests an escrow; this tests the contract that a job names as its evaluator.
///         A target says how a job is agreed with the evaluator and how to send it a yes, a no and a forgery. The checks
///         stay the same for every target. Each one looks at the job's status and the balances afterwards, never at
///         whether a call reverted. EvaluatorProfile.t.sol shows that each check fails on the mistake it is for.
abstract contract ERC8183EvaluatorProfile is Test {
    AgenticCommerce internal escrow;
    MockUSDC internal usdc;
    bool internal ready;
    uint256 internal heldBefore;

    address internal client = makeAddr("profile-client");
    address internal provider = makeAddr("profile-provider");
    address internal stranger = makeAddr("profile-stranger");
    uint256 internal constant BUDGET = 1_000_000; // 1.00 in a 6-decimal stablecoin
    uint256 internal constant LIFETIME = 2 days;
    bytes32 internal constant DELIVERABLE = keccak256("evaluator profile deliverable");

    // ───────────── what each target provides ─────────────

    /// Deploy the evaluator, or fork the chain it is on, and set `escrow` and `usdc`. Return false to skip.
    function _setUpTarget() internal virtual returns (bool);
    function _evaluator() internal view virtual returns (address);
    /// What the client, the provider or the judge settle with the evaluator while the job is Open: terms, criteria, a bar.
    function _agree(uint256 jobId) internal virtual;
    /// An honest yes for the delivered work, sent by whoever may send it. It must not revert when the evaluator refuses.
    function _yes(uint256 jobId) internal virtual;
    /// The evaluator's way to end a job against the provider, if it has one (see _hasNo).
    function _no(uint256 jobId) internal virtual;
    /// A yes that is not genuine, sent by a stranger.
    function _forgedYes(uint256 jobId) internal virtual;
    /// The best attempt, by whoever could, to change what the job is judged against.
    function _moveTheBar(uint256 jobId) internal virtual;
    /// How the evaluator's own fee leaves it. Nothing to do where the evaluator passes the fee on by itself.
    function _collectFee() internal virtual {}

    function _hasNo() internal pure virtual returns (bool) {
        return true;
    }

    /// When the refund opens for submitted work. An escrow with a grace period for its evaluator overrides this.
    function _settleBy(uint256 jobId) internal view virtual returns (uint256) {
        return escrow.getJob(jobId).expiredAt;
    }

    /// Deployed evaluators are measured only on request: a failing check there is a finding, not a broken build.
    function _measureDeployed() internal view returns (bool) {
        return vm.envOr("ERC8183_CONFORMANCE", false);
    }

    // ───────────── helpers ─────────────

    function setUp() public {
        ready = _setUpTarget();
        if (ready) heldBefore = usdc.balanceOf(_evaluator());
    }

    modifier onTarget() {
        vm.skip(!ready);
        _;
    }

    /// The ERC's reference escrow with a 1% evaluator fee, so that a check can see where the fee ends up.
    function _deployEscrow() internal {
        if (block.timestamp < 1 days) vm.warp(1_790_000_000); // a local test chain starts at second 1
        usdc = new MockUSDC();
        bytes memory init = abi.encodeCall(AgenticCommerce.initialize, (address(usdc), makeAddr("treasury")));
        escrow = AgenticCommerce(address(new ERC1967Proxy(address(new AgenticCommerce()), init)));
        escrow.setEvaluatorFee(100);
    }

    function _funded() internal returns (uint256 jobId) {
        vm.prank(client);
        jobId = escrow.createJob(provider, _evaluator(), block.timestamp + LIFETIME, "evaluator profile", address(0));
        _agree(jobId);
        vm.prank(provider);
        escrow.setBudget(jobId, BUDGET, "");
        usdc.mint(client, BUDGET);
        vm.startPrank(client);
        usdc.approve(address(escrow), BUDGET);
        escrow.fund(jobId, "");
        vm.stopPrank();
    }

    function _deliver(uint256 jobId) internal {
        vm.prank(provider);
        escrow.submit(jobId, DELIVERABLE, "");
    }

    function _delivered() internal returns (uint256 jobId) {
        jobId = _funded();
        _deliver(jobId);
    }

    function _tryRefund(uint256 jobId) internal {
        vm.prank(client);
        try escrow.claimRefund(jobId) {} catch {}
    }

    function _status(uint256 jobId) internal view returns (uint8) {
        return uint8(escrow.getJob(jobId).status);
    }

    function _assertStatus(uint256 jobId, AgenticCommerce.JobStatus expected, string memory why) internal view {
        assertEq(_status(jobId), uint8(expected), why);
    }

    /// Completed, with the whole budget at the provider and, as its fee, at the evaluator.
    function _assertPaid(uint256 jobId, string memory why) internal view {
        _assertStatus(jobId, AgenticCommerce.JobStatus.Completed, why);
        assertEq(usdc.balanceOf(client), 0, "the client got money back on a paid job");
        assertEq(
            usdc.balanceOf(provider) + usdc.balanceOf(_evaluator()) - heldBefore,
            BUDGET,
            "part of the budget is missing"
        );
    }

    function _assertRefunded(uint256 jobId, AgenticCommerce.JobStatus expected, string memory why) internal view {
        _assertStatus(jobId, expected, why);
        assertEq(usdc.balanceOf(client), BUDGET, "the client did not get the whole budget back");
    }

    // ───────────── controls: without these, the rest means nothing ─────────────

    function test_control_aYesPaysTheProvider() public onTarget {
        uint256 jobId = _delivered();
        _yes(jobId);
        _assertPaid(jobId, "an honest yes did not complete the job");
    }

    function test_control_aNoRefundsTheClient() public onTarget {
        vm.skip(!_hasNo());
        uint256 jobId = _delivered();
        _no(jobId);
        _assertRefunded(jobId, AgenticCommerce.JobStatus.Rejected, "an honest no did not reject the job");
    }

    // ───────────── the deadline: from the moment the refund is open, the evaluator settles nothing ─────────────
    // The draft gives complete and reject no time limit, so on most escrows this is the evaluator's to hold.

    function test_deadline_aYesSettlesInTheLastSecond() public onTarget {
        uint256 jobId = _delivered();
        vm.warp(_settleBy(jobId) - 1);
        _yes(jobId);
        _assertPaid(jobId, "a yes in the last second did not complete the job");
    }

    /// Trace E4 of Ethereum Magicians t/27902 (post 517).
    function test_deadline_aLateYesIsRefused() public onTarget {
        uint256 jobId = _delivered();
        vm.warp(_settleBy(jobId));
        _yes(jobId);
        _assertStatus(jobId, AgenticCommerce.JobStatus.Submitted, "a yes settled the job after the refund had opened");
        _tryRefund(jobId);
        _assertRefunded(jobId, AgenticCommerce.JobStatus.Expired, "the refund failed after a late yes");
    }

    /// Trace G4 of the same thread (post 525): the client has the money either way, but the provider's record differs.
    function test_deadline_aLateNoIsRefused() public onTarget {
        vm.skip(!_hasNo());
        uint256 jobId = _delivered();
        vm.warp(_settleBy(jobId));
        _no(jobId);
        _assertStatus(jobId, AgenticCommerce.JobStatus.Submitted, "a no settled the job after the refund had opened");
        _tryRefund(jobId);
        _assertRefunded(jobId, AgenticCommerce.JobStatus.Expired, "the refund failed after a late no");
    }

    function test_deadline_theOrderInsideABlockDoesNotMatter() public onTarget {
        uint256 jobId = _delivered();
        vm.warp(_settleBy(jobId));
        uint256 start = vm.snapshotState();
        _yes(jobId);
        _tryRefund(jobId);
        uint8 status = _status(jobId);
        uint256 clientHas = usdc.balanceOf(client);
        vm.revertToState(start);
        _tryRefund(jobId);
        _yes(jobId);
        assertEq(_status(jobId), status, "the order of two transactions decided how the job ended");
        assertEq(usdc.balanceOf(client), clientHas, "the order of two transactions decided who got the money");
    }

    // ───────────── nobody can use the evaluator against the job ─────────────

    /// Anyone can send a bad proof or a bad signature, so it must neither pay, nor end the job, nor block an honest yes.
    function test_aForgedYesChangesNothing() public onTarget {
        uint256 jobId = _delivered();
        _forgedYes(jobId);
        _assertStatus(jobId, AgenticCommerce.JobStatus.Submitted, "a forged yes ended the job");
        _yes(jobId);
        _assertPaid(jobId, "after a forged yes, an honest one no longer completes the job");
    }

    function test_aYesSentTooEarlyDoesNotUseUpTheJob() public onTarget {
        uint256 jobId = _funded();
        _yes(jobId);
        _assertStatus(jobId, AgenticCommerce.JobStatus.Funded, "the job was decided before anything was delivered");
        _deliver(jobId);
        _yes(jobId);
        _assertPaid(jobId, "after an early yes, an honest one no longer completes the job");
    }

    function test_theBarIsFixedOnceWorkIsDelivered() public onTarget {
        uint256 jobId = _delivered();
        _moveTheBar(jobId);
        _yes(jobId);
        _assertPaid(jobId, "the bar moved after delivery, so work that met it was not paid");
    }

    /// The reference escrow can pay its evaluator a share of each completed job. A contract that cannot pass it on burns it.
    function test_theEvaluatorsFeeIsNotStuck() public onTarget {
        vm.skip(escrow.evaluatorFeeBP() == 0);
        uint256 jobId = _delivered();
        _yes(jobId);
        _assertPaid(jobId, "an honest yes did not complete the job");
        _collectFee();
        assertEq(usdc.balanceOf(_evaluator()), heldBefore, "the evaluator's fee cannot leave the evaluator");
    }
}
