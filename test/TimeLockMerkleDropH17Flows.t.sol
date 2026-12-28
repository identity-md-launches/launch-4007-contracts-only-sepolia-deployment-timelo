// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TimeLockMerkleDropH17 as Drop} from "src/TimeLockMerkleDropH17.sol";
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
contract TimeLockMerkleDropH17FlowsTest is WalletGas {
    uint256 private constant OPEN = 1_798_711_200;
    uint256 private constant EXPIRY = 1_798_797_600;
    address private constant ALICE = address(0xA11CE);
    address payable private constant BOB = payable(address(0xB0B));

    Drop private drop;
    bytes32 private root;
    address private owner;

    event DropClaimed(
        uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt
    );
    event Swept(address indexed to, uint256 amount);

    function setUp() public {
        drop = new Drop();
        owner = drop.owner();
        root = drop.MERKLE_ROOT();
    }

    function test_DeploymentAtTimestampExtremesCannotWrapIntoWindow() public {
        // The middle timestamp looks exactly like OPEN if truncated to uint64 before the time check.
        uint256[3] memory times = [uint256(0), (uint256(1) << 64) + OPEN, type(uint256).max];
        for (uint256 i; i < times.length; ++i) {
            vm.warp(times[i]);
            Drop fresh = new Drop();
            assertEq(address(fresh).codehash, address(drop).codehash);
            assertFalse(fresh.isWindowOpen());
            vm.expectRevert(i == 0 ? Drop.NotYetUnlocked.selector : Drop.DropExpired.selector);
            fresh.claim(17, root, new bytes32[](0));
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
        assertSameAtWalletGas(ALICE, address(drop), abi.encodeCall(drop.claim, (17, root, new bytes32[](0))));
        vm.prank(ALICE);
        drop.claim(17, root, new bytes32[](0));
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
        _checkRecord(17, ALICE, OPEN);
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
        address predicted = vm.computeCreate2Address(salt, keccak256(type(Drop).creationCode), address(this));
        vm.deal(predicted, 1 wei);
        drop = new Drop{salt: salt}();
        assertEq(address(drop), predicted);
        assertEq(drop.owner(), owner);
        assertEq(address(drop).balance, 1 wei);

        bytes32[] memory path = new bytes32[](0);
        vm.expectRevert(Drop.NotYetUnlocked.selector);
        drop.claim(255, root, path);
        vm.warp(OPEN);
        vm.prank(ALICE);
        drop.claim(255, root, path);

        vm.warp(EXPIRY - 1);
        vm.expectRevert(Drop.AlreadyClaimed.selector);
        drop.claim(255, root, path);
        vm.expectEmit(true, true, true, true, address(drop));
        emit DropClaimed(17, 256, BOB, root, uint64(EXPIRY - 1));
        vm.prank(BOB);
        drop.claim(256, root, path);
        vm.prank(owner);
        vm.expectRevert(Drop.DropNotExpired.selector);
        drop.sweepAfterExpiry(BOB);

        vm.warp(EXPIRY);
        vm.expectRevert(Drop.DropExpired.selector);
        drop.claim(257, root, path);
        vm.expectRevert(Drop.NotOwner.selector);
        drop.sweepAfterExpiry(BOB); // deployer
        vm.prank(owner);
        drop.sweepAfterExpiry(BOB);
        assertEq(BOB.balance, 1 wei);
        assertEq(address(drop).balance, 0);
        _checkRecord(255, ALICE, OPEN);
        _checkRecord(256, BOB, EXPIRY - 1);
        assertFalse(drop.isClaimed(257));
    }

    function testFuzz_RejectsBitFlipAndAppendedSiblingsWithoutConsumingIndex(
        uint256 index,
        uint8 bit,
        bytes32[] memory siblings
    ) public {
        vm.warp(OPEN);
        // The only supplied positive vector is the public root with an empty path.
        bytes32[] memory empty = new bytes32[](0);
        bytes32 altered = root ^ bytes32(uint256(1) << bit);
        if (siblings.length == 0) siblings = new bytes32[](1);
        assertFalse(drop.verifyLeaf(altered, empty));
        assertFalse(drop.verifyLeaf(root, siblings));
        vm.expectRevert(Drop.InvalidProof.selector);
        drop.claim(index, altered, empty);
        vm.expectRevert(Drop.InvalidProof.selector);
        drop.claim(index, root, siblings);
        assertFalse(drop.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(claimant, address(0));
        assertEq(leaf, bytes32(0));
        assertEq(claimedAt, 0);

        vm.prank(ALICE);
        drop.claim(index, root, empty);
        _checkRecord(index, ALICE, OPEN);
    }

    function testFuzz_PacksLowInteriorAndHighBitsIntoOneWord(uint248 word, uint8 offset) public {
        vm.warp(OPEN);
        uint256 first = uint256(word) << 8;
        uint256 middle = bound(offset, 1, 254);
        bytes32[] memory path = new bytes32[](0);
        drop.claim(first + 255, root, path);
        drop.claim(first, root, path);
        drop.claim(first + middle, root, path);

        // Locate the bitmap through its getter so changes to inherited storage don't matter.
        vm.record();
        assertTrue(drop.isClaimed(first));
        (bytes32[] memory reads,) = vm.accesses(address(drop));
        assertEq(reads.length, 1);
        uint256 mask = 1 | (uint256(1) << middle) | (uint256(1) << 255);
        assertEq(uint256(vm.load(address(drop), reads[0])), mask);
        drop.claim(first ^ 256, root, path);
        assertEq(uint256(vm.load(address(drop), reads[0])), mask);
        assertFalse(drop.isClaimed((first ^ 256) + middle));
    }

    function _expectUnavailable(bytes memory data) private {
        vm.prank(owner);
        (bool ok, bytes memory result) = address(drop).call(data);
        assertFalse(ok);
        assertEq(result.length, 0);
    }

    function _checkRecord(uint256 index, address account, uint256 time) private view {
        assertTrue(drop.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(claimant, account);
        assertEq(leaf, root);
        assertEq(claimedAt, time);
    }
}
