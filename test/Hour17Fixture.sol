// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH17 as Drop} from "src/TimeLockMerkleDropH17.sol";

/// @notice Supplies genuine sibling paths. The brief gives a root but no path for it, so the vault is
/// deployed from the shipped creation code with only the 32-byte root literal changed.
abstract contract Hour17Fixture is Test {
    uint256 internal constant OPEN = 1_798_711_200;
    uint256 internal constant EXPIRY = 1_798_797_600;
    bytes32 internal constant ROOT = 0xc710bac58e013c001d51305b21b1fec19d4e6add5d94c9a8ac680b9842e567b5;

    /// @dev Seven leaves leave an odd node on two levels: leaf 6 has two siblings, the rest have three.
    uint256 internal constant LEAVES = 7;

    function _leaf(uint256 position) internal pure returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode("hour 17", position))));
    }

    /// @dev Bottom-up path of `position` and the root it leads to. An odd last node moves up unpaired.
    function _tree(uint256 position) internal pure returns (bytes32[] memory path, bytes32 root) {
        bytes32[] memory level = new bytes32[](LEAVES);
        for (uint256 i; i < LEAVES; ++i) {
            level[i] = _leaf(i);
        }
        while (level.length > 1) {
            uint256 sibling = position ^ 1;
            if (sibling < level.length) path = _append(path, level[sibling]);
            bytes32[] memory next = new bytes32[]((level.length + 1) / 2);
            for (uint256 i; i < next.length; ++i) {
                next[i] = 2 * i + 1 < level.length ? _pair(level[2 * i], level[2 * i + 1]) : level[2 * i];
            }
            level = next;
            position /= 2;
        }
        root = level[0];
    }

    function _path(uint256 position) internal pure returns (bytes32[] memory path) {
        (path,) = _tree(position);
    }

    function _pair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return keccak256(a < b ? abi.encodePacked(a, b) : abi.encodePacked(b, a));
    }

    function _append(bytes32[] memory path, bytes32 word) internal pure returns (bytes32[] memory longer) {
        longer = new bytes32[](path.length + 1);
        for (uint256 i; i < path.length; ++i) {
            longer[i] = path[i];
        }
        longer[path.length] = word;
    }

    function _creationCode(bytes32 root) internal pure returns (bytes memory code) {
        code = type(Drop).creationCode;
        require(_replace(code, ROOT, root) != 0, "root literal not found");
    }

    function _deploy(bytes32 root, bytes32 salt) internal returns (Drop vault) {
        bytes memory code = _creationCode(root);
        address created;
        assembly ("memory-safe") {
            created := create2(0, add(code, 32), mload(code), salt)
        }
        require(created != address(0), "fixture deployment failed");
        vault = Drop(payable(created));

        // Putting the real root back must restore the shipped runtime byte for byte.
        bytes memory runtime = created.code;
        _replace(runtime, root, ROOT);
        assertEq(keccak256(runtime), keccak256(type(Drop).runtimeCode), "fixture differs beyond the root");
        assertEq(vault.MERKLE_ROOT(), root);
    }

    function _replace(bytes memory code, bytes32 from, bytes32 to) private pure returns (uint256 swaps) {
        for (uint256 i = 32; i <= code.length; ++i) {
            assembly ("memory-safe") {
                let word := add(code, i)
                if eq(mload(word), from) {
                    mstore(word, to)
                    swaps := add(swaps, 1)
                }
            }
        }
    }
}
