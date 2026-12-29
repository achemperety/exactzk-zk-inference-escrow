#!/usr/bin/env python3
"""Check a deployment made by script/DeployV32BaseSepolia.s.sol, read-only, against the chain.

    python3 scripts/check_deployment.py <broadcast run json> <rpc-url> [--write deployments/base-sepolia-v3.2.json]

From Forge's broadcast file it takes only the transaction hashes. Everything else is read from the
chain through the given endpoint: each receipt (status, block, created address), the runtime code of
every created contract, the verifier entries, the seeds and every link. Our contracts are compared
with a build of the sources at tag v3.2.0-testnet, not of this checkout: src/ has changed since
(`ProofEvaluator8183.forfeit` stops at `expiredAt`), and the deployed contracts have not. The script
takes the tag's files, and the OpenZeppelin commit the tag pins, from this clone into a temporary
folder and builds them there (without metadata; immutables zeroed on both sides). The clone needs the
tag (`git fetch --tags`) and the submodule. The two EZKL verifiers are compared with the code hashes in
circuits/spike-mlp/MANIFEST.md; the ERC-8004 registries and x402's escrow are the ones
script/DeployV32BaseSepolia.s.sol names; both files are read at the tag too. With --write it reads
the record the script wrote when it broadcast, checks that every address and id in it is what the chain
shows, and adds the commit, the blocks and the date; it changes nothing else in the file.

The v3.0 and v3.1 deployments were checked by this script's earlier versions (tags v3.0.0-testnet and
v3.1.0-testnet): their entries held addresses, which v3.2's do not.
"""
import io, json, os, re, shutil, subprocess, sys, tarfile, tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CAST = shutil.which("cast") or os.path.expanduser("~/.foundry/bin/cast")
FORGE = shutil.which("forge") or os.path.expanduser("~/.foundry/bin/forge")
TAG = "v3.2.0-testnet"  # the deployed sources
OZ = "lib/openzeppelin-contracts"  # the only library src/ imports
SLOT = "0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc"
SCRIPT = "script/DeployV32BaseSepolia.s.sol"
MANIFEST = "circuits/spike-mlp/MANIFEST.md"
# lanes, outputSize, minVerifyGas, adapterCodeHash, targetCodeHash, vkHash, emptyLane: no addresses.
ENTRY = "entry(bytes32)((uint32,uint32,uint32,bytes32,bytes32,bytes32,bytes32))"
OURS = ["VerifierRegistry", "Halo2EzklAdapterV4", "SoloSettlement", "ChannelSettlement",
        "ProofEvaluator8183", "ProofValidator8004", "AuthCaptureProofOperator"]
BUILD = None  # the temporary folder holding the sources at TAG and their build
failures = []


def cast(*args):
    return subprocess.run([CAST, *args], capture_output=True, text=True, check=True).stdout.strip()


def check(ok, what):
    print(("ok    " if ok else "FAIL  ") + what)
    if not ok:
        failures.append(what)


def extract(repo, commit, paths, into):
    tar = subprocess.run(["git", "-C", repo, "archive", commit, *paths], capture_output=True, check=True).stdout
    with tarfile.open(fileobj=io.BytesIO(tar)) as t:
        t.extractall(into, filter="data")


def build_tag(into):
    """The sources at TAG, built in `into`."""
    def git(*args):
        return subprocess.run(["git", "-C", ROOT, *args], capture_output=True, text=True).stdout.strip()

    commit = git("rev-parse", "--verify", "--quiet", TAG + "^{commit}")
    if not commit:
        sys.exit(f"tag {TAG} is not in this clone: git fetch --tags")
    extract(ROOT, commit, ["foundry.toml", "src", SCRIPT, MANIFEST], into)
    oz = git("rev-parse", f"{commit}:{OZ}")
    os.makedirs(os.path.join(into, OZ))
    extract(os.path.join(ROOT, OZ), oz, ["contracts"], os.path.join(into, OZ))
    subprocess.run([FORGE, "build", "--root", into, "src"], check=True, stdout=subprocess.DEVNULL)
    print(f"built the sources of {TAG} ({commit[:7]}), OpenZeppelin at {oz[:7]}")


