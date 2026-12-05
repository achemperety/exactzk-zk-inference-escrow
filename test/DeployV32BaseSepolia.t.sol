// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ProofCoreBase} from "./ProofCoreBase.sol";
import {MockERC3009} from "./mocks/MockERC3009.sol";
import {ReferenceDeploy} from "./external/ReferenceDeploy.sol";
import {DeployV32BaseSepolia} from "../script/DeployV32BaseSepolia.s.sol";
import {ProofStatus} from "../src/ProofCheck.sol";
import {ProofCheckHarness} from "./mocks/Mocks.sol";
import {VerifierEntry} from "../src/IVerifierRegistry.sol";
import {Halo2EzklAdapterV4} from "../src/Halo2EzklAdapterV4.sol";
import {IdentityRegistryUpgradeable} from "lib/erc-8004-contracts/contracts/IdentityRegistryUpgradeable.sol";
import {ValidationRegistryUpgradeable} from "lib/erc-8004-contracts/contracts/ValidationRegistryUpgradeable.sol";
import {AuthCaptureEscrow} from "lib/commerce-payments/src/AuthCaptureEscrow.sol";
import {ERC3009PaymentCollector} from "lib/commerce-payments/src/collectors/ERC3009PaymentCollector.sol";

/// The v3.2 script against local copies of what it relies on.
contract DeployV32BaseSepoliaHarness is DeployV32BaseSepolia {
    Expected internal expected;

    function expect(Expected memory c) external {
        expected = c;
    }

    function _chain() internal view override returns (Expected memory) {
        return expected;
    }

    function recordJson(Deployment memory d) external returns (string memory) {
        return _recordJson(expected, d);
    }
}

