# ERC-8004 settlement replay: the profile's vectors, run in Foundry

**The profile, the nine vectors, the check order and the refusal reasons are the work of Asin-hhc.org.** They were published as `erc8004-settlement-replay`, draft v1, at [dbottrader/asin-hhc-recovered-data, commit `3811ced`](https://github.com/dbottrader/asin-hhc-recovered-data/tree/3811ced23a8bf01bc8087900117ee716f5072642/erc8004-settlement-replay). The draft was first posted in [post 523 of the ERC-8004 discussion](https://ethereum-magicians.org/t/erc-8004-trustless-agents/25098/523) and published at commit `659095d`, with eight vectors. Vector 08 and the authorization check were added in `3811ced`, after pipavlo82 pointed out, in posts 526 and 528, that receipt uniqueness is not authorization uniqueness. The `.json` files here are byte-identical copies under that folder's MIT [`LICENSE`](LICENSE). The profile's own README and its reference checker, `check.py`, are at the link. The Foundry harness and this README are ours.

The sibling corpus, [`erc8004-request-binding/`](../erc8004-request-binding/README.md), asks which agent and validator a request belongs to. This profile takes the consumer's side: when may a payer, an escrow or a reputation reader act on a receipt presented to it? It assumes the receipt itself has already been verified.

This corpus is not part of ERC-8004.

## Run it

```
forge test --match-path 'test/erc8004-settlement-replay/*' -vv
```

## Columns and results

- `control`: a consumer that checks none of the bindings, the expiry or the consumption.
- `settlementReplay`: a consumer that applies the profile. It checks, in this order:
  - consumer, chain, registry, validator, agent, asset and amount;
  - expiry (inclusive);
  - the receipt's consumption (reason `already-consumed`);
  - the consumption of the authorization the receipt names (`authorization-consumed`).

  The first check that fails gives the reason. Accepting consumes the receipt and its authorization together with the payment. A refusal consumes nothing.

Run on 2026-12-15 at `3811ced`. Every outcome is the one the vector expects.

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
| `08-same-authorization-different-receipt` | accept (pays the authorization twice) | refuse, `authorization-consumed` |

`check.py` from the same commit also gives 9 of 9; it covers the `settlementReplay` column only.

## The harness

It is in [`test/erc8004-settlement-replay/`](../../../test/erc8004-settlement-replay/). `SettlementReplayCheck.sol` holds the check, `SettlementConsumer.sol` a consumer that books what it would pay. Both were written for this corpus only; they are not audited and not deployed.

Each run puts the consumer at `presentation.consumer`, on `presentation.chainId`, at `presentation.presentedAt`. Those three then come from the execution, as they would on a chain, and the caller claims the rest. After the decision the harness also checks that the receipt, and the authorization it names, were consumed and the payment booked if, and only if, the consumer accepted.

It refuses a field or a column it does not know, so a later revision cannot be half run. A pass shows the decisions of these vectors. It does not show that an implementation consumes atomically or resists a rollback.

**Our additions.** Four tests named `test_ours_*` cover rules the profile's README states and its vectors do not exercise (first point below). They are not part of the profile. One of them, `test_ours_acceptance_consumes_the_authorization`, is the positive pair of vector 08 that post 531 suggested: with nothing consumed before, 08's receipt is accepted, and the same authorization under another fresh `receiptId` is then refused.

## Pins

Each vector's SHA-256 is checked in the harness and, through [`provenance/TEST_VECTORS.sha256`](../../../provenance/TEST_VECTORS.sha256), by `scripts/hygiene_scan.sh`. The values equal the `SHA256SUMS` file of `3811ced`.

Vectors 00 to 07, `LICENSE` and `POST.md` are byte-identical at `659095d` and `3811ced`. The commit changed only vector 08 (new), `check.py`, `README.md` and `SHA256SUMS`.

Vector 08 hashes to the pin posted in post 530, `f32ff1fd…`. That post was hidden by community flags on 15 December; its text had been read the day before.

The pins posted in post 523 match too, with one exception. For `02-asset-mismatch.json` the post gives `33541644…`, and the published file hashes to `8ed98b24…`. Only the `description` differs. Writing its two addresses as `0x5555...` and `0x6666...`, as the copy in the post does, gives a file that hashes to the posted value exactly. No field that a check reads changed.

All 72 address fields have 40 hex digits. The compact copies in post 523 had lost digits in vectors 01 to 07. In 08, `receiptId`, the consumed receipt and `authorizationId` are the SHA-256 of the strings the profile's README gives.

## Notes on the envelope

What the harness had to settle or work around, for the next revision of the profile.

1. **The vectors leave part of the profile unpinned.**
   - No vector gives `registry-mismatch` or `validator-mismatch`: a checker without either check still gets 9 of 9. In 05 the chain hides the registry.
   - 04 is one second late, so a checker that refuses at exactly `expiresAt` also gets 9 of 9.
   - Of the order, the vectors fix only chain before registry. Half of all orderings of the ten checks (1,814,400 of 3,628,800) get 9 of 9. No vector has both the receipt and its authorization consumed, so nothing fixes which of those two reasons comes first.
   - No vector accepts a receipt that names an authorization, so none shows that accepting consumes it.
2. **`presentation` mixes the consumer's context with the presenter's claims.** On a chain, `consumer`, `chainId` and `presentedAt` are the contract's own address, `block.chainid` and `block.timestamp`, and nobody should be able to claim them. The README calls any difference from the receipt "the attack", but in 05 the presentation is the honest side.
3. **`presentation` has no `receiptId`.** The README says it has the same fields as the receipt plus `presentedAt`. It has neither `receiptId`, `issuedAt` nor `expiresAt`.
4. **`issuedAt` is never checked.** A receipt presented before it was issued is accepted.
5. **Spelling is not specified.** `check.py` compares JSON values as written, a contract compares decoded ones. The same address in another letter case, or the amount `"0100"` against `"100"`, is a mismatch for the first and a match for the second. The vectors use lowercase addresses and canonical decimals throughout, so the two agree here. The harness enforces that spelling.
6. **`amount` is a string, `agentId` and `chainId` are numbers.** All three are `uint256` on a chain, and many JSON readers lose precision above 2^53 - 1.
7. **`reason: null` needs care in Foundry.** `vm.parseJsonString` reads `null` as the string `"null"`. Leaving `reason` out, or an empty string, would avoid it.
8. **Consumption is an input only.** `priorState` says what was consumed before; nothing states what is consumed afterwards. "Accepting consumes, a refusal consumes nothing" is in the README but cannot be read from a vector. An `expected.<column>.consumedAfter` list, or steps as in the request-binding corpus, would say it.
9. **The authorization check is optional.** Only 08's receipt has an `authorizationId`. Without one the check is skipped, as `check.py` does, so 00 to 07 would also accept the same authorization under a fresh `receiptId`. If authorization uniqueness is the invariant, a receipt without an `authorizationId` should be refused, or the profile should say where else the id comes from.
10. **Who derives `authorizationId` is not stated.** The README defines it as the hash of the canonical authorization identity, but the vector carries it as a receipt field. If the issuer, or anyone who can make a valid receipt, chooses it, a new value renews the authorization. The consumer should derive it from the verified authorization, or the receipt's verification should cover it.
11. **One check, two names.** The profile's README calls the ninth check `receipt-consumed`; `check.py` and vector 01 give the reason `already-consumed`. The harness uses `already-consumed`, as the vectors do.
12. **The shared fields differ a little from request-binding.** The README lists `source` and `actors`; the files have neither. The descriptions still name `consumerA`, `consumerB` and `validatorV`, which nothing defines.