def script_constant(name):
    text = open(os.path.join(BUILD, SCRIPT)).read()
    return re.search(name + r"\s*[:=]\s*(0x[0-9a-fA-F]+)", text).group(1)


def manifest_hashes():
    text = open(os.path.join(BUILD, MANIFEST)).read()
    pinned = re.findall(r"as pinned \(what `EXTCODEHASH` returns\) \| `(0x[0-9a-f]{64})`", text)
    vk = re.findall(r"`keccak256\(vk\.key\)` \| `(0x[0-9a-f]{64})`", text)
    assert len(pinned) == 2 and len(vk) == 2
    return {"solo": (pinned[0], vk[0]), "k8": (pinned[1], vk[1])}


def zeroed(code, refs):
    b = bytearray(code)
    for start, length in refs:
        b[start : start + length] = bytes(length)
    return bytes(b)


def built(name):
    art = json.load(open(os.path.join(BUILD, f"out/{name}.sol/{name}.json")))["deployedBytecode"]
    refs = [(r["start"], r["length"]) for rs in art.get("immutableReferences", {}).values() for r in rs]
    return bytes.fromhex(art["object"][2:]), refs


def main():
    global BUILD
    with tempfile.TemporaryDirectory() as BUILD:
        build_tag(BUILD)
        run_checks()


