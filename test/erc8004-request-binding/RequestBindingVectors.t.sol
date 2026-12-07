// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {ReferenceDeploy} from "../external/ReferenceDeploy.sol";
import {IdentityRegistryUpgradeable} from "lib/erc-8004-contracts/contracts/IdentityRegistryUpgradeable.sol";
import {ValidationRegistryUpgradeable} from "lib/erc-8004-contracts/contracts/ValidationRegistryUpgradeable.sol";
import {KeyedValidationRegistry} from "./KeyedValidationRegistry.sol";
import {PayloadBindingCheck, RequestDocument} from "./PayloadBindingCheck.sol";
import {CombinedProfileCheck} from "./CombinedProfileCheck.sol";
import {CanonicalDocumentReader} from "./CanonicalDocumentReader.sol";

/// Runs every vector in docs/test-vectors/erc8004-request-binding/ (format and expected results in
/// that folder's README) four times, each on fresh registries:
///
/// - `control`: the ERC-8004 reference Validation Registry (erc-8004/erc-8004-contracts at b9e466c,
///   `lib/erc-8004-contracts`) with a validator that answers by hash. This is the unmitigated case of
///   docs/erc8004-finding-repro.t.sol.
/// - `payloadBinding`, approach (a): the same reference registry; the validator applies
///   `PayloadBindingCheck` (ERC pull request 2314) before it answers.
/// - `keyedRegistry`, approach (b): `KeyedValidationRegistry`, written for this corpus, keyed by
///   `(agentId, requestHash)`; the validator answers by key, with no payload check, so that the
///   column shows what the registry change does on its own.
/// - `combined`: the profile `erc8004.request-binding.combined-v0` from an independent review of this
///   corpus: `KeyedValidationRegistry`, and a validator that applies `CombinedProfileCheck`. Its
///   expected outcomes are not in the vector files but in `combined-v0/combined-v0.json`, which
///   pins each vector file by SHA-256. Its controls, scenarios of their own, are in
///   `combined-v0/combined-v0-controls.json`. Since a second independent review (of combined-v0 at
///   9bd81c0) the validator reads documents with `CanonicalDocumentReader`, as the proposed
///   `combined-v1/combined-v1.json` admits them; every combined-v0 expectation still holds under it,
///   and `combined-v1/combined-v1-controls.json` adds the cases that tell the two readings apart.
///
/// Two checks on different code paths bind the vector files to their published bytes: each
/// combined-v0 entry's `vectorSha256` (in `_runVector`), and
/// `test_vector_files_match_provenance_pins`, which recomputes every file of the corpus against
/// provenance/TEST_VECTORS.sha256.
///
/// The Identity Registry is the reference one in every column. A validator whose policy is
/// `answers-anything` (one the copier controls) answers every request addressed to it in every
/// column. Each step's result, each validator decision and the final state are compared with the
/// expectation for the column being run.
contract RequestBindingVectorsTest is Test {
    string internal constant DIR = "docs/test-vectors/erc8004-request-binding/";
    string internal constant COMBINED_DIR = "docs/test-vectors/erc8004-request-binding/combined-v0/";
    string internal constant COMBINED = "docs/test-vectors/erc8004-request-binding/combined-v0/combined-v0.json";
    string internal constant CONTROLS =
        "docs/test-vectors/erc8004-request-binding/combined-v0/combined-v0-controls.json";
    string internal constant V1_DIR = "docs/test-vectors/erc8004-request-binding/combined-v1/";
    string internal constant V1 = "docs/test-vectors/erc8004-request-binding/combined-v1/combined-v1.json";
    string internal constant V1_CONTROLS =
        "docs/test-vectors/erc8004-request-binding/combined-v1/combined-v1-controls.json";
    string internal constant PINS = "provenance/TEST_VECTORS.sha256";

    enum Setup {
        Control,
        PayloadBinding,
        KeyedRegistry,
        Combined
    }

    // State of the run in progress. The scenario (actors, documents, steps) is read from `json` under
    // the JSON path prefix `root`. Expectations are read from `expJson`: under
    // `<root>.steps[i].expect.<column>` and `<root>.final.<column>` when `inlineExpect`, otherwise
    // under `<expRoot>.steps[i]` and `<expRoot>.final`.
    string internal json;
    string internal root;
    string internal expJson;
    string internal expRoot;
    bool internal inlineExpect;
    string internal label;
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
        _runVector(0);
    }

    function test_02_copier_chosen_validator() public {
        _runVector(1);
    }

    function test_03_distinct_hash_recovers() public {
        _runVector(2);
    }

    function test_04_open_registration() public {
        _runVector(3);
    }

    function test_05_missing_agent_id() public {
        _runVector(4);
    }

    function test_06_mismatched_chain_id() public {
        _runVector(5);
    }

    function test_07_mismatched_validator() public {
        _runVector(6);
    }

    /// Every control of combined-v0, each on fresh registries, in the combined column only.
    function test_combined_v0_controls() public {
        _runControls(CONTROLS, "erc8004.request-binding.combined-v0");
    }

    /// The controls of combined-v1, one test each: the cases the second review found (a number given
    /// as a string, a duplicate spelled with an escape, a same-named member of a nested object) and
    /// their neighbours.
    function test_combined_v1_P6_nested_same_named_member() public {
        _runV1Control(0);
    }

    function test_combined_v1_P7_escaped_name_once() public {
        _runV1Control(1);
    }

    function test_combined_v1_N6_agent_id_as_string() public {
        _runV1Control(2);
    }

    function test_combined_v1_N7_chain_id_as_string() public {
        _runV1Control(3);
    }

    function test_combined_v1_N8_escaped_duplicate_agent_id() public {
        _runV1Control(4);
    }

    function test_combined_v1_N9_agent_id_with_fraction() public {
        _runV1Control(5);
    }

    function test_combined_v1_N10_escaped_duplicate_validator() public {
        _runV1Control(6);
    }

    function _v1ControlIds() internal pure returns (string[7] memory) {
        return [
            "P6-nested-same-named-member",
            "P7-escaped-name-once",
            "N6-agent-id-as-string",
            "N7-chain-id-as-string",
            "N8-escaped-duplicate-agent-id",
            "N9-agent-id-with-fraction",
            "N10-escaped-duplicate-validator"
        ];
    }

    /// A control added to combined-v1-controls.json without a test above would never run.
    function test_combined_v1_every_control_is_run() public view {
        string memory controls = vm.readFile(V1_CONTROLS);
        string[7] memory want = _v1ControlIds();
        assertEq(vm.parseJsonUint(controls, ".count"), want.length, "count");
        for (uint256 k; k < want.length; k++) {
            assertEq(vm.parseJsonString(controls, _at(".controls", k, ".id")), want[k], "control order");
        }
        assertFalse(vm.keyExistsJson(controls, _at(".controls", want.length, "")), "more controls than tests");
    }

    function _runV1Control(uint256 k) internal {
        string memory controls = vm.readFile(V1_CONTROLS);
        assertEq(vm.parseJsonString(controls, ".profile"), "erc8004.request-binding.combined-v1", "profile");
        assertEq(vm.parseJsonUint(controls, ".version"), 1, "format version");
        json = controls;
        root = _at(".controls", k, "");
        expJson = controls;
        inlineExpect = true;
        label = vm.parseJsonString(controls, string.concat(root, ".id"));
        assertEq(label, _v1ControlIds()[k], "control id");
        _run(Setup.Combined, "combined");
    }

    function _runControls(string memory path, string memory profile) internal {
        string memory controls = vm.readFile(path);
        assertEq(vm.parseJsonString(controls, ".profile"), profile, "profile");
        assertEq(vm.parseJsonUint(controls, ".version"), 1, "format version");
        uint256 n;
        for (; vm.keyExistsJson(controls, _at(".controls", n, "")); n++) {
            json = controls;
            root = _at(".controls", n, "");
            expJson = controls;
            inlineExpect = true;
            label = vm.parseJsonString(controls, string.concat(root, ".id"));
            _run(Setup.Combined, "combined");
        }
        assertEq(n, vm.parseJsonUint(controls, ".count"), "number of controls");
    }

    /// The second integrity check, independent of the `vectorSha256` entries of combined-v0.json:
    /// every `.json` file of the corpus (this folder, combined-v0/ and combined-v1/) is listed in
    /// provenance/TEST_VECTORS.sha256, and its bytes hash to the value listed there.
    function test_vector_files_match_provenance_pins() public view {
        string[] memory lines = vm.split(vm.readFile(PINS), "\n");
        string[] memory pinned = new string[](lines.length);
        uint256 n;
        for (uint256 i; i < lines.length; i++) {
            string memory line = vm.trim(lines[i]);
            if (bytes(line).length == 0) continue;
            string[] memory parts = vm.split(line, "  ");
            assertEq(parts.length, 2, string.concat("malformed line in ", PINS));
            if (!_startsWith(parts[1], DIR)) continue;
            assertEq(
                sha256(bytes(vm.readFile(parts[1]))),
                vm.parseBytes32(string.concat("0x", parts[0])),
                string.concat("bytes differ from ", PINS, ": ", parts[1])
            );
            pinned[n++] = parts[1];
        }
        string[3] memory dirs = [DIR, COMBINED_DIR, V1_DIR];
        uint256 files;
        for (uint256 d; d < dirs.length; d++) {
            string[] memory found = _jsonFiles(dirs[d]);
            for (uint256 j; j < found.length; j++) {
                string memory want = string.concat(dirs[d], _fileName(found[j]));
                bool listed;
                for (uint256 k; k < n; k++) {
                    if (_eq(pinned[k], want)) listed = true;
                }
                assertTrue(listed, string.concat("not pinned in ", PINS, ": ", want));
                files++;
            }
        }
        assertEq(n, files, "pins for files that are not in the corpus");
    }

    /// combined-v1 is a profile file: it names the outcome file it keeps for the seven vectors,
    /// combined-v0.json, by SHA-256, and its folder holds the profile and its controls only.
    function test_combined_v1_profile_file() public view {
        string memory v1 = vm.readFile(V1);
        assertEq(vm.parseJsonString(v1, ".profile"), "erc8004.request-binding.combined-v1", "profile");
        assertEq(vm.parseJsonString(v1, ".sevenVectorOutcomes.file"), "combined-v0/combined-v0.json", "outcome file");
        assertEq(
            sha256(bytes(vm.readFile(COMBINED))),
            vm.parseJsonBytes32(v1, ".sevenVectorOutcomes.sha256"),
            "combined-v1 names another version of combined-v0.json"
        );
        string[] memory files = _jsonFiles(V1_DIR);
        assertEq(files.length, 2, "number of .json files in combined-v1/");
        for (uint256 j; j < files.length; j++) {
            string memory f = _fileName(files[j]);
            assertTrue(
                _eq(f, "combined-v1.json") || _eq(f, "combined-v1-controls.json"), string.concat("unexpected file ", f)
            );
        }
    }

    /// A vector added to the folder without a test above would never run.
    function test_every_vector_in_the_folder_is_run() public view {
        string[] memory files = _jsonFiles(DIR);
        string[7] memory names = _names();
        assertEq(files.length, names.length, "number of .json files in the folder");
        for (uint256 i; i < names.length; i++) {
            bool found;
            for (uint256 j; j < files.length; j++) {
                if (_eq(_fileName(files[j]), string.concat(names[i], ".json"))) found = true;
            }
            assertTrue(found, string.concat("missing vector file ", names[i]));
        }
    }

    /// The combined profile's folder holds its two files, and its outcome file covers the seven
    /// vectors, in order.
    function test_combined_v0_covers_every_vector() public view {
        string[] memory files = _jsonFiles(COMBINED_DIR);
        assertEq(files.length, 2, "number of .json files in combined-v0/");
        for (uint256 j; j < files.length; j++) {
            string memory f = _fileName(files[j]);
            assertTrue(
                _eq(f, "combined-v0.json") || _eq(f, "combined-v0-controls.json"), string.concat("unexpected file ", f)
            );
        }
        string memory c = vm.readFile(COMBINED);
        string[7] memory names = _names();
        for (uint256 k; k < names.length; k++) {
            assertEq(vm.parseJsonString(c, _at(".vectors", k, ".id")), names[k], "vector order");
        }
        assertFalse(vm.keyExistsJson(c, _at(".vectors", names.length, "")), "more vectors than files");
    }

    /// The folder guard compares file names, whatever separator `vm.readDir` puts in the path
    /// (Windows returns backslashes; reported in the independent review of this corpus).
    function test_file_names_are_read_after_either_separator() public pure {
        assertEq(_fileName("docs/test-vectors/erc8004-request-binding/01-x.json"), "01-x.json");
        assertEq(_fileName("C:\\repo\\docs\\test-vectors\\erc8004-request-binding\\01-x.json"), "01-x.json");
        assertEq(_fileName("C:\\repo/docs\\mixed/01-x.json"), "01-x.json");
        assertEq(_fileName("01-x.json"), "01-x.json");
    }

    // ── one vector, four columns ─────────────────────────────────────────────

    function _runVector(uint256 index) internal {
        string memory name = _names()[index];
        string memory path = string.concat(DIR, name, ".json");
        json = vm.readFile(path);
        root = "";
        label = name;
        assertEq(vm.parseJsonString(json, ".corpus"), "erc8004-request-binding", "corpus");
        assertEq(vm.parseJsonUint(json, ".version"), 1, "format version");
        assertEq(vm.parseJsonString(json, ".id"), name, "id matches the file name");

        expJson = json;
        inlineExpect = true;
        _run(Setup.Control, "control");
        _run(Setup.PayloadBinding, "payloadBinding");
        _run(Setup.KeyedRegistry, "keyedRegistry");

        // The combined column's expectations come from combined-v0.json, for exactly these bytes.
        expJson = vm.readFile(COMBINED);
        assertEq(vm.parseJsonString(expJson, ".profile"), "erc8004.request-binding.combined-v0", "profile");
        expRoot = _at(".vectors", index, "");
        assertEq(vm.parseJsonString(expJson, string.concat(expRoot, ".id")), name, "combined-v0 entry");
        assertEq(
            sha256(bytes(json)),
            vm.parseJsonBytes32(expJson, string.concat(expRoot, ".vectorSha256")),
            "combined-v0 was written for another version of this vector file"
        );
        uint256 steps;
        while (vm.keyExistsJson(json, _at(".steps", steps, ""))) steps++;
        assertTrue(vm.keyExistsJson(expJson, _at(string.concat(expRoot, ".steps"), steps - 1, "")), "too few steps");
        assertFalse(vm.keyExistsJson(expJson, _at(string.concat(expRoot, ".steps"), steps, "")), "too many steps");
        inlineExpect = false;
        _run(Setup.Combined, "combined");
    }

    function _run(Setup s, string memory col) internal {
        runId++;
        setup = s;
        column = col;
        (identity, refRegistry) = ReferenceDeploy.erc8004();
        keyed = s == Setup.KeyedRegistry || s == Setup.Combined
            ? new KeyedValidationRegistry(address(identity))
            : KeyedValidationRegistry(address(0));
        vm.chainId(vm.parseJsonUint(json, _p(".chainId")));
        _checkDocuments();

        for (uint256 i; vm.keyExistsJson(json, _at(_p(".steps"), i, "")); i++) {
            string memory op = vm.parseJsonString(json, _at(_p(".steps"), i, ".op"));
            if (_eq(op, "register")) _register(i);
            else if (_eq(op, "approveAll")) _approveAll(i);
            else if (_eq(op, "request")) _request(i);
            else if (_eq(op, "serve")) _serve(i);
            else if (_eq(op, "respond")) _respondDirectly(i);
            else revert(string.concat("unknown op ", op));
        }
        _checkFinalState();
    }

    /// Every document hashes to the request hash the scenario gives for it.
    function _checkDocuments() internal view {
        string[] memory docs = vm.parseJsonKeys(json, _p(".documents"));
        for (uint256 i; i < docs.length; i++) {
            assertEq(
                keccak256(bytes(_docText(docs[i]))),
                vm.parseJsonBytes32(json, _p(string.concat(".documents.", docs[i], ".requestHash"))),
                string.concat(label, ": requestHash of ", docs[i])
            );
        }
    }

    // ── steps ────────────────────────────────────────────────────────────────

    function _step(uint256 i, string memory field) internal view returns (string memory) {
        return vm.parseJsonString(json, _at(_p(".steps"), i, field));
    }

    function _register(uint256 i) internal {
        address actor = _actor(_step(i, ".actor"));
        vm.prank(actor);
        uint256 agentId = identity.register();
        assertEq(agentId, vm.parseJsonUint(json, _at(_p(".steps"), i, ".agentId")), _msg(i, "agentId assigned"));
    }

    function _approveAll(uint256 i) internal {
        address owner = _actor(_step(i, ".actor"));
        address operator = _actor(_step(i, ".operator"));
        vm.prank(owner);
        identity.setApprovalForAll(operator, true);
    }

    function _request(uint256 i) internal {
        address actor = _actor(_step(i, ".actor"));
        address validator = _actor(_step(i, ".validator"));
        uint256 agentId = vm.parseJsonUint(json, _at(_p(".steps"), i, ".agentId"));
        bytes32 h = _docHash(_step(i, ".document"));
        string memory uri = _step(i, ".uri");

        string memory result;
        vm.prank(actor);
        if (_keyedSetup()) {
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
        assertEq(result, vm.parseJsonString(expJson, _stepExpect(i)), _msg(i, "request"));
    }

    /// The validator handles, in the registry's order, every request addressed to it that it has not
    /// handled yet in this run, and decides for each whether to answer.
    function _serve(uint256 i) internal {
        string memory name = _step(i, ".validator");
        address v = _actor(name);
        string memory policy = vm.parseJsonString(json, _p(string.concat(".validators.", name, ".policy")));
        uint8 response = uint8(vm.parseJsonUint(json, _p(string.concat(".validators.", name, ".response"))));
        string memory tag = vm.parseJsonString(json, _p(string.concat(".validators.", name, ".tag")));

        (uint256[] memory agentIds, bytes32[] memory hashes) = _queue(v);
        string memory expect = _stepExpect(i);
        uint256 k;
        for (uint256 q = served[runId][v]; q < hashes.length; q++) {
            string memory e = _at(expect, k, "");
            assertTrue(vm.keyExistsJson(expJson, e), _msg(i, "more requests in the queue than expected"));
            string memory doc = _docByHash(hashes[q]);
            string memory decision = _decide(policy, v, agentIds[q], hashes[q], doc);
            if (_eq(decision, "respond")) _respond(v, agentIds[q], hashes[q], response, tag);

            assertEq(agentIds[q], vm.parseJsonUint(expJson, string.concat(e, ".agentId")), _msg(i, "queue agentId"));
            assertEq(doc, vm.parseJsonString(expJson, string.concat(e, ".document")), _msg(i, "queue document"));
            assertEq(decision, vm.parseJsonString(expJson, string.concat(e, ".decision")), _msg(i, "decision"));
            k++;
        }
        assertFalse(vm.keyExistsJson(expJson, _at(expect, k, "")), _msg(i, "fewer requests in the queue than expected"));
        served[runId][v] = hashes.length;
    }

    /// The validator calls `validationResponse` for one request without consulting its policy, as
    /// in the original reproduction, to show whether the registry lets it answer at all.
    function _respondDirectly(uint256 i) internal {
        string memory name = _step(i, ".validator");
        address v = _actor(name);
        uint256 agentId = vm.parseJsonUint(json, _at(_p(".steps"), i, ".agentId"));
        bytes32 h = _docHash(_step(i, ".document"));
        uint8 response = uint8(vm.parseJsonUint(json, _p(string.concat(".validators.", name, ".response"))));
        string memory tag = vm.parseJsonString(json, _p(string.concat(".validators.", name, ".tag")));

        string memory result;
        vm.prank(v);
        if (_keyedSetup()) {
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
        assertEq(result, vm.parseJsonString(expJson, _stepExpect(i)), _msg(i, "respond"));
    }

    function _decide(string memory policy, address v, uint256 keyAgentId, bytes32 h, string memory doc)
        internal
        view
        returns (string memory r)
    {
        if (_eq(policy, "answers-anything")) return "respond";
        require(_eq(policy, "under-test"), string.concat("unknown policy ", policy));
        if (setup == Setup.PayloadBinding) {
            (, uint256 storedAgentId,,,,) = refRegistry.getValidationStatus(h);
            r = PayloadBindingCheck.refusal(_parse(doc), storedAgentId, block.chainid, v);
        } else if (setup == Setup.Combined) {
            (bool parsed, RequestDocument memory d) = _parseStrict(doc);
            r = CombinedProfileCheck.refusal(parsed, d, keyAgentId, block.chainid, v);
        } else {
            // The document was found by its hash, so it matches the request hash; a validator that
            // answers by hash or by key checks nothing else.
            return "respond";
        }
        return bytes(r).length == 0 ? "respond" : string.concat("refuse:", r);
    }

    function _respond(address v, uint256 agentId, bytes32 h, uint8 response, string memory tag) internal {
        vm.prank(v);
        if (_keyedSetup()) keyed.validationResponse(agentId, h, response, "", bytes32(0), tag);
        else refRegistry.validationResponse(h, response, "", bytes32(0), tag);
    }

    function _queue(address v) internal view returns (uint256[] memory agentIds, bytes32[] memory hashes) {
        if (_keyedSetup()) {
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
        string memory base = inlineExpect ? _p(string.concat(".final.", column)) : string.concat(expRoot, ".final");

        for (uint256 i; vm.keyExistsJson(expJson, _at(string.concat(base, ".summaries"), i, "")); i++) {
            string memory e = _at(string.concat(base, ".summaries"), i, "");
            uint256 agentId = vm.parseJsonUint(expJson, string.concat(e, ".agentId"));
            address[] memory validators = _actorList(string.concat(e, ".validators"));
            (uint64 count, uint8 avg) = _keyedSetup()
                ? keyed.getSummary(agentId, validators, "")
                : refRegistry.getSummary(agentId, validators, "");
            string memory what = string.concat(_where(), "summary of agent ", vm.toString(agentId));
            assertEq(count, vm.parseJsonUint(expJson, string.concat(e, ".count")), string.concat(what, ", count"));
            assertEq(avg, vm.parseJsonUint(expJson, string.concat(e, ".avg")), string.concat(what, ", average"));
        }

        for (uint256 i; vm.keyExistsJson(expJson, _at(string.concat(base, ".requests"), i, "")); i++) {
            string memory e = _at(string.concat(base, ".requests"), i, "");
            uint256 agentId = vm.parseJsonUint(expJson, string.concat(e, ".agentId"));
            string memory doc = vm.parseJsonString(expJson, string.concat(e, ".document"));
            assertEq(
                _state(agentId, _docHash(doc)),
                vm.parseJsonString(expJson, string.concat(e, ".state")),
                string.concat(_where(), "request of agent ", vm.toString(agentId), " for ", doc)
            );
        }

        for (uint256 i; vm.keyExistsJson(expJson, _at(string.concat(base, ".lists"), i, "")); i++) {
            string memory e = _at(string.concat(base, ".lists"), i, "");
            uint256 agentId = vm.parseJsonUint(expJson, string.concat(e, ".agentId"));
            bytes32[] memory listed =
                _keyedSetup() ? keyed.getAgentValidations(agentId) : refRegistry.getAgentValidations(agentId);
            string memory what = string.concat(_where(), "requests listed under agent ", vm.toString(agentId));
            uint256 n;
            for (; vm.keyExistsJson(expJson, _at(string.concat(e, ".documents"), n, "")); n++) {
                string memory doc = vm.parseJsonString(expJson, _at(string.concat(e, ".documents"), n, ""));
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
        if (_keyedSetup()) {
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

    // ── scenario data ────────────────────────────────────────────────────────

    function _p(string memory suffix) internal view returns (string memory) {
        return string.concat(root, suffix);
    }

    function _stepExpect(uint256 i) internal view returns (string memory) {
        return inlineExpect
            ? _at(_p(".steps"), i, string.concat(".expect.", column))
            : _at(string.concat(expRoot, ".steps"), i, "");
    }

    function _keyedSetup() internal view returns (bool) {
        return setup == Setup.KeyedRegistry || setup == Setup.Combined;
    }

    function _actor(string memory name) internal view returns (address) {
        return vm.parseJsonAddress(json, _p(string.concat(".actors.", name)));
    }

    function _actorList(string memory key) internal view returns (address[] memory list) {
        uint256 n;
        while (vm.keyExistsJson(expJson, _at(key, n, ""))) n++;
        list = new address[](n);
        for (uint256 i; i < n; i++) {
            list[i] = _actor(vm.parseJsonString(expJson, _at(key, i, "")));
        }
    }

    function _docText(string memory doc) internal view returns (string memory) {
        return vm.parseJsonString(json, _p(string.concat(".documents.", doc, ".text")));
    }

    function _docHash(string memory doc) internal view returns (bytes32) {
        return keccak256(bytes(_docText(doc)));
    }

    function _docByHash(bytes32 h) internal view returns (string memory) {
        string[] memory docs = vm.parseJsonKeys(json, _p(".documents"));
        for (uint256 i; i < docs.length; i++) {
            if (_docHash(docs[i]) == h) return docs[i];
        }
        revert("no document for a request hash in the queue");
    }

    /// The fields a payload-binding validator (pull request 2314) reads from the document, which is
    /// itself JSON.
    function _parse(string memory doc) internal view returns (RequestDocument memory d) {
        string memory text = _docText(doc);
        d.hasAgentId = vm.keyExistsJson(text, ".agentId");
        if (d.hasAgentId) d.agentId = vm.parseJsonUint(text, ".agentId");
        d.hasChainId = vm.keyExistsJson(text, ".chainId");
        if (d.hasChainId) d.chainId = vm.parseJsonUint(text, ".chainId");
        d.hasValidator = vm.keyExistsJson(text, ".validator");
        if (d.hasValidator) d.validator = vm.parseJsonAddress(text, ".validator");
    }

    /// The combined profile's reading of a document: `CanonicalDocumentReader`, which admits it as
    /// combined-v1 says (typed JSON numbers and an address string; root member names decoded before
    /// duplicates of the three required members are refused; nested members not counted).
    function _parseStrict(string memory doc) internal view returns (bool parsed, RequestDocument memory d) {
        return CanonicalDocumentReader.read(bytes(_docText(doc)));
    }

    // ── helpers ──────────────────────────────────────────────────────────────

    function _jsonFiles(string memory dir) internal view returns (string[] memory files) {
        VmSafe.DirEntry[] memory entries = vm.readDir(dir);
        files = new string[](entries.length);
        uint256 n;
        for (uint256 i; i < entries.length; i++) {
            if (!entries[i].isDir && _endsWith(entries[i].path, ".json")) files[n++] = entries[i].path;
        }
        assembly {
            mstore(files, n)
        }
    }

    /// The part of `path` after its last `/` or `\`.
    function _fileName(string memory path) internal pure returns (string memory) {
        bytes memory p = bytes(path);
        uint256 start;
        for (uint256 i; i < p.length; i++) {
            if (p[i] == "/" || p[i] == "\\") start = i + 1;
        }
        bytes memory out = new bytes(p.length - start);
        for (uint256 i; i < out.length; i++) {
            out[i] = p[start + i];
        }
        return string(out);
    }

    function _startsWith(string memory str, string memory prefix) internal pure returns (bool) {
        bytes memory a = bytes(str);
        bytes memory b = bytes(prefix);
        if (b.length > a.length) return false;
        for (uint256 i; i < b.length; i++) {
            if (a[i] != b[i]) return false;
        }
        return true;
    }

    function _at(string memory key, uint256 i, string memory rest) internal pure returns (string memory) {
        return string.concat(key, "[", vm.toString(i), "]", rest);
    }

    function _where() internal view returns (string memory) {
        return string.concat(label, ", ", column, ": ");
    }

    function _msg(uint256 step, string memory what) internal view returns (string memory) {
        return string.concat(_where(), "step ", vm.toString(step), ", ", what);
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
