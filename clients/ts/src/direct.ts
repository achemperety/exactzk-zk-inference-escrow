/**
 * Paying the deployment directly, without a server: the payer holds a published proof and settles
 * against it in one transaction (`SoloSettlement.settle`). The quickstart's published-proof mode.
 */
import { decodeEventLog, type Account, type Address, type Chain, type Hex, type PublicClient, type Transport, type WalletClient } from "viem";
import { ABI, CHAIN_ID, codeHash, reasonOf, tokenDomain, USDC, ZERO, type Deployment } from "./chain.js";
import { random32, requestId, signReceive, termsArg, type Signer, type Terms } from "./terms.js";

export type Result = {
  outcome: "settled" | "not settled";
  reason?: string;
  transaction?: Hex;
  block?: bigint;
  gasUsed?: bigint;
  output?: Hex;
  requestId?: Hex;
};

export type DirectArgs = {
  pub: PublicClient;
  wallet: WalletClient<Transport, Chain, Account>;
  signer: Signer;
  deployment: Deployment;
  verifierId: Hex;
  inputCommitment: Hex;
  output: Hex;
  proof: Hex;
  payTo: Address;
  amount: bigint;
  proveWindowSeconds?: number;
};

/** What a presenter passes with a proof (ERC-8535): the registered entry, live copies of its code, and the gas. */
export type Presentation = {
  entry: {
    lanes: number; outputSize: number; minVerifyGas: number;
    adapterCodeHash: Hex; targetCodeHash: Hex; vkHash: Hex; emptyLane: Hex;
  };
  adapter: Address;
  target: Address;
  verifyGas: bigint;
};

/** The registered entry of `verifierId`, with the copies of its code this deployment made and the entry's floor as
 * the gas, after checking that each copy runs the code the entry names. The entry holds code hashes only, so the
 * copies come from the deployment record: its adapter, and whichever of its verifiers has the entry's code. */
export async function presentation(pub: PublicClient, d: Deployment, verifierId: Hex): Promise<Presentation> {
  const registry = d.contracts.VerifierRegistry;
  if (!(await pub.readContract({ address: registry, abi: ABI.registry, functionName: "exists", args: [verifierId] }))) {
    throw new Error(`verifier ${verifierId} is not registered`);
  }
  const entry = await pub.readContract({ address: registry, abi: ABI.registry, functionName: "entry", args: [verifierId] });
  const adapter = d.contracts.Halo2EzklAdapterV4;
  if (!adapter) throw new Error("this deployment record names no copy of the adapter (Halo2EzklAdapterV4)");
  if ((await codeHash(pub, adapter)) !== entry.adapterCodeHash) throw new Error("the adapter's code is not the registered code");
  let target: Address = ZERO;
  if (BigInt(entry.targetCodeHash) !== 0n) {
    const copies = [d.contracts.soloVerifier, d.contracts.k8Verifier];
    const hashes = await Promise.all(copies.map(a => codeHash(pub, a).catch(() => undefined)));
    const i = hashes.findIndex(h => h === entry.targetCodeHash);
    if (i < 0) throw new Error("no verifier of this deployment runs the registered code");
    target = copies[i];
  }
  return { entry, adapter, target, verifyGas: BigInt(entry.minVerifyGas) };
}

export async function settleWithProof(a: DirectArgs): Promise<Result> {
  const settlement = a.deployment.contracts.SoloSettlement;
  const shown = await presentation(a.pub, a.deployment, a.verifierId);
  const now = Math.floor(Date.now() / 1000);
  const terms: Terms = {
    payer: a.signer.address,
    payTo: a.payTo,
    asset: USDC,
    amount: a.amount.toString(),
    verifierId: a.verifierId,
    inputCommitment: a.inputCommitment,
    proveBy: now + (a.proveWindowSeconds ?? 600),
    salt: random32(),
  };
  const id = requestId(CHAIN_ID, settlement, "authorization", terms);
  const onChain = await a.pub.readContract({ address: settlement, abi: ABI.settlement, functionName: "paymentRequestId", args: [termsArg(terms)] });
  if (onChain !== id) throw new Error("the settlement contract computes another request id for these terms");
  const validBefore = String(terms.proveBy);
  const sig = await signReceive(a.signer, await tokenDomain(a.pub, USDC), {
    from: terms.payer, to: settlement, value: terms.amount, validAfter: "0", validBefore, nonce: id,
  });

  const args = [termsArg(terms), shown.entry, shown.adapter, shown.target, shown.verifyGas, BigInt(validBefore), sig, a.output, a.proof] as const;
  try {
    const { request } = await a.pub.simulateContract({ account: a.wallet.account, address: settlement, abi: ABI.settlement, functionName: "settle", args });
    const hash = await a.wallet.writeContract(request);
    const r = await a.pub.waitForTransactionReceipt({ hash });
    if (r.status !== "success") return { outcome: "not settled", reason: "invalid_proof_gated_evm_transaction_reverted", transaction: hash, requestId: id };
    for (const log of r.logs) {
      if (log.address.toLowerCase() !== settlement.toLowerCase()) continue;
      const ev = decodeEventLog({ abi: ABI.settlement, data: log.data, topics: log.topics });
      if (ev.eventName === "Settled" && ev.args.requestId === id) {
        return { outcome: "settled", transaction: hash, block: r.blockNumber, gasUsed: r.gasUsed, output: ev.args.output, requestId: id };
      }
    }
    return { outcome: "not settled", reason: "no Settled event for this request", transaction: hash, requestId: id };
  } catch (err) {
    const reason = reasonOf(err);
    if (!reason) throw err;
    return { outcome: "not settled", reason, requestId: id };
  }
}
