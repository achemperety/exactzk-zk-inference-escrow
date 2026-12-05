/**
 * The auth-capture policy route end to end, on a local fork of Base Sepolia (clients/e2e/policy-fork.sh):
 * Circle's USDC, x402's canonical escrow and collector, and the v3.2 registry with its solo entry, all as
 * deployed. `ProofCapturePolicy` and `PolicyCaptureOperator` are deployed on the fork only, from `out/`.
 *
 * A hold placed through the client is refused with `ProofInvalid` (a tampered proof), `VerifierUnavailable`
 * (an entry that is not the registered one; the presented verifier's code changed) and `Denied` (data for other terms),
 * each mapped to its errorReason, with nothing moved; then the published proof captures it, and the output is
 * read from the capture's call data. A second hold is left unproven: the payer cannot reclaim it before the
 * capture deadline, nobody can capture it from then on, and the payer reclaims it.
 */
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import {
  createPublicClient, createTestClient, createWalletClient, encodeAbiParameters, http, keccak256, publicActions,
  type Address, type Hex,
} from "viem";
import { privateKeyToAccount } from "viem/accounts";
import {
  ABI, USDC, ZERO, baseSepolia, captureWithPolicy, checkPolicyRoute, heldOf, holdWithPolicy, loadDeployment, policyData,
  reclaimHold, statusWord, type Deployment, type PaymentInfo,
} from "../src/index.js";

const ROOT = join(dirname(fileURLToPath(import.meta.url)), "..", "..", "..");
const RPC = process.env.RPC_URL ?? "http://127.0.0.1:8546";
const STATE = join(ROOT, "x402", ".state", "policy-fork");
// The local node's published default accounts: public test keys, worthless on any real network.
const KEYS: Hex[] = [
  "0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80",
  "0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d",
  "0x5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a",
];
const [anyone, payer, receiver] = KEYS.map(k => privateKeyToAccount(k));
const SERVER: Address = "0x90F79bf6EB2c4f870365E785982E1f101E93b906"; // default account 3: the server's receiver authorizer
const AMOUNT = 1_000_000n;

const pub = createPublicClient({ chain: baseSepolia, transport: http(RPC) });
const node = createTestClient({ chain: baseSepolia, mode: "anvil", transport: http(RPC) }).extend(publicActions);
const wallet = (a: typeof anyone) => createWalletClient({ account: a, chain: baseSepolia, transport: http(RPC) });
const balance = (a: Address) => pub.readContract({ address: USDC, abi: ABI.token, functionName: "balanceOf", args: [a] });
let failed = 0;
function expect(ok: boolean, what: string) {
  console.log(`  ${ok ? "ok  " : "FAIL"} ${what}`);
  if (!ok) failed++;
}

/** Circle's FiatToken keeps balances in the mapping at slot 9. */
async function fundUsdc(who: Address, amount: bigint) {
  const slot = keccak256(encodeAbiParameters([{ type: "address" }, { type: "uint256" }], [who, 9n]));
  await node.setStorageAt({ address: USDC, index: slot, value: encodeAbiParameters([{ type: "uint256" }], [amount]) });
  if ((await balance(who)) !== amount) throw new Error("USDC balance slot is not 9 on this fork");
}

async function deploy(name: string, args: Hex): Promise<Address> {
  const art = JSON.parse(readFileSync(join(ROOT, "out", `${name}.sol`, `${name}.json`), "utf8"));
  const hash = await wallet(anyone).sendTransaction({ data: `${art.bytecode.object}${args.slice(2)}` as Hex });
  const r = await pub.waitForTransactionReceipt({ hash });
  if (!r.contractAddress) throw new Error(`${name} not deployed`);
  return r.contractAddress;
}

