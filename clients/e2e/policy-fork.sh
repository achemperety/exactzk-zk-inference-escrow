#!/usr/bin/env bash
# The auth-capture policy route (ProofCapturePolicy + PolicyCaptureOperator) through the TypeScript client,
# on a local fork of Base Sepolia:
#
#   bash clients/e2e/policy-fork.sh
#
# Needs Foundry (forge, anvil) and `npm install` done in clients/ts. Forks Base Sepolia at FORK_BLOCK
# (default 67852972, the last block of the v3.2 deployment) from FORK_RPC_URL (default the public
# endpoint), so Circle's USDC, x402's escrow and collector and the v3.2 registry are the deployed ones.
# The policy and the operator are deployed on the fork only. Nothing is sent to Base Sepolia.
#
# Two runs against the same fork: clients/ts/test/policy-fork.ts (authorize, refusals with their
# errorReason, capture, reclaim after the deadline), then the quickstart's `policy` mode with a
# throwaway key for the fork, funded there.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
STATE="x402/.state/policy-fork"
mkdir -p "$STATE"
FORGE="${FORGE:-$(command -v forge || echo ~/.foundry/bin/forge)}"
ANVIL="${ANVIL:-$(command -v anvil || echo ~/.foundry/bin/anvil)}"
CAST="${CAST:-$(command -v cast || echo ~/.foundry/bin/cast)}"
FORK_RPC_URL="${FORK_RPC_URL:-https://sepolia.base.org}"
FORK_BLOCK="${FORK_BLOCK:-67852972}"
PORT="${PORT:-8546}"
RPC="http://127.0.0.1:$PORT"

"$FORGE" build --skip test > "$STATE/forge-build.log" 2>&1
"$ANVIL" --fork-url "$FORK_RPC_URL" --fork-block-number "$FORK_BLOCK" --chain-id 84532 --port "$PORT" --silent &
ANVIL_PID=$!
trap 'kill $ANVIL_PID 2>/dev/null || true' EXIT
for _ in $(seq 100); do "$CAST" chain-id --rpc-url "$RPC" > /dev/null 2>&1 && break; sleep 0.2; done

cd clients/ts
RPC_URL="$RPC" ./node_modules/.bin/tsx test/policy-fork.ts

echo "quickstart: policy mode against the fork"
# A key drawn for this run only, funded on the fork alone.
KEY="0x$(python3 -I -c 'import secrets; print(secrets.token_hex(32))')"
printf '%s\n' "$KEY" > "$ROOT/$STATE/quickstart-key"
chmod 600 "$ROOT/$STATE/quickstart-key"
WHO="$("$CAST" wallet address "$KEY")"
SLOT="$("$CAST" index address "$WHO" 9)"
"$CAST" rpc --rpc-url "$RPC" anvil_setStorageAt 0x036CbD53842c5426634e7929541eC2318f3dCF7e "$SLOT" \
  "$("$CAST" to-uint256 1000000)" > /dev/null
"$CAST" rpc --rpc-url "$RPC" anvil_setBalance "$WHO" 0x16345785d8a0000 > /dev/null # 0.1 ETH
RPC_URL="$RPC" QUICKSTART_KEY="$ROOT/$STATE/quickstart-key" DEPLOYMENT_FILE="$ROOT/$STATE/deployment.json" QUICKSTART_WAIT=30 \
  ./node_modules/.bin/tsx bin/quickstart.ts policy
