/**
 * The deployment on Base Sepolia (deployments/base-sepolia-v3.2.json; v3.1 and v3.0 in base-sepolia-v3.1.json and base-sepolia.json), the
 * parts of its ABIs the client uses, and how a contract error becomes an x402 `errorReason` (docs/spec-notes.md, rule 2).
 */
import { readFileSync } from "node:fs";
import { join } from "node:path";
import {
  BaseError, ContractFunctionRevertedError, defineChain, keccak256, parseAbi, stringToHex,
  type Address, type Hex, type PublicClient,
} from "viem";

export const CHAIN_ID = 84532;
/** Base Sepolia, without viem's OP-stack formatters, so clients have the plain client types. */
export const baseSepolia = defineChain({
  id: CHAIN_ID,
  name: "Base Sepolia",
  nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 },
  rpcUrls: { default: { http: ["https://sepolia.base.org"] } },
  blockExplorers: { default: { name: "Basescan", url: "https://sepolia.basescan.org" } },
  testnet: true,
});
export const NETWORK = "eip155:84532" as const;
export const USDC: Address = "0x036CbD53842c5426634e7929541eC2318f3dCF7e";
export const ESCROW: Address = "0xf96815976523E00e65Be8f34cA5e64b4f41EB19c";
export const COLLECTOR: Address = "0x8612dfdc421f80336cd14E8EF9cb1E765dB5ab88";
export const ZERO: Address = "0x0000000000000000000000000000000000000000";

export type Deployment = {
  chainId: number;
  commit: string;
  contracts: Record<
    "VerifierRegistry" | "soloVerifier" | "k8Verifier" | "SoloSettlement" | "ChannelSettlement" | "ProofEvaluator8183" |
      "AuthCaptureProofOperator",
    Address
  > &
    // v3.2 has Halo2EzklAdapterV4, the copy of the entries' adapter this client presents. v3.0 and v3.1 (Halo2EzklAdapter,
    // Halo2EzklAdapterV2) registered entries of another shape, which this client no longer reads.
    // The auth-capture policy route (ProofCapturePolicy, PolicyCaptureOperator) is not deployed on Base Sepolia;
    // a record that has it names both (src/policy.ts).
    Partial<
      Record<"Halo2EzklAdapterV4" | "ProofValidator8004" | "ProofCapturePolicy" | "PolicyCaptureOperator", Address>
    >;
  verifierIds: { solo: Hex; k8: Hex };
};

/** `deployments/<name>.json` of this repository; by default the current one, v3.2. The v3.1 and v3.0 records
 * (`base-sepolia-v3.1.json`, `base-sepolia.json`) hold entries of another shape. */
export function loadDeployment(repoRoot: string, name = "base-sepolia-v3.2"): Deployment {
  return JSON.parse(readFileSync(join(repoRoot, "deployments", `${name}.json`), "utf8"));
}

/** ERC-8535's `VerifierEntry`: code hashes only. The presenter names live copies of the code and the gas, at least
 * `minVerifyGas`, beside it. */
export const ENTRY =
  "(uint32 lanes, uint32 outputSize, uint32 minVerifyGas, bytes32 adapterCodeHash, bytes32 targetCodeHash, bytes32 vkHash, bytes32 emptyLane)";
const GAS_ERRORS = [
  "error GasBelowMinimum(uint256 minVerifyGas, uint256 verifyGas)",
  "error InsufficientGasForVerifier(uint256 verifyGas, uint256 available)",
] as const;
const PAYMENT_INFO =
  "struct PaymentInfo { address operator; address payer; address receiver; address token; uint120 maxAmount; uint48 preApprovalExpiry; uint48 authorizationExpiry; uint48 refundExpiry; uint16 minFeeBps; uint16 maxFeeBps; address feeReceiver; uint256 salt; }";
