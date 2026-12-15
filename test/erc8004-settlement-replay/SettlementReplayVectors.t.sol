// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test, console} from "forge-std/Test.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {Presentation, SettlementReceipt, SettlementReplayCheck} from "./SettlementReplayCheck.sol";
import {SettlementConsumer} from "./SettlementConsumer.sol";

/// Runs every vector in docs/test-vectors/erc8004-settlement-replay/ in its two columns. The vectors,
/// the check order and the refusal reasons are the profile erc8004-settlement-replay by Asin-hhc.org
/// (github.com/dbottrader/asin-hhc-recovered-data at 3811ced); that folder's README has the credit, the
/// results and what the envelope leaves open.
///
/// - `control`: a consumer that checks none of the bindings.
/// - `settlementReplay`: a consumer that applies the profile (`SettlementReplayCheck`).
///
/// Each run puts a consumer at `presentation.consumer`, on `presentation.chainId`, at
/// `presentation.presentedAt`, so those three come from the execution and not from the caller.
///
/// The tests named `test_ours_*` are this repository's, not the profile's. They cover rules its README
/// states and its vectors do not exercise.
contract SettlementReplayVectorsTest is Test {
    string internal constant DIR = "docs/test-vectors/erc8004-settlement-replay/";

    struct Vector {
        string name;
        bytes32 pin;
    }

    /// The SHA-256 of each file at 3811ced, as that commit's SHA256SUMS gives it. 00-07 are unchanged
    /// since 659095d. All but 02 are also the pins posted in posts 523 and 530 (the README explains 02).
    function _vectors() internal pure returns (Vector[9] memory) {
        return [
            Vector("00-positive-control", 0xf00033c38898a44330300cff76ead8d0ebe0b8ed19f6354432783dd79efcf976),
            Vector("01-double-consumption", 0x6ceebdbb71602260dd662e117a33f1d2a4377b331c522f01658c4fc642de93f6),
            Vector("02-asset-mismatch", 0x8ed98b247eefe8da10f3abf3b7f1ded2cc7ed06154fc14f0b294d475f80d4634),
            Vector("03-amount-mismatch", 0x9f16b29ed1c5a8c3942641301826d1708313bcbedd0526f50ea546f6ddcd652b),
            Vector("04-expired", 0x118366db9f804793348b84c84eb3b0e333e10eacc7df8d5527d9bd63a969d045),
            Vector("05-chain-registry-mismatch", 0xd52a25fb5fc05add48859cf5457494cb8f8db4829a5749f0ae23ebe3993d6c61),
            Vector("06-agent-mismatch", 0xcfd04ff962e1128be6c25f3c28d4c7cca9a8681ff8dbdc6a20f2b9dd0feefe07),
            Vector("07-cross-consumer-replay", 0xadf5b827d3211ae51723019c8c08366db09762b809aa720f878b55fe08344977),
            Vector(
                "08-same-authorization-different-receipt",
                0xf32ff1fd6e0b39fa7a7917a31fae2ac5cd613e56cf8e9a9779a5e042a657d0ad
            )
        ];
    }

    function test_00_positive_control() public {
        _runVector(0);
    }

    function test_01_double_consumption() public {
        _runVector(1);
    }

    function test_02_asset_mismatch() public {
        _runVector(2);
    }

    function test_03_amount_mismatch() public {
        _runVector(3);
    }

    function test_04_expired() public {
        _runVector(4);
    }

    function test_05_chain_registry_mismatch() public {
        _runVector(5);
    }

    function test_06_agent_mismatch() public {
        _runVector(6);
    }

    function test_07_cross_consumer_replay() public {
        _runVector(7);
    }

    function test_08_same_authorization_different_receipt() public {
        _runVector(8);
    }

    /// A vector added to the folder without a test above would never run.
    function test_every_vector_in_the_folder_is_run() public view {
        VmSafe.DirEntry[] memory entries = vm.readDir(DIR);
        uint256 files;
        for (uint256 i; i < entries.length; i++) {
            if (vm.contains(entries[i].path, ".json")) files++;
        }
        Vector[9] memory v = _vectors();
        assertEq(files, v.length, "number of .json files in the folder");
        for (uint256 i; i < v.length; i++) {
            assertTrue(vm.exists(_path(v[i].name)), string.concat("missing vector file ", v[i].name));
        }
    }

    // ── ours: rules the README states and the vectors do not exercise ────────

    /// All ten checks fail at first, then are repaired one at a time in the profile's order. Each
    /// repair must bring up the next reason. The vectors fix only that chain comes before registry, and
    /// never give `registry-mismatch` or `validator-mismatch`.
    function test_ours_check_order() public view {
        (SettlementReceipt memory r, Presentation memory good) = _load(vm.readFile(_path("00-positive-control")));
        r.hasAuthorizationId = true;
        r.authorizationId = sha256("an authorization");
        Presentation memory p = Presentation({
            consumer: address(0xbad),
            chainId: good.chainId + 1,
            registry: address(0xbad),
            validator: address(0xbad),
            agentId: good.agentId + 1,
            asset: address(0xbad),
            amount: good.amount + 1,
            presentedAt: r.expiresAt + 1
        });
        assertEq(SettlementReplayCheck.refusal(r, p, true, true), "consumer-mismatch");
        p.consumer = good.consumer;
        assertEq(SettlementReplayCheck.refusal(r, p, true, true), "chain-mismatch");
        p.chainId = good.chainId;
        assertEq(SettlementReplayCheck.refusal(r, p, true, true), "registry-mismatch");
        p.registry = good.registry;
        assertEq(SettlementReplayCheck.refusal(r, p, true, true), "validator-mismatch");
        p.validator = good.validator;
        assertEq(SettlementReplayCheck.refusal(r, p, true, true), "agent-mismatch");
        p.agentId = good.agentId;
        assertEq(SettlementReplayCheck.refusal(r, p, true, true), "asset-mismatch");
        p.asset = good.asset;
        assertEq(SettlementReplayCheck.refusal(r, p, true, true), "amount-mismatch");
        p.amount = good.amount;
        assertEq(SettlementReplayCheck.refusal(r, p, true, true), "expired");
        p.presentedAt = r.expiresAt;
        assertEq(SettlementReplayCheck.refusal(r, p, true, true), "already-consumed");
        assertEq(SettlementReplayCheck.refusal(r, p, false, true), "authorization-consumed");
        assertEq(SettlementReplayCheck.refusal(r, p, false, false), "", "nothing left to refuse");
    }

    /// Expiry is inclusive. Vector 04 covers only the second after `expiresAt`.
    function test_ours_expiry_is_inclusive() public view {
        (SettlementReceipt memory r, Presentation memory p) = _load(vm.readFile(_path("04-expired")));
        assertEq(p.presentedAt, r.expiresAt + 1, "vector 04 is one second late");
        p.presentedAt = r.expiresAt;
        assertEq(SettlementReplayCheck.refusal(r, p, false, false), "", "at expiresAt");
    }

    /// A refusal consumes nothing: the same receipt, refused for its amount, is then accepted as issued.
    /// Accepting consumes it: presented a third time, it is refused. The control pays again.
    function test_ours_only_acceptance_consumes() public {
        (SettlementReceipt memory r, Presentation memory p) = _load(vm.readFile(_path("03-amount-mismatch")));
        SettlementConsumer c = _consumerAt(p, true);
        assertEq(_present(c, r, p), "amount-mismatch", "inflated");
        assertFalse(c.consumed(r.receiptId), "a refusal consumed the receipt");
        p.amount = r.amount;
        assertEq(_present(c, r, p), "", "as issued");
        assertEq(_present(c, r, p), "already-consumed", "again");
        assertEq(c.payments(), 1, "payments");
        assertEq(c.paid(r.asset), r.amount, "paid");

        SettlementConsumer control = new SettlementConsumer(false);
        assertEq(_present(control, r, p), "", "control");
        assertEq(_present(control, r, p), "", "control, again");
        assertEq(control.payments(), 2, "the control pays twice");
    }

    /// Vector 08's pair: with nothing consumed before, its receipt is accepted, and that consumes the
    /// authorization too. The same authorization under another fresh receiptId is then refused. (The
    /// pair was suggested in post 531 of the ERC-8004 discussion.)
    function test_ours_acceptance_consumes_the_authorization() public {
        (SettlementReceipt memory r, Presentation memory p) =
            _load(vm.readFile(_path("08-same-authorization-different-receipt")));
        assertTrue(r.hasAuthorizationId, "vector 08 names an authorization");
        SettlementConsumer c = _consumerAt(p, true);
        assertEq(_present(c, r, p), "", "first presentation");
        assertTrue(c.consumed(r.receiptId), "receipt consumed");
        assertTrue(c.authorizationConsumed(r.authorizationId), "authorization consumed");

        r.receiptId = sha256("another fresh receipt for the same authorization");
        assertEq(_present(c, r, p), "authorization-consumed", "fresh receiptId");
        assertFalse(c.consumed(r.receiptId), "a refusal consumed the receipt");
        assertEq(c.payments(), 1, "payments");
    }

    // ── one vector, two columns ──────────────────────────────────────────────

    function _runVector(uint256 index) internal {
        Vector memory v = _vectors()[index];
        string memory json = vm.readFile(_path(v.name));
        assertEq(sha256(bytes(json)), v.pin, "the file's bytes are not those published at 3811ced");
        assertEq(vm.parseJsonString(json, ".corpus"), "erc8004-settlement-replay", "corpus");
        assertEq(_number(json, ".version"), 1, "format version");
        assertEq(vm.parseJsonString(json, ".id"), v.name, "id matches the file name");
        // A field or a column this harness does not know must fail, not be skipped.
        // The two fields vector 08 added are optional; nothing else is.
        assertEq(
            vm.parseJsonKeys(json, ".priorState").length,
            vm.keyExistsJson(json, ".priorState.consumedAuthorizationIds") ? 2 : 1,
            "priorState fields"
        );
        assertEq(
            vm.parseJsonKeys(json, ".receipt").length,
            vm.keyExistsJson(json, ".receipt.authorizationId") ? 11 : 10,
            "receipt fields"
        );
        assertEq(vm.parseJsonKeys(json, ".presentation").length, 8, "presentation fields");
        assertEq(vm.parseJsonKeys(json, ".expected").length, 2, "columns");

        uint256 clean = vm.snapshotState();
        _runColumn(json, v.name, "control", false);
        vm.revertToState(clean);
        _runColumn(json, v.name, "settlementReplay", true);
    }

    function _runColumn(string memory json, string memory name, string memory column, bool applyProfile) internal {
        (SettlementReceipt memory r, Presentation memory p) = _load(json);
        SettlementConsumer c = _consumerAt(p, applyProfile);
        bytes32[] memory prior = vm.parseJsonBytes32Array(json, ".priorState.consumedReceiptIds");
        for (uint256 i; i < prior.length; i++) {
            c.seedConsumed(prior[i]);
        }
        if (vm.keyExistsJson(json, ".priorState.consumedAuthorizationIds")) {
            prior = vm.parseJsonBytes32Array(json, ".priorState.consumedAuthorizationIds");
            for (uint256 i; i < prior.length; i++) {
                c.seedAuthorizationConsumed(prior[i]);
            }
        }
        bool consumedBefore = c.consumed(r.receiptId);
        bool authorizationBefore = c.authorizationConsumed(r.authorizationId);

        string memory reason = _present(c, r, p);
        bool accepted = bytes(reason).length == 0;
        console.log(string.concat(name, ", ", column, ": ", accepted ? "accept" : string.concat("refuse, ", reason)));

        string memory what = string.concat(name, ", ", column, ": ");
        string memory e = string.concat(".expected.", column);
        assertEq(
            accepted ? "accept" : "refuse",
            vm.parseJsonString(json, string.concat(e, ".decision")),
            string.concat(what, "decision")
        );
        assertEq(reason, _reason(json, string.concat(e, ".reason")), string.concat(what, "reason"));

        // The profile: accepting consumes the receipt, and its authorization, together with the payment;
        // refusing does none of it.
        assertEq(c.consumed(r.receiptId), accepted || consumedBefore, string.concat(what, "consumed afterwards"));
        if (r.hasAuthorizationId) {
            assertEq(
                c.authorizationConsumed(r.authorizationId),
                accepted || authorizationBefore,
                string.concat(what, "authorization consumed afterwards")
            );
        }
        assertEq(c.payments(), accepted ? 1 : 0, string.concat(what, "payments"));
        assertEq(c.paid(p.asset), accepted ? p.amount : 0, string.concat(what, "paid"));
    }

    /// A fresh consumer at the address the receipt is presented to, on that chain, at that time.
    function _consumerAt(Presentation memory p, bool applyProfile) internal returns (SettlementConsumer) {
        vm.etch(p.consumer, address(new SettlementConsumer(applyProfile)).code);
        vm.chainId(p.chainId);
        vm.warp(p.presentedAt);
        return SettlementConsumer(p.consumer);
    }

    function _present(SettlementConsumer c, SettlementReceipt memory r, Presentation memory p)
        internal
        returns (string memory)
    {
        return c.present(r, p.registry, p.validator, p.agentId, p.asset, p.amount);
    }

    // ── reading a vector, strictly ───────────────────────────────────────────
    //
    // The profile's reference checker compares JSON values as they are written; this harness compares
    // decoded ones. The two agree only if each value has a single spelling, so the spelling is checked.

    function _load(string memory json) internal view returns (SettlementReceipt memory r, Presentation memory p) {
        r = SettlementReceipt({
            receiptId: _id(json, ".receipt.receiptId"),
            consumer: _address(json, ".receipt.consumer"),
            chainId: _number(json, ".receipt.chainId"),
            registry: _address(json, ".receipt.registry"),
            validator: _address(json, ".receipt.validator"),
            agentId: _number(json, ".receipt.agentId"),
            asset: _address(json, ".receipt.asset"),
            amount: _decimal(json, ".receipt.amount"),
            issuedAt: _number(json, ".receipt.issuedAt"),
            expiresAt: _number(json, ".receipt.expiresAt"),
            hasAuthorizationId: vm.keyExistsJson(json, ".receipt.authorizationId"),
            authorizationId: bytes32(0)
        });
        if (r.hasAuthorizationId) r.authorizationId = _id(json, ".receipt.authorizationId");
        p = Presentation({
            consumer: _address(json, ".presentation.consumer"),
            chainId: _number(json, ".presentation.chainId"),
            registry: _address(json, ".presentation.registry"),
            validator: _address(json, ".presentation.validator"),
            agentId: _number(json, ".presentation.agentId"),
            asset: _address(json, ".presentation.asset"),
            amount: _decimal(json, ".presentation.amount"),
            presentedAt: _number(json, ".presentation.presentedAt")
        });
    }

    /// 0x and 40 lowercase hex digits.
    function _address(string memory json, string memory key) internal pure returns (address a) {
        string memory s = vm.parseJsonString(json, key);
        assertEq(bytes(s).length, 42, string.concat("not 40 hex digits: ", key));
        a = vm.parseAddress(s);
        assertEq(s, vm.toLowercase(vm.toString(a)), string.concat("not lowercase: ", key));
    }

    /// 0x and 64 lowercase hex digits.
    function _id(string memory json, string memory key) internal pure returns (bytes32 v) {
        string memory s = vm.parseJsonString(json, key);
        assertEq(bytes(s).length, 66, string.concat("not 64 hex digits: ", key));
        v = vm.parseBytes32(s);
        assertEq(s, vm.toString(v), string.concat("not lowercase: ", key));
    }

    /// A JSON number. `vm.parseJsonUint` alone would also take a string.
    function _number(string memory json, string memory key) internal pure returns (uint256) {
        assertEq(vm.parseJson(json, key).length, 32, string.concat("not a JSON number: ", key));
        return vm.parseJsonUint(json, key);
    }

    /// A JSON string holding a decimal number without leading zeros.
    function _decimal(string memory json, string memory key) internal pure returns (uint256 n) {
        assertGt(vm.parseJson(json, key).length, 32, string.concat("not a JSON string: ", key));
        n = vm.parseJsonUint(json, key);
        assertEq(vm.parseJsonString(json, key), vm.toString(n), string.concat("not canonical decimal: ", key));
    }

    /// An empty string for JSON null. `vm.parseJsonString` reads null as the string "null", so the two
    /// are told apart by their encoding.
    function _reason(string memory json, string memory key) internal pure returns (string memory) {
        bytes memory raw = vm.parseJson(json, key);
        if (raw.length == 32) {
            assertEq(bytes32(raw), bytes32(0), string.concat("neither null nor a string: ", key));
            return "";
        }
        return abi.decode(raw, (string));
    }

    function _path(string memory name) internal pure returns (string memory) {
        return string.concat(DIR, name, ".json");
    }
}
