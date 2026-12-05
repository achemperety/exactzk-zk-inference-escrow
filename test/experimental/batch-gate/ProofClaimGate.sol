// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {SignatureChecker} from "@openzeppelin/contracts/utils/cryptography/SignatureChecker.sol";
import {x402BatchSettlement} from "../../external/x402/src/x402BatchSettlement.sol";
import {IVerifierRegistry, VerifierEntry} from "../../../src/IVerifierRegistry.sol";
import {ProofCheck, ProofStatus} from "../../../src/ProofCheck.sol";

/// @title ProofClaimGate (PROTOTYPE, not for deployment)
/// @notice A claim condition for x402's `batch-settlement` channels: a voucher's value is claimed only
/// for requests whose input commitments the payer signed and a valid proof covers, and it is paid to
/// the payee the payer committed for that request. The gate is the channel's `receiverAuthorizer` and
/// its `receiver`; the voucher format is unchanged.
///
/// - The payer signs once per batch an EIP-712 `CommitmentRoot` in this gate's domain: the channel, the
///   verifier, the root of a Merkle tree over the batch's ordered requests, each an input commitment
///   with its payee, the count, the price per proven request and the amount already claimed before
///   the batch.
/// - A claim presents one signed leaf, `Leaf{inputCommitment, payee}`, as the payer signed it, with its
///   position and an inclusion path, and a proof for the commitment. The gate checks the root
///   signature, the inclusion of that leaf at that position, and the proof against that very
///   commitment, then claims exactly one `unitPrice` more on the payer's voucher, never past
///   `baseClaimed + proven * unitPrice`, and pays that unit to `leaf.payee` in the same call. The claim
///   has no payout argument: the payee is read only from the signed leaf. Who calls is not checked:
///   presenting a proof is permissionless, and a presenter cannot name the payout.
///
/// The gate must also be the channel's `receiver`: `x402BatchSettlement.claim` admits the receiver as
/// well as the receiver authorizer, so a receiver other than the gate could claim without a proof. The
/// gate therefore receives the settled unit and passes it on. It implements no ERC-1271, so
/// `claimWithSignature` and `refundWithSignature` cannot be authorized for its channels; the payer
/// leaves through the timed withdrawal.
///
/// Tree: leaf `i` is `keccak256(abi.encode(LEAF_TAG, i, leaf_i))`, that is, of the tag, the position,
/// the input commitment and the payee, each in one 32-byte word; leaves past `count`
/// are zero up to the next power of two; a node is `keccak256(left ‖ right)`; the path goes from the
/// leaf up, and bit `j` of the position says whether the node at height `j` is a right child.
contract ProofClaimGate is EIP712 {
    using SafeERC20 for IERC20;

    bytes32 public constant COMMITMENT_ROOT_TYPEHASH = keccak256(
        "CommitmentRoot(bytes32 channelId,bytes32 verifierId,bytes32 root,uint32 count,uint128 unitPrice,uint128 baseClaimed)"
    );
    bytes32 public constant LEAF_TAG = keccak256("x402.proof-claim-gate.leaf.v1");

    x402BatchSettlement public immutable settlement;
    IVerifierRegistry public immutable registry;

    /// @notice What the payer signs once per batch, apart from the channel id the gate computes.
    struct RootTerms {
        bytes32 verifierId;
        bytes32 root;
        uint32 count;
        uint128 unitPrice;
        uint128 baseClaimed;
    }

    /// @notice One request of a batch, exactly as the payer signed it under the root.
    struct Leaf {
        bytes32 inputCommitment;
        address payee;
    }

    /// @notice Where a leaf sits in the batch, and the path from it to the root.
    struct Inclusion {
        uint32 position;
        bytes32[] path;
    }

    mapping(bytes32 rootDigest => mapping(uint256 position => bool)) public proven;
    mapping(bytes32 rootDigest => uint32) public provenCount;

    event ClaimProven(
        bytes32 indexed channelId,
        bytes32 indexed rootDigest,
        uint32 position,
        bytes32 commitment,
        address indexed payee,
        bytes output
    );

    error NotThisGate();
    error RootSignatureInvalid();
    error PositionOutOfRange(uint32 position, uint32 count);
    error InclusionInvalid();
    error AlreadyProven(uint32 position);
    error ProofInvalid();
    error VerifierUnavailable(bytes32 verifierId);
    error ClaimExceedsProven(uint128 totalClaimed, uint256 ceiling);
    error ClaimNotOneUnit(uint128 totalClaimed, uint256 expected);

    constructor(x402BatchSettlement settlement_, IVerifierRegistry registry_) EIP712("x402 proof claim gate", "0") {
        settlement = settlement_;
        registry = registry_;
    }

    /// @notice Claim one unit of a voucher for one more proven request of a signed batch, and pay it to
    /// the payee of that request's signed leaf. Anyone may call this; nothing in the call names a payout.
    /// `adapter`, `target` and `verifyGas` come from the presenter, beside the proof; the payer's root
    /// does not cover them.
    function claimWithProof(
        x402BatchSettlement.VoucherClaim calldata vc,
        RootTerms calldata r,
        bytes calldata rootSignature,
        Leaf calldata leaf,
        Inclusion calldata inc,
        VerifierEntry calldata e,
        address adapter,
        address target,
        uint256 verifyGas,
        bytes calldata output,
        bytes calldata proof
    ) external {
        x402BatchSettlement.ChannelConfig calldata c = vc.voucher.channel;
        if (c.receiverAuthorizer != address(this) || c.receiver != address(this)) revert NotThisGate();
        bytes32 channelId = settlement.getChannelId(c);
        bytes32 rootDigest = rootDigestOf(channelId, r);
        address signer = c.payerAuthorizer != address(0) ? c.payerAuthorizer : c.payer;
        if (!SignatureChecker.isValidSignatureNow(signer, rootDigest, rootSignature)) revert RootSignatureInvalid();

        if (inc.position >= r.count) revert PositionOutOfRange(inc.position, r.count);
        if (!includes(r.root, r.count, leaf, inc)) revert InclusionInvalid();
        if (proven[rootDigest][inc.position]) revert AlreadyProven(inc.position);

        ProofStatus s = ProofCheck.checkOne(
            registry, r.verifierId, e, adapter, target, verifyGas, leaf.inputCommitment, output, proof
        );
        if (s == ProofStatus.Unverifiable) revert VerifierUnavailable(r.verifierId);
        if (s != ProofStatus.Valid) revert ProofInvalid();

        proven[rootDigest][inc.position] = true;
        uint32 n = ++provenCount[rootDigest];
        uint256 ceiling = uint256(r.baseClaimed) + uint256(n) * r.unitPrice;
        if (vc.totalClaimed > ceiling) revert ClaimExceedsProven(vc.totalClaimed, ceiling);
        // Exactly one unit per proof: a claim that moved less would leave value for a later request's
        // payee to collect, and one that moved more would take it from an earlier one.
        (, uint128 before) = settlement.channels(channelId);
        uint256 expected = uint256(before) + r.unitPrice;
        if (vc.totalClaimed != expected) revert ClaimNotOneUnit(vc.totalClaimed, expected);

        x402BatchSettlement.VoucherClaim[] memory claims = new x402BatchSettlement.VoucherClaim[](1);
        claims[0] = vc;
        settlement.claim(claims);
        settlement.settle(address(this), c.token);
        IERC20(c.token).safeTransfer(leaf.payee, r.unitPrice);
        emit ClaimProven(channelId, rootDigest, inc.position, leaf.inputCommitment, leaf.payee, output);
    }

    // ── Views ───────────────────────────────────────────────────────────────────────────────────

    function rootDigestOf(bytes32 channelId, RootTerms calldata r) public view returns (bytes32) {
        return _hashTypedDataV4(
            keccak256(
                abi.encode(
                    COMMITMENT_ROOT_TYPEHASH, channelId, r.verifierId, r.root, r.count, r.unitPrice, r.baseClaimed
                )
            )
        );
    }

    function leafHash(uint32 position, Leaf calldata leaf) public pure returns (bytes32) {
        return keccak256(abi.encode(LEAF_TAG, position, leaf));
    }

    /// @notice Whether `leaf`, at `inc.position` with `inc.path`, opens `root`, for a tree over `count` leaves.
    function includes(bytes32 root, uint32 count, Leaf calldata leaf, Inclusion calldata inc)
        public
        pure
        returns (bool)
    {
        uint256 depth;
        while ((uint256(1) << depth) < count) depth++;
        if (inc.path.length != depth) return false;
        bytes32 node = leafHash(inc.position, leaf);
        uint256 index = inc.position;
        for (uint256 i = 0; i < depth; i++) {
            bytes32 sibling = inc.path[i];
            node = index & 1 == 0
                ? keccak256(abi.encodePacked(node, sibling))
                : keccak256(abi.encodePacked(sibling, node));
            index >>= 1;
        }
        return node == root;
    }
}
