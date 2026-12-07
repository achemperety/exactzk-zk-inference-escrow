# ERC-8004 Validation Registry: a request hash can be opened first for another agent

Code: `erc-8004/erc-8004-contracts` at `b9e466c`, `contracts/ValidationRegistryUpgradeable.sol`; the same code, compiler metadata aside, runs behind the Validation Registry proxies on Base Sepolia and Base mainnet (checked again on 2026-11-26 with `scripts/erc8004_live_check.py`).

**Behaviour.** A request is keyed by `requestHash` alone (line 86, `"exists"`). The caller is checked only against the `agentId` given in the same call (lines 90–96), and that agent is stored with the request (lines 98–110). A response is accepted by hash and attributed to the stored agent (lines 123–132).

Anyone who controls some agent B, and learns a hash that agent A's owner means to use (from a pending transaction or published data), can open it first for B:

- A's request with that hash then reverts with `"exists"`; it neither overwrites nor coexists.
- A validator that answers by hash writes its answer under agent B, and `getSummary` counts it for B.
- If the copier names a different validator, A's validator can no longer answer that hash.

Registering an agent is permissionless; the only cost is gas. No funds are involved; the copier takes attribution or blocks A's use of that hash.

**Who is exposed.** Validators whose request hash does not commit to the agent, and validators that do not check the agent the registry stored.

**Reproduction.** Copy [`erc8004-finding-repro.t.sol`](erc8004-finding-repro.t.sol) (four tests) to the registry repository's `test/` as `ERC8004RequestHashFinding.t.sol` and run `npx hardhat test solidity test/ERC8004RequestHashFinding.t.sol`. Checked 2026-11-26 with Node 24 and npm 11: that repository's `npm ci` needs `--legacy-peer-deps` (a peer-dependency conflict between its Hardhat 3 and a Hardhat 2 plugin), and its Hardhat config refuses to load unless `SEPOLIA_RPC_URL` and `MAINNET_RPC_URL` are set to some URL, which the tests never use; with both, the four tests pass. The same four tests run in this repository as `test/ERC8004RequestHashFinding.t.sol`, against the registry pinned in `lib/erc-8004-contracts`.

**Conformance vectors.** [`docs/test-vectors/erc8004-request-binding/`](test-vectors/erc8004-request-binding/README.md) turns the four tests into JSON vectors and adds three cases: a document without an `agentId`, one written for another chain, and one written for another validator. Each vector gives its outcome under validator-side binding (the mitigation below, as ethereum/ERCs pull request 2314 words it) and, separately, under a registry keyed by `(agentId, requestHash)`. A Foundry harness runs both, and a fourth column runs both together, as the combined profile an independent review of the corpus proposed.

**Mitigation for validators.** Make the request hash commit to `agentId` (and to the chain and the validator), and before answering read `getValidationStatus(requestHash)` and refuse if the stored `agentId` differs.

**Possible change to the ERC.** Key requests by `(agentId, requestHash)`, so that a copy under another agent is a different request; or state that `requestHash` MUST commit to `agentId` and that a validator MUST check the stored agent before it responds.
