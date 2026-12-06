# ERC-8004 request binding: a conformance corpus

The ERC-8004 Validation Registry keys a validation request by `requestHash` alone. Anyone who controls some agent, and learns a hash that another agent's owner means to use, can open it first for their own agent. The issue is described in [`docs/erc8004-request-hash-note.md`](../../erc8004-request-hash-note.md), and [`docs/erc8004-finding-repro.t.sol`](../../erc8004-finding-repro.t.sol) reproduces it.

Two fixes have been discussed:

- **(a) Validator-side payload binding.** This is what [ethereum/ERCs pull request 2314](https://github.com/ethereum/ERCs/pull/2314) (head `9880bf4e`) proposes. The request payload SHOULD name `agentId`, and MAY name the chain ID and `validatorAddress`. Before it responds, a validator SHOULD check that these match what the registry stored. If one differs, or the payload names no `agentId`, it SHOULD NOT respond. The interface does not change.
- **(b) Registry-level keying by `(agentId, requestHash)`.** A copy under another agent then becomes a different request. This changes the interface.

In [post 493 of the ERC-8004 discussion](https://ethereum-magicians.org/t/erc-8004-trustless-agents/25098/493), pipavlo82 asked for vectors that keep the two fixes apart. The point is that (a) prevents wrong attribution, while (b) should also prevent request collisions. Each vector here gives its expected outcome for (a) and for (b) separately, with a control column before them. The harness runs every vector under all three columns.

This corpus is not part of ERC-8004 or of pull request 2314.

## Files

| File | What it is |
|---|---|
| `01-copied-hash-same-validator.json` | The copier opens A's hash first, with the validator A chose (repro test 1) |
| `02-copier-chosen-validator.json` | The copier opens it first, addressed to a validator the copier controls (repro test 2) |
| `03-distinct-hash-recovers.json` | A recovers with another hash (repro test 3) |
| `04-open-registration.json` | An address with no agent is refused, registers one, and copies (repro test 4); A then tries the same hash |
| `05-missing-agent-id.json` | A's own request, whose document names no `agentId` |
| `06-mismatched-chain-id.json` | A document written for agent 0 on chain 1, opened on this chain by the owner of this chain's agent 0 |
| `07-mismatched-validator.json` | A's document names validatorX; an operator A's owner approved addresses it to validatorV |
| [`test/erc8004-request-binding/RequestBindingVectors.t.sol`](../../../test/erc8004-request-binding/RequestBindingVectors.t.sol) | The Foundry harness |
| [`test/erc8004-request-binding/PayloadBindingCheck.sol`](../../../test/erc8004-request-binding/PayloadBindingCheck.sol) | Approach (a): the check pull request 2314 recommends |
| [`test/erc8004-request-binding/KeyedValidationRegistry.sol`](../../../test/erc8004-request-binding/KeyedValidationRegistry.sol) | Approach (b): a minimal registry keyed by `(agentId, requestHash)`. **Written for this corpus only.** It is not the ERC's interface or a proposed text for it. It is not audited and has never been deployed. |

The reproduction's four tests map to vectors 01–04. In each, the control column asserts what the test asserts. The control column of vector 04 also has A's owner try the copied hash afterwards; the original test does not.

## Running it

```
git submodule update --init --recursive
forge test --match-path 'test/erc8004-request-binding/*' -vv
```

8 tests pass: one per vector, plus one that fails if a `.json` file in this folder has no test. Each vector test runs the vector three times, each time on newly deployed registries:

| Column | Registry | How validatorV decides |
|---|---|---|
| `control` | The ERC-8004 reference `ValidationRegistryUpgradeable`, erc-8004/erc-8004-contracts at `b9e466c` (`lib/erc-8004-contracts`), behind its proxy as the repository's own tests deploy it | Answers by hash: it fetches the document that hashes to `requestHash` and checks nothing else. This is the unmitigated case, the reproduction. |
| `payloadBinding` (a) | The same reference registry | `PayloadBindingCheck`, in this order: the document names an `agentId`; it equals the `agentId` that `getValidationStatus(requestHash)` returns; where the document names a chain ID, it equals `block.chainid`; where it names a validator, that validator is validatorV. The first failure is the reason validatorV does not answer. |
| `keyedRegistry` (b) | `KeyedValidationRegistry` | Answers by key, with no payload check, so that the column shows what the registry change does on its own |

Every column uses the reference Identity Registry. A validator the copier controls (validatorW, policy `answers-anything`) answers 0 to everything addressed to it in every column.

The harness checks all of the following against the vector's expectation for the column being run:

- every request's result;
- every decision a validator makes, and the order of its queue;
- at the end, `getSummary`, each request's state and `getAgentValidations`.

## Expected results

"Counted" is `getSummary` for that agent. "A" is agent 1 in every vector.

| Vector | control | (a) payload binding | (b) keyed registry |
|---|---|---|---|
| 01 copied hash, same validator | A's request reverts `exists`. validatorV answers B's copy, and it is counted for B (1 × 100). | A's request reverts `exists`. validatorV refuses B's copy (`agent-mismatch`). Nothing is counted. | A's request is recorded. validatorV answers both requests, and each is counted: A 1 × 100, B 1 × 100. |
| 02 copier's own validator | A's request reverts `exists`. validatorV cannot answer (`not validator`). validatorW's 0 is counted for B. | As control | A's request is recorded and validatorV answers it (A 1 × 100). validatorW's 0 is counted for B. |
| 03 a distinct hash | A's second document is answered (A 1 × 100). B's copy is answered too (B 1 × 100). | A 1 × 100. B's copy is refused (`agent-mismatch`), and nothing is counted for B. | A 1 × 100, B 1 × 100 |
| 04 open registration | Without an agent: `Not authorized`. With a fresh agent 2, the copy is recorded, A's request reverts `exists`, and agent 2 is counted 1 × 100. | Without an agent: `Not authorized`. A's request reverts `exists`. The copy is refused (`agent-mismatch`), and nothing is counted. | Without an agent: `Not authorized`. A's request is recorded, and both requests are answered: A 1 × 100, agent 2 1 × 100. |
| 05 no `agentId` in the document | Answered: A 1 × 100 | Refused (`no-agent-id`). The request stays pending, and no 0 is counted. | Answered: A 1 × 100 |
| 06 another chain's document | Answered, and counted for this chain's agent 0 | Refused (`chain-mismatch`). The `agentId` check alone passes here. | Answered, and counted for agent 0 |
| 07 another validator's document | Answered by validatorV | Refused (`validator-mismatch`) | Answered by validatorV |

Each vector's `notes` field states its result in a sentence per column.

## What each approach leaves open

**(a) Payload binding**

- **The collision remains (01, 02, 04).** Anyone with an agent can open a hash first, and registering an agent costs only gas. The intended agent's request then reverts with `exists`, and it has to use a new hash (03). The vectors show one round. Each new hash can be copied in the same way once it is visible, for example in a pending transaction.
- **It binds only validators that apply it (02).** A copier who names a validator it controls is not bound by the check. The validator the intended agent chose is never asked.
- **A document without an `agentId` gets no answer (05).** This is by design: an answer of 0 would count as a failed validation of an agent that may be honest. Such a request stays pending until the agent sends a document that names its `agentId`, under a new hash.
- **The chain ID and the validator are optional.** The pull request makes them MAY. A document that leaves them out gets no protection from cases 06 and 07.
- **The payload has no fixed format.** The validator has to fetch the document and read its fields. The vectors use JSON with `agentId`, `chainId` and `validator`, as one deployed validator does, but pull request 2314 does not fix a format.

**(b) Keyed registry**

- **Wrong attribution remains (01, 03, 04).** A copy under another agent is now a separate request. A validator that answers by key credits the copier for the intended agent's work, in addition to the agent. This closes only if the validator also checks that the document names the agent of the key, which is (a)'s first check. That combination is not run here.
- **Cross-chain replay (06) and rerouting to another validator (07) are untouched.** The registry sees neither the chain nor the validator that a document names.
- **A copier's own validator (02).** As in (a), nothing stops an agent's owner from choosing a validator it controls. Under (b), however, that validator's answer can no longer stand in place of the intended agent's request.
- **The interface changes.** `validationResponse` and `getValidationStatus` take the `agentId` of the key, and `getValidatorRequests` returns keys. Validators and indexers built for the reference interface would need changes.

Neither approach removes every gap on its own. Per the columns above, (b)'s registry plus (a)'s `agentId` and chain checks would close the gaps that each leaves alone. That is a reading of the results, not a run.

## Replaying the vectors elsewhere

Everything a replay needs is in each file. None of it is private: the accounts are public test accounts, and nothing is deployed.

- **Chain:** `chainId` is the chain ID of the run (31337). The harness sets it with `vm.chainId`.
- **Actors:** `actors` maps names to addresses, all of them Anvil/Hardhat default accounts 1–7. `roles` says who each one is. A replay only needs to send from these addresses; no keys are involved.
- **Agent ids:** the reference Identity Registry assigns them from 0, in order of registration. Each `register` step states the id it expects.
- **Documents:** `documents.<name>.text` is the request document, byte for byte. `requestHash` is `keccak256` of its UTF-8 bytes. The `request` steps take `uri` as the `requestURI`.
- **Steps:**
  - `register`: the actor calls `register()`.
  - `approveAll`: the actor calls `setApprovalForAll(operator, true)`.
  - `request`: the actor calls `validationRequest(validator, agentId, uri, requestHash)`.
  - `respond`: the validator calls `validationResponse` for that request without consulting its policy.
  - `serve`: the validator handles, in the order of `getValidatorRequests`, every request addressed to it that it has not handled yet. It decides `respond` or `refuse:<reason>` for each, and answers with its `response` and `tag` when it responds.
- **Expectations:** a step's `expect.<column>` is `ok` or `revert:<reason string>`, or for `serve` the list of decisions in order.
- **End state:** `final.<column>` gives three things:
  - `summaries`: `getSummary(agentId, validators, "")`, where an empty list means all validators;
  - `requests`: the state of each `(agentId, document)`, which is `absent`, `pending` or `responded:<response>`. On the reference registry, a request belongs to that agent only if the record under the hash names it.
  - `lists`: what `getAgentValidations(agentId)` returns, as document names in order.

The SHA-256 of each `.json` file is pinned in [`provenance/TEST_VECTORS.sha256`](../../../provenance/TEST_VECTORS.sha256), and `scripts/hygiene_scan.sh` checks them on every run. The harness was checked against ten deliberate breakages: of the binding check, of the keyed registry, of the harness's own validator and of the vector files. Each made a test fail. They are recorded as RB1–RB10 in [`test/MUTATIONS.md`](../../../test/MUTATIONS.md).