const ESCROW_ERRORS = [
  "error InvalidSender(address sender, address expected)",
  "error ZeroAmount()",
  "error ExceedsMaxAmount(uint256 amount, uint256 maxAmount)",
  "error AfterPreApprovalExpiry(uint48 timestamp, uint48 expiry)",
  "error PaymentAlreadyCollected(bytes32 paymentInfoHash)",
  "error AfterAuthorizationExpiry(uint48 timestamp, uint48 expiry)",
  "error InsufficientAuthorization(bytes32 paymentInfoHash, uint256 authorizedAmount, uint256 requestedAmount)",
  "error ZeroAuthorization(bytes32 paymentInfoHash)",
  "error BeforeAuthorizationExpiry(uint48 timestamp, uint48 expiry)",
] as const;
const TERMS = "(address payer, address payTo, address asset, uint256 amount, bytes32 verifierId, bytes32 inputCommitment, uint64 proveBy, bytes32 salt)";

export const ABI = {
  registry: parseAbi([
    `function entry(bytes32 verifierId) view returns (${ENTRY})`,
    "function exists(bytes32 verifierId) view returns (bool)",
    "function entryHash(bytes32 verifierId) view returns (bytes32)",
  ]),
  settlement: parseAbi([
    `function settle(${TERMS} t, ${ENTRY} e, address adapter, address target, uint256 verifyGas, uint256 validBefore, bytes paymentSig, bytes output, bytes proof)`,
    `function open(${TERMS} t, uint256 validBefore, bytes paymentSig) returns (bytes32)`,
    `function release(${TERMS} t, ${ENTRY} e, address adapter, address target, uint256 verifyGas, bytes output, bytes proof)`,
    `function paymentRequestId(${TERMS} t) view returns (bytes32)`,
    "event Settled(bytes32 indexed requestId, bytes32 indexed verifierId, address indexed payTo, bytes output)",
    "error ProofInvalid()",
    "error VerifierUnavailable(bytes32 verifierId)",
    "error Expired()",
    "error NotExpired()",
    "error AlreadyOpened(bytes32 requestId)",
    "error NotOpen(bytes32 requestId)",
    "error TransferFailed()",
    "error TermsMismatch()",
    ...GAS_ERRORS,
  ]),
  token: parseAbi([
    "function name() view returns (string)",
    "function version() view returns (string)",
    "function balanceOf(address) view returns (uint256)",
  ]),
  escrow: parseAbi([
    PAYMENT_INFO,
    "function getHash(PaymentInfo paymentInfo) view returns (bytes32)",
    "function paymentState(bytes32 paymentInfoHash) view returns (bool hasCollectedPayment, uint120 capturableAmount, uint120 refundableAmount)",
    "function reclaim(PaymentInfo paymentInfo)",
    "event PaymentReclaimed(bytes32 indexed paymentInfoHash, uint256 amount)",
    ...ESCROW_ERRORS,
  ]),
  /** `PolicyCaptureOperator`: the "custom" operator fixed to one reason-returning policy. */
  policyOperator: parseAbi([
    PAYMENT_INFO,
    "function escrow() view returns (address)",
    "function policy() view returns (address)",
    "function authorize(PaymentInfo paymentInfo, uint256 amount, address tokenCollector, bytes collectorData)",
    "function captureWithPolicy(PaymentInfo paymentInfo, bytes policyData)",
    "function voidByReceiver(PaymentInfo paymentInfo)",
    "event CapturedWithPolicy(bytes32 indexed paymentInfoHash, uint256 amount, bytes32 policyDataHash)",
    "error PolicyRefused(bytes32 status)",
    "error NotReceiver()",
    "error PartialAuthorization(uint256 amount, uint256 maxAmount)",
    "error PolicyRequired()",
    ...GAS_ERRORS,
    ...ESCROW_ERRORS,
  ]),
  /** `ProofCapturePolicy`: the read-only proof policy. */
  policy: parseAbi([
    PAYMENT_INFO,
    "function registry() view returns (address)",
    "function supportsInterface(bytes4 interfaceId) view returns (bool)",
    "function saltNonce(bytes32 verifierId, bytes32 inputCommitment) pure returns (uint256)",
    "function boundSalt(address receiverAuthorizer, address policy, bytes32 verifierId, bytes32 inputCommitment) pure returns (uint256)",
    "function captureStatus(PaymentInfo paymentInfo, uint256 amount, uint256 feeAmount, address feeReceiver, bytes policyData) view returns (bytes32)",
    "function chargeStatus(PaymentInfo paymentInfo, uint256 amount, uint256 feeAmount, address feeReceiver, bytes policyData) view returns (bytes32)",
  ]),
};

