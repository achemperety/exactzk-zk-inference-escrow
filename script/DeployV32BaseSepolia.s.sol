// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Fixtures} from "../test/fixtures/Fixtures.sol";
import {FixturesK8} from "../test/fixtures/FixturesK8.sol";
import {VerifierRegistry} from "../src/VerifierRegistry.sol";
import {VerifierEntry} from "../src/IVerifierRegistry.sol";
import {Halo2EzklAdapterV4} from "../src/Halo2EzklAdapterV4.sol";
import {IProofAdapter} from "../src/IProofAdapter.sol";
import {ProofCheck, ProofStatus} from "../src/ProofCheck.sol";
import {SoloSettlement} from "../src/SoloSettlement.sol";
import {ChannelSettlement} from "../src/ChannelSettlement.sol";
import {ProofEvaluator8183} from "../src/ProofEvaluator8183.sol";
import {ProofValidator8004} from "../src/ProofValidator8004.sol";
import {IValidationRegistry} from "../src/IValidationRegistry.sol";
import {AuthCaptureProofOperator} from "../src/AuthCaptureProofOperator.sol";
import {IAuthCaptureEscrow} from "../src/IAuthCaptureEscrow.sol";

interface IIdentityRegistryLink {
    function getIdentityRegistry() external view returns (address);
}

interface ICollectorLink {
    function authCaptureEscrow() external view returns (address);
}

