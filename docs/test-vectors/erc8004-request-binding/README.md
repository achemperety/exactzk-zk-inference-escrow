# ERC-8004 request binding: a conformance corpus

The ERC-8004 Validation Registry keys a validation request by `requestHash` alone. Anyone who controls some agent, and learns a hash that another agent's owner means to use, can open it first for their own agent. The issue is described in [`docs/erc8004-request-hash-note.md`](../../erc8004-request-hash-note.md), and [`docs/erc8004-finding-repro.t.sol`](../../erc8004-finding-repro.t.sol) reproduces it.

Two fixes have been discussed:

- **(a) Validator-side payload binding.** This is what [ethereum/ERCs pull request 2314](https://github.com/ethereum/ERCs/pull/2314) (head `9880bf4e`) proposes. The request payload SHOULD name `agentId`, and MAY name the chain ID and `validatorAddress`. Before it responds, a validator SHOULD check that these match what the registry stored. If one differs, or the payload names no `agentId`, it SHOULD NOT respond. The interface does not change.
- **(b) Registry-level keying by `(agentId, requestHash)`.** A copy under another agent then becomes a different request. This changes the interface.

In [post 493 of the ERC-8004 discussion](https://ethereum-magicians.org/t/erc-8004-trustless-agents/25098/493), pipavlo82 asked for vectors that keep the two fixes apart. The point is that (a) prevents wrong attribution, while (b) should also prevent request collisions. Each vector here gives its expected outcome for (a) and for (b) separately, with a control column before them. The harness runs every vector under all three columns.

A fourth column, `combined`, implements the combined profile that pipavlo82's independent review of this corpus proposed. It is described [below](#the-combined-column-combined-v0).

This corpus is not part of ERC-8004 or of pull request 2314.

## Independent review

pipavlo82 reviewed the corpus at `3814e28` independently: [pipavlo82/erc8373-independent-review at `5b9f3b41`, `erc8004-request-binding-independent-review-20261206/`](https://github.com/pipavlo82/erc8373-independent-review/tree/5b9f3b410f2d39ed3374e709af6f244b0332b1fc/erc8004-request-binding-independent-review-20261206). The review did three things:

- It ran the harness on Linux/WSL, with 8 of 8 tests passing, online and with `--offline`.
- It replayed all three columns with a separate Python model, which matched 21 of 21 vector-column results.
- It proposed the combined profile `erc8004.request-binding.combined-v0` (`original/PROPOSED_COMBINED_PROFILE.md` there).

The review also found a portability bug. On Windows, `vm.readDir` returns paths with backslashes, so the folder guard, which looked for `/<name>.json`, failed there. The guard now compares the file name after the last `/` or `\`. `test_file_names_are_read_after_either_separator` covers it, and mutation RB11 shows that test catches a regression.

pipavlo82 then reviewed `combined-v0` at `9bd81c0`: [pipavlo82/erc8373-independent-review at `8fe9ede6`, `erc8004-combined-profile-independent-review-20261207/`](https://github.com/pipavlo82/erc8373-independent-review/tree/8fe9ede67d72ddf71bbc9acc526a0224345f5e8d/erc8004-combined-profile-independent-review-20261207). See `FINAL_REPORT_EN.md`, `PARSER_ADMISSION_ANALYSIS.md` and `MINIMIZED_COUNTEREXAMPLES.md` there. The review re-ran RB11–RB23 and 22 mutations of its own, and found three harness gaps. Its verdict was ITERATE. The gaps are now closed, without changing the seven vector files, the `combined-v0` files or any of their pinned hashes:

1. **A hash-pin survivor.** If the `vectorSha256` assertion was removed and a space appended to a vector file, all 11 tests still passed. A second, independent check now runs on a different code path: `test_vector_files_match_provenance_pins`. It recomputes every `.json` file of the corpus against `provenance/TEST_VECTORS.sha256`, and fails on a file that has no pin. Removing either check alone is caught (RB24, RB25). Removing both passes forge (RB26); the hygiene scan still fails on the changed file.
2. **Type coercion.** The harness read the JSON string `"1"` as the number 1, because Foundry's `parseJsonUint` accepts it. Required numbers must now be JSON numbers. Controls N6 and N7 give a string `agentId` and a string `chainId`.
3. **Duplicate keys.** The harness counted raw substrings. It missed `"\u0061gentId"`, and it counted same-named members of nested objects. `CanonicalDocumentReader` replaces both the Foundry cheatcodes and the count. It is a root-level reader that tracks strings and nesting, decodes member names (escapes included), and refuses a duplicate required root member however it is spelled. Members of nested objects are not counted. N8 and N10 give escaped duplicates of `agentId` and `validator`. P6 gives a nested `agentId` and is answered, and P7 gives a single escaped spelling and is answered too.

From this review came the proposed profile [`combined-v1`](#combined-v1-proposed). Both reviews are credited in `combined-v1/combined-v1.json`.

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
| [`combined-v0/combined-v0.json`](combined-v0/combined-v0.json) | The `combined` column: the profile's rules, and the expected outcome for each of the seven vectors. Each entry pins its vector file by SHA-256. |
| [`combined-v0/combined-v0-controls.json`](combined-v0/combined-v0-controls.json) | Ten controls for the profile, in the vector format with the one column: five positive (P1–P5) and five negative (N1–N5) |
| [`test/erc8004-request-binding/CombinedProfileCheck.sol`](../../../test/erc8004-request-binding/CombinedProfileCheck.sol) | The combined profile's validator check. **Written for this corpus only**; not ERC text, not audited, not deployed. |
| [`test/erc8004-request-binding/KeyedValidationRegistry.sol`](../../../test/erc8004-request-binding/KeyedValidationRegistry.sol) | Approach (b), and the registry of the `combined` column: a minimal registry keyed by `(agentId, requestHash)`. **Written for this corpus only.** It is not the ERC's interface or a proposed text for it. It is not audited and has never been deployed. |

The reproduction's four tests map to vectors 01–04. In each, the control column asserts what the test asserts. The control column of vector 04 also has A's owner try the copied hash afterwards; the original test does not.

## Running it

```
git submodule update --init --recursive
forge test --match-path 'test/erc8004-request-binding/*' -vv
```

21 tests pass:

- one per vector;
- `test_combined_v0_controls`, which runs the ten v0 controls;
- one per v1 control (`test_combined_v1_P6_…` to `test_combined_v1_N10_…`);
- guards that fail if anything is left unrun or out of place:
  - `test_every_vector_in_the_folder_is_run`: a `.json` file in this folder has no test;
  - `test_combined_v0_covers_every_vector`: `combined-v0/` holds a file it should not, or misses a vector;
  - `test_combined_v1_every_control_is_run`: a v1 control has no test;
  - `test_combined_v1_profile_file`: `combined-v1.json` names another version of `combined-v0.json`, or `combined-v1/` holds a file it should not;
- `test_vector_files_match_provenance_pins`, the second integrity check;
- `test_file_names_are_read_after_either_separator`.

Each vector test runs the vector four times, each time on newly deployed registries:

| Column | Registry | How validatorV decides |
|---|---|---|
| `control` | The ERC-8004 reference `ValidationRegistryUpgradeable`, erc-8004/erc-8004-contracts at `b9e466c` (`lib/erc-8004-contracts`), behind its proxy as the repository's own tests deploy it | Answers by hash: it fetches the document that hashes to `requestHash` and checks nothing else. This is the unmitigated case, the reproduction. |
| `payloadBinding` (a) | The same reference registry | `PayloadBindingCheck`, in this order: the document names an `agentId`; it equals the `agentId` that `getValidationStatus(requestHash)` returns; where the document names a chain ID, it equals `block.chainid`; where it names a validator, that validator is validatorV. The first failure is the reason validatorV does not answer. |
| `keyedRegistry` (b) | `KeyedValidationRegistry` | Answers by key, with no payload check, so that the column shows what the registry change does on its own |
| `combined` | `KeyedValidationRegistry` | `CombinedProfileCheck` against the key it serves. The document must parse and must contain `agentId`, `chainId` and `validator`, and all three must equal the key's agent, `block.chainid` and validatorV. Otherwise it sends no response. Expected outcomes come from `combined-v0/combined-v0.json`. |

Every column uses the reference Identity Registry. A validator the copier controls (validatorW, policy `answers-anything`) answers 0 to everything addressed to it in every column, `combined` included: the profile binds conforming validators only.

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

Each vector's `notes` field states its result in a sentence per column. The `combined` column's sentence is the `note` of its entry in `combined-v0/combined-v0.json`.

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

Neither approach removes every gap on its own. The `combined` column below runs the two together.

## The combined column (`combined-v0`)

The profile is pipavlo82's (`PROPOSED_COMBINED_PROFILE.md` in the review linked above). Its rules:

1. Requests are keyed by `(agentId, requestHash)`.
2. The request document MUST contain `agentId`, `chainId` and the validator's address, and `requestHash` is the keccak256 of its exact bytes.
3. A conforming validator MUST compare all three. On any absence, parse failure or mismatch it sends no response transaction, not a 0.
4. The reference authorization rules stay.
5. A response is counted only under its exact key.

Two contracts implement it, both written for this corpus only:

- **`KeyedValidationRegistry`** covers rules 1, 4 and 5. They are what approach (b)'s registry already does, so the same contract serves both columns.
- **`CombinedProfileCheck`** covers rules 2 and 3.

`combined-v0/combined-v0.json` holds the rules and the details of the document format. Choices made in this implementation:

- **The key name.** The JSON key for the validator's address is `validator`, as in the corpus documents and in the review's model. The profile text calls the field `validatorAddress`.
- **Parse failures.** A parse failure is any of these: a document that is not JSON; a required field that does not read as its type; a required key that occurs twice. The duplicate-key rule is this implementation's reading of rule 2. Foundry's parser silently keeps the last value of a duplicated key, so validators with different parsers could otherwise read different agents.
- **The reader has changed since 9bd81c0.** At `9bd81c0` the harness read documents with Foundry's cheatcodes and a raw substring count. It now uses `CanonicalDocumentReader`, which applies combined-v1's rules (below). Every combined-v0 expectation still holds under it: the seven vectors and all ten v0 controls. The note in `combined-v0.json` that a decimal string reads as a number describes the harness at `9bd81c0`. The file itself is unchanged.
- **Not canonicalised.** v0 does not fix key order, whitespace or number formatting. The hash is over the bytes as sent.

| Vector | combined |
|---|---|
| 01 copied hash, same validator | A's request is recorded and answered (A 1 × 100). B's copy is stored under B's key and refused (`agent-mismatch`); B 0. |
| 02 copier's own validator | A's request is recorded, and validatorV answers it (A 1 × 100). validatorW applies no check, so its 0 is counted under B's own key; nothing reaches A. |
| 03 a distinct hash | A 1 × 100. B's copy is refused (`agent-mismatch`). |
| 04 open registration | Without an agent: `Not authorized`. The fresh agent's copy is stored and refused (`agent-mismatch`). A is not blocked and is answered: A 1 × 100, agent 2 0. |
| 05 no `agentId` in the document | Refused (`no-agent-id`). Pending, and no 0 is counted. |
| 06 another chain's document | Refused (`chain-mismatch`) |
| 07 another validator's document | Refused (`validator-mismatch`) |

These are the outcomes for the documents as the seven vector files give them. None of those files changed, and their SHA-256 values are the ones pinned before.

| Control | Kind | Result |
|---|---|---|
| P1 own canonical request | positive | Answered; A 1 × 100, B 0 |
| P2 owner first, then copy | positive | A answered; B's later copy refused (`agent-mismatch`); A not displaced |
| P3 exact-key counting | positive | A's and B's own documents answered; B's copy of A's refused; each counted once (rule 5) |
| P4 operator's request | positive | An operator approved by A's owner opens A's document; answered for A (rule 4) |
| P5 conforming copier's validator | positive | Vector 02's document with validatorW applying the profile: validatorW refuses B's copy (`agent-mismatch`), and validatorV answers A |
| N1 not JSON | negative | `parse-failure`, no response |
| N2 `agentId` is `"one"` | negative | `parse-failure`, no response |
| N3 no `chainId` | negative | `no-chain-id`, no response. Pull request 2314 would answer it: the chain ID is optional there. |
| N4 no validator | negative | `no-validator`, no response. Pull request 2314 would answer it. |
| N5 `agentId` twice (1, then 0), opened for agent 0 | negative | `parse-failure`, no response. A last-value parser would read agent 0 and answer. |

**Where this differs from the review's model.**

- **Vector 02.** The review's model made validatorW apply the profile as well, so it refuses B's copy. The vector file says validatorW answers anything, and the profile does not bind a nonconforming validator, so here its 0 counts under B's own key. Control P5 runs the review's assumption and gets the review's result.
- **Optional fields.** The review's model checks the chain and the validator only where the document names them, as pull request 2314 does. The profile text requires both. No vector document lacks them, so the seven outcomes agree; controls N3 and N4 show the difference.

**What the combined profile still leaves open.**

- **Nonconforming validators.** A validator the copier controls can still answer the copier's own request (02). Nothing in the profile can make a nonconforming validator conform.
- **The interface.** It changes as in (b), and every validator and indexer has to read the payload as in (a).
- **Out of scope:**
  - whether the URI serves the hashed bytes, or stays available;
  - a canonical serialisation (v0 has none);
  - Unicode normalisation;
  - migration from the reference registry;
  - the truth of the validated work.

## combined-v1 (proposed)

[`combined-v1/combined-v1.json`](combined-v1/combined-v1.json) is a proposed revision of the profile, written after the second review. `combined-v0/` is kept unchanged next to it. combined-v1 changes three things from v0:

- **Typed fields.** `agentId` and `chainId` MUST be JSON numbers in unsigned-integer form: digits only, with no sign, fraction or exponent, and below 2^256. `validator` MUST be a JSON string whose decoded value is `0x` followed by 40 hex digits. A JSON string such as `"1"` is a parse failure.
- **Duplicates.** The duplicate rule applies to decoded member names of the root object. A required root member that occurs twice is a parse failure, however each occurrence is spelled. Members of nested objects are not root members, and do not count.
- **Parse failures** include a root that is not an object. As before, a validator sends no response on any parse failure, absence or mismatch.

The file lists what v1 leaves **open** rather than assuming it:

- duplicates of optional root members;
- duplicates inside nested objects;
- whether a parser that accepts a duplicate takes the first value or the last;
- numbers above 2^53 − 1, which a JavaScript `Number` cannot hold exactly;
- EIP-55 checksums;
- byte-order marks, invalid UTF-8 and lone surrogate escapes;
- key order and whitespace;
- nesting depth.

Where the harness has to do something with these, the file says what it does: it accepts open duplicates, refuses a lone surrogate escape and refuses nesting deeper than 32. No control depends on any of it.

Under v1, each of the seven vectors has the outcome `combined-v0.json` gives it. `combined-v1.json` names that file by SHA-256, and `test_combined_v1_profile_file` checks the match.

| v1 control | Kind | Result |
|---|---|---|
| P6 nested object with its own `agentId` | positive | Answered: only root members count. The 9bd81c0 harness refused it. |
| P7 `\u0061gentId`, once | positive | Answered: the escaped name decodes to `agentId` |
| N6 `"agentId":"1"` | negative | `parse-failure`. The 9bd81c0 harness answered it. |
| N7 `"chainId":"31337"` | negative | `parse-failure` |
| N8 `agentId` 1, then `\u0061gentId` 0, opened for agent 0 | negative | `parse-failure`. A last-value parser reads agent 0 and answers. The 9bd81c0 harness answered it. |
| N9 `"agentId":1.0` | negative | `parse-failure` |
| N10 `validator` V, then `\u0076alidator` W, addressed to W | negative | `parse-failure`. A last-value parser at W reads itself and answers. |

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

**The combined column.** Its expectations are not inside the vector files:

- `combined-v0/combined-v0.json` has one entry per vector, in file order. `vectorSha256` is the SHA-256 of the vector file it was written for; the harness refuses to run it against any other bytes. `steps[i]` is the expectation for step `i` of the vector file: `-` for `register` and `approveAll`, a result string for `request` and `respond`, and a list of decisions for `serve`. `final` has the shape of `final.<column>`.
- `combined-v0/combined-v0-controls.json` holds the controls. Each has the shape of a vector file with one column, `combined`.

The SHA-256 of each `.json` file, those in `combined-v0/` and `combined-v1/` included, is pinned in [`provenance/TEST_VECTORS.sha256`](../../../provenance/TEST_VECTORS.sha256). Three checks use those pins:

- `scripts/hygiene_scan.sh` checks them on every run;
- `test_vector_files_match_provenance_pins` checks them inside forge;
- combined-v0's own `vectorSha256` values pin the seven vector files a second way.

The repository's `.gitattributes` turns off line-ending conversion for these files, so a Windows checkout keeps their bytes.

The harness was checked against 34 deliberate breakages, recorded as RB1–RB34 in [`test/MUTATIONS.md`](../../../test/MUTATIONS.md). They hit:

- the checks;
- the keyed registry;
- the harness's own validator and reader;
- the folder guards;
- the expectation and pin files.

Every one made a test fail except RB26, which removes both forge integrity checks at once; the hygiene scan catches that one.
