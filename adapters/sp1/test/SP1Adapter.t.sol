// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Test, console} from "forge-std/Test.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {VerifierEntry} from "erc8535/IVerifierRegistry.sol";
import {VerifierRegistry} from "erc8535/VerifierRegistry.sol";
import {IProofAdapter} from "erc8535/IProofAdapter.sol";
import {ProofStatus} from "erc8535/ProofCheck.sol";
import {CheckHarness} from "./CheckHarness.sol";
import {SP1Fixtures as F} from "fixtures/SP1Fixtures.sol";
import {SP1Adapter} from "../src/SP1Adapter.sol";

/// The adapter's code with one precompile replaced by an address that has no code, which is what a
/// chain without that precompile looks like to a contract. `absent` 5 replaces none.
contract SP1AdapterOnAChainWithout is SP1Adapter {
    uint256 internal immutable absent;
    address internal immutable standIn;

    constructor(uint256 absent_, address standIn_) {
        absent = absent_;
        standIn = standIn_;
    }

    function _precompile(uint256 i) internal view override returns (address) {
        return i == absent ? standIn : super._precompile(i);
    }
}

/// A verifier whose `VERIFIER_HASH()` is none the adapter knows.
contract UnknownSP1Verifier {
    function VERIFIER_HASH() external pure returns (bytes32) {
        return bytes32(uint256(1));
    }
}