def run_checks():
    run_file, rpc = sys.argv[1], sys.argv[2]
    out = sys.argv[sys.argv.index("--write") + 1] if "--write" in sys.argv else None
    run = json.load(open(run_file))
    check(cast("chain-id", "--rpc-url", rpc) == "84532", "the endpoint serves chain id 84532")
    head = cast("block-number", "--rpc-url", rpc)
    print(f"read at block {head}")

    created, blocks = {}, []
    verifiers = []
    for t in run["transactions"]:
        r = json.loads(cast("receipt", t["hash"], "--json", "--rpc-url", rpc))
        blocks.append(int(r["blockNumber"], 16))
        label = t.get("contractName") or t.get("function") or "?"
        check(r["status"] == "0x1", f"{label}: transaction {t['hash'][:10]}… succeeded in block {blocks[-1]}")
        if t["transactionType"] == "CREATE":
            addr = cast("to-check-sum-address", r["contractAddress"])
            check(addr.lower() == (t["contractAddress"] or "").lower(), f"{label}: receipt creates {addr}")
            if t.get("contractName"):
                created[t["contractName"]] = addr
            else:
                verifiers.append(addr)
    check(len(verifiers) == 2, "two contracts created from raw runtime bytes (the verifiers)")
    solo_v, k8_v = verifiers

    for name in OURS:
        live = bytes.fromhex(cast("code", created[name], "--rpc-url", rpc, "--block", head)[2:])
        code, refs = built(name)
        same = len(live) == len(code) and zeroed(live, refs) == zeroed(code, refs)
        check(same, f"{name} at {created[name]}: {len(live)} bytes, equal to the build of {TAG} ({len(refs)} immutable references zeroed)")

    pins = manifest_hashes()
    ids = {"solo": script_constant("SOLO_ID"), "k8": script_constant("K8_ID")}
    shape = {"solo": (1, 645000), "k8": (8, 712000)}
    registry, adapter = created["VerifierRegistry"], created["Halo2EzklAdapterV4"]
    adapter_hash = cast("keccak", cast("code", adapter, "--rpc-url", rpc, "--block", head))
    for key, addr in (("solo", solo_v), ("k8", k8_v)):
        code_hash, vk_hash = pins[key]
        live_hash = cast("keccak", cast("code", addr, "--rpc-url", rpc, "--block", head))
        check(live_hash == code_hash, f"{key} verifier at {addr}: code hash {live_hash} equals MANIFEST.md")
        check(cast("call", registry, "exists(bytes32)(bool)", ids[key], "--rpc-url", rpc) == "true", f"{key} id {ids[key]} registered")
        e = [x.strip() for x in cast("call", registry, ENTRY, ids[key], "--rpc-url", rpc).strip("()").split(",")]
        lanes, gas = shape[key]
        expect = [str(lanes), "320", str(gas), adapter_hash, code_hash, vk_hash, "0x" + "0" * 64]
        got = [e[0], e[1], e[2].split()[0], e[3], e[4], e[5], e[6]]
        check(got == expect, f"{key} entry: {lanes} lane(s), 320 output bytes, minVerifyGas {gas}, both code hashes, vk hash")

    usdc = script_constant("usdc")
    for name in ("SoloSettlement", "ChannelSettlement"):
        bal = cast("call", usdc, "balanceOf(address)(uint256)", created[name], "--rpc-url", rpc, "--block", head).split()[0]
        # Exactly the seed right after deployment; afterwards the contracts also hold what payers have
        # locked or deposited and what providers have not yet withdrawn.
        check(int(bal) >= 1, f"{name} holds {bal} unit(s) of USDC, its one-unit seed included")

    validation = script_constant("validationRegistry")
    for name in ("SoloSettlement", "ChannelSettlement", "ProofEvaluator8183", "ProofValidator8004", "AuthCaptureProofOperator"):
        got = cast("call", created[name], "registry()(address)", "--rpc-url", rpc)
        check(got.lower() == registry.lower(), f"{name}.registry() is the VerifierRegistry")
    got = cast("call", created["ProofValidator8004"], "validationRegistry()(address)", "--rpc-url", rpc)
    check(got.lower() == validation.lower(), f"ProofValidator8004.validationRegistry() is the ERC-8004 authors' testnet registry {validation}")
    impl = "0x" + cast("storage", validation, SLOT, "--rpc-url", rpc, "--block", head)[-40:]
    check(impl.lower() == script_constant("validationImplementation").lower(), f"that registry's implementation is still {impl}")
    escrow = script_constant("escrow")
    got = cast("call", created["AuthCaptureProofOperator"], "escrow()(address)", "--rpc-url", rpc)
    check(got.lower() == escrow.lower(), f"AuthCaptureProofOperator.escrow() is x402's canonical escrow {escrow}")

    if failures:
        sys.exit(f"{len(failures)} check(s) failed")
    print("all checks passed")
    if out:
        # The record the script wrote when it broadcast: every address and id in it must be what the
        # chain shows. Only the commit, the blocks and the date are added.
        record = json.load(open(out))
        mine = {**{n: created[n] for n in OURS}, "soloVerifier": solo_v, "k8Verifier": k8_v}
        for name, addr in mine.items():
            check(record["contracts"].get(name, "").lower() == addr.lower(), f"record: {name} is {addr}")
        for key in ("solo", "k8"):
            check(record["verifierIds"][key] == ids[key], f"record: {key} id is {ids[key]}")
        if failures:
            sys.exit(f"the record disagrees with the chain in {len(failures)} place(s); {out} left as it was")
        commit = subprocess.run(["git", "-C", ROOT, "rev-parse", run["commit"]], capture_output=True, text=True, check=True).stdout.strip()
        if record.get("commit"):
            check(record["commit"] == commit, f"record: commit {commit}")
        ts = int(cast("block", str(min(blocks)), "--field", "timestamp", "--rpc-url", rpc))
        record["commit"] = commit
        record["blocks"] = [min(blocks), max(blocks)]
        record["date"] = subprocess.run(["date", "-u", "-r", str(ts), "+%Y-%m-%d"], capture_output=True, text=True).stdout.strip()
        with open(out, "w") as f:
            json.dump(record, f, indent=2)
            f.write("\n")
        print("completed", out)

if __name__ == "__main__":
    main()
