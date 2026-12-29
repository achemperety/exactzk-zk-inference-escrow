# Evaluator checks from judge-protocol

Ten checks of an ERC-8183 evaluator, by vijaygopalbalasa: when it may settle a job, and who ends up with the money. They look only at the job's status and the balances. What each one checks, and the author's results for three evaluators: [EVALUATOR-PROFILE.md](https://github.com/vijaygopalbalasa/judge-protocol/blob/4f427fbc770f2554c0b1fbbbe57fd5a88828fa54/docs/EVALUATOR-PROFILE.md).

| | |
|---|---|
| Source | [`vijaygopalbalasa/judge-protocol`](https://github.com/vijaygopalbalasa/judge-protocol), MIT (`LICENSE`, copied from there) |
| Pinned at | Commit `4f427fbc770f2554c0b1fbbbe57fd5a88828fa54` (2026-12-29) |
| `ERC8183EvaluatorProfile.sol` | `contracts/test/evaluator/ERC8183EvaluatorProfile.sol`, SHA-256 there `bc64d11beefa7a64dadb0a1b41b5498d33d49e9d5c0c0c2a7ff8cf3ec78e1e63`. **Changed: two import paths, nothing else** (below) |
| `MockUSDC.sol` | `contracts/src/mocks/MockUSDC.sol`, the test token the checks are written against. Unchanged, SHA-256 `42b235e19a39ed11cb93511e1a1766a0e5c8edec927d69028cf26ac2fb4b6b7d` |
| `LICENSE` | Unchanged, SHA-256 `a056f22b3623aa8aeb682f0e3dc31d378696884dc96259d9c369ad6c4bba9c68` |
| Built with | This repository's settings and OpenZeppelin v5.4.0, like the job contract ([test/external/README.md](../README.md)). The author uses solc 0.8.28, 200 runs, without `via_ir`, for Cancun |

```diff
-import "../conformance/reference/AgenticCommerce.sol";
-import "../../src/mocks/MockUSDC.sol";
+import "../erc8183/AgenticCommerce.sol";
+import "./MockUSDC.sol";
```

`../erc8183/AgenticCommerce.sol` is this repository's copy of the ERC's reference job contract. The author's copy, from the same commit of the ERC, is the same code under a four-line comment.

The target is [`test/ProofEvaluator8183Profile.t.sol`](../../ProofEvaluator8183Profile.t.sol): `ProofEvaluator8183` from `src/`, deployed locally, with the stored solo proof. It needs no fork and no endpoint, and all ten checks run in every `forge test`. The author's own target for this evaluator, a fork of the testnet with the deployed v3.2, is not copied.

`test_deadline_aLateNoIsRefused` is the check v3.2 fails. Without the `expiredAt` check in `forfeit`, which is v3.2's code, it fails here too, and the other nine pass (EV29 in [test/MUTATIONS.md](../../MUTATIONS.md)).
