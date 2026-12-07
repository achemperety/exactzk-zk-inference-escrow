// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IIdentityRegistryView {
    function ownerOf(uint256 tokenId) external view returns (address);
    function getApproved(uint256 tokenId) external view returns (address);
    function isApprovedForAll(address owner, address operator) external view returns (bool);
}

/// WRITTEN FOR THIS TEST CORPUS ONLY (docs/test-vectors/erc8004-request-binding/). Not the ERC-8004
/// reference registry, not a proposed text for the ERC, not audited, never deployed.
///
/// A minimal ERC-8004 Validation Registry keyed by `(agentId, requestHash)` instead of by
/// `requestHash` alone: approach (b) of the corpus. Everything else follows the reference
/// `ValidationRegistryUpgradeable` at erc-8004/erc-8004-contracts b9e466c: the same checks in the same
/// order (`"bad validator"`, `"exists"`, `"Not authorized"`; `"unknown"`, `"not validator"`,
/// `"resp>100"`), the same events, and the same `getSummary`. What the key changes:
///
/// - `validationResponse` and `getValidationStatus` take the `agentId` of the key;
/// - `getValidatorRequests` returns keys, since a hash alone no longer names a request.
///
/// No upgradeability and no owner: the corpus needs the keying, nothing else.
///
/// It is also the registry of the corpus's `combined` column (profile
/// `erc8004.request-binding.combined-v0`, combined-v0/ in the vector folder): that profile's
/// registry rules (requests keyed by `(agentId, requestHash)`, the reference authorization kept,
/// responses counted only under their exact key) are what this contract already does.
contract KeyedValidationRegistry {
    event ValidationRequest(
        address indexed validatorAddress, uint256 indexed agentId, string requestURI, bytes32 indexed requestHash
    );

    event ValidationResponse(
        address indexed validatorAddress,
        uint256 indexed agentId,
        bytes32 indexed requestHash,
        uint8 response,
        string responseURI,
        bytes32 responseHash,
        string tag
    );

    struct ValidationStatus {
        address validatorAddress;
        uint8 response;
        bytes32 responseHash;
        string tag;
        uint256 lastUpdate;
        bool hasResponse;
    }

    struct Key {
        uint256 agentId;
        bytes32 requestHash;
    }

    IIdentityRegistryView public immutable identityRegistry;

    mapping(uint256 agentId => mapping(bytes32 requestHash => ValidationStatus)) private _validations;
    mapping(uint256 agentId => bytes32[]) private _agentValidations;
    mapping(address validator => Key[]) private _validatorRequests;

    constructor(address identityRegistry_) {
        require(identityRegistry_ != address(0), "bad identity");
        identityRegistry = IIdentityRegistryView(identityRegistry_);
    }

    function validationRequest(
        address validatorAddress,
        uint256 agentId,
        string calldata requestURI,
        bytes32 requestHash
    ) external {
        require(validatorAddress != address(0), "bad validator");
        require(_validations[agentId][requestHash].validatorAddress == address(0), "exists");

        address owner = identityRegistry.ownerOf(agentId);
        require(
            msg.sender == owner || identityRegistry.isApprovedForAll(owner, msg.sender)
                || identityRegistry.getApproved(agentId) == msg.sender,
            "Not authorized"
        );

        _validations[agentId][requestHash] = ValidationStatus({
            validatorAddress: validatorAddress,
            response: 0,
            responseHash: bytes32(0),
            tag: "",
            lastUpdate: block.timestamp,
            hasResponse: false
        });
        _agentValidations[agentId].push(requestHash);
        _validatorRequests[validatorAddress].push(Key(agentId, requestHash));

        emit ValidationRequest(validatorAddress, agentId, requestURI, requestHash);
    }

    function validationResponse(
        uint256 agentId,
        bytes32 requestHash,
        uint8 response,
        string calldata responseURI,
        bytes32 responseHash,
        string calldata tag
    ) external {
        ValidationStatus storage s = _validations[agentId][requestHash];
        require(s.validatorAddress != address(0), "unknown");
        require(msg.sender == s.validatorAddress, "not validator");
        require(response <= 100, "resp>100");
        s.response = response;
        s.responseHash = responseHash;
        s.tag = tag;
        s.lastUpdate = block.timestamp;
        s.hasResponse = true;
        emit ValidationResponse(s.validatorAddress, agentId, requestHash, response, responseURI, responseHash, tag);
    }

    function getValidationStatus(uint256 agentId, bytes32 requestHash)
        external
        view
        returns (address validatorAddress, uint8 response, bytes32 responseHash, string memory tag, uint256 lastUpdate)
    {
        ValidationStatus memory s = _validations[agentId][requestHash];
        require(s.validatorAddress != address(0), "unknown");
        return (s.validatorAddress, s.response, s.responseHash, s.tag, s.lastUpdate);
    }

    function getSummary(uint256 agentId, address[] calldata validatorAddresses, string calldata tag)
        external
        view
        returns (uint64 count, uint8 avgResponse)
    {
        uint256 totalResponse;
        bytes32[] storage requestHashes = _agentValidations[agentId];
        for (uint256 i; i < requestHashes.length; i++) {
            ValidationStatus storage s = _validations[agentId][requestHashes[i]];
            bool matchValidator = (validatorAddresses.length == 0);
            for (uint256 j; !matchValidator && j < validatorAddresses.length; j++) {
                matchValidator = s.validatorAddress == validatorAddresses[j];
            }
            bool matchTag = (bytes(tag).length == 0) || (keccak256(bytes(s.tag)) == keccak256(bytes(tag)));
            if (matchValidator && matchTag && s.hasResponse) {
                totalResponse += s.response;
                count++;
            }
        }
        avgResponse = count > 0 ? uint8(totalResponse / count) : 0;
    }

    function getAgentValidations(uint256 agentId) external view returns (bytes32[] memory) {
        return _agentValidations[agentId];
    }

    function getValidatorRequests(address validatorAddress) external view returns (Key[] memory) {
        return _validatorRequests[validatorAddress];
    }
}
