# ERC-8004 settlement replay: the profile's vectors, run in Foundry

**The profile, the eight vectors, the check order and the refusal reasons are the work of Asin-hhc.org.** They were published as `erc8004-settlement-replay`, draft v1, at [dbottrader/asin-hhc-recovered-data, commit `659095d`](https://github.com/dbottrader/asin-hhc-recovered-data/tree/659095dff537d53d4553100c4b813ca3129ed2b8/erc8004-settlement-replay), after [post 523 of the ERC-8004 discussion](https://ethereum-magicians.org/t/erc-8004-trustless-agents/25098/523). The `.json` files here are byte-identical copies under that folder's MIT [`LICENSE`](LICENSE). The profile's own README and its reference checker, `check.py`, are at the link. The Foundry harness and this README are ours.

The sibling corpus, [`erc8004-request-binding/`](../erc8004-request-binding/README.md), asks which agent and validator a request belongs to. This profile takes the consumer's side: when may a payer, an escrow or a reputation reader act on a receipt presented to it? It assumes the receipt itself has already been verified.

This corpus is not part of ERC-8004.

## Run it

```
forge test --match-path 'test/erc8004-settlement-replay/*' -vv
```

## Columns and results

- `control`: a consumer that checks none of the bindings, the expiry or the consumption.
- `settlementReplay`: a consumer that applies the profile. It checks, in this order, consumer, chain, registry, validator, agent, asset, amount, expiry (inclusive) and consumption. The first check that fails gives the reason. Accepting consumes the receipt together with the payment; a refusal consumes nothing.

Run on 2026-12-15. Every outcome is the one the vector expects.

| Vector | `control` | `settlementReplay` |
|---|---|---|
| `00-positive-control` | accept | accept |
| `01-double-consumption` | accept (pays again) | refuse, `already-consumed` |
| `02-asset-mismatch` | accept | refuse, `asset-mismatch` |
| `03-amount-mismatch` | accept (pays 1000 for 100) | refuse, `amount-mismatch` |
| `04-expired` | accept | refuse, `expired` |
| `05-chain-registry-mismatch` | accept | refuse, `chain-mismatch` |
| `06-agent-mismatch` | accept | refuse, `agent-mismatch` |
| `07-cross-consumer-replay` | accept | refuse, `consumer-mismatch` |

`check.py` from the same commit also gives 8 of 8; it covers the `settlementReplay` column only.

## The harness

It is in [`test/erc8004-settlement-replay/`](../../../test/erc8004-settlement-replay/). `SettlementReplayCheck.sol` holds the check, `SettlementConsumer.sol` a consumer that books what it would pay. Both were written for this corpus only; they are not audited and not deployed.

Each run puts the consumer at `presentation.consumer`, on `presentation.chainId`, at `presentation.presentedAt`. Those three then come from the execution, as they would on a chain, and the caller claims the rest. After the decision the harness also checks that the receipt was consumed and the payment booked if, and only if, the consumer accepted.

It refuses a field or a column it does not know, so a later revision cannot be half run. A pass shows the decisions of these vectors. It does not show that an implementation consumes atomically or resists a rollback.

**Our additions.** Three tests named `test_ours_*` cover rules the profile's README states and its vectors do not exercise (first point below). They are not part of the profile.

## Pins

Each vector's SHA-256 is checked in the harness and, through [`provenance/TEST_VECTORS.sha256`](../../../provenance/TEST_VECTORS.sha256), by `scripts/hygiene_scan.sh`. The values equal the `SHA256SUMS` file of `659095d`.

They also equal the pins posted in post 523, with one exception. For `02-asset-mismatch.json` the post gives `33541644…`, and the published file hashes to `8ed98b24…`. Only the `description` differs. Writing its two addresses as `0x5555...` and `0x6666...`, as the copy in the post does, gives a file that hashes to the posted value exactly. No field that a check reads changed.

All 64 address fields have 40 hex digits. The compact copies in post 523 had lost digits in vectors 01 to 07.

A later commit of the profile, `3811ced`, adds a ninth vector (the same authorization under a fresh `receiptId`) and leaves these eight unchanged. It is not run here.

## Notes on the envelope

What the harness had to settle or work around, for the next revision of the profile.

1. **The vectors leave part of the profile unpinned.**
   - No vector gives `registry-mismatch` or `validator-mismatch`: a checker without either check still gets 8 of 8. In 05 the chain hides the registry.
   - 04 is one second late, so a checker that refuses at exactly `expiresAt` also gets 8 of 8.
   - Of the order, the vectors fix only chain before registry. Half of all orderings of the nine checks (181,440 of 362,880) get 8 of 8.
2. **`presentation` mixes the consumer's context with the presenter's claims.** On a chain, `consumer`, `chainId` and `presentedAt` are the contract's own address, `block.chainid` and `block.timestamp`, and nobody should be able to claim them. The README calls any difference from the receipt "the attack", but in 05 the presentation is the honest side.
3. **`presentation` has no `receiptId`.** The README says it has the same fields as the receipt plus `presentedAt`. It has neither `receiptId`, `issuedAt` nor `expiresAt`.
4. **`issuedAt` is never checked.** A receipt presented before it was issued is accepted.
5. **Spelling is not specified.** `check.py` compares JSON values as written, a contract compares decoded ones. The same address in another letter case, or the amount `"0100"` against `"100"`, is a mismatch for the first and a match for the second. The vectors use lowercase addresses and canonical decimals throughout, so the two agree here. The harness enforces that spelling.
6. **`amount` is a string, `agentId` and `chainId` are numbers.** All three are `uint256` on a chain, and many JSON readers lose precision above 2^53 - 1.
7. **`reason: null` needs care in Foundry.** `vm.parseJsonString` reads `null` as the string `"null"`. Leaving `reason` out, or an empty string, would avoid it.
8. **Consumption is an input only.** `priorState` says what was consumed before; nothing states what is consumed afterwards. "Accepting consumes, a refusal consumes nothing" is in the README but cannot be read from a vector. An `expected.<column>.consumedAfter` list, or steps as in the request-binding corpus, would say it.
9. **The shared fields differ a little from request-binding.** The README lists `source` and `actors`; the files have neither. The descriptions still name `consumerA`, `consumerB` and `validatorV`, which nothing defines.
