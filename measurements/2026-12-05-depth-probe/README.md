# Depth probe, 2026-12-05

The second probe of ERC-8535's Probe section: it measures the depth an entry actually has. For each of the two reference entries, the real EZKL verifier and its valid proof behind `Halo2EzklAdapterV3`, it runs the valid proof at every budget from half its cost up to its cost, in steps of 250 gas. It calls the adapter as step 5 of the check does (`STATICCALL` with exactly that budget; `used` is the gas left before the call minus the gas left after it) and reports the largest share of the budget left unspent. Below its cost a valid proof never completes, so every one of these calls ends in exhaustion somewhere in the call chain. The test also asserts that no call below the cost succeeds and that the largest share stays below 1/16 (6.25%).

| File | What it is |
|---|---|
| `test/DepthProbe.t.sol` | The probe |
| `src/Halo2EzklAdapterV3.sol`, `src/IProofAdapter.sol` | Copied unchanged from the ERC's assets (`assets/erc-8535/src/`, ERC pull request at commit `6dff214e`) |
| `foundry.toml` | The compiler settings of the ERC's assets, Osaka schedule |

The verifiers and proofs are this repository's pinned fixtures, `test/fixtures/Fixtures.sol` (solo) and `test/fixtures/FixturesK8.sol` (K=8).

## Run

From a fresh clone of this repository:

```
git submodule update --init lib/forge-std
cd measurements/2026-12-05-depth-probe
forge test -vv
```

## Expected output

Measured with Forge 1.7.1 and solc 0.8.28 on the Osaka schedule. The figures are EVM gas, so they don't depend on the machine.

```
[PASS] test_depth_probe_k8() (gas: 610930055)
Logs:
  K=8: cost 641945 | budgets 1284 | largest unspent 17516 ppm (1.75%) at 641722, 223 gas below the cost

[PASS] test_depth_probe_solo() (gas: 501162689)
Logs:
  solo: cost 581200 | budgets 1163 | largest unspent 17807 ppm (1.78%) at 581100, 100 gas below the cost
```

| Entry | Budgets | Largest unspent | Where | Bound at `d = 2` |
|---|---:|---:|---|---:|
| solo | 1,163 | 1.78% | 100 gas below the cost | 3.10% |
| K=8 | 1,284 | 1.75% | 223 gas below the cost | 3.10% |

"Cost" is the valid path called with the adapter and the verifier already warm, as they are when step 5 runs in a check. It is not the first-call figure that set the entries' gas floors. In both entries the largest share comes just below the cost. Both stay below the bound for `d = 2`, `1 - (63/64)^2`, and well below the 6.25% of step 6.

Seen failing: with the threshold in the test lowered from 62,500 to 17,600 ppm, `test_depth_probe_solo` fails with `below 1/16: 17807 >= 17600`.