/** A status word of the auth-capture policy profile: a short ASCII name, left-aligned in 32 bytes. */
export const statusWord = (name: string): Hex => stringToHex(name, { size: 32 });

/** The profile's status words and their `errorReason` (`auth_capture_policy_evm.md`, "Status words"). `Authorized`
 * has no reason; every other word, zero included, is `policy_denied`. */
export const POLICY_STATUS_REASONS: Record<string, string> = {
  ProofInvalid: "invalid_auth_capture_evm_proof_invalid",
  VerifierUnavailable: "invalid_auth_capture_evm_verifier_unavailable",
  Denied: "invalid_auth_capture_evm_policy_denied",
};

/** The `errorReason` for a `PolicyRefused(status)` word: never `proof_invalid` for a word the table does not name. */
export function statusReason(status: Hex): string {
  for (const [name, reason] of Object.entries(POLICY_STATUS_REASONS)) {
    if (status.toLowerCase() === statusWord(name).toLowerCase()) return reason;
  }
  return "invalid_auth_capture_evm_policy_denied";
}

/** The agreed `errorReason` for each contract error; the first two are the distinct pair of rule 2, named
 * as the specification names them (`auth_capture_policy_evm.md`, "Status words"). */
export const ERROR_REASONS: Record<string, string> = {
  ProofInvalid: "invalid_auth_capture_evm_proof_invalid",
  VerifierUnavailable: "invalid_auth_capture_evm_verifier_unavailable",
  Expired: "invalid_proof_gated_evm_expired",
  AlreadyOpened: "invalid_proof_gated_evm_payment_already_used",
  NotOpen: "invalid_proof_gated_evm_not_open",
  TermsMismatch: "invalid_proof_gated_evm_terms_mismatch",
  TransferFailed: "invalid_proof_gated_evm_transfer_failed",
  InsufficientGasForVerifier: "invalid_proof_gated_evm_insufficient_gas",
};

/** The `errorReason` for a failed simulation or transaction, or undefined if it is not a revert. */
export function reasonOf(err: unknown): string | undefined {
  if (!(err instanceof BaseError)) return undefined;
  const revert = err.walk(e => e instanceof ContractFunctionRevertedError) as ContractFunctionRevertedError | null;
  if (!revert) return undefined;
  const name = revert.data?.errorName;
  if (name === "PolicyRefused") return statusReason(revert.data!.args![0] as Hex);
  if (name && ERROR_REASONS[name]) return ERROR_REASONS[name];
  return `invalid_proof_gated_evm_reverted${name ? `_${name}` : revert.reason ? `: ${revert.reason}` : ""}`;
}

/** The token's ERC-712 domain, read from the token itself. */
export async function tokenDomain(pub: PublicClient, token: Address) {
  const [name, version] = await Promise.all([
    pub.readContract({ address: token, abi: ABI.token, functionName: "name" }),
    pub.readContract({ address: token, abi: ABI.token, functionName: "version" }),
  ]);
  return { address: token, name, version, chainId: CHAIN_ID };
}

/** keccak256 of the code at `address`: what `EXTCODEHASH` returns. */
export async function codeHash(pub: PublicClient, address: Address): Promise<Hex> {
  const code = await pub.getCode({ address });
  if (!code) throw new Error(`no code at ${address}`);
  return keccak256(code);
}

const R = 21888242871839275222246405745257275088548364400416034343698204186575808495617n;

/** A circuit output (32-byte field elements) as numbers: negative values wrap around the field. */
export function decodeOutput(output: Hex, scale = 13): number[] {
  const words = output.slice(2).match(/.{64}/g) ?? [];
  return words.map(w => {
    const v = BigInt(`0x${w}`);
    return Number(v > R / 2n ? v - R : v) / 2 ** scale;
  });
}
