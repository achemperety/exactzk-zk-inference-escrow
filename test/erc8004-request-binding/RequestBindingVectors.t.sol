// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {ReferenceDeploy} from "../external/ReferenceDeploy.sol";
import {IdentityRegistryUpgradeable} from "lib/erc-8004-contracts/contracts/IdentityRegistryUpgradeable.sol";
import {ValidationRegistryUpgradeable} from "lib/erc-8004-contracts/contracts/ValidationRegistryUpgradeable.sol";
import {KeyedValidationRegistry} from "./KeyedValidationRegistry.sol";
import {PayloadBindingCheck, RequestDocument} from "./PayloadBindingCheck.sol";

/// Runs every vector in docs/test-vectors/erc8004-request-binding/ (format and expected results in
/// that folder's README) three times, each on fresh registries:
///
/// - `control`: the ERC-8004 reference Validation Registry (erc-8004/erc-8004-contracts at b9e466c,
///   `lib/erc-8004-contracts`) with a validator that answers by hash. This is the unmitigated case of
///   docs/erc8004-finding-repro.t.sol.
/// - `payloadBinding`, approach (a): the same reference registry; the validator applies
///   `PayloadBindingCheck` (ERC pull request 2314) before it answers.
/// - `keyedRegistry`, approach (b): `KeyedValidationRegistry`, written for this corpus, keyed by
///   `(agentId, requestHash)`; the validator answers by key, with no payload check, so that the
///   column shows what the registry change does on its own.
///
/// The Identity Registry is the reference one in all three. A validator whose policy is
/// `answers-anything` (one the copier controls) answers every request addressed to it in every
/// column. Each step's result, each validator decision and the final state are compared with the
/// vector's expectation for the column being run.
contract RequestBindingVectorsTest is Test {
    string internal constant DIR = "docs/test-vectors/erc8004-request-binding/";

    enum Setup {
        Control,
        PayloadBinding,
        KeyedRegistry
    }

    // State of the run in progress.
    string internal json;
    Setup internal setup;
    string internal column;
    IdentityRegistryUpgradeable internal identity;
    ValidationRegistryUpgradeable internal refRegistry;
    KeyedValidationRegistry internal keyed;
    uint256 internal runId;
    /// runId => validator => requests in its queue it has already handled.
    mapping(uint256 => mapping(address => uint256)) internal served;

    function _names() internal pure returns (string[7] memory) {
        return [
            "01-copied-hash-same-validator",
            "02-copier-chosen-validator",
            "03-distinct-hash-recovers",
            "04-open-registration",
            "05-missing-agent-id",
            "06-mismatched-chain-id",
            "07-mismatched-validator"
        ];
    }

    function test_01_copied_hash_same_validator() public {
        _runVector(_names()[0]);
    }

    function test_02_copier_chosen_validator() public {
        _runVector(_names()[1]);
    }

    function test_03_distinct_hash_recovers() public {
        _runVector(_names()[2]);
    }

    function test_04_open_registration() public {
        _runVector(_names()[3]);
    }

    function test_05_missing_agent_id() public {
        _runVector(_names()[4]);
    }

    function test_06_mismatched_chain_id() public {
        _runVector(_names()[5]);
    }

    function test_07_mismatched_validator() public {
        _runVector(_names()[6]);
    }

    /// A vector added to the folder without a test above would never run.
    function test_every_vector_in_the_folder_is_run() public view {
        string[] memory files = _jsonFiles();
        string[7] memory names = _names();
        assertEq(files.length, names.length, "number of .json files in the folder");
        for (uint256 i; i < names.length; i++) {
            bool found;
            for (uint256 j; j < files.length; j++) {
                if (_endsWith(files[j], string.concat("/", names[i], ".json"))) found = true;
            }
            assertTrue(found, string.concat("missing vector file ", names[i]));
        }
    }

    // ── one vector, three columns ────────────────────────────────────────────

    function _runVector(string memory name) internal {
        json = vm.readFile(string.concat(DIR, name, ".json"));
        assertEq(vm.parseJsonString(json, ".corpus"), "erc8004-request-binding", "corpus");
        assertEq(vm.parseJsonUint(json, ".version"), 1, "format version");
        assertEq(vm.parseJsonString(json, ".id"), name, "id matches the file name");
        _run(Setup.Control, "control");
        _run(Setup.PayloadBinding, "payloadBinding");
        _run(Setup.KeyedRegistry, "keyedRegistry");
    }

    function _run(Setup s, string memory col) internal {
        runId++;
        setup = s;
        column = col;
        (identity, refRegistry) = ReferenceDeploy.erc8004();
        keyed = s == Setup.KeyedRegistry
            ? new KeyedValidationRegistry(address(identity))
            : KeyedValidationRegistry(address(0));
        vm.chainId(vm.parseJsonUint(json, ".chainId"));
        _checkDocuments();

        for (uint256 i; vm.keyExistsJson(json, _at(".steps", i, "")); i++) {
            string memory op = vm.parseJsonString(json, _at(".steps", i, ".op"));
            if (_eq(op, "register")) _register(i);
            else if (_eq(op, "approveAll")) _approveAll(i);
            else if (_eq(op, "request")) _request(i);
            else if (_eq(op, "serve")) _serve(i);
            else if (_eq(op, "respond")) _respondDirectly(i);
            else revert(string.concat("unknown op ", op));
        }
        _checkFinalState();
    }

    /// Every document hashes to the request hash the vector gives for it.
    function _checkDocuments() internal view {
        string[] memory docs = vm.parseJsonKeys(json, ".documents");
        for (uint256 i; i < docs.length; i++) {
            assertEq(
                keccak256(bytes(_docText(docs[i]))),
                vm.parseJsonBytes32(json, string.concat(".documents.", docs[i], ".requestHash")),
                string.concat("requestHash of ", docs[i])
            );
        }
    }

    // ── steps ────────────────────────────────────────────────────────────────

    function _register(uint256 i) internal {
        address actor = _actor(vm.parseJsonString(json, _at(".steps", i, ".actor")));
        vm.prank(actor);
        uint256 agentId = identity.register();
        assertEq(agentId, vm.parseJsonUint(json, _at(".steps", i, ".agentId")), _msg(i, "agentId assigned"));
    }

    function _approveAll(uint256 i) internal {
        address owner = _actor(vm.parseJsonString(json, _at(".steps", i, ".actor")));
        address operator = _actor(vm.parseJsonString(json, _at(".steps", i, ".operator")));
        vm.prank(owner);
        identity.setApprovalForAll(operator, true);
    }

    function _request(uint256 i) internal {
        address actor = _actor(vm.parseJsonString(json, _at(".steps", i, ".actor")));
        address validator = _actor(vm.parseJsonString(json, _at(".steps", i, ".validator")));
        uint256 agentId = vm.parseJsonUint(json, _at(".steps", i, ".agentId"));
        bytes32 h = _docHash(vm.parseJsonString(json, _at(".steps", i, ".document")));
        string memory uri = vm.parseJsonString(json, _at(".steps", i, ".uri"));

        string memory result;
        vm.prank(actor);
        if (setup == Setup.KeyedRegistry) {
            try keyed.validationRequest(validator, agentId, uri, h) {
                result = "ok";
            } catch Error(string memory reason) {
                result = string.concat("revert:", reason);
            } catch {
                result = "revert:custom-error";
            }
        } else {
            try refRegistry.validationRequest(validator, agentId, uri, h) {
                result = "ok";
            } catch Error(string memory reason) {
                result = string.concat("revert:", reason);
            } catch {
                result = "revert:custom-error";
            }
        }
        assertEq(
            result, vm.parseJsonString(json, _at(".steps", i, string.concat(".expect.", column))), _msg(i, "request")
        );
    }

    /// The validator handles, in the registry's order, every request addressed to it that it has not
    /// handled yet in this run, and decides for each whether to answer.
    function _serve(uint256 i) internal {
        string memory name = vm.parseJsonString(json, _at(".steps", i, ".validator"));
        address v = _actor(name);
        string memory policy = vm.parseJsonString(json, string.concat(".validators.", name, ".policy"));
        uint8 response = uint8(vm.parseJsonUint(json, string.concat(".validators.", name, ".response")));
        string memory tag = vm.parseJsonString(json, string.concat(".validators.", name, ".tag"));

        (uint256[] memory agentIds, bytes32[] memory hashes) = _queue(v);
        string memory expect = _at(".steps", i, string.concat(".expect.", column));
        uint256 k;
        for (uint256 q = served[runId][v]; q < hashes.length; q++) {
            string memory e = _at(expect, k, "");
            assertTrue(vm.keyExistsJson(json, e), _msg(i, "more requests in the queue than expected"));
            string memory doc = _docByHash(hashes[q]);
            string memory decision = _decide(policy, v, hashes[q], doc);
            if (_eq(decision, "respond")) _respond(v, agentIds[q], hashes[q], response, tag);

            assertEq(agentIds[q], vm.parseJsonUint(json, string.concat(e, ".agentId")), _msg(i, "queue agentId"));
            assertEq(doc, vm.parseJsonString(json, string.concat(e, ".document")), _msg(i, "queue document"));
            assertEq(decision, vm.parseJsonString(json, string.concat(e, ".decision")), _msg(i, "decision"));
            k++;
        }
        assertFalse(vm.keyExistsJson(json, _at(expect, k, "")), _msg(i, "fewer requests in the queue than expected"));
        served[runId][v] = hashes.length;
    }

    /// The validator calls `validationResponse` for one request without consulting its policy, as
    /// in the original reproduction, to show whether the registry lets it answer at all.
    function _respondDirectly(uint256 i) internal {
        string memory name = vm.parseJsonString(json, _at(".steps", i, ".validator"));
        address v = _actor(name);
        uint256 agentId = vm.parseJsonUint(json, _at(".steps", i, ".agentId"));
        bytes32 h = _docHash(vm.parseJsonString(json, _at(".steps", i, ".document")));
        uint8 response = uint8(vm.parseJsonUint(json, string.concat(".validators.", name, ".response")));
        string memory tag = vm.parseJsonString(json, string.concat(".validators.", name, ".tag"));

        string memory result;
        vm.prank(v);
        if (setup == Setup.KeyedRegistry) {
            try keyed.validationResponse(agentId, h, response, "", bytes32(0), tag) {
                result = "ok";
            } catch Error(string memory reason) {
                result = string.concat("revert:", reason);
            }
        } else {
            try refRegistry.validationResponse(h, response, "", bytes32(0), tag) {
                result = "ok";
            } catch Error(string memory reason) {
                result = string.concat("revert:", reason);
            }
        }
        assertEq(
            result, vm.parseJsonString(json, _at(".steps", i, string.concat(".expect.", column))), _msg(i, "respond")
        );
    }

    function _decide(string memory policy, address v, bytes32 h, string memory doc)
        internal
        view
        returns (string memory)
    {
        if (_eq(policy, "answers-anything")) return "respond";
        require(_eq(policy, "under-test"), string.concat("unknown policy ", policy));
        // The document was found by its hash, so it matches the request hash; a validator that answers
        // by hash checks nothing else.
        if (setup != Setup.PayloadBinding) return "respond";
        (, uint256 storedAgentId,,,,) = refRegistry.getValidationStatus(h);
        string memory r = PayloadBindingCheck.refusal(_parse(doc), storedAgentId, block.chainid, v);
        return bytes(r).length == 0 ? "respond" : string.concat("refuse:", r);
    }

    function _respond(address v, uint256 agentId, bytes32 h, uint8 response, string memory tag) internal {
        vm.prank(v);
        if (setup == Setup.KeyedRegistry) keyed.validationResponse(agentId, h, response, "", bytes32(0), tag);
        else refRegistry.validationResponse(h, response, "", bytes32(0), tag);
    }

    function _queue(address v) internal view returns (uint256[] memory agentIds, bytes32[] memory hashes) {
        if (setup == Setup.KeyedRegistry) {
            KeyedValidationRegistry.Key[] memory keys = keyed.getValidatorRequests(v);
            agentIds = new uint256[](keys.length);
            hashes = new bytes32[](keys.length);
            for (uint256 i; i < keys.length; i++) {
                (agentIds[i], hashes[i]) = (keys[i].agentId, keys[i].requestHash);
            }
        } else {
            hashes = refRegistry.getValidatorRequests(v);
            agentIds = new uint256[](hashes.length);
            for (uint256 i; i < hashes.length; i++) {
                (, agentIds[i],,,,) = refRegistry.getValidationStatus(hashes[i]);
            }
        }
    }

    // ── final state ──────────────────────────────────────────────────────────

    function _checkFinalState() internal view {
        string memory base = string.concat(".final.", column);

        for (uint256 i; vm.keyExistsJson(json, _at(string.concat(base, ".summaries"), i, "")); i++) {
            string memory e = _at(string.concat(base, ".summaries"), i, "");
            uint256 agentId = vm.parseJsonUint(json, string.concat(e, ".agentId"));
            address[] memory validators = _actorList(string.concat(e, ".validators"));
            (uint64 count, uint8 avg) = setup == Setup.KeyedRegistry
                ? keyed.getSummary(agentId, validators, "")
                : refRegistry.getSummary(agentId, validators, "");
            string memory what = string.concat(column, ": summary of agent ", vm.toString(agentId));
            assertEq(count, vm.parseJsonUint(json, string.concat(e, ".count")), string.concat(what, ", count"));
            assertEq(avg, vm.parseJsonUint(json, string.concat(e, ".avg")), string.concat(what, ", average"));
        }

        for (uint256 i; vm.keyExistsJson(json, _at(string.concat(base, ".requests"), i, "")); i++) {
            string memory e = _at(string.concat(base, ".requests"), i, "");
            uint256 agentId = vm.parseJsonUint(json, string.concat(e, ".agentId"));
            string memory doc = vm.parseJsonString(json, string.concat(e, ".document"));
            assertEq(
                _state(agentId, _docHash(doc)),
                vm.parseJsonString(json, string.concat(e, ".state")),
                string.concat(column, ": request of agent ", vm.toString(agentId), " for ", doc)
            );
        }

        for (uint256 i; vm.keyExistsJson(json, _at(string.concat(base, ".lists"), i, "")); i++) {
            string memory e = _at(string.concat(base, ".lists"), i, "");
            uint256 agentId = vm.parseJsonUint(json, string.concat(e, ".agentId"));
            bytes32[] memory listed = setup == Setup.KeyedRegistry
                ? keyed.getAgentValidations(agentId)
                : refRegistry.getAgentValidations(agentId);
            string memory what = string.concat(column, ": requests listed under agent ", vm.toString(agentId));
            uint256 n;
            for (; vm.keyExistsJson(json, _at(string.concat(e, ".documents"), n, "")); n++) {
                string memory doc = vm.parseJsonString(json, _at(string.concat(e, ".documents"), n, ""));
                assertTrue(n < listed.length, what);
                assertEq(listed[n], _docHash(doc), what);
            }
            assertEq(listed.length, n, what);
        }
    }

    /// "absent", "pending" or "responded:<response>" for the request of `agentId` with hash `h`. On the
    /// reference registry a request is that agent's only if the record under `h` names it. Every
    /// validator in the corpus answers with a non-empty tag, and a request starts with an empty one.
    function _state(uint256 agentId, bytes32 h) internal view returns (string memory) {
        uint256 stored;
        uint8 response;
        string memory tag;
        if (setup == Setup.KeyedRegistry) {
            try keyed.getValidationStatus(agentId, h) returns (address, uint8 r, bytes32, string memory t, uint256) {
                (stored, response, tag) = (agentId, r, t);
            } catch {
                return "absent";
            }
        } else {
            try refRegistry.getValidationStatus(h) returns (
                address, uint256 a, uint8 r, bytes32, string memory t, uint256
            ) {
                (stored, response, tag) = (a, r, t);
            } catch {
                return "absent";
            }
            if (stored != agentId) return "absent";
        }
        return bytes(tag).length == 0 ? "pending" : string.concat("responded:", vm.toString(uint256(response)));
    }

    // ── vector data ──────────────────────────────────────────────────────────

    function _actor(string memory name) internal view returns (address) {
        return vm.parseJsonAddress(json, string.concat(".actors.", name));
    }

    function _actorList(string memory key) internal view returns (address[] memory list) {
        uint256 n;
        while (vm.keyExistsJson(json, _at(key, n, ""))) n++;
        list = new address[](n);
        for (uint256 i; i < n; i++) {
            list[i] = _actor(vm.parseJsonString(json, _at(key, i, "")));
        }
    }

    function _docText(string memory doc) internal view returns (string memory) {
        return vm.parseJsonString(json, string.concat(".documents.", doc, ".text"));
    }

    function _docHash(string memory doc) internal view returns (bytes32) {
        return keccak256(bytes(_docText(doc)));
    }

    function _docByHash(bytes32 h) internal view returns (string memory) {
        string[] memory docs = vm.parseJsonKeys(json, ".documents");
        for (uint256 i; i < docs.length; i++) {
            if (_docHash(docs[i]) == h) return docs[i];
        }
        revert("no document for a request hash in the queue");
    }

    /// The fields a payload-binding validator reads from the document, which is itself JSON.
    function _parse(string memory doc) internal view returns (RequestDocument memory d) {
        string memory text = _docText(doc);
        d.hasAgentId = vm.keyExistsJson(text, ".agentId");
        if (d.hasAgentId) d.agentId = vm.parseJsonUint(text, ".agentId");
        d.hasChainId = vm.keyExistsJson(text, ".chainId");
        if (d.hasChainId) d.chainId = vm.parseJsonUint(text, ".chainId");
        d.hasValidator = vm.keyExistsJson(text, ".validator");
        if (d.hasValidator) d.validator = vm.parseJsonAddress(text, ".validator");
    }

    // ── helpers ──────────────────────────────────────────────────────────────

    function _jsonFiles() internal view returns (string[] memory files) {
        VmSafe.DirEntry[] memory entries = vm.readDir(DIR);
        files = new string[](entries.length);
        uint256 n;
        for (uint256 i; i < entries.length; i++) {
            if (!entries[i].isDir && _endsWith(entries[i].path, ".json")) files[n++] = entries[i].path;
        }
        assembly {
            mstore(files, n)
        }
    }

    function _at(string memory key, uint256 i, string memory rest) internal pure returns (string memory) {
        return string.concat(key, "[", vm.toString(i), "]", rest);
    }

    function _msg(uint256 step, string memory what) internal view returns (string memory) {
        return string.concat(column, ": step ", vm.toString(step), ", ", what);
    }

    function _eq(string memory a, string memory b) internal pure returns (bool) {
        return keccak256(bytes(a)) == keccak256(bytes(b));
    }

    function _endsWith(string memory s, string memory suffix) internal pure returns (bool) {
        bytes memory a = bytes(s);
        bytes memory b = bytes(suffix);
        if (b.length > a.length) return false;
        for (uint256 i; i < b.length; i++) {
            if (a[a.length - b.length + i] != b[i]) return false;
        }
        return true;
    }
}