/// Deploys v3.2 to Base Sepolia: the address-free registry of ERC-8535 (PR 2297 at 3400678a), with
/// its two reference entries, and a fresh copy of every contract that checks proofs.
///
///     forge script script/DeployV32BaseSepolia.s.sol --rpc-url <rpc> --account <keystore>             (simulation)
///     forge script script/DeployV32BaseSepolia.s.sol --rpc-url <rpc> --account <keystore> --broadcast --slow
///
/// `scripts/deploy.sh` wraps both. Nothing of v3.0 or v3.1 is reused: their registry holds entries
/// with addresses, and v3.2's entries are another struct. The two pinned EZKL verifiers are deployed
/// again from the runtime bytes in test/fixtures/, not recompiled, so their code hashes are the pinned
/// ones in circuits/spike-mlp/MANIFEST.md; the registry refuses to register them otherwise.
///
/// Before anything is sent, the whole run is executed locally, and it stops if the chain is not what
/// was checked: the ERC-8004 registries' implementations, the code of x402's escrow and ERC-3009
/// collector at the canonical addresses, the deployer's USDC for the seeds. After deploying, it
/// checks what it built (code hashes, the ERC's two reference ids, floors, seeds, every contract's
/// links) and runs the stored solo proof through the full check against the new contracts, and both
/// stored proofs through the new adapter at their floors.
///
/// With `--broadcast`, and only then, it writes deployments/base-sepolia-v3.2.json: the addresses,
/// ids and entries. Forge runs the script before it sends anything, so the file is written from that
/// run; transaction hashes, blocks and gas are in broadcast/DeployV32BaseSepolia.s.sol/84532/run-latest.json.
/// `DEPLOY_COMMIT` (set by scripts/deploy.sh) is recorded as the commit.
///
/// v3.2 was deployed on 2026-12-05 from the sources at tag v3.2.0-testnet. src/ has changed since
/// (`ProofEvaluator8183.forfeit` stops at `expiredAt`), so from a later commit this script no longer
/// builds v3.2's evaluator, and scripts/deploy.sh refuses to run it there.
contract DeployV32BaseSepolia is Script {
    /// What the deployment relies on that is not ours. `run` stops if the chain disagrees.
    struct Expected {
        uint256 chainId;
        address usdc;
        address validationRegistry;
        address validationImplementation;
        address identityRegistry;
        address identityImplementation;
        address escrow;
        bytes32 escrowCodeHash;
        address collector;
        bytes32 collectorCodeHash;
    }

    struct Deployment {
        address deployer;
        VerifierRegistry registry;
        Halo2EzklAdapterV4 adapter;
        address soloVerifier;
        address k8Verifier;
        bytes32 soloId;
        bytes32 k8Id;
        SoloSettlement solo;
        ChannelSettlement channel;
        ProofEvaluator8183 evaluator;
        ProofValidator8004 validator;
        AuthCaptureProofOperator operator;
    }

    bytes32 internal constant ERC1967_IMPLEMENTATION_SLOT =
        0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc;

    // circuits/spike-mlp/MANIFEST.md: keccak256 of the pinned runtime bytecode, and of vk.key.
    bytes32 internal constant SOLO_CODE_HASH = 0x8cd0b80f6b67e187a9ee98478fdd1278b8e1b666d666d442920aaf911f485f49;
    bytes32 internal constant K8_CODE_HASH = 0x471c8109f1a03375b17ae6afd421f5857346edf92bf37fce1c7b90a3e02d7ef1;
    bytes32 internal constant SOLO_VK_HASH = 0x13cff0426abe00c941934bdd6bb7757f2e703fb9f6862bf08a783eeca08b4ff2;
    bytes32 internal constant K8_VK_HASH = 0xdd03fb0c69e96cc02cbcc6bed8ef51665f934c01cddaf2a855bd1c7fce94675f;

    // ERC-8535's reference entries (Test Cases): adapter V4, these floors, and the ids they get.
    uint32 internal constant OUTPUT_SIZE = 320;
    uint32 internal constant SOLO_MIN_VERIFY_GAS = 645_000;
    uint32 internal constant K8_MIN_VERIFY_GAS = 712_000;
    bytes32 internal constant SOLO_ID = 0x40936d83e9f1a91879f4a738b1c0aceb68560c1a530bb28c2e2e17acedc00384;
    bytes32 internal constant K8_ID = 0xcbd9f7020d1ba5defffb6c80530dd5e7d2e17d72f12c69259ced773d9926683a;

    /// One unit of USDC in each settlement contract (docs/deployment-notes.md, "Why the seed").
    uint256 internal constant SEED = 1;

    string internal constant RECORD = "deployments/base-sepolia-v3.2.json";

    /// Creation code that returns the bytes appended to it as the runtime code:
    /// PUSH1 11, CODESIZE, SUB, DUP1, PUSH1 11, RETURNDATASIZE, CODECOPY, RETURNDATASIZE, RETURN.
    bytes internal constant RAW_RUNTIME_PREFIX = hex"600b380380600b3d393df3";

    function run() external returns (Deployment memory d) {
        Expected memory c = _chain();
        vm.startBroadcast();
        (, d.deployer,) = vm.readCallers();
        _preflight(c, d.deployer);

        d.registry = new VerifierRegistry();
        d.adapter = new Halo2EzklAdapterV4();
        d.soloVerifier = _deployRuntime(Fixtures.verifierBytecode());
        d.k8Verifier = _deployRuntime(FixturesK8.verifierBytecode());
        d.soloId = d.registry.register(_soloEntry(d.adapter), address(d.adapter), d.soloVerifier);
        d.k8Id = d.registry.register(_k8Entry(d.adapter), address(d.adapter), d.k8Verifier);
        d.solo = new SoloSettlement(d.registry);
        d.channel = new ChannelSettlement(d.registry);
        require(IERC20(c.usdc).transfer(address(d.solo), SEED), "seed: SoloSettlement");
        require(IERC20(c.usdc).transfer(address(d.channel), SEED), "seed: ChannelSettlement");
        d.evaluator = new ProofEvaluator8183(d.registry);
        d.validator = new ProofValidator8004(d.registry, IValidationRegistry(c.validationRegistry));
        d.operator = new AuthCaptureProofOperator(IAuthCaptureEscrow(c.escrow), d.registry);
        vm.stopBroadcast();

        _check(c, d);
        _smoke(d);
        _log(d);
        if (vm.isContext(VmSafe.ForgeContext.ScriptBroadcast)) vm.writeJson(_recordJson(c, d), RECORD);
    }

    /// The chain as checked on 2026-11-24 and again for v3.1 (docs/deployment-notes.md).
    function _chain() internal view virtual returns (Expected memory) {
        return Expected({
            chainId: 84532,
            usdc: 0x036CbD53842c5426634e7929541eC2318f3dCF7e,
            // TESTNET_ADDRESSES in lib/erc-8004-contracts/scripts/addresses.ts
            validationRegistry: 0x8004Cb1BF31DAf7788923b405b754f57acEB4272,
            validationImplementation: 0xDB31f5d9167f8ebc8B30FbBF814c4d297c2D7F99,
            identityRegistry: 0x8004A818BFB912233c491871b3d84c89A494BD9e,
            identityImplementation: 0x7274e874CA62410a93Bd8bf61c69d8045E399c02,
            // x402's auth-capture v1.1 deployment set: base/commerce-payments v1.1.0
            escrow: 0xf96815976523E00e65Be8f34cA5e64b4f41EB19c,
            escrowCodeHash: 0x33558f6cb34733174fdd6ec5ca8257834a8e4302abc08a4542f73ddf07d8702a,
            collector: 0x8612dfdc421f80336cd14E8EF9cb1E765dB5ab88,
            collectorCodeHash: 0xe27322c83d2cb91d01f59fc5c86512f4ecb5e9f300ed17120d78c55fbc5fb62f
        });
    }

    function _preflight(Expected memory c, address deployer) internal view {
        _preflightChain(c);
        require(
            IERC20(c.usdc).balanceOf(deployer) >= 2 * SEED, "preflight: deployer needs 2 units of USDC for the seeds"
        );
    }

    /// The chain's contracts this deployment depends on are the ones pinned above.
    function _preflightChain(Expected memory c) internal view {
        require(block.chainid == c.chainId, "preflight: wrong chain");
        require(
            _implementation(c.validationRegistry) == c.validationImplementation,
            "preflight: Validation Registry implementation changed"
        );
        require(
            IIdentityRegistryLink(c.validationRegistry).getIdentityRegistry() == c.identityRegistry,
            "preflight: Validation Registry points at another Identity Registry"
        );
        require(
            _implementation(c.identityRegistry) == c.identityImplementation,
            "preflight: Identity Registry implementation changed"
        );
        require(c.escrow.codehash == c.escrowCodeHash, "preflight: escrow code differs");
        require(c.collector.codehash == c.collectorCodeHash, "preflight: collector code differs");
        require(
            ICollectorLink(c.collector).authCaptureEscrow() == c.escrow, "preflight: collector serves another escrow"
        );
    }

    function _check(Expected memory c, Deployment memory d) internal view {
        require(address(d.registry).codehash == keccak256(type(VerifierRegistry).runtimeCode), "check: registry code");
        require(address(d.adapter).codehash == keccak256(type(Halo2EzklAdapterV4).runtimeCode), "check: adapter code");
        require(d.soloVerifier.codehash == SOLO_CODE_HASH, "check: solo verifier code hash");
        require(d.k8Verifier.codehash == K8_CODE_HASH, "check: K=8 verifier code hash");
        require(d.soloId == SOLO_ID, "check: solo id is the ERC's reference id");
        require(d.k8Id == K8_ID, "check: K=8 id is the ERC's reference id");
        require(d.registry.entryHash(d.soloId) == keccak256(abi.encode(_soloEntry(d.adapter))), "check: solo entry");
        require(d.registry.entryHash(d.k8Id) == keccak256(abi.encode(_k8Entry(d.adapter))), "check: K=8 entry");
        require(IERC20(c.usdc).balanceOf(address(d.solo)) == SEED, "check: SoloSettlement seed");
        require(IERC20(c.usdc).balanceOf(address(d.channel)) == SEED, "check: ChannelSettlement seed");
        require(d.solo.registry() == d.registry, "check: SoloSettlement registry");
        require(d.channel.registry() == d.registry, "check: ChannelSettlement registry");
        require(d.evaluator.registry() == d.registry, "check: evaluator registry");
        require(d.validator.registry() == d.registry, "check: validator registry");
        require(
            address(d.validator.validationRegistry()) == c.validationRegistry, "check: validator's ERC-8004 registry"
        );
        require(d.operator.registry() == d.registry, "check: operator registry");
        require(address(d.operator.escrow()) == c.escrow, "check: operator escrow");
    }

    /// The stored proofs against what was just deployed, as local calls (nothing is sent): the solo
    /// proof through the full check, Valid, and with a changed output, Invalid; both proofs through
    /// the adapter at their floors.
    function _smoke(Deployment memory d) internal view {
        (bytes32[] memory c, bytes memory o) = _split(Fixtures.instances(), 1);
        bytes memory p = Fixtures.proofBytes();
        VerifierEntry memory e = _soloEntry(d.adapter);
        address a = address(d.adapter);
        require(
            ProofCheck.checkOneInMemory(d.registry, d.soloId, e, a, d.soloVerifier, SOLO_MIN_VERIFY_GAS, c[0], o, p)
                == ProofStatus.Valid,
            "smoke: solo proof Valid"
        );
        require(
            IProofAdapter(a).verify{gas: SOLO_MIN_VERIFY_GAS}(d.soloVerifier, SOLO_VK_HASH, OUTPUT_SIZE, c, o, p),
            "smoke: solo through the adapter"
        );
        bytes memory wrong = bytes.concat(o);
        wrong[31] = bytes1(uint8(wrong[31]) ^ 0x01);
        require(
            ProofCheck.checkOneInMemory(d.registry, d.soloId, e, a, d.soloVerifier, SOLO_MIN_VERIFY_GAS, c[0], wrong, p)
                == ProofStatus.Invalid,
            "smoke: wrong output Invalid"
        );
        (c, o) = _split(FixturesK8.instances(), 8);
        require(
            IProofAdapter(a).verify{gas: K8_MIN_VERIFY_GAS}(
                d.k8Verifier, K8_VK_HASH, OUTPUT_SIZE, c, o, FixturesK8.proofBytes()
            ),
            "smoke: K=8 through the adapter"
        );
    }

    function _soloEntry(Halo2EzklAdapterV4 adapter) internal view returns (VerifierEntry memory) {
        return _entry(adapter, 1, SOLO_MIN_VERIFY_GAS, SOLO_CODE_HASH, SOLO_VK_HASH);
    }

    function _k8Entry(Halo2EzklAdapterV4 adapter) internal view returns (VerifierEntry memory) {
        return _entry(adapter, 8, K8_MIN_VERIFY_GAS, K8_CODE_HASH, K8_VK_HASH);
    }

    function _entry(
        Halo2EzklAdapterV4 adapter,
        uint32 lanes,
        uint32 minVerifyGas,
        bytes32 targetCodeHash,
        bytes32 vkHash
    ) internal view returns (VerifierEntry memory) {
        return VerifierEntry({
            lanes: lanes,
            outputSize: OUTPUT_SIZE,
            minVerifyGas: minVerifyGas,
            adapterCodeHash: address(adapter).codehash,
            targetCodeHash: targetCodeHash, // the pinned hash: registration fails if the code differs
            vkHash: vkHash,
            emptyLane: bytes32(0)
        });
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

    function _deployRuntime(bytes memory runtime) internal returns (address a) {
        bytes memory init = abi.encodePacked(RAW_RUNTIME_PREFIX, runtime);
        assembly ("memory-safe") {
            a := create(0, add(init, 0x20), mload(init))
        }
        require(a != address(0), "deploy: verifier");
    }

    function _implementation(address proxy) internal view returns (address) {
        return address(uint160(uint256(vm.load(proxy, ERC1967_IMPLEMENTATION_SLOT))));
    }

    /// The record written to deployments/base-sepolia-v3.2.json. A client builds the entry it passes
    /// from `entries` (or reads it from the registry), and presents the copies in `contracts` with at
    /// least the entry's `minVerifyGas`.
    function _recordJson(Expected memory c, Deployment memory d) internal returns (string memory) {
        string memory k = "contracts";
        vm.serializeAddress(k, "VerifierRegistry", address(d.registry));
        vm.serializeAddress(k, "Halo2EzklAdapterV4", address(d.adapter));
        vm.serializeAddress(k, "soloVerifier", d.soloVerifier);
        vm.serializeAddress(k, "k8Verifier", d.k8Verifier);
        vm.serializeAddress(k, "SoloSettlement", address(d.solo));
        vm.serializeAddress(k, "ChannelSettlement", address(d.channel));
        vm.serializeAddress(k, "ProofEvaluator8183", address(d.evaluator));
        vm.serializeAddress(k, "ProofValidator8004", address(d.validator));
        string memory contracts = vm.serializeAddress(k, "AuthCaptureProofOperator", address(d.operator));

        k = "verifierIds";
        vm.serializeBytes32(k, "solo", d.soloId);
        string memory ids = vm.serializeBytes32(k, "k8", d.k8Id);

        string memory entries = vm.serializeString("entries", "solo", _entryJson("solo", _soloEntry(d.adapter)));
        entries = vm.serializeString("entries", "k8", _entryJson("k8", _k8Entry(d.adapter)));

        k = "external";
        vm.serializeAddress(k, "usdc", c.usdc);
        vm.serializeAddress(k, "validationRegistry", c.validationRegistry);
        vm.serializeAddress(k, "authCaptureEscrow", c.escrow);
        string memory ext = vm.serializeAddress(k, "erc3009Collector", c.collector);

        k = "record";
        vm.serializeString(k, "network", "Base Sepolia");
        vm.serializeUint(k, "chainId", c.chainId);
        vm.serializeString(k, "version", "v3.2.0-testnet");
        vm.serializeString(k, "commit", vm.envOr("DEPLOY_COMMIT", string("")));
        vm.serializeString(
            k, "erc", "ERC-8535, ethereum/ERCs pull request 2297 at 3400678a3a9eb5d0fc5b87acde9345ea761ed323"
        );
        vm.serializeUint(k, "simulatedAtBlock", block.number);
        vm.serializeString(
            k,
            "note",
            "Written by script/DeployV32BaseSepolia.s.sol from its run before broadcasting; transaction hashes, blocks and gas are in broadcast/DeployV32BaseSepolia.s.sol/84532/run-latest.json. Entries hold code hashes only: a presenter names live copies of the code (the addresses below are the copies this deployment made) and at least minVerifyGas. Supersedes base-sepolia-v3.1.json; nothing of v3.0 or v3.1 is reused."
        );
        vm.serializeString(k, "contracts", contracts);
        vm.serializeString(k, "verifierIds", ids);
        vm.serializeString(k, "entries", entries);
        return vm.serializeString(k, "external", ext);
    }

    function _entryJson(string memory k, VerifierEntry memory e) internal returns (string memory) {
        vm.serializeUint(k, "lanes", e.lanes);
        vm.serializeUint(k, "outputSize", e.outputSize);
        vm.serializeUint(k, "minVerifyGas", e.minVerifyGas);
        vm.serializeBytes32(k, "adapterCodeHash", e.adapterCodeHash);
        vm.serializeBytes32(k, "targetCodeHash", e.targetCodeHash);
        vm.serializeBytes32(k, "vkHash", e.vkHash);
        return vm.serializeBytes32(k, "emptyLane", e.emptyLane);
    }

    function _log(Deployment memory d) internal pure {
        console.log("VerifierRegistry        ", address(d.registry));
        console.log("Halo2EzklAdapterV4      ", address(d.adapter));
        console.log("solo verifier (pinned)  ", d.soloVerifier);
        console.log("K=8 verifier (pinned)   ", d.k8Verifier);
        console.log("solo verifier id");
        console.logBytes32(d.soloId);
        console.log("K=8 verifier id");
        console.logBytes32(d.k8Id);
        console.log("SoloSettlement          ", address(d.solo));
        console.log("ChannelSettlement       ", address(d.channel));
        console.log("ProofEvaluator8183      ", address(d.evaluator));
        console.log("ProofValidator8004      ", address(d.validator));
        console.log("AuthCaptureProofOperator", address(d.operator));
    }
}
