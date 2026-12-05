/**
 * The auth-capture policy route, paid directly: x402's escrow holds the payment through
 * `PolicyCaptureOperator`, which pays it out only when `ProofCapturePolicy` answers `Authorized`
 * (specs/schemes/proof-gated/auth_capture_policy_evm.md, "The route today").
 *
 * - `holdWithPolicy`: the payer signs x402's ERC-3009 authorization for a payment whose salt binds the
 *   terms (`proofSaltNonce(verifierId, inputCommitment)`), and the hold is placed. Before signing, the
 *   client checks the route (`checkPolicyRoute`), the verifier's entry and the copies of its code, and that the policy
 *   computes the same bound salt.
 * - `captureWithPolicy`: anyone presents the proof. A refusal is the policy's status word mapped to its
 *   `errorReason`, from the simulation; nothing is sent and nothing moves. A capture's output is read
 *   from the transaction's call data and checked against the operator's event.
 * - `reclaimHold`: from the capture deadline on, the payer takes an uncaptured hold back.
 */
import {
  decodeAbiParameters, decodeEventLog, decodeFunctionData, encodeAbiParameters, getAbiItem, keccak256, toFunctionSelector,
  type AbiFunction,
  type Account, type Address, type Chain, type Hex, type PublicClient, type Transport, type WalletClient,
} from "viem";
import { ABI, COLLECTOR, ESCROW, USDC, ZERO, reasonOf, tokenDomain, type Deployment } from "./chain.js";
import { presentation, type Presentation } from "./direct.js";
import { boundSalt, proofSaltNonce, signReceive, type Signer } from "./terms.js";

type Wallet = WalletClient<Transport, Chain, Account>;

/** x402's `PaymentInfo`, as the escrow's ABI takes it. */
export type PaymentInfo = {
  operator: Address; payer: Address; receiver: Address; token: Address; maxAmount: bigint;
  preApprovalExpiry: number; authorizationExpiry: number; refundExpiry: number;
  minFeeBps: number; maxFeeBps: number; feeReceiver: Address; salt: bigint;
};


/** `ICapturePolicyStatus`'s ERC-165 id: `captureStatus.selector ^ chargeStatus.selector`. */
export const CAPTURE_POLICY_STATUS_ID: Hex = (() => {
  const sel = (name: "captureStatus" | "chargeStatus") => Number(toFunctionSelector(getAbiItem({ abi: ABI.policy, name }) as AbiFunction));
  return `0x${((sel("captureStatus") ^ sel("chargeStatus")) >>> 0).toString(16).padStart(8, "0")}`;
})();

const PROOF_DATA = [{
  type: "tuple",
  components: [
    { name: "receiverAuthorizer", type: "address" },
    { name: "policy", type: "address" },
    { name: "verifierId", type: "bytes32" },
    { name: "inputCommitment", type: "bytes32" },
    {
      name: "entry", type: "tuple",
      components: [
        { name: "lanes", type: "uint32" }, { name: "outputSize", type: "uint32" }, { name: "minVerifyGas", type: "uint32" },
        { name: "adapterCodeHash", type: "bytes32" }, { name: "targetCodeHash", type: "bytes32" },
        { name: "vkHash", type: "bytes32" }, { name: "emptyLane", type: "bytes32" },
      ],
    },
    { name: "adapter", type: "address" },
    { name: "target", type: "address" },
    { name: "verifyGas", type: "uint256" },
    { name: "output", type: "bytes" },
    { name: "proof", type: "bytes" },
  ],
}] as const;

/** `ProofCapturePolicy.ProofData` without `policy`: the terms, the entry with the copies of its code and the gas
 * (a `Presentation`), and the proof. */
export type ProofData = Presentation & {
  receiverAuthorizer: Address;
  verifierId: Hex;
  inputCommitment: Hex;
  output: Hex;
  proof: Hex;
};

/** `abi.encode(ProofCapturePolicy.ProofData)` for the `"custom"` route: `policy` is zero. */
export function policyData(d: ProofData): Hex {
  const { receiverAuthorizer, verifierId, inputCommitment, entry, adapter, target, verifyGas, output, proof } = d;
  return encodeAbiParameters(PROOF_DATA, [
    { receiverAuthorizer, policy: ZERO, verifierId, inputCommitment, entry, adapter, target, verifyGas, output, proof },
  ]);
}

export function decodePolicyData(data: Hex) {
  return decodeAbiParameters(PROOF_DATA, data)[0];
}

/** The route's two contracts from the deployment record, after checking that they are wired to each other,
 * to x402's escrow and to this deployment's registry, and that the policy advertises `ICapturePolicyStatus`. */