/// The chain as the script expects it, built locally: test USDC, x402's escrow and collector built
/// from source at the canonical addresses, the ERC-8004 reference registries behind proxies.
contract DeployV32BaseSepoliaTest is ProofCoreBase {
    address internal constant USDC = 0x036CbD53842c5426634e7929541eC2318f3dCF7e;
    address internal constant ESCROW = 0xf96815976523E00e65Be8f34cA5e64b4f41EB19c;
    address internal constant COLLECTOR = 0x8612dfdc421f80336cd14E8EF9cb1E765dB5ab88;
    address internal constant MULTICALL3 = 0xcA11bde05977b3631167028862bE2a173976CA11;
    bytes32 internal constant SLOT = 0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc;

    DeployV32BaseSepolia.Expected internal chain;
    DeployV32BaseSepoliaHarness internal script;

    function setUp() public override {
        super.setUp();
        vm.chainId(84532);
        deployCodeTo("MockERC3009.sol:MockERC3009", USDC);
        deployCodeTo("AuthCaptureEscrow.sol:AuthCaptureEscrow", ESCROW);
        deployCodeTo("ERC3009PaymentCollector.sol:ERC3009PaymentCollector", abi.encode(ESCROW, MULTICALL3), COLLECTOR);
        (IdentityRegistryUpgradeable identity, ValidationRegistryUpgradeable validation) = ReferenceDeploy.erc8004();
        chain = DeployV32BaseSepolia.Expected({
            chainId: 84532,
            usdc: USDC,
            validationRegistry: address(validation),
            validationImplementation: address(uint160(uint256(vm.load(address(validation), SLOT)))),
            identityRegistry: address(identity),
            identityImplementation: address(uint160(uint256(vm.load(address(identity), SLOT)))),
            escrow: ESCROW,
            escrowCodeHash: ESCROW.codehash,
            collector: COLLECTOR,
            collectorCodeHash: COLLECTOR.codehash
        });
        script = new DeployV32BaseSepoliaHarness();
        script.expect(chain);
        MockERC3009(USDC).mint(DEFAULT_SENDER, 2);
    }

    function test_deploys_the_reference_entries_and_every_consumer() public {
        DeployV32BaseSepolia.Deployment memory d = script.run();

        assertEq(d.soloId, SOLO_ID_V4, "solo: the ERC's reference id");
        assertEq(d.k8Id, K8_ID_V4, "K=8: the ERC's reference id");
        assertEq(d.registry.entryHash(d.soloId), registry.entryHash(soloId), "solo: the entry the tests use");
        assertEq(d.registry.entryHash(d.k8Id), registry.entryHash(k8Id), "K=8: the entry the tests use");
        assertEq(address(d.adapter).codehash, address(adapterV4).codehash, "adapter V4");
        assertEq(d.soloVerifier.codehash, SOLO.codehash, "the pinned solo verifier");
        assertEq(d.k8Verifier.codehash, K8.codehash, "the pinned K=8 verifier");

        assertEq(MockERC3009(USDC).balanceOf(address(d.solo)), 1, "SoloSettlement seed");
        assertEq(MockERC3009(USDC).balanceOf(address(d.channel)), 1, "ChannelSettlement seed");
        assertEq(MockERC3009(USDC).balanceOf(DEFAULT_SENDER), 0, "both units came from the deployer");
        assertEq(address(d.validator.validationRegistry()), chain.validationRegistry, "validator's ERC-8004 registry");
        assertEq(address(d.operator.escrow()), ESCROW, "operator escrow");
    }

    /// The deployed registry checks the stored proofs, with the copies the script made or any other.
    function test_the_deployed_registry_checks_with_any_copies() public {
        DeployV32BaseSepolia.Deployment memory d = script.run();
        ProofCheckHarness h = new ProofCheckHarness(d.registry);
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        _assertStatus(h.checkById(d.soloId, address(d.adapter), d.soloVerifier, 645_000, c, o, p), ProofStatus.Valid);
        _assertStatus(h.checkById(d.soloId, address(adapterV4), SOLO, 645_000, c, o, p), ProofStatus.Valid);
        (c, o, p) = _k8();
        _assertStatus(h.checkById(d.k8Id, address(d.adapter), d.k8Verifier, 712_000, c, o, p), ProofStatus.Valid);
        _setWord(o, 0, _word(o, 0) + 1);
        _assertStatus(h.checkById(d.k8Id, address(d.adapter), d.k8Verifier, 712_000, c, o, p), ProofStatus.Invalid);
    }

    function test_the_record_holds_the_addresses_ids_and_entries() public {
        DeployV32BaseSepolia.Deployment memory d = script.run();
        string memory j = script.recordJson(d);
        assertEq(vm.parseJsonUint(j, ".chainId"), 84532);
        assertEq(vm.parseJsonString(j, ".version"), "v3.2.0-testnet");
        assertEq(vm.parseJsonAddress(j, ".contracts.VerifierRegistry"), address(d.registry));
        assertEq(vm.parseJsonAddress(j, ".contracts.Halo2EzklAdapterV4"), address(d.adapter));
        assertEq(vm.parseJsonAddress(j, ".contracts.soloVerifier"), d.soloVerifier);
        assertEq(vm.parseJsonAddress(j, ".contracts.k8Verifier"), d.k8Verifier);
        assertEq(vm.parseJsonAddress(j, ".contracts.SoloSettlement"), address(d.solo));
        assertEq(vm.parseJsonAddress(j, ".contracts.ChannelSettlement"), address(d.channel));
        assertEq(vm.parseJsonAddress(j, ".contracts.ProofEvaluator8183"), address(d.evaluator));
        assertEq(vm.parseJsonAddress(j, ".contracts.ProofValidator8004"), address(d.validator));
        assertEq(vm.parseJsonAddress(j, ".contracts.AuthCaptureProofOperator"), address(d.operator));
        assertEq(vm.parseJsonBytes32(j, ".verifierIds.solo"), SOLO_ID_V4);
        assertEq(vm.parseJsonBytes32(j, ".verifierIds.k8"), K8_ID_V4);
        assertEq(vm.parseJsonAddress(j, ".external.authCaptureEscrow"), ESCROW);
        assertFalse(
            vm.keyExistsJson(j, ".deployer"), "the deployer's address is not recorded (docs/deployment-notes.md)"
        );

        VerifierEntry memory e = VerifierEntry({
            lanes: uint32(vm.parseJsonUint(j, ".entries.k8.lanes")),
            outputSize: uint32(vm.parseJsonUint(j, ".entries.k8.outputSize")),
            minVerifyGas: uint32(vm.parseJsonUint(j, ".entries.k8.minVerifyGas")),
            adapterCodeHash: vm.parseJsonBytes32(j, ".entries.k8.adapterCodeHash"),
            targetCodeHash: vm.parseJsonBytes32(j, ".entries.k8.targetCodeHash"),
            vkHash: vm.parseJsonBytes32(j, ".entries.k8.vkHash"),
            emptyLane: vm.parseJsonBytes32(j, ".entries.k8.emptyLane")
        });
        assertEq(keccak256(abi.encode(e)), d.registry.entryHash(d.k8Id), "the K=8 entry, rebuilt from the record");
        assertEq(vm.parseJsonUint(j, ".entries.solo.minVerifyGas"), 645_000);
    }

    /// A dry run writes nothing: the record is written only when the script broadcasts. Once the
    /// deployment is recorded, a run leaves the record as it is.
    function test_a_dry_run_leaves_the_record_alone() public {
        string memory path = "deployments/base-sepolia-v3.2.json";
        bool had = vm.exists(path);
        bytes32 before = had ? keccak256(bytes(vm.readFile(path))) : bytes32(0);
        script.run();
        assertEq(vm.exists(path), had, "no record written");
        if (had) assertEq(keccak256(bytes(vm.readFile(path))), before, "record unchanged");
    }

    function test_refuses_a_chain_whose_escrow_code_differs() public {
        vm.etch(ESCROW, hex"600160005260206000f3");
        vm.expectRevert(bytes("preflight: escrow code differs"));
        script.run();
    }

    function test_refuses_another_chain() public {
        vm.chainId(8453);
        vm.expectRevert(bytes("preflight: wrong chain"));
        script.run();
    }

    function test_refuses_without_usdc_for_the_seeds() public {
        vm.prank(DEFAULT_SENDER);
        MockERC3009(USDC).transfer(address(1), 1);
        vm.expectRevert(bytes("preflight: deployer needs 2 units of USDC for the seeds"));
        script.run();
    }
}
