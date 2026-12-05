/**
 * The auth-capture policy route's client side without a chain: the map from a `PolicyRefused` word to an
 * `errorReason` (auth_capture_policy_evm.md, "Status words"), the terms bound through the salt nonce,
 * the interface id and the policy data. The route against a fork of Base Sepolia is test/policy-fork.ts.
 *
 *   node --import tsx --test test/policy.test.ts
 */
import assert from "node:assert/strict";
import { test } from "node:test";
import { BaseError, ContractFunctionRevertedError, encodeErrorResult, getAddress, keccak256, toBytes, type Hex } from "viem";
import {
  ABI, CAPTURE_POLICY_STATUS_ID, ZERO, boundSalt, decodePolicyData, policyData, proofSaltNonce, reasonOf, statusWord,
  type Presentation,
} from "../src/index.js";

const refused = (word: Hex) =>
  new ContractFunctionRevertedError({
    abi: ABI.policyOperator,
    functionName: "captureWithPolicy",
    data: encodeErrorResult({ abi: ABI.policyOperator, errorName: "PolicyRefused", args: [word] }),
  });

test("ProofInvalid is reported as an invalid proof", () => {
  assert.equal(reasonOf(refused(statusWord("ProofInvalid"))), "invalid_auth_capture_evm_proof_invalid");
});

test("VerifierUnavailable is reported as unavailable, never as invalid", () => {
  assert.equal(reasonOf(refused(statusWord("VerifierUnavailable"))), "invalid_auth_capture_evm_verifier_unavailable");
});

test("Denied is reported as policy_denied", () => {
  assert.equal(reasonOf(refused(statusWord("Denied"))), "invalid_auth_capture_evm_policy_denied");
});

test("an unknown word, the zero word and a near miss are policy_denied, never proof_invalid", () => {
  for (const w of [statusWord("Maybe"), `0x${"00".repeat(32)}` as Hex, statusWord("proofinvalid"), statusWord("ProofInvalid ")]) {
    assert.equal(reasonOf(refused(w)), "invalid_auth_capture_evm_policy_denied", w);
  }
});

test("the refusal is found inside a wrapping error", () => {
  const wrapped = new BaseError("simulation failed", { cause: refused(statusWord("VerifierUnavailable")) });
  assert.equal(reasonOf(wrapped), "invalid_auth_capture_evm_verifier_unavailable");
});

test("the status words are the contract's: ASCII, left-aligned in 32 bytes", () => {
  assert.equal(statusWord("Denied"), `0x44656e696564${"0".repeat(52)}`);
});

test("the salt nonce and the bound salt follow the profile's derivation", () => {
  // Recomputed from the type strings, by concatenating the 32-byte words abi.encode lays out.
  const tag = (s: string) => keccak256(toBytes(s));
  const word = (h: string) => h.slice(2).padStart(64, "0");
  const v: Hex = `0x${"0c".repeat(32)}`;
  const c: Hex = `0x${"0d".repeat(32)}`;
  const authorizer = `0x${"33".repeat(20)}` as const;
  const nonce = proofSaltNonce(v, c);
  assert.equal(nonce, keccak256(`0x${word(tag("ProofGatedTerms(bytes32 verifierId,bytes32 inputCommitment)"))}${word(v)}${word(c)}`));
  assert.equal(
    boundSalt(authorizer, ZERO, nonce),
    keccak256(`0x${word(tag("x402AuthCaptureSaltBinding(address receiverAuthorizer,address policy,uint256 saltNonce)"))}${word(authorizer)}${word(ZERO)}${word(nonce)}`),
  );
  assert.notEqual(proofSaltNonce(c, v), nonce, "the order of the terms matters");
});

test("the ICapturePolicyStatus interface id is captureStatus ^ chargeStatus (0x2e4cc495 ^ 0x9b83ed79)", () => {
  assert.equal(CAPTURE_POLICY_STATUS_ID, "0xb5cf29ec");
});

test("the policy data round-trips, with policy zero on the custom route, the copies and the gas beside the entry", () => {
  const shown: Presentation = {
    entry: {
      lanes: 1, outputSize: 320, minVerifyGas: 645_000,
      adapterCodeHash: `0x${"01".repeat(32)}`, targetCodeHash: `0x${"02".repeat(32)}`, vkHash: `0x${"03".repeat(32)}`, emptyLane: `0x${"00".repeat(32)}`,
    },
    adapter: getAddress(`0x${"0a".repeat(20)}`), target: getAddress(`0x${"0b".repeat(20)}`), verifyGas: 700_000n,
  };
  const d = { receiverAuthorizer: `0x${"33".repeat(20)}`, verifierId: `0x${"0c".repeat(32)}`, inputCommitment: `0x${"0d".repeat(32)}`, ...shown, output: "0x1234", proof: "0xabcd" } as const;
  const back = decodePolicyData(policyData(d));
  assert.equal(back.policy, ZERO);
  assert.equal(back.output, "0x1234");
  assert.equal(back.proof, "0xabcd");
  assert.deepEqual(back.entry, shown.entry);
  assert.equal(back.adapter, shown.adapter);
  assert.equal(back.target, shown.target);
  assert.equal(back.verifyGas, 700_000n);
});