export async function checkPolicyRoute(pub: PublicClient, d: Deployment): Promise<{ operator: Address; policy: Address }> {
  const operator = d.contracts.PolicyCaptureOperator;
  const policy = d.contracts.ProofCapturePolicy;
  if (!operator || !policy) throw new Error("this deployment record has no policy route (PolicyCaptureOperator, ProofCapturePolicy)");
  const same = (a: string, b: string) => a.toLowerCase() === b.toLowerCase();
  const [escrow, fixed, registry, advertises] = await Promise.all([
    pub.readContract({ address: operator, abi: ABI.policyOperator, functionName: "escrow" }),
    pub.readContract({ address: operator, abi: ABI.policyOperator, functionName: "policy" }),
    pub.readContract({ address: policy, abi: ABI.policy, functionName: "registry" }),
    pub.readContract({ address: policy, abi: ABI.policy, functionName: "supportsInterface", args: [CAPTURE_POLICY_STATUS_ID] }),
  ]);
  if (!same(escrow, ESCROW)) throw new Error(`the operator's escrow ${escrow} is not x402's`);
  if (!same(fixed, policy)) throw new Error(`the operator is fixed to policy ${fixed}, not ${policy}`);
  if (!same(registry, d.contracts.VerifierRegistry)) throw new Error(`the policy reads registry ${registry}, not this deployment's`);
  if (!advertises) throw new Error("the policy does not advertise ICapturePolicyStatus");
  return { operator, policy };
}

export type HoldArgs = {
  pub: PublicClient;
  /** Sends `authorize`; anyone may. */
  wallet: Wallet;
  /** The payer. */
  signer: Signer;
  deployment: Deployment;
  verifierId: Hex;
  inputCommitment: Hex;
  receiver: Address;
  /** The server's address (`extra.receiverAuthorizer`); it signs nothing on this route. */
  receiverAuthorizer: Address;
  amount: bigint;
  /** From now to the capture deadline; the payer reclaims from then on. Default an hour. */
  captureWindowSeconds?: number;
};

export type Hold = {
  outcome: "held" | "not held";
  reason?: string;
  transaction?: Hex;
  gasUsed?: bigint;
  paymentInfo: PaymentInfo;
  paymentInfoHash: Hex;
  /** The entry, the copies and the gas a capture presents. */
  presented: Presentation;
};

/** Sign and place a hold that only a valid proof for these terms can capture. */
export async function holdWithPolicy(a: HoldArgs): Promise<Hold> {
  if (BigInt(a.receiverAuthorizer) === 0n) throw new Error("the receiver authorizer must not be zero");
  const { operator, policy } = await checkPolicyRoute(a.pub, a.deployment);
  const presented = await presentation(a.pub, a.deployment, a.verifierId);
  const salt = boundSalt(a.receiverAuthorizer, ZERO, proofSaltNonce(a.verifierId, a.inputCommitment));
  const onChain = await a.pub.readContract({
    address: policy, abi: ABI.policy, functionName: "boundSalt", args: [a.receiverAuthorizer, ZERO, a.verifierId, a.inputCommitment],
  });
  if (onChain !== BigInt(salt)) throw new Error("the policy computes another bound salt for these terms");

  const now = Number((await a.pub.getBlock()).timestamp);
  const deadline = now + (a.captureWindowSeconds ?? 3600);
  const paymentInfo: PaymentInfo = {
    operator, payer: a.signer.address, receiver: a.receiver, token: USDC, maxAmount: a.amount,
    preApprovalExpiry: Math.min(now + 600, deadline), authorizationExpiry: deadline, refundExpiry: deadline,
    minFeeBps: 0, maxFeeBps: 0, feeReceiver: ZERO, salt: BigInt(salt),
  };
  const [nonce, paymentInfoHash] = await Promise.all([
    a.pub.readContract({ address: ESCROW, abi: ABI.escrow, functionName: "getHash", args: [{ ...paymentInfo, payer: ZERO }] }),
    a.pub.readContract({ address: ESCROW, abi: ABI.escrow, functionName: "getHash", args: [paymentInfo] }),
  ]);
  const signature = await signReceive(a.signer, await tokenDomain(a.pub, USDC), {
    from: a.signer.address, to: COLLECTOR, value: a.amount.toString(), validAfter: "0",
    validBefore: String(paymentInfo.preApprovalExpiry), nonce,
  });
  const held = { paymentInfo, paymentInfoHash, presented };
  try {
    const { request } = await a.pub.simulateContract({
      account: a.wallet.account, address: operator, abi: ABI.policyOperator, functionName: "authorize",
      args: [paymentInfo, a.amount, COLLECTOR, signature],
    });
    const hash = await a.wallet.writeContract(request);
    const r = await a.pub.waitForTransactionReceipt({ hash });
    if (r.status !== "success") return { outcome: "not held", reason: "the authorize transaction reverted", transaction: hash, ...held };
    return { outcome: "held", transaction: hash, gasUsed: r.gasUsed, ...held };
  } catch (err) {
    const reason = reasonOf(err);
    if (!reason) throw err;
    return { outcome: "not held", reason, ...held };
  }
}

