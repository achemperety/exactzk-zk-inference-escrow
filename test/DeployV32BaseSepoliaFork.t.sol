// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {DeployV32BaseSepolia} from "../script/DeployV32BaseSepolia.s.sol";

interface IUSDCBalance {
    function balanceOf(address) external view returns (uint256);
}

/// The v3.2 deployment script as it is, with every expectation it has about Base Sepolia, run on a
/// fork of that chain; its own checks include the stored proofs against what it deployed. Skipped
/// unless `FORK_RPC_URL` is set, so CI never depends on a network:
///
///     FORK_RPC_URL=https://sepolia.base.org forge test --match-path test/DeployV32BaseSepoliaFork.t.sol -vv
///
/// `FORK_BLOCK` pins the block. Only the two seed units are given to the broadcaster with `deal`.
contract DeployV32BaseSepoliaForkTest is Test {
    address internal constant USDC = 0x036CbD53842c5426634e7929541eC2318f3dCF7e;
    address internal constant VALIDATION_REGISTRY = 0x8004Cb1BF31DAf7788923b405b754f57acEB4272;
    address internal constant ESCROW = 0xf96815976523E00e65Be8f34cA5e64b4f41EB19c;
    bytes32 internal constant SOLO_ID = 0x40936d83e9f1a91879f4a738b1c0aceb68560c1a530bb28c2e2e17acedc00384;
    bytes32 internal constant K8_ID = 0xcbd9f7020d1ba5defffb6c80530dd5e7d2e17d72f12c69259ced773d9926683a;

    bool internal forked;

    function setUp() public {
        string memory rpc = vm.envOr("FORK_RPC_URL", string(""));
        if (bytes(rpc).length == 0) return;
        uint256 blockNumber = vm.envOr("FORK_BLOCK", uint256(0));
        if (blockNumber == 0) vm.createSelectFork(rpc);
        else vm.createSelectFork(rpc, blockNumber);
        forked = true;
        deal(USDC, DEFAULT_SENDER, 2);
    }

    function test_fork_the_script_deploys_against_the_live_chain() public {
        if (!forked) vm.skip(true);
        DeployV32BaseSepolia.Deployment memory d = new DeployV32BaseSepolia().run();
        emit log_named_uint("fork block", block.number);

        assertEq(d.soloId, SOLO_ID, "solo: the ERC's reference id");
        assertEq(d.k8Id, K8_ID, "K=8: the ERC's reference id");
        assertEq(IUSDCBalance(USDC).balanceOf(address(d.solo)), 1, "SoloSettlement seed");
        assertEq(IUSDCBalance(USDC).balanceOf(address(d.channel)), 1, "ChannelSettlement seed");
        assertEq(address(d.validator.validationRegistry()), VALIDATION_REGISTRY, "the authors' testnet registry");
        assertEq(address(d.operator.escrow()), ESCROW, "x402's canonical escrow");
    }
}
