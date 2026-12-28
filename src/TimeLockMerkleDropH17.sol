// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {BitMaps} from "@openzeppelin/contracts/utils/structs/BitMaps.sol";

/// @title Secret Santa Hour 17 — Subfactorial Growth
/// @notice Records the first successful submission per index and per leaf. Claims pay nothing.
/// @dev A claim needs a nonempty sibling path, and each leaf is accepted once. The proof still covers
/// the supplied bytes32 alone, so neither index nor sender is authenticated.
contract TimeLockMerkleDropH17 is ReentrancyGuard {
    using BitMaps for BitMaps.BitMap;

    uint8 public constant DROP_HOUR = 17;
    uint256 public constant UNLOCK_AT = 1_798_711_200;
    uint256 public constant EXPIRES_AT = 1_798_797_600;
    bytes32 public constant MERKLE_ROOT = 0xc710bac58e013c001d51305b21b1fec19d4e6add5d94c9a8ac680b9842e567b5;

    // The launch owner is fixed independently of the deploying factory.
    address private constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    struct ClaimRecord {
        address claimant;
        uint64 claimedAt;
        bytes32 leaf;
    }

    BitMaps.BitMap private _claimed;
    mapping(uint256 index => ClaimRecord) private _records;
    mapping(bytes32 leaf => bool) private _leafClaimed;

    error NotYetUnlocked();
    error DropExpired();
    error AlreadyClaimed();
    error InvalidProof();
    error NotOwner();
    error DropNotExpired();
    error InvalidRecipient();
    error SweepFailed();

    event DropClaimed(
        uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt
    );
    event Swept(address indexed to, uint256 amount);

    /// @notice Optional ETH is recoverable by the owner after expiry.
    receive() external payable {}

    function owner() external pure returns (address) {
        return OWNER;
    }

    function symbol() external pure returns (string memory) {
        return "TLMD17";
    }

    function totalSupply() external pure returns (uint256) {
        return 0;
    }

    function isWindowOpen() external view returns (bool) {
        return block.timestamp >= UNLOCK_AT && block.timestamp < EXPIRES_AT;
    }

    function isClaimed(uint256 index) public view returns (bool) {
        return _claimed.get(index);
    }

    /// @notice True once a claim has consumed this leaf, at whichever index it was submitted.
    function isLeafClaimed(bytes32 leaf) public view returns (bool) {
        return _leafClaimed[leaf];
    }

    /// @notice Returns all zeros for an unclaimed index.
    function claimRecord(uint256 index) external view returns (address claimant, bytes32 leaf, uint64 claimedAt) {
        ClaimRecord storage record = _records[index];
        return (record.claimant, record.leaf, record.claimedAt);
    }

    /// @dev An empty path verifies when leaf equals MERKLE_ROOT. claim() refuses empty paths.
    function verifyLeaf(bytes32 leaf, bytes32[] calldata proof) public pure returns (bool) {
        return MerkleProof.verify(proof, MERKLE_ROOT, leaf);
    }

    function claim(uint256 index, bytes32 leaf, bytes32[] calldata proof) external {
        if (block.timestamp < UNLOCK_AT) revert NotYetUnlocked();
        if (block.timestamp >= EXPIRES_AT) revert DropExpired();
        if (isClaimed(index) || isLeafClaimed(leaf)) revert AlreadyClaimed();
        // The root is public. Without a sibling path it proves nothing about the caller.
        if (proof.length == 0 || !verifyLeaf(leaf, proof)) revert InvalidProof();

        // The exclusive expiry bounds every successful timestamp well below 2^64.
        uint64 claimedAt = uint64(block.timestamp);
        _claimed.set(index);
        _leafClaimed[leaf] = true;
        _records[index] = ClaimRecord({claimant: msg.sender, claimedAt: claimedAt, leaf: leaf});
        emit DropClaimed(DROP_HOUR, index, msg.sender, leaf, claimedAt);
    }

    /// @notice Sends the entire native balance, including any ETH received since a prior sweep.
    function sweepAfterExpiry(address payable to) external nonReentrant {
        if (msg.sender != OWNER) revert NotOwner();
        if (block.timestamp < EXPIRES_AT) revert DropNotExpired();
        if (to == address(0) || to == address(this)) revert InvalidRecipient();

        uint256 amount = address(this).balance;
        if (amount == 0) return;
        emit Swept(to, amount);
        (bool sent,) = to.call{value: amount}("");
        if (!sent) revert SweepFailed();
    }
}