/// SP1 v4.0.0-rc.3 and v6.0.0, Groth16 and Plonk: the verifiers deployed on Ethereum mainnet, the
/// proofs from sp1-contracts' own tests, behind `SP1Adapter` and the ERC-8535 check in this
/// repository's src/ (the ERC's assets at 3400678a).
contract SP1AdapterTest is Test {
    struct Case {
        string name;
        address target;
        address adapter;
        bytes32 vkey;
        bytes32[] c;
        bytes o;
        bytes p;
        uint32 floor;
    }

    /// Floors: the first call (adapter and verifier cold) times 1.10, rounded up to a thousand.
    uint32 internal constant V4_GROTH16_FLOOR = 228_000;
    uint32 internal constant V4_PLONK_FLOOR = 327_000;
    uint32 internal constant V6_GROTH16_FLOOR = 251_000;
    uint32 internal constant V6_PLONK_FLOOR = 333_000;

    VerifierRegistry internal registry;
    CheckHarness internal harness;
    address internal adapter;
    address[4] internal targets;

    function setUp() public {
        registry = new VerifierRegistry();
        harness = new CheckHarness(registry);
        adapter = address(new SP1Adapter());
        targets[0] = _deployRuntime(F.v4Groth16Runtime());
        targets[1] = _deployRuntime(F.v4PlonkRuntime());
        targets[2] = _deployRuntime(F.v6Groth16Runtime());
        targets[3] = _deployRuntime(F.v6PlonkRuntime());
    }

    // ---------------------------------------------------------------- helpers

    function _deployRuntime(bytes memory runtime) internal returns (address a) {
        bytes memory init = abi.encodePacked(hex"62", uint24(runtime.length), hex"80600b5f395ff3", runtime);
        assembly ("memory-safe") {
            a := create(0, add(init, 0x20), mload(init))
        }
        assertEq(keccak256(a.code), keccak256(runtime));
    }

    /// Public values `pv` as a statement: the first word is the lane's commitment, the rest its output.
    function _statement(bytes memory pv) internal pure returns (bytes32[] memory c, bytes memory o) {
        c = new bytes32[](1);
        bytes32 w;
        assembly ("memory-safe") {
            w := mload(add(pv, 0x20))
        }
        c[0] = w;
        o = new bytes(pv.length - 32);
        for (uint256 i = 0; i < o.length; i++) {
            o[i] = pv[i + 32];
        }
    }

    function _cases() internal view returns (Case[4] memory cs) {
        cs[0] = _case(
            "v4.0.0-rc.3 Groth16",
            targets[0],
            adapter,
            F.V4GROTH16_VKEY,
            F.v4Groth16PublicValues(),
            F.v4Groth16Proof(),
            V4_GROTH16_FLOOR
        );
        cs[1] = _case(
            "v4.0.0-rc.3 Plonk  ",
            targets[1],
            adapter,
            F.V4PLONK_VKEY,
            F.v4PlonkPublicValues(),
            F.v4PlonkProof(),
            V4_PLONK_FLOOR
        );
        cs[2] = _case(
            "v6.0.0 Groth16     ",
            targets[2],
            adapter,
            F.V6GROTH16_VKEY,
            F.v6Groth16PublicValues(),
            F.v6Groth16Proof(),
            V6_GROTH16_FLOOR
        );
        cs[3] = _case(
            "v6.0.0 Plonk       ",
            targets[3],
            adapter,
            F.V6PLONK_VKEY,
            F.v6PlonkPublicValues(),
            F.v6PlonkProof(),
            V6_PLONK_FLOOR
        );
    }

    function _case(string memory n, address t, address a, bytes32 vk, bytes memory pv, bytes memory p, uint32 floor)
        internal
        pure
        returns (Case memory x)
    {
        (bytes32[] memory c, bytes memory o) = _statement(pv);
        x = Case(n, t, a, vk, c, o, p, floor);
    }

    function _entry(Case memory x, address adapter, uint32 minGas) internal view returns (VerifierEntry memory) {
        return VerifierEntry({
            lanes: 1,
            outputSize: uint32(x.o.length),
            minVerifyGas: minGas,
            adapterCodeHash: adapter.codehash,
            targetCodeHash: x.target.codehash,
            vkHash: x.vkey, // SP1: the program key itself
            emptyLane: bytes32(0)
        });
    }

    function _register(Case memory x, address adapter, uint32 minGas)
        internal
        returns (bytes32 id, VerifierEntry memory e)
    {
        e = _entry(x, adapter, minGas);
        id = registry.register(e, adapter, x.target);
    }

    function _calldata(Case memory x, bytes memory o, bytes memory p) internal pure returns (bytes memory) {
        return abi.encodeCall(IProofAdapter.verify, (x.target, x.vkey, uint32(o.length), x.c, o, p));
    }

    function _wrong(bytes memory o) internal pure returns (bytes memory w) {
        w = bytes.concat(o);
        w[w.length - 1] = bytes1(uint8(w[w.length - 1]) ^ 1);
    }

    /// `used` as step 5 measures it: the gas left before the call minus the gas left after it. `answered`
    /// is true if the call succeeded with exactly 32 bytes; `word` is what they hold.
    function _used(address a, bytes memory data, uint256 budget)
        internal
        view
        returns (bool answered, uint256 word, uint256 used)
    {
        uint256 before;
        uint256 afterCall;
        assembly ("memory-safe") {
            mstore(0x00, 0)
            before := gas()
            let ok := staticcall(budget, a, add(data, 0x20), mload(data), 0x00, 0x20)
            afterCall := gas()
            answered := and(ok, eq(returndatasize(), 0x20))
            word := mload(0x00)
        }
        used = before - afterCall;
    }

    /// The assets' `_usedAny` (test/CheckBase.sol), with the budget as a literal: the method behind the
    /// ERC's first-call figures.
    function _usedLiteral(address a, bytes memory cd) internal view returns (bool ok, uint256 used) {
        uint256 before;
        uint256 afterCall;
        assembly ("memory-safe") {
            mstore(0x00, 0)
            before := gas()
            ok := staticcall(2000000, a, add(cd, 0x20), mload(cd), 0x00, 0x20)
            afterCall := gas()
        }
        used = before - afterCall;
    }

    function _status(
        bytes32 id,
        VerifierEntry memory e,
        address a,
        Case memory x,
        uint256 g,
        bytes memory o,
        bytes memory p
    ) internal view returns (ProofStatus) {
        return harness.check(id, e, a, x.target, g, x.c, o, p);
    }

    // ---------------------------------------------------------------- gas of a valid check

    /// The first call in a transaction, as the ERC's floors were sized: adapter and verifier cold.
    function _firstCall(uint256 i) internal view {
        Case memory x = _cases()[i];
        (bool ok, uint256 cold) = _usedLiteral(x.adapter, _calldata(x, x.o, x.p));
        assertTrue(ok);
        (, uint256 warm) = _usedLiteral(x.adapter, _calldata(x, x.o, x.p));
        uint256 floor = (cold * 110 + 99_999) / 100_000 * 1000;
        console.log(string.concat(x.name, ": first call, repeat, 1.10x rounded up to 1,000"), cold, warm, floor);
        assertEq(cold - warm, 5_000, "adapter and verifier cold");
        if (x.floor != 0) assertGe(uint256(x.floor) * 100, cold * 110, "floor >= 1.10 x first call");
    }

    function test_first_call_v4_groth16() public view {
        _firstCall(0);
    }

    function test_first_call_v4_plonk() public view {
        _firstCall(1);
    }

    function test_first_call_v6_groth16() public view {
        _firstCall(2);
    }

    function test_first_call_v6_plonk() public view {
        _firstCall(3);
    }

    // ---------------------------------------------------------------- answers at the floor

    /// At the floor: a valid proof reads Valid. A wrong output, the proof of another program, a proof
    /// for the other proof type or version, a truncated proof, outputs of the wrong length and (v6) an
    /// exit code that is not 0 read Invalid. Logs the wrong output's unspent share at the floor.
    function test_answers_at_the_floor() public {
        Case[4] memory cs = _cases();
        for (uint256 i = 0; i < 4; i++) {
            _answers(cs[i], cs[i ^ 1].p, i >= 2);
        }
        // The v4 proof against the v6 verifier of the same type.
        Case memory b = cs[2];
        VerifierEntry memory eB = _entry(b, b.adapter, b.floor);
        bytes32 idB = registry.computeId(keccak256("sp1"), eB);
        _assertStatus(_status(idB, eB, b.adapter, b, b.floor, b.o, cs[0].p), ProofStatus.Invalid, "other version");
    }

    function _answers(Case memory x, bytes memory otherType, bool v6) internal {
        (bytes32 id, VerifierEntry memory e) = _register(x, x.adapter, x.floor);
        _assertStatus(_status(id, e, x.adapter, x, x.floor, x.o, x.p), ProofStatus.Valid, "valid");
        _assertStatus(_status(id, e, x.adapter, x, x.floor, _wrong(x.o), x.p), ProofStatus.Invalid, "wrong output");
        _wrongAtTheFloor(x);
        _otherProgram(x);
        _assertStatus(_status(id, e, x.adapter, x, x.floor, x.o, otherType), ProofStatus.Invalid, "other proof type");
        _assertStatus(_status(id, e, x.adapter, x, x.floor, x.o, _cut(x.p, 32)), ProofStatus.Invalid, "truncated");
        _assertStatus(_status(id, e, x.adapter, x, x.floor, x.o, hex"00"), ProofStatus.Invalid, "one byte");
        _assertStatus(
            _status(id, e, x.adapter, x, x.floor, bytes.concat(x.o, hex"00"), x.p),
            ProofStatus.Invalid,
            "outputs not lanes x outputSize"
        );
        if (v6) {
            _assertStatus(
                _status(id, e, x.adapter, x, x.floor, x.o, _setWord(x.p, 4, 1)), ProofStatus.Invalid, "exit code"
            );
        }
    }

    function _wrongAtTheFloor(Case memory x) internal view {
        (bool answered, uint256 word, uint256 used) = _used(x.adapter, _calldata(x, _wrong(x.o), x.p), x.floor);
        assertTrue(answered && word == 0);
        console.log(
            string.concat(x.name, ": wrong output at the floor, unspent, bp"),
            x.floor - used,
            (x.floor - used) * 10_000 / x.floor
        );
    }

    /// The same proof under an adapter for another program.
    function _otherProgram(Case memory x) internal {
        Case memory y = Case(x.name, x.target, x.adapter, keccak256(abi.encode(x.vkey)) >> 8, x.c, x.o, x.p, x.floor);
        (bytes32 id, VerifierEntry memory e) = _register(y, x.adapter, x.floor);
        _assertStatus(_status(id, e, x.adapter, y, x.floor, x.o, x.p), ProofStatus.Invalid, "other program");
    }

    function _assertStatus(ProofStatus got, ProofStatus want, string memory what) internal pure {
        assertEq(uint8(got), uint8(want), what);
    }

    function _cut(bytes memory p, uint256 n) internal pure returns (bytes memory c) {
        c = new bytes(p.length - n);
        for (uint256 j = 0; j < c.length; j++) {
            c[j] = p[j];
        }
    }

    /// A copy of `p` with the 32-byte word at byte offset `at` set to `v`.
    function _setWord(bytes memory p, uint256 at, uint256 v) internal pure returns (bytes memory q) {
        q = bytes.concat(p);
        assembly ("memory-safe") {
            mstore(add(add(q, 0x20), at), v)
        }
    }

    function _word(bytes memory p, uint256 at) internal pure returns (uint256 v) {
        assembly ("memory-safe") {
            v := mload(add(add(p, 0x20), at))
        }
    }

    // ---------------------------------------------------------------- malformed proofs

    uint256 internal constant R = 0x30644e72e131a029b85045b68181585d2833e84879b9709143e1f593f0000001;

    /// Each proof that the arguments alone decide: the adapter answers false, before the verifier is
    /// asked to check it.
    function test_malformed_proofs_return_false() public view {
        Case[4] memory cs = _cases();
        for (uint256 i = 0; i < 4; i++) {
            Case memory x = cs[i];
            console.log(x.name);
            bytes memory flipped = bytes.concat(x.p);
            flipped[0] = bytes1(uint8(flipped[0]) ^ 1);
            _malformed(x, "selector", flipped);
            _malformed(x, "length: 32 bytes more", bytes.concat(x.p, new bytes(32)));
            _malformed(x, "length: 32 bytes fewer", _cut(x.p, 32));
            _malformed(x, "other proof type", cs[i ^ 1].p);
            _malformed(x, "other version", cs[i ^ 2].p);
            if (i >= 2) {
                _malformed(x, "exit code 1", _setWord(x.p, 4, 1));
                _malformed(x, "VK root + 1", _setWord(x.p, 36, _word(x.p, 36) + 1));
                _malformed(x, "nonce = R", _setWord(x.p, 68, R));
            }
            if (i % 2 == 1) {
                uint256 h = i >= 2 ? 100 : 4;
                _malformed(x, "opening L(zeta) = R", _setWord(x.p, h + 0x180, R));
                _malformed(x, "opening QCP(zeta) = R", _setWord(x.p, h + 0x300, R));
                _malformed(x, "point L: y + 1", _setWord(x.p, h + 0x20, _word(x.p, h + 0x20) + 1));
                _malformed(x, "point BSB: y + 1", _setWord(x.p, h + 0x340, _word(x.p, h + 0x340) + 1));
            }
        }
    }

    function _malformed(Case memory x, string memory what, bytes memory p) internal view {
        assertFalse(SP1Adapter(x.adapter).verify(x.target, x.vkey, uint32(x.o.length), x.c, x.o, p), what);
    }

    /// The adapter's own answers, without the check: true; false for a wrong output and for statements
    /// it cannot be asked about; a revert for a verifier it does not know or an account without code.
    function test_adapter_answers_and_reverts() public {
        Case[4] memory cs = _cases();
        address unknown = address(new UnknownSP1Verifier());
        for (uint256 i = 0; i < 4; i++) {
            Case memory x = cs[i];
            SP1Adapter a = SP1Adapter(x.adapter);
            assertTrue(a.verify(x.target, x.vkey, uint32(x.o.length), x.c, x.o, x.p));
            assertFalse(a.verify(x.target, x.vkey, uint32(x.o.length), x.c, _wrong(x.o), x.p));
            assertFalse(a.verify(x.target, x.vkey, uint32(x.o.length), new bytes32[](0), x.o, x.p));
            assertFalse(a.verify(x.target, x.vkey, uint32(x.o.length), x.c, bytes.concat(x.o, hex"00"), x.p));
            (bool ok, bytes memory ret) = x.adapter
                .staticcall(
                    abi.encodeCall(IProofAdapter.verify, (address(0xbeef), x.vkey, uint32(x.o.length), x.c, x.o, x.p))
                );
            assertFalse(ok);
            assertEq(ret, abi.encodeWithSelector(SP1Adapter.NoVerifier.selector, address(0xbeef)));
            (ok, ret) = x.adapter
                .staticcall(abi.encodeCall(IProofAdapter.verify, (unknown, x.vkey, uint32(x.o.length), x.c, x.o, x.p)));
            assertFalse(ok);
            assertEq(ret, abi.encodeWithSelector(SP1Adapter.UnsupportedVerifier.selector, unknown, bytes32(uint256(1))));
        }
        // A program key that is not below R can never verify.
        Case memory z = cs[0];
        assertFalse(SP1Adapter(z.adapter).verify(z.target, bytes32(R), uint32(z.o.length), z.c, z.o, z.p));
    }

    // ---------------------------------------------------------------- the depth probe

    /// A valid proof at every budget from 1,000 gas up to its cost, in steps of 50 (`SP1_SWEEP_STEP`), and at every budget
    /// in the last 3,000 below its cost, called as step 5 calls the adapter. Reports the largest unspent
    /// share over all budgets, and over those where the adapter answered `false`, the only answer that
    /// a check could read as Invalid. Below its cost the adapter never answers `true`.
    function _sweep(uint256 i) internal view {
        Case memory x = _cases()[i];
        bytes memory data = _calldata(x, x.o, x.p);
        (bool okCost,, uint256 cost) = _used(x.adapter, data, 2_000_000);
        assertTrue(okCost);
        // The least budget at which the valid proof is accepted.
        uint256 lo = cost / 2;
        uint256 hi = 2 * cost;
        {
            (bool a, uint256 w,) = _used(x.adapter, data, hi);
            assertTrue(a && w == 1);
        }
        while (lo + 1 < hi) {
            uint256 mid = (lo + hi) / 2;
            (bool a, uint256 w,) = _used(x.adapter, data, mid);
            if (a && w == 1) hi = mid;
            else lo = mid;
        }
        uint256 need = hi;
        uint256 worst;
        uint256 worstAt;
        uint256 worstFalse;
        uint256 worstFalseAt;
        uint256 runs;
        uint256 falses;
        // SP1_SWEEP_STEP=1 tries every budget (about a minute per case).
        uint256 step = vm.envOr("SP1_SWEEP_STEP", uint256(50));
        for (uint256 b = 1000; b < need; b += (b + 3000 < need ? step : 1)) {
            (bool answered, uint256 word, uint256 used) = _used(x.adapter, data, b);
            assertFalse(answered && word == 1, "below its cost the adapter never answers true");
            uint256 share = used >= b ? 0 : (b - used) * 1_000_000 / b;
            if (share > worst) (worst, worstAt) = (share, b);
            if (answered && word == 0) {
                falses++;
                if (share > worstFalse) (worstFalse, worstFalseAt) = (share, b);
            }
            runs++;
        }
        console.log(string.concat(x.name, ": gas used (first call), least accepted budget, budgets"), cost, need, runs);
        console.log("  largest unspent share over all budgets (ppm), at", worst, worstAt);
        console.log(
            "  budgets answered false; largest unspent share among them (ppm), at", falses, worstFalse, worstFalseAt
        );
        assertLt(worst, 62_500, "below 1/16");
    }

    function test_depth_probe_v4_groth16() public view {
        _sweep(0);
    }

    function test_depth_probe_v4_plonk() public view {
        _sweep(1);
    }

    function test_depth_probe_v6_groth16() public view {
        _sweep(2);
    }

    function test_depth_probe_v6_plonk() public view {
        _sweep(3);
    }

    /// The check itself, with an entry whose floor is 1 so that any amount is accepted: at every budget
    /// from 1,000 up to twice the valid path, in steps of 50 and by 1 in the 3,000 below the least
    /// accepted budget, a valid proof reads Unverifiable or Valid, never Invalid; and Valid from the
    /// least accepted budget on.
    function _neverInvalid(uint256 i) internal {
        Case memory x = _cases()[i];
        (bytes32 id, VerifierEntry memory e) = _register(x, x.adapter, 1);
        bytes memory data = _calldata(x, x.o, x.p);
        (,, uint256 cost) = _used(x.adapter, data, 2_000_000);
        uint256 lo = cost / 2;
        uint256 hi = 2 * cost;
        assertEq(uint8(_status(id, e, x.adapter, x, hi, x.o, x.p)), uint8(ProofStatus.Valid));
        while (lo + 1 < hi) {
            uint256 mid = (lo + hi) / 2;
            if (_status(id, e, x.adapter, x, mid, x.o, x.p) == ProofStatus.Valid) hi = mid;
            else lo = mid;
        }
        uint256 runs;
        for (uint256 b = 1000; b < 2 * cost; b += (b + 3000 < hi || b > hi + 100 ? 50 : 1)) {
            ProofStatus s = _status(id, e, x.adapter, x, b, x.o, x.p);
            assertTrue(s != ProofStatus.Invalid, "a valid proof never reads Invalid");
            assertEq(uint8(s), uint8(b < hi ? ProofStatus.Unverifiable : ProofStatus.Valid));
            runs++;
        }
        console.log(string.concat(x.name, ": check, least budget read Valid, budgets"), hi, runs);
    }

    function test_never_invalid_v4_groth16() public {
        _neverInvalid(0);
    }

    function test_never_invalid_v4_plonk() public {
        _neverInvalid(1);
    }

    function test_never_invalid_v6_groth16() public {
        _neverInvalid(2);
    }

    function test_never_invalid_v6_plonk() public {
        _neverInvalid(3);
    }

    // ---------------------------------------------------------------- calls below the check

    /// Every call below the adapter on the valid path, from a recording of the check: its depth below
    /// the adapter and the callee. The deepest must be no more than 4 (ERC-8535, Adapter).
    function test_call_depth() public {
        Case[4] memory cs = _cases();
        for (uint256 i = 0; i < 4; i++) {
            Case memory x = cs[i];
            (bytes32 id, VerifierEntry memory e) = _register(x, x.adapter, x.floor);
            vm.startStateDiffRecording();
            ProofStatus s = _status(id, e, x.adapter, x, x.floor, x.o, x.p);
            VmSafe.AccountAccess[] memory acc = vm.stopAndReturnStateDiff();
            assertEq(uint8(s), uint8(ProofStatus.Valid));
            uint64 base;
            uint256 deepest;
            uint256[9] memory perPrecompile;
            uint256 selfCalls;
            for (uint256 j = 0; j < acc.length; j++) {
                VmSafe.AccountAccess memory a = acc[j];
                if (a.kind != VmSafe.AccountAccessKind.StaticCall && a.kind != VmSafe.AccountAccessKind.Call) continue;
                if (a.account == x.adapter && base == 0) base = a.depth;
                if (base == 0 || a.depth <= base) continue;
                uint256 d = a.depth - base;
                if (d > deepest) deepest = d;
                if (uint160(a.account) <= 8) perPrecompile[uint160(a.account)]++;
                if (a.account == x.target && a.accessor == x.target) selfCalls++;
            }
            console.log(
                string.concat(x.name, ": deepest call below the adapter, verifier self-calls"), deepest, selfCalls
            );
            console.log(
                string.concat(
                    "  calls to 0x02, 0x05, 0x06, 0x07, 0x08: ",
                    vm.toString(perPrecompile[2]),
                    ", ",
                    vm.toString(perPrecompile[5]),
                    ", ",
                    vm.toString(perPrecompile[6]),
                    ", ",
                    vm.toString(perPrecompile[7]),
                    ", ",
                    vm.toString(perPrecompile[8])
                )
            );
            assertLe(deepest, 4);
        }
    }

    // ---------------------------------------------------------------- missing precompiles

    /// With an account without code in place of any one of the five precompiles, every check reads
    /// Unverifiable, and the adapter reverts with the missing precompile.
    function test_a_missing_precompile_makes_every_check_unverifiable() public {
        address noCode = makeAddr("an account without code");
        Case[4] memory cs = _cases();
        for (uint256 i = 0; i < 4; i++) {
            Case memory x = cs[i];
            SP1AdapterOnAChainWithout all = new SP1AdapterOnAChainWithout(5, noCode);
            (bytes32 id0, VerifierEntry memory e0) = _register(x, address(all), x.floor);
            _assertStatus(_status(id0, e0, address(all), x, x.floor, x.o, x.p), ProofStatus.Valid, "none missing");
            _assertStatus(
                _status(id0, e0, address(all), x, x.floor, _wrong(x.o), x.p), ProofStatus.Invalid, "none missing"
            );
            for (uint256 k = 0; k < 5; k++) {
                SP1AdapterOnAChainWithout a = new SP1AdapterOnAChainWithout(k, noCode);
                (bytes32 id, VerifierEntry memory e) = _register(x, address(a), x.floor);
                _assertStatus(_status(id, e, address(a), x, x.floor, x.o, x.p), ProofStatus.Unverifiable, "valid");
                _assertStatus(
                    _status(id, e, address(a), x, x.floor, _wrong(x.o), x.p), ProofStatus.Unverifiable, "wrong"
                );
                _assertStatus(_status(id, e, address(a), x, x.floor, x.o, hex"00"), ProofStatus.Unverifiable, "garbage");
                (bool ok, bytes memory ret) = address(a).staticcall{gas: x.floor}(_calldata(x, x.o, x.p));
                assertFalse(ok);
                assertEq(ret, abi.encodeWithSelector(SP1Adapter.PrecompileMissing.selector, noCode));
            }
        }
    }

    /// Code hashes and identifiers of the four entries, with the floors above.
    function test_entries() public {
        Case[4] memory cs = _cases();
        console.log("adapter code hash, every program", vm.toString(adapter.codehash));
        for (uint256 i = 0; i < 4; i++) {
            Case memory x = cs[i];
            (bytes32 id,) = _register(x, x.adapter, x.floor);
            console.log(
                string.concat(x.name, ": verifier code hash, id"), vm.toString(x.target.codehash), vm.toString(id)
            );
        }
    }
}
