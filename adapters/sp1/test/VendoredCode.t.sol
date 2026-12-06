// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {SP1Fixtures as F} from "fixtures/SP1Fixtures.sol";

/// The vendored runtime code is the code on Ethereum mainnet. Each `fixtures/onchain/*.hex` is the
/// `cast code` of one sp1-contracts verifier; its keccak256 must be that verifier's mainnet code hash,
/// and the runtime the tests deploy (`fixtures/SP1Fixtures.sol`) must be the same bytes.
contract VendoredCodeTest is Test {
    /// keccak256 of the runtime code at each mainnet address (README, "Layout").
    bytes32 internal constant V4_GROTH16 = 0x217a765174e8eaac0850676292051cbf451865833e9a92ca9daf2102d336ac6b;
    bytes32 internal constant V4_PLONK = 0xcb13408d45ad805c584a2453d2aae88c7c3ac118824dc7dc24069825d784b9b7;
    bytes32 internal constant V6_GROTH16 = 0xdf34e327244216e855305a1b40f911e42644fca8d97f2cdbcedfc447c70469f2;
    bytes32 internal constant V6_PLONK = 0xd955589a03a44c34a951cbc188af9a64cfd3da40ca0ddae2bd9df01fe635207a;

    function _vendored(string memory name) internal view returns (bytes memory) {
        return vm.parseBytes(vm.trim(vm.readFile(string.concat("fixtures/onchain/", name, ".hex"))));
    }

    function _check(string memory name, bytes memory deployed, bytes32 mainnet) internal view {
        bytes memory code = _vendored(name);
        assertEq(keccak256(code), mainnet, string.concat(name, ".hex: the mainnet code hash"));
        assertEq(keccak256(deployed), mainnet, string.concat(name, ": SP1Fixtures deploys the same bytes"));
    }

    function test_the_vendored_runtime_code_is_the_mainnet_code() public view {
        _check("v4g", F.v4Groth16Runtime(), V4_GROTH16);
        _check("v4p", F.v4PlonkRuntime(), V4_PLONK);
        _check("v6g", F.v6Groth16Runtime(), V6_GROTH16);
        _check("v6p", F.v6PlonkRuntime(), V6_PLONK);
    }
}