async function main() {
  const block = await pub.getBlockNumber();
  const base = loadDeployment(ROOT);
  const published = JSON.parse(readFileSync(join(ROOT, "clients", "ts", "published", "solo-proof.json"), "utf8"));
  console.log(`fork of Base Sepolia at block ${block}; v3.2 registry ${base.contracts.VerifierRegistry}`);

  const policy = await deploy("ProofCapturePolicy", encodeAbiParameters([{ type: "address" }], [base.contracts.VerifierRegistry]));
  const operator = await deploy("PolicyCaptureOperator", encodeAbiParameters([{ type: "address" }, { type: "address" }], ["0xf96815976523E00e65Be8f34cA5e64b4f41EB19c", policy]));
  const d: Deployment = { ...base, commit: "local fork", contracts: { ...base.contracts, ProofCapturePolicy: policy, PolicyCaptureOperator: operator } };
  mkdirSync(STATE, { recursive: true });
  writeFileSync(join(STATE, "deployment.json"), JSON.stringify(d, null, 2) + "\n");
  console.log(`policy ${policy}, operator ${operator}`);

  console.log("the route");
  const route = await checkPolicyRoute(pub, d).then(() => "ok", e => (e as Error).message);
  expect(route === "ok", `the client accepts the route (${route})`);
  const other = await deploy("ProofCapturePolicy", encodeAbiParameters([{ type: "address" }], [base.contracts.VerifierRegistry]));
  const wrong = await checkPolicyRoute(pub, { ...d, contracts: { ...d.contracts, ProofCapturePolicy: other } }).then(() => "accepted", e => (e as Error).message);
  expect(/fixed to policy/.test(wrong), `the client refuses a record whose policy is not the operator's (${wrong})`);

  // A policy that answers like this one but does not advertise ICapturePolicyStatus: its code with the
  // interface id in `supportsInterface` (a left-aligned PUSH32) changed by one bit, behind an operator fixed to it.
  const mute = await deploy("ProofCapturePolicy", encodeAbiParameters([{ type: "address" }], [base.contracts.VerifierRegistry]));
  const runtime = (await pub.getCode({ address: mute }))!;
  if (runtime.split("7fb5cf29ec").length !== 2) throw new Error("the interface id is not pushed exactly once");
  await node.setCode({ address: mute, bytecode: runtime.replace("7fb5cf29ec", "7fb5cf29ed") as Hex });
  const muteOperator = await deploy("PolicyCaptureOperator", encodeAbiParameters([{ type: "address" }, { type: "address" }], ["0xf96815976523E00e65Be8f34cA5e64b4f41EB19c", mute]));
  const silent = await checkPolicyRoute(pub, { ...d, contracts: { ...d.contracts, ProofCapturePolicy: mute, PolicyCaptureOperator: muteOperator } })
    .then(() => "accepted", e => (e as Error).message);
  expect(/does not advertise/.test(silent), `the client refuses a policy that does not advertise ICapturePolicyStatus (${silent})`);

  await fundUsdc(payer.address, 10n * AMOUNT);
  // The default accounts may hold testnet USDC on Base Sepolia itself: compare with what they had.
  const [r0, x0] = [await balance(receiver.address), await balance(anyone.address)];
  const terms = { verifierId: d.verifierIds.solo, inputCommitment: published.inputCommitment as Hex };

  console.log("hold A: authorize");
  const tA = Number((await pub.getBlock()).timestamp);
  const a = await holdWithPolicy({
    pub, wallet: wallet(anyone), signer: payer, deployment: d, ...terms, receiver: receiver.address, receiverAuthorizer: SERVER, amount: AMOUNT,
  });
  expect(a.outcome === "held", `held by a third party's transaction (${a.reason ?? `${a.transaction}, ${a.gasUsed} gas`})`);
  const heldA = await heldOf(pub, a.paymentInfo);
  expect(heldA.capturable === AMOUNT && heldA.refundable === 0n, "the escrow holds 1 USDC, capturable");
  expect(a.paymentInfo.authorizationExpiry === tA + 3600 && a.paymentInfo.refundExpiry === tA + 3600, "the capture deadline is an hour from the chain's time, by default");
  expect((await balance(payer.address)) === 9n * AMOUNT, "the payer's 1 USDC left for the escrow");

  const data = (o: Partial<{ output: Hex; proof: Hex; entry: typeof a.presented.entry; receiverAuthorizer: Address }> = {}) =>
    policyData({ receiverAuthorizer: SERVER, ...terms, ...a.presented, output: published.output, proof: published.proof, ...o });
  const flipped = (h: Hex, i: number) => {
    const b = Buffer.from(h.slice(2), "hex");
    b[i] ^= 1;
    return `0x${b.toString("hex")}` as Hex;
  };
  const unchanged = async (p: PaymentInfo, what: string) => {
    const h = await heldOf(pub, p);
    expect(h.capturable === AMOUNT && h.refundable === 0n && (await balance(receiver.address)) === r0, `${what}: nothing moved, the hold stays capturable`);
  };
  const refusal = async (what: string, policyDataHex: Hex, word: string) => {
    console.log(`hold A: ${what}`);
    const status = await pub.readContract({ address: policy, abi: ABI.policy, functionName: "captureStatus", args: [a.paymentInfo, AMOUNT, 0n, ZERO, policyDataHex] });
    expect(status === statusWord(word), `the policy answers ${word}`);
    const r = await captureWithPolicy({ pub, wallet: wallet(anyone), deployment: d, paymentInfo: a.paymentInfo, data: policyDataHex });
    expect(r.outcome === "not captured" && r.transaction === undefined, `refused before anything is sent: ${r.reason}`);
    await unchanged(a.paymentInfo, what);
    return r.reason;
  };
  const reasons: Record<string, string | undefined> = {};
  reasons.tampered = await refusal("a tampered proof", data({ proof: flipped(published.proof, 100) }), "ProofInvalid");
  expect(reasons.tampered === "invalid_auth_capture_evm_proof_invalid", "tampered proof -> invalid_auth_capture_evm_proof_invalid");
  reasons.otherOutput = await refusal("an output the proof does not prove", data({ output: flipped(published.output, 31) }), "ProofInvalid");
  expect(reasons.otherOutput === "invalid_auth_capture_evm_proof_invalid", "other output -> invalid_auth_capture_evm_proof_invalid");
  reasons.wrongEntry = await refusal("an entry that is not the registered one", data({ entry: { ...a.presented.entry, minVerifyGas: a.presented.entry.minVerifyGas + 1 } }), "VerifierUnavailable");
  expect(reasons.wrongEntry === "invalid_auth_capture_evm_verifier_unavailable", "wrong entry -> invalid_auth_capture_evm_verifier_unavailable");

  const code = (await pub.getCode({ address: a.presented.target }))!;
  await node.setCode({ address: a.presented.target, bytecode: "0x600160005260206000f3" }); // answers true to anything
  reasons.codeChanged = await refusal("the presented verifier's code is not the registered code", data(), "VerifierUnavailable");
  expect(reasons.codeChanged === "invalid_auth_capture_evm_verifier_unavailable", "code changed -> invalid_auth_capture_evm_verifier_unavailable");
  await node.setCode({ address: a.presented.target, bytecode: code });

  reasons.otherTerms = await refusal("data for other terms (another receiver authorizer)", data({ receiverAuthorizer: receiver.address }), "Denied");
  expect(reasons.otherTerms === "invalid_auth_capture_evm_policy_denied", "other terms -> invalid_auth_capture_evm_policy_denied");

  const elsewhere = await captureWithPolicy({ pub, wallet: wallet(anyone), deployment: d, paymentInfo: { ...a.paymentInfo, operator: other }, data: data() })
    .then(r => r.outcome, e => (e as Error).message);
  expect(/not this deployment's PolicyCaptureOperator/.test(elsewhere), `the client presents a proof only to this deployment's operator (${elsewhere})`);

  console.log("hold A: the published proof");
  const c = await captureWithPolicy({ pub, wallet: wallet(anyone), deployment: d, paymentInfo: a.paymentInfo, data: data() });
  expect(c.outcome === "captured" && c.amount === AMOUNT, `captured by a third party (${c.reason ?? `${c.transaction}, ${c.gasUsed} gas`})`);
  expect(c.output === published.output, "the output read from the capture's call data is the proof's");
  expect((await balance(receiver.address)) === r0 + AMOUNT && (await balance(anyone.address)) === x0, "1 USDC to the receiver, nothing to the caller");
  const afterA = await heldOf(pub, a.paymentInfo);
  expect(afterA.capturable === 0n && afterA.refundable === AMOUNT, "the hold is spent");
  const again = await captureWithPolicy({ pub, wallet: wallet(anyone), deployment: d, paymentInfo: a.paymentInfo, data: data() });
  expect(again.outcome === "not captured", `a hold is captured once (${again.reason})`);

  console.log("hold B: never proven, reclaimed after the capture deadline");
  const tB = Number((await pub.getBlock()).timestamp);
  const b = await holdWithPolicy({
    pub, wallet: wallet(payer), signer: payer, deployment: d, ...terms, receiver: receiver.address, receiverAuthorizer: SERVER, amount: AMOUNT,
    captureWindowSeconds: 300,
  });
  expect(b.outcome === "held", `held (${b.reason ?? b.transaction})`);
  expect(b.paymentInfo.authorizationExpiry === tB + 300, "the capture deadline is the 300 s asked for");
  const p0 = await balance(payer.address);
  const early = await reclaimHold(pub, wallet(payer), b.paymentInfo);
  expect(early.outcome === "not reclaimed" && /BeforeAuthorizationExpiry/.test(early.reason ?? ""), `no reclaim before the deadline (${early.reason})`);
  await node.setNextBlockTimestamp({ timestamp: BigInt(b.paymentInfo.authorizationExpiry) });
  await node.mine({ blocks: 1 });
  const late = await captureWithPolicy({ pub, wallet: wallet(anyone), deployment: d, paymentInfo: b.paymentInfo, data: data() });
  expect(late.outcome === "not captured" && /AfterAuthorizationExpiry/.test(late.reason ?? ""), `from the deadline on, the valid proof captures nothing (${late.reason})`);
  const notPayer = await reclaimHold(pub, wallet(anyone), b.paymentInfo);
  expect(notPayer.outcome === "not reclaimed", `only the payer reclaims (${notPayer.reason})`);
  const back = await reclaimHold(pub, wallet(payer), b.paymentInfo);
  expect(back.outcome === "reclaimed" && back.amount === AMOUNT, `the payer reclaims 1 USDC (${back.reason ?? back.transaction})`);
  expect((await balance(payer.address)) === p0 + AMOUNT && (await balance(receiver.address)) === r0 + AMOUNT, "the payer has it back; the receiver got only hold A");
  const afterB = await heldOf(pub, b.paymentInfo);
  expect(afterB.capturable === 0n && afterB.refundable === 0n, "nothing left in the escrow for hold B");

  writeFileSync(join(STATE, "reasons.json"), JSON.stringify(reasons, null, 2) + "\n");
  console.log(failed ? `${failed} check(s) failed` : "all checks passed");
  process.exit(failed ? 1 : 0);
}

main().catch(e => {
  console.error(e);
  process.exit(1);
});
