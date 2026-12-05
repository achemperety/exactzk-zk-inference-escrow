// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Test, console} from "forge-std/Test.sol";
import {Fixtures} from "fixtures/Fixtures.sol";
import {FixturesK8} from "fixtures/FixturesK8.sol";
import {IProofAdapter} from "../src/IProofAdapter.sol";
import {Halo2EzklAdapterV3} from "../src/Halo2EzklAdapterV3.sol";

/// The second probe of ERC-8535's Probe section: the depth an entry actually has. For each reference
/// entry (the real EZKL verifier and its valid proof, behind Halo2EzklAdapterV3), it runs the valid
/// proof at every budget from half its cost up to its cost, in steps of 250 gas, calls the adapter as
/// step 5 of the check does, and reports the largest share of the budget left unspent.
///
/// Below its cost a valid proof never completes, so every one of these calls ends in exhaustion
/// somewhere in the call chain. Exhaustion `d` all-gas calls deep leaves at most `1 - (63/64)^d`
/// unspent; an entry whose largest share reaches 1/16 (6.25%) is outside the depth assumption.
contract DepthProbeTest is Test {
    uint256 internal constant STEP = 250;
    uint256 internal constant ONE_SIXTEENTH_PPM = 62_500;

    Halo2EzklAdapterV3 internal adapter;
    address internal solo;
    address internal k8;

    function setUp() public {
        adapter = new Halo2EzklAdapterV3();
        solo = _deployRuntime(Fixtures.verifierBytecode());
        k8 = _deployRuntime(FixturesK8.verifierBytecode());
    }

    /// Deploys `runtime` as the code of a new account, unchanged.
    function _deployRuntime(bytes memory runtime) internal returns (address a) {
        bytes memory init = abi.encodePacked(hex"62", uint24(runtime.length), hex"80600b5f395ff3", runtime);
        assembly ("memory-safe") {
            a := create(0, add(init, 0x20), mload(init))
        }
        assertEq(keccak256(a.code), keccak256(runtime));
    }

    /// The verifier's public inputs as the adapter takes them: one commitment per lane, then the outputs.
    function _split(uint256[] memory instances, uint256 lanes)
        internal
        pure
        returns (bytes32[] memory c, bytes memory o)
    {
        c = new bytes32[](lanes);
        for (uint256 i = 0; i < lanes; i++) {
            c[i] = bytes32(instances[i]);
        }
        o = new bytes((instances.length - lanes) * 32);
        for (uint256 j = 0; j < instances.length - lanes; j++) {
            uint256 v = instances[lanes + j];
            assembly ("memory-safe") {
                mstore(add(add(o, 0x20), mul(j, 0x20)), v)
            }
        }
    }

    /// Calls `a` as step 5 calls the adapter: STATICCALL with exactly `budget` gas. `used` is the gas
    /// left before the call minus the gas left after it; `ret` holds the first word returned.
    function _used(address a, bytes memory data, uint256 budget)
        internal
        view
        returns (bool ok, bytes memory ret, uint256 used)
    {
        uint256 before;
        uint256 afterCall;
        assembly ("memory-safe") {
            mstore(0x00, 0)
            before := gas()
            ok := staticcall(budget, a, add(data, 0x20), mload(data), 0x00, 0x20)
            afterCall := gas()
        }
        used = before - afterCall;
        ret = abi.encode(_word0());
    }

    function _word0() private pure returns (uint256 w) {
        assembly ("memory-safe") {
            w := mload(0x00)
        }
    }

    function _probe(string memory name, address target, uint256[] memory instances, uint256 lanes, bytes memory proof)
        internal
        view
    {
        (bytes32[] memory c, bytes memory o) = _split(instances, lanes);
        bytes memory data = abi.encodeCall(IProofAdapter.verify, (target, 320, c, o, proof));

        // In a check, the steps before step 5 read the code hashes of the adapter and the verifier, so
        // both are warm when step 5 calls. One call warms them here; the cost is the next one's.
        address a = address(adapter);
        _used(a, data, 2_000_000);
        (bool valid, bytes memory ret, uint256 cost) = _used(a, data, 2_000_000);
        assertTrue(valid && abi.decode(ret, (bool)), "the valid proof is accepted at its cost");

        uint256 worst;
        uint256 worstAt;
        uint256 budgets;
        for (uint256 b = cost / 2; b < cost; b += STEP) {
            (bool ok,, uint256 used) = _used(a, data, b);
            assertFalse(ok, "below its cost the adapter never answers");
            uint256 share = (b - used) * 1_000_000 / b;
            if (share > worst) (worst, worstAt) = (share, b);
            budgets++;
        }

        console.log(
            string.concat(
                name,
                ": cost ",
                vm.toString(cost),
                " | budgets ",
                vm.toString(budgets),
                " | largest unspent ",
                vm.toString(worst),
                " ppm (",
                _percent(worst),
                ") at ",
                vm.toString(worstAt),
                ", ",
                vm.toString(cost - worstAt),
                " gas below the cost"
            )
        );
        assertLt(worst, ONE_SIXTEENTH_PPM, "below 1/16");
    }

    /// Parts per million as a percentage with two decimals, rounded down.
    function _percent(uint256 ppm) internal pure returns (string memory) {
        uint256 bp = ppm / 100;
        uint256 frac = bp % 100;
        return string.concat(vm.toString(bp / 100), ".", frac < 10 ? "0" : "", vm.toString(frac), "%");
    }

    function test_depth_probe_solo() public view {
        _probe("solo", solo, Fixtures.instances(), 1, Fixtures.proofBytes());
    }

    function test_depth_probe_k8() public view {
        _probe("K=8", k8, FixturesK8.instances(), 8, FixturesK8.proofBytes());
    }
}
