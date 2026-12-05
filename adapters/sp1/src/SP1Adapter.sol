// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {IProofAdapter} from "erc8535/IProofAdapter.sol";

/// @title SP1Adapter
/// @notice ERC-8535 adapter for SP1 proofs, checked by a deployed SP1 Groth16 or Plonk
/// verifier of sp1-contracts (`SP1VerifierGroth16` or `SP1VerifierPlonk`, any version that has
/// `verifyProof(bytes32,bytes,bytes)`). The verifier is `target`, a specific verifier and not a
/// gateway: its code hash is the entry's `targetCodeHash`, so the entry fixes the version and the
/// proof type.
///
/// @dev The program is the entry's `vkHash`, which the check passes in: for SP1, `vkHash` is the
/// program key `vk.bytes32()` itself, and this adapter passes it to the verifier as `programVKey`.
/// An SP1 verifier serves every program, so its code does not fix the program, as an EZKL verifier's
/// code fixes its circuit; the identifier binds the program through `vkHash` instead. One deployment
/// serves every program.
///
/// @dev Statement: the public values the program commits are the lane commitments followed by the
/// outputs, `commitments[0] ‖ … ‖ commitments[n-1] ‖ outputs`, with no padding. For one lane and a
/// 32-byte output this is `abi.encode(inputHash, outputHash)`. `outputSize` may be any number of
/// bytes; SP1 hashes the public values with SHA-256, so they have no field restriction.
///
/// @dev Answers (IProofAdapter: `false` for a definite rejection, a revert when nothing could be
/// decided):
/// - `false` for anything the arguments alone decide, before the verifier is asked to check the proof.
///   The adapter reads `target.VERIFIER_HASH()`, which the entry's `targetCodeHash` fixes, and knows
///   the four verifiers below. Then it returns `false` if:
///   - the proof's first 4 bytes are not that verifier's selector;
///   - the proof is not exactly that verifier's length (Groth16: 4 + 8 words; Plonk: 4 + 27 words;
///     v6 adds three words for exit code, VK root and nonce), which rejects non-canonical encodings;
///   - (v6) the exit code is not 0, the VK root is not the verifier's, or the nonce is not below the
///     scalar field modulus;
///   - (Plonk) one of the seven openings is not below the scalar field modulus, or one of the eleven
///     points is neither on the curve nor (0, 0);
///   - there are no lanes, or the outputs are not `lanes * outputSize` bytes;
///   - the program key `vkHash` is not below the scalar field modulus;
/// - `true` if `verifyProof` returns;
/// - `false` if it reverts with exactly SP1's own invalid-proof error: `InvalidProof()` from the
///   wrapper, or `ProofInvalid()` from the Groth16 verifier beneath it. The Groth16 verifier also
///   raises `ProofInvalid()` when a precompile call fails, which includes a precompile that ran out
///   of gas; the check's 1/16 rule (ERC-8535, step 6) reads such a `false` as Unverifiable, because
///   exhaustion leaves no more than 1/16 of the check's gas unspent;
/// - a revert with the same data for anything else. After the checks above, what is left is a
///   precompile call that failed on well-formed input, which happens only when it runs out of gas,
///   and a verifier that ran out of gas.
/// - a revert with `UnsupportedVerifier` if `target` is none of the four verifiers below.
///
/// @dev Before anything else it checks that the precompiles the verifiers call are present (SHA-256,
/// MODEXP, ECADD, ECMUL, ECPAIRING) and reverts with `PrecompileMissing` if one is not. `target` is
/// called with STATICCALL and all available gas. The adapter holds no state.
contract SP1Adapter is IProofAdapter {
    /// @notice A precompile the verifier calls is not present on this chain. Nothing was decided.
    error PrecompileMissing(address precompile);
    /// @notice `target` has no code. Nothing was decided.
    error NoVerifier(address target);
    /// @notice `target` is not one of the SP1 verifiers this adapter knows. Nothing was decided.
    error UnsupportedVerifier(address target, bytes32 verifierHash);

    /// @dev `VERIFIER_HASH()` of the four verifiers this adapter knows (sp1-contracts).
    bytes32 internal constant V4_GROTH16 = 0x11b6a09d63d255ad425ee3a7f6211d5ec63fbde9805b40551c3136275b6f4eb4;
    bytes32 internal constant V4_PLONK = 0x1b34fe11a637737f0c75c88241669dcf9ca3c03713659265b8241f398a2d286d;
    bytes32 internal constant V6_GROTH16 = 0x0e78f4db7a6771a3a6a7d9c3b0de6fe73d58781368967a7fe84d87aefffec896;
    bytes32 internal constant V6_PLONK = 0xbb1a6f2930e94bfe8b35e794faf43133214534a17d2ad8e51358cad437b3c317;
    /// @dev `VK_ROOT()` of both v6.0.0 verifiers.
    uint256 internal constant V6_VK_ROOT = 0x008cd56e10c2fe24795cff1e1d1f40d3a324528d315674da45d26afb376e8670;
    /// @dev BN254 scalar field and base field moduli.
    uint256 internal constant R = 0x30644e72e131a029b85045b68181585d2833e84879b9709143e1f593f0000001;
    uint256 internal constant Q = 0x30644e72e131a029b85045b68181585d97816a916871ca8d3c208c16d87cfd47;

    /// @dev keccak256("sp1")
    bytes32 public constant PROOF_SYSTEM = keccak256("sp1");

    /// @inheritdoc IProofAdapter
    function proofSystem() external pure returns (bytes32) {
        return PROOF_SYSTEM;
    }

    /// @inheritdoc IProofAdapter
    function verify(
        address target,
        bytes32 vkHash,
        uint32 outputSize,
        bytes32[] calldata commitments,
        bytes calldata outputs,
        bytes calldata proof
    ) external view returns (bool ok) {
        _requirePrecompiles();
        uint256 lanes = commitments.length;
        if (lanes == 0 || outputs.length != lanes * uint256(outputSize)) return false;
        // The program key is a public input: one that is not below R can never verify.
        if (uint256(vkHash) >= R) return false;
        if (target.code.length == 0) revert NoVerifier(target);
        if (!_wellFormed(_verifierHash(target), target, proof)) return false;
        bytes32 vkey = vkHash;

        assembly ("memory-safe") {
            // verifyProof(bytes32 programVKey, bytes publicValues, bytes proofBytes):
            //   selector | vkey | 0x60 | offset of proof | public values length | public values,
            //   padded | proof length | proof, padded
            let ptr := mload(0x40)
            let commitmentBytes := shl(5, lanes)
            let pvLength := add(commitmentBytes, outputs.length)
            let pvPadded := and(add(pvLength, 0x1f), not(0x1f))
            let proofPadded := and(add(proof.length, 0x1f), not(0x1f))

            mstore(ptr, shl(224, 0x41493c60)) // verifyProof(bytes32,bytes,bytes)
            mstore(add(ptr, 0x04), vkey)
            mstore(add(ptr, 0x24), 0x60)
            mstore(add(ptr, 0x44), add(0x80, pvPadded))
            mstore(add(ptr, 0x64), pvLength)
            let cursor := add(ptr, 0x84)
            // Zero the last word of each padded field before copying into it.
            mstore(add(cursor, sub(pvPadded, 0x20)), 0)
            calldatacopy(cursor, commitments.offset, commitmentBytes)
            calldatacopy(add(cursor, commitmentBytes), outputs.offset, outputs.length)
            cursor := add(cursor, pvPadded)
            mstore(cursor, proof.length)
            cursor := add(cursor, 0x20)
            if proofPadded { mstore(add(cursor, sub(proofPadded, 0x20)), 0) }
            calldatacopy(cursor, proof.offset, proof.length)
            cursor := add(cursor, proofPadded)

            let success := staticcall(gas(), target, ptr, sub(cursor, ptr), 0, 0)
            switch success
            case 1 { ok := 1 }
            default {
                let size := returndatasize()
                let isInvalid := 0
                if eq(size, 4) {
                    returndatacopy(0, 0, 4)
                    let selector := shr(224, mload(0))
                    // InvalidProof() (SP1Verifier) or ProofInvalid() (Groth16Verifier)
                    isInvalid := or(eq(selector, 0x09bde339), eq(selector, 0x7fcdd1f4))
                }
                if iszero(isInvalid) {
                    returndatacopy(ptr, 0, size)
                    revert(ptr, size)
                }
            }
        }
    }

    /// @dev `target.VERIFIER_HASH()`, called with all available gas. A failure is passed on.
    function _verifierHash(address target) private view returns (bytes32 h) {
        assembly ("memory-safe") {
            mstore(0x00, shl(224, 0x2a510436)) // VERIFIER_HASH()
            let success := staticcall(gas(), target, 0x00, 0x04, 0x00, 0x20)
            if iszero(and(success, eq(returndatasize(), 0x20))) {
                let ptr := mload(0x40)
                returndatacopy(ptr, 0, returndatasize())
                revert(ptr, returndatasize())
            }
            h := mload(0x00)
        }
    }

    /// @dev What the arguments alone decide: selector, length, the v6 header, and for Plonk the
    /// openings and points. Reverts with `UnsupportedVerifier` for a verifier it does not know.
    function _wellFormed(bytes32 vh, address target, bytes calldata proof) private pure returns (bool) {
        uint256 header; // bytes before the gnark proof: the selector, and for v6 three words
        bool plonk;
        if (vh == V4_GROTH16) (header, plonk) = (4, false);
        else if (vh == V4_PLONK) (header, plonk) = (4, true);
        else if (vh == V6_GROTH16) (header, plonk) = (100, false);
        else if (vh == V6_PLONK) (header, plonk) = (100, true);
        else revert UnsupportedVerifier(target, vh);
        // gnark: Groth16 is 8 words; Plonk is 0x300 bytes plus 0x60 for its one custom gate.
        if (proof.length != header + (plonk ? 0x360 : 0x100)) return false;
        if (bytes4(proof[:4]) != bytes4(vh)) return false;
        if (header == 100) {
            if (uint256(bytes32(proof[4:36])) != 0) return false; // exit code
            if (uint256(bytes32(proof[36:68])) != V6_VK_ROOT) return false;
            if (uint256(bytes32(proof[68:100])) >= R) return false; // nonce, a public input
        }
        if (plonk) return _plonkWellFormed(proof[header:]);
        return true;
    }

    /// @dev The gnark Plonk proof (one custom gate): the seven openings below R, and the eleven
    /// commitments on the curve or (0, 0), the encoding of the point at infinity. Offsets are those of
    /// PlonkVerifier.sol in both versions.
    function _plonkWellFormed(bytes calldata g) private pure returns (bool ok) {
        assembly ("memory-safe") {
            let o := g.offset
            ok := 1
            // L, R, O, S1, S2 at zeta; Z at zeta * omega; QCP at zeta.
            for { let i := 0x180 } lt(i, 0x220) { i := add(i, 0x20) } { ok := and(ok, lt(calldataload(add(o, i)), R)) }
            ok := and(ok, lt(calldataload(add(o, 0x260)), R))
            ok := and(ok, lt(calldataload(add(o, 0x300)), R))
            // L, R, O, H0, H1, H2 (0x00 to 0x140), Z (0x220), the two KZG openings (0x280, 0x2c0), BSB (0x320).
            function onCurve(p) -> b {
                let x := calldataload(p)
                let y := calldataload(add(p, 0x20))
                b := or(
                    and(iszero(x), iszero(y)),
                    and(and(lt(x, Q), lt(y, Q)), eq(mulmod(y, y, Q), addmod(mulmod(mulmod(x, x, Q), x, Q), 3, Q)))
                )
            }
            for { let i := 0 } lt(i, 0x180) { i := add(i, 0x40) } { ok := and(ok, onCurve(add(o, i))) }
            ok := and(ok, onCurve(add(o, 0x220)))
            ok := and(ok, onCurve(add(o, 0x280)))
            ok := and(ok, onCurve(add(o, 0x2c0)))
            ok := and(ok, onCurve(add(o, 0x320)))
        }
    }

    /// @dev Address of the `i`-th precompile the SP1 verifiers call, `i` from 0 to 4: SHA-256 (0x02),
    /// MODEXP (0x05), ECADD (0x06), ECMUL (0x07), ECPAIRING (0x08). Virtual only so that tests can
    /// stand an account without code in for one of them; the deployed adapter is this contract.
    function _precompile(uint256 i) internal view virtual returns (address) {
        return i == 0 ? address(0x02) : address(uint160(0x04 + i));
    }

    /// @dev Reverts with `PrecompileMissing` unless each of the five precompiles fails a call with
    /// 1 gas and no input. SHA-256 costs 60 gas for no input and the others more, so each real
    /// precompile fails, while an account without code succeeds. These are the only calls that do
    /// not forward all of the gas: their success can only make the adapter revert.
    function _requirePrecompiles() private view {
        _probe(_precompile(0));
        _probe(_precompile(1));
        _probe(_precompile(2));
        _probe(_precompile(3));
        _probe(_precompile(4));
    }

    function _probe(address p) private view {
        bool missing;
        assembly ("memory-safe") {
            missing := staticcall(1, p, 0, 0, 0, 0)
        }
        if (missing) revert PrecompileMissing(p);
    }
}
