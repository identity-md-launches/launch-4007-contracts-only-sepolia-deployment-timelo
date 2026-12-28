// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TimeLockMerkleDropH17 as Drop} from "src/TimeLockMerkleDropH17.sol";
import {Hour17Fixture} from "./Hour17Fixture.sol";
import {WalletGas} from "./WalletGas.sol";

contract ReturningRecipient {
    event Received(address indexed vault, uint256 amount);

    receive() external payable {
        emit Received(msg.sender, msg.value);
        (bool sent,) = msg.sender.call{value: 1 wei}("");
        require(sent, "return failed");
    }
}

/// forge-config: default.fuzz.runs = 1000
contract TimeLockMerkleDropH17FlowsTest is Hour17Fixture, WalletGas {
    address private constant ALICE = address(0xA11CE);
    address payable private constant BOB = payable(address(0xB0B));

    /// @dev Exactly what ships. No genuine path for its root is known.
    Drop private shipped;
    /// @dev The shipped code with the root of the fixture tree.
    Drop private drop;
    bytes32 private root;
    address private owner;

    event DropClaimed(
        uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt
    );
    event Swept(address indexed to, uint256 amount);

    function setUp() public {
        shipped = new Drop();
        owner = shipped.owner();
        (, root) = _tree(0);
        drop = _deploy(root, 0);
    }

    function test_DeploymentAtTimestampExtremesCannotWrapIntoWindow() public {
        // The middle timestamp looks exactly like OPEN if truncated to uint64 before the time check.
        uint256[3] memory times = [uint256(0), (uint256(1) << 64) + OPEN, type(uint256).max];
        for (uint256 i; i < times.length; ++i) {
            vm.warp(times[i]);
            Drop fresh = new Drop();
            assertEq(address(fresh).codehash, address(shipped).codehash);
            assertFalse(fresh.isWindowOpen());
            vm.expectRevert(i == 0 ? Drop.NotYetUnlocked.selector : Drop.DropExpired.selector);
            fresh.claim(17, ROOT, new bytes32[](0));
            assertFalse(fresh.isClaimed(17));
        }
    }

    function test_OwnerHasNoMintPauseUpgradeOrOwnershipTransferEntryPoints() public {
        vm.warp(OPEN);
        _expectUnavailable(abi.encodeWithSignature("mint(address,uint256)", ALICE, 1));
        _expectUnavailable(abi.encodeWithSignature("pause()"));
        _expectUnavailable(abi.encodeWithSignature("upgradeTo(address)", address(this)));
        _expectUnavailable(abi.encodeWithSignature("upgradeToAndCall(address,bytes)", address(this), bytes("")));
        _expectUnavailable(abi.encodeWithSignature("transferOwnership(address)", ALICE));
        assertEq(drop.owner(), owner);
        assertEq(drop.totalSupply(), 0);
        assertTrue(drop.isWindowOpen());
    }

    function test_WalletGasForDepositClaimAndSweepWithCallback() public {
        uint256 amount = 1 ether + 1 wei;
        vm.deal(ALICE, amount);
        assertSameAtWalletGas(ALICE, address(drop), amount, "");
        vm.prank(ALICE);
        (bool funded,) = address(drop).call{value: amount}("");
        assertTrue(funded);

        vm.warp(OPEN);
        assertSameAtWalletGas(ALICE, address(drop), abi.encodeCall(drop.claim, (17, _leaf(3), _path(3))));
        vm.prank(ALICE);
        drop.claim(17, _leaf(3), _path(3));
        assertEq(address(drop).balance, amount);

        vm.warp(EXPIRY);
        address payable recipient = payable(address(new ReturningRecipient()));
        assertSameAtWalletGas(owner, address(drop), abi.encodeCall(drop.sweepAfterExpiry, (recipient)));
        vm.expectEmit(true, false, false, true, address(drop));
        emit Swept(recipient, amount);
        vm.expectEmit(true, false, false, true, recipient);
        emit ReturningRecipient.Received(address(drop), amount);
        vm.prank(owner);
        drop.sweepAfterExpiry(recipient);
        assertEq(recipient.balance, 1 ether);
        assertEq(address(drop).balance, 1 wei);

        // ETH sent back during the callback is available to the next sweep.
        vm.prank(owner);
        drop.sweepAfterExpiry(BOB);
        assertEq(BOB.balance, 1 wei);
        assertEq(address(drop).balance, 0);
        _checkRecord(17, ALICE, _leaf(3), OPEN);
    }

    function test_EmptySweepsStillCheckTimeAndAuthorityAndEmitNothing() public {
        vm.warp(EXPIRY - 1);
        vm.prank(owner);
        vm.expectRevert(Drop.DropNotExpired.selector);
        drop.sweepAfterExpiry(BOB);

        vm.warp(EXPIRY);
        vm.prank(ALICE, owner);
        vm.expectRevert(Drop.NotOwner.selector);
        drop.sweepAfterExpiry(BOB);

        // This test contract has no receive function. Even a zero-value call would fail.
        vm.recordLogs();
        vm.prank(owner);
        drop.sweepAfterExpiry(payable(address(this)));
        assertEq(vm.getRecordedLogs().length, 0);
    }

    function test_PrefundedDeploymentAcrossBothWindowEdges() public {
        vm.warp(OPEN - 1);
        bytes32 salt = keccak256("Hour 17");
        address predicted = vm.computeCreate2Address(salt, keccak256(_creationCode(root)), address(this));
        vm.deal(predicted, 1 wei);
        drop = _deploy(root, salt);
        assertEq(address(drop), predicted);
        assertEq(drop.owner(), owner);
        assertEq(address(drop).balance, 1 wei);

        // Leaf 0 has three siblings and leaf 6 has two, because the tree is unbalanced.
        bytes32[] memory path = _path(0);
        bytes32[] memory shortPath = _path(6);
        assertEq(path.length, 3);
        assertEq(shortPath.length, 2);
        vm.expectRevert(Drop.NotYetUnlocked.selector);
        drop.claim(255, _leaf(0), path);
        vm.warp(OPEN);
        vm.expectEmit(true, true, true, true, address(drop));
        emit DropClaimed(17, 255, ALICE, _leaf(0), uint64(OPEN));
        vm.prank(ALICE);
        drop.claim(255, _leaf(0), path);

        vm.warp(EXPIRY - 1);
        vm.expectRevert(Drop.AlreadyClaimed.selector);
        drop.claim(255, _leaf(6), shortPath); // used index, unused leaf
        vm.expectRevert(Drop.AlreadyClaimed.selector);
        drop.claim(256, _leaf(0), path); // unused index, used leaf
        vm.expectEmit(true, true, true, true, address(drop));
        emit DropClaimed(17, 256, BOB, _leaf(6), uint64(EXPIRY - 1));
        vm.prank(BOB);
        drop.claim(256, _leaf(6), shortPath);
        vm.prank(owner);
        vm.expectRevert(Drop.DropNotExpired.selector);
        drop.sweepAfterExpiry(BOB);

        vm.warp(EXPIRY);
        vm.expectRevert(Drop.DropExpired.selector);
        drop.claim(257, _leaf(1), _path(1));
        vm.expectRevert(Drop.NotOwner.selector);
        drop.sweepAfterExpiry(BOB); // deployer
        vm.prank(owner);
        drop.sweepAfterExpiry(BOB);
        assertEq(BOB.balance, 1 wei);
        assertEq(address(drop).balance, 0);
        _checkRecord(255, ALICE, _leaf(0), OPEN);
        _checkRecord(256, BOB, _leaf(6), EXPIRY - 1);
        assertFalse(drop.isClaimed(257));
        assertFalse(drop.isLeafClaimed(_leaf(1)));
    }

    /// @dev Builds a root over an arbitrary path, so every length and sibling order is accepted, while
    /// one flipped bit anywhere, a missing sibling or an extra one is refused and consumes nothing.
    function testFuzz_OnlyTheExactPathClaims(
        uint256 index,
        bytes32 leaf,
        bytes32[] memory siblings,
        uint8 bit,
        uint256 position,
        bool lastSecond
    ) public {
        if (siblings.length == 0) siblings = new bytes32[](1);
        bytes32 top = leaf;
        for (uint256 i; i < siblings.length; ++i) {
            top = _pair(top, siblings[i]);
        }
        drop = _deploy(top, keccak256("arbitrary path"));
        uint256 time = lastSecond ? EXPIRY - 1 : OPEN;
        vm.warp(time);

        bytes32 flip = bytes32(uint256(1) << bit);
        position = bound(position, 0, siblings.length - 1);
        _expectRefused(index, leaf ^ flip, siblings);
        siblings[position] ^= flip;
        _expectRefused(index, leaf, siblings);
        siblings[position] ^= flip;
        _expectRefused(index, leaf, _append(siblings, flip));
        bytes32[] memory missing = new bytes32[](siblings.length - 1);
        for (uint256 i; i < missing.length; ++i) {
            missing[i] = siblings[i];
        }
        _expectRefused(index, leaf, missing);

        assertTrue(drop.verifyLeaf(leaf, siblings));
        vm.prank(ALICE);
        drop.claim(index, leaf, siblings);
        _checkRecord(index, ALICE, leaf, time);
    }

    function testFuzz_PacksLowInteriorAndHighBitsIntoOneWord(uint248 word, uint8 offset) public {
        vm.warp(OPEN);
        uint256 first = uint256(word) << 8;
        uint256 middle = bound(offset, 1, 254);
        drop.claim(first + 255, _leaf(0), _path(0));
        drop.claim(first, _leaf(1), _path(1));
        drop.claim(first + middle, _leaf(2), _path(2));

        // Locate the bitmap through its getter so changes to inherited storage don't matter.
        vm.record();
        assertTrue(drop.isClaimed(first));
        (bytes32[] memory reads,) = vm.accesses(address(drop));
        assertEq(reads.length, 1);
        uint256 mask = 1 | (uint256(1) << middle) | (uint256(1) << 255);
        assertEq(uint256(vm.load(address(drop), reads[0])), mask);
        drop.claim(first ^ 256, _leaf(6), _path(6));
        assertEq(uint256(vm.load(address(drop), reads[0])), mask);
        assertFalse(drop.isClaimed((first ^ 256) + middle));
    }

    function _expectRefused(uint256 index, bytes32 leaf, bytes32[] memory path) private {
        assertFalse(drop.verifyLeaf(leaf, path));
        vm.expectRevert(Drop.InvalidProof.selector);
        drop.claim(index, leaf, path);
        assertFalse(drop.isClaimed(index));
        assertFalse(drop.isLeafClaimed(leaf));
        (address claimant, bytes32 recorded, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(claimant, address(0));
        assertEq(recorded, bytes32(0));
        assertEq(claimedAt, 0);
    }

    function _expectUnavailable(bytes memory data) private {
        vm.prank(owner);
        (bool ok, bytes memory result) = address(drop).call(data);
        assertFalse(ok);
        assertEq(result.length, 0);
    }

    function _checkRecord(uint256 index, address account, bytes32 expected, uint256 time) private view {
        assertTrue(drop.isClaimed(index));
        assertTrue(drop.isLeafClaimed(expected));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(claimant, account);
        assertEq(leaf, expected);
        assertEq(claimedAt, time);
    }
}
