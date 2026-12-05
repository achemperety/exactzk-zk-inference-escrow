# Sourced by x402/run_e2e.sh and clients/e2e/run.sh: three fresh throwaway accounts for one local run.
#
#   X402_SERVER, X402_SERVER_KEY   sends the server's transactions
#   X402_PAYER,  X402_PAYER_KEY    pays, and reclaims an uncaptured hold
#   X402_PAY_TO                    is paid; its key is discarded
#
# Drawn with `cast wallet new`, exported to the processes of this run only and never written to disk.
# script/X402LocalChain.s.sol funds them on the local node; they hold nothing anywhere else. The local
# node runs with no default accounts (`anvil --accounts 0`), so nothing falls back on its published keys.
_fresh_account() {
  "$CAST" wallet new --json | python3 -I -c 'import json, sys; w = json.load(sys.stdin)[0]; print(w["address"], w["private_key"])'
}
read -r X402_SERVER X402_SERVER_KEY < <(_fresh_account)
read -r X402_PAYER X402_PAYER_KEY < <(_fresh_account)
read -r X402_PAY_TO _ < <(_fresh_account)
export X402_SERVER X402_SERVER_KEY X402_PAYER X402_PAYER_KEY X402_PAY_TO
echo "fresh accounts for this run: server $X402_SERVER, payer $X402_PAYER, payTo $X402_PAY_TO"