/** What the escrow still holds for a payment, and what it has paid out. */
export async function heldOf(pub: PublicClient, paymentInfo: PaymentInfo) {
  const hash = await pub.readContract({ address: ESCROW, abi: ABI.escrow, functionName: "getHash", args: [paymentInfo] });
  const [collected, capturable, refundable] = await pub.readContract({
    address: ESCROW, abi: ABI.escrow, functionName: "paymentState", args: [hash],
  });
  return { collected, capturable, refundable };
}

export type CaptureArgs = {
  pub: PublicClient;
  /** Sends the capture; anyone may. */
  wallet: Wallet;
  deployment: Deployment;
  paymentInfo: PaymentInfo;
  /** `policyData(...)`. */
  data: Hex;
};

export type Capture = {
  outcome: "captured" | "not captured";
  /** The `errorReason`: for a refusal, the policy's word through the profile's table. */
  reason?: string;
  transaction?: Hex;
  gasUsed?: bigint;
  amount?: bigint;
  /** The output, from the capture's call data, whose hash the operator's event carries. */
  output?: Hex;
};

/** Capture the whole hold for the receiver with a proof. A refusal moves nothing and leaves the hold capturable. */
export async function captureWithPolicy(a: CaptureArgs): Promise<Capture> {
  const operator = a.paymentInfo.operator;
  if (!a.deployment.contracts.PolicyCaptureOperator || operator.toLowerCase() !== a.deployment.contracts.PolicyCaptureOperator.toLowerCase()) {
    throw new Error("the payment's operator is not this deployment's PolicyCaptureOperator");
  }
  try {
    const { request } = await a.pub.simulateContract({
      account: a.wallet.account, address: operator, abi: ABI.policyOperator, functionName: "captureWithPolicy",
      args: [a.paymentInfo, a.data],
    });
    const hash = await a.wallet.writeContract(request);
    const r = await a.pub.waitForTransactionReceipt({ hash });
    if (r.status !== "success") return { outcome: "not captured", reason: "the capture transaction reverted", transaction: hash };
    const paymentInfoHash = await a.pub.readContract({ address: ESCROW, abi: ABI.escrow, functionName: "getHash", args: [a.paymentInfo] });
    const tx = await a.pub.getTransaction({ hash });
    const call = decodeFunctionData({ abi: ABI.policyOperator, data: tx.input });
    if (call.functionName !== "captureWithPolicy") return { outcome: "not captured", reason: "the transaction is not a capture", transaction: hash };
    const sent = call.args[1] as Hex;
    for (const log of r.logs) {
      if (log.address.toLowerCase() !== operator.toLowerCase()) continue;
      try {
        const ev = decodeEventLog({ abi: ABI.policyOperator, data: log.data, topics: log.topics });
        if (ev.eventName !== "CapturedWithPolicy" || ev.args.paymentInfoHash !== paymentInfoHash) continue;
        if (ev.args.policyDataHash !== keccak256(sent)) return { outcome: "not captured", reason: "the event does not carry this call's data", transaction: hash };
        return { outcome: "captured", transaction: hash, gasUsed: r.gasUsed, amount: ev.args.amount, output: decodePolicyData(sent).output };
      } catch {
        // another event of the same contract
      }
    }
    return { outcome: "not captured", reason: "no CapturedWithPolicy event for this payment", transaction: hash };
  } catch (err) {
    const reason = reasonOf(err);
    if (!reason) throw err;
    return { outcome: "not captured", reason };
  }
}

export type Reclaim = { outcome: "reclaimed" | "not reclaimed"; reason?: string; transaction?: Hex; amount?: bigint };

/** From the capture deadline on, the payer (`wallet`) takes the uncaptured hold back from the escrow. */
export async function reclaimHold(pub: PublicClient, wallet: Wallet, paymentInfo: PaymentInfo): Promise<Reclaim> {
  try {
    const { request } = await pub.simulateContract({
      account: wallet.account, address: ESCROW, abi: ABI.escrow, functionName: "reclaim", args: [paymentInfo],
    });
    const hash = await wallet.writeContract(request);
    const r = await pub.waitForTransactionReceipt({ hash });
    if (r.status !== "success") return { outcome: "not reclaimed", reason: "the reclaim transaction reverted", transaction: hash };
    for (const log of r.logs) {
      if (log.address.toLowerCase() !== ESCROW.toLowerCase()) continue;
      try {
        const ev = decodeEventLog({ abi: ABI.escrow, data: log.data, topics: log.topics });
        if (ev.eventName === "PaymentReclaimed") return { outcome: "reclaimed", transaction: hash, amount: ev.args.amount };
      } catch {
        // another event of the escrow
      }
    }
    return { outcome: "not reclaimed", reason: "no PaymentReclaimed event", transaction: hash };
  } catch (err) {
    const reason = reasonOf(err);
    if (!reason) throw err;
    return { outcome: "not reclaimed", reason };
  }
}
