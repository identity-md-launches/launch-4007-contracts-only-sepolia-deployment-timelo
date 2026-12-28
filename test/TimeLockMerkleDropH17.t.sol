// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {TimeLockMerkleDropH17} from "../src/TimeLockMerkleDropH17.sol";

contract TimeLockMerkleDropH17Test is Test {
    uint256 private constant OPEN = 1_798_711_200;
    uint256 private constant EXPIRY = 1_798_797_600;
    bytes32 private constant ROOT = 0xc710bac58e013c001d51305b21b1fec19d4e6add5d94c9a8ac680b9842e567b5;
    address private constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    address private constant ALICE = address(0xA11CE);
    address payable private constant BOB = payable(address(0xB0B));

    TimeLockMerkleDropH17 private drop;

    event DropClaimed(
        uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt
    );
    event Swept(address indexed to, uint256 amount);

    function setUp() public {
        drop = new TimeLockMerkleDropH17();
    }

    function test_LaunchParametersAndEmptyRecord() public view {
        assertEq(drop.symbol(), "TLMD17");
        assertEq(drop.totalSupply(), 0);
        assertEq(drop.DROP_HOUR(), 17);
        assertEq(drop.UNLOCK_AT(), OPEN);
        assertEq(drop.EXPIRES_AT(), EXPIRY);
        assertEq(drop.EXPIRES_AT() - drop.UNLOCK_AT(), 1 days);
        assertEq(drop.MERKLE_ROOT(), ROOT);
        assertEq(drop.owner(), OWNER);
        assertNotEq(drop.owner(), address(this));
        _assertUnused(0);
    }

    function test_DeploymentAtAndAfterExpiry() public {
        vm.warp(EXPIRY);
        TimeLockMerkleDropH17 atExpiry = new TimeLockMerkleDropH17();
        assertFalse(atExpiry.isWindowOpen());
        vm.warp(type(uint64).max);
        TimeLockMerkleDropH17 late = new TimeLockMerkleDropH17();
        assertEq(address(late).codehash, address(drop).codehash);
        assertEq(late.owner(), OWNER);
        vm.expectRevert(TimeLockMerkleDropH17.DropExpired.selector);
        late.claim(0, ROOT, new bytes32[](0));
    }

    function test_OneSecondEarlyRevertsBeforeProofCheck() public {
        vm.warp(OPEN - 1);
        assertFalse(drop.isWindowOpen());
        assertTrue(drop.verifyLeaf(ROOT, new bytes32[](0)));
        vm.expectRevert(TimeLockMerkleDropH17.NotYetUnlocked.selector);
        drop.claim(0, ROOT, new bytes32[](0));
        vm.expectRevert(TimeLockMerkleDropH17.NotYetUnlocked.selector);
        drop.claim(0, bytes32(0), new bytes32[](0));
        _assertUnused(0);
    }

    function test_ClaimAtUnlockEmitsAndMovesNoFunds() public {
        _fund(1 ether);
        vm.warp(OPEN);
        assertTrue(drop.isWindowOpen());
        vm.expectEmit(true, true, true, true, address(drop));
        emit DropClaimed(17, 0, ALICE, ROOT, uint64(OPEN));
        vm.prank(ALICE);
        drop.claim(0, ROOT, new bytes32[](0));
        _assertClaim(0, ALICE, OPEN);
        assertEq(address(drop).balance, 1 ether);
        assertEq(ALICE.balance, 0);
        assertEq(drop.totalSupply(), 0);
    }

    function test_ClaimRejectsAttachedETH() public {
        vm.warp(OPEN);
        vm.deal(address(this), 1 ether);
        (bool success,) = address(drop).call{value: 1 ether}(abi.encodeCall(drop.claim, (1, ROOT, new bytes32[](0))));
        assertFalse(success);
        _assertUnused(1);
        assertEq(address(drop).balance, 0);
    }

    function test_LastSecondSucceedsAndExpiryTakesPrecedence() public {
        vm.warp(EXPIRY - 1);
        assertTrue(drop.isWindowOpen());
        vm.prank(ALICE);
        drop.claim(17, ROOT, new bytes32[](0));
        _assertClaim(17, ALICE, EXPIRY - 1);

        vm.warp(EXPIRY);
        assertFalse(drop.isWindowOpen());
        vm.expectRevert(TimeLockMerkleDropH17.DropExpired.selector);
        drop.claim(18, ROOT, new bytes32[](0));
        vm.expectRevert(TimeLockMerkleDropH17.DropExpired.selector);
        drop.claim(17, bytes32(0), new bytes32[](0));
        _assertUnused(18);
        _assertClaim(17, ALICE, EXPIRY - 1);
        assertTrue(drop.verifyLeaf(ROOT, new bytes32[](0)));
    }

    function test_DuplicatePrecedesProofCheckAndKeepsOriginalRecord() public {
        vm.warp(OPEN);
        vm.prank(ALICE);
        drop.claim(1, ROOT, new bytes32[](0));
        vm.warp(OPEN + 1);
        vm.startPrank(BOB);
        vm.expectRevert(TimeLockMerkleDropH17.AlreadyClaimed.selector);
        drop.claim(1, ROOT, new bytes32[](0));
        vm.expectRevert(TimeLockMerkleDropH17.AlreadyClaimed.selector);
        drop.claim(1, bytes32(0), new bytes32[](0));
        vm.stopPrank();
        _assertClaim(1, ALICE, OPEN);
    }

    function test_InvalidPathsDoNotConsumeIndex() public {
        vm.warp(OPEN);
        bytes32[] memory proof = new bytes32[](2);
        proof[0] = bytes32(uint256(1));
        proof[1] = bytes32(type(uint256).max);
        assertFalse(drop.verifyLeaf(ROOT, proof));
        vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
        drop.claim(42, ROOT, proof);
        assertFalse(drop.verifyLeaf(bytes32(0), new bytes32[](0)));
        vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
        drop.claim(42, bytes32(0), new bytes32[](0));
        _assertUnused(42);

        drop.claim(42, ROOT, new bytes32[](0));
        _assertClaim(42, address(this), OPEN);
    }

    function test_SameProofWorksAcrossCallersAndBitmapWords() public {
        vm.warp(OPEN);
        vm.prank(ALICE);
        drop.claim(255, ROOT, new bytes32[](0));
        _assertUnused(254);
        _assertUnused(256);
        vm.prank(BOB);
        drop.claim(256, ROOT, new bytes32[](0));
        drop.claim(type(uint256).max, ROOT, new bytes32[](0));
        _assertClaim(255, ALICE, OPEN);
        _assertClaim(256, BOB, OPEN);
        _assertClaim(type(uint256).max, address(this), OPEN);
        _assertUnused(0);
    }

    function testFuzz_ClaimWithinWindowIsolatesBits(uint256 index, uint32 offset) public {
        uint256 timestamp = OPEN + (uint256(offset) % 1 days);
        vm.warp(timestamp);
        assertTrue(drop.isWindowOpen());
        vm.prank(ALICE);
        drop.claim(index, ROOT, new bytes32[](0));

        // Toggle a bit within the same word, then the word number at the same bit offset.
        _assertUnused(index ^ 1);
        _assertUnused(index ^ 256);
        vm.prank(BOB);
        drop.claim(index ^ 1, ROOT, new bytes32[](0));
        _assertClaim(index, ALICE, timestamp);
        _assertClaim(index ^ 1, BOB, timestamp);
        _assertUnused(index ^ 256);
        vm.expectRevert(TimeLockMerkleDropH17.AlreadyClaimed.selector);
        drop.claim(index, ROOT, new bytes32[](0));
    }

    function testFuzz_DeploymentAndClaimWindow(uint256 time) public {
        uint256 timestamp = bound(time, OPEN - 1 days, EXPIRY + 1 days);
        vm.warp(timestamp);
        TimeLockMerkleDropH17 fresh = new TimeLockMerkleDropH17{salt: bytes32(time)}();
        assertEq(fresh.owner(), OWNER);
        bool open = timestamp >= OPEN && timestamp < EXPIRY;
        assertEq(fresh.isWindowOpen(), open);
        if (timestamp < OPEN) vm.expectRevert(TimeLockMerkleDropH17.NotYetUnlocked.selector);
        if (timestamp >= EXPIRY) vm.expectRevert(TimeLockMerkleDropH17.DropExpired.selector);
        fresh.claim(0, ROOT, new bytes32[](0));
        assertEq(fresh.isClaimed(0), open);
    }

    function test_OnlyOwnerCanSweepAndOnlyStartingAtExpiry() public {
        _fund(2 ether);
        vm.warp(OPEN - 1);
        vm.prank(OWNER);
        vm.expectRevert(TimeLockMerkleDropH17.DropNotExpired.selector);
        drop.sweepAfterExpiry(BOB);
        vm.warp(EXPIRY - 1);
        vm.prank(OWNER);
        vm.expectRevert(TimeLockMerkleDropH17.DropNotExpired.selector);
        drop.sweepAfterExpiry(BOB);

        vm.warp(EXPIRY);
        vm.prank(ALICE);
        vm.expectRevert(TimeLockMerkleDropH17.NotOwner.selector);
        drop.sweepAfterExpiry(BOB);
        assertEq(address(drop).balance, 2 ether);
        assertEq(BOB.balance, 0);
        vm.expectEmit(true, false, false, true, address(drop));
        emit Swept(BOB, 2 ether);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(BOB);
        assertEq(address(drop).balance, 0);
        assertEq(BOB.balance, 2 ether);
    }

    function test_InvalidOrRejectingRecipientLeavesBalanceRecoverable() public {
        _fund(1 ether);
        vm.warp(EXPIRY + 1);
        vm.startPrank(OWNER);
        vm.expectRevert(TimeLockMerkleDropH17.InvalidRecipient.selector);
        drop.sweepAfterExpiry(payable(address(0)));
        vm.expectRevert(TimeLockMerkleDropH17.InvalidRecipient.selector);
        drop.sweepAfterExpiry(payable(address(drop)));
        vm.expectRevert(TimeLockMerkleDropH17.SweepFailed.selector);
        drop.sweepAfterExpiry(payable(address(this)));
        assertEq(address(drop).balance, 1 ether);
        drop.sweepAfterExpiry(BOB);
        vm.stopPrank();
        assertEq(BOB.balance, 1 ether);
        assertEq(address(drop).balance, 0);
    }

    function test_EvenOwnerCannotReenterSweep() public {
        // Give the authorized address a callback so the owner check alone cannot pass this test.
        vm.etch(OWNER, type(ReenteringOwner).runtimeCode);
        _fund(1 ether);
        vm.warp(EXPIRY);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(OWNER));
        assertEq(ReenteringOwner(payable(OWNER)).reason(), ReentrancyGuard.ReentrancyGuardReentrantCall.selector);
        assertEq(OWNER.balance, 1 ether);
        assertEq(address(drop).balance, 0);
    }

    function testFuzz_LateDepositsCanBeSweptAgain(uint96 amount, uint32 delay) public {
        vm.warp(EXPIRY + uint256(delay));
        _fund(1 ether);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(BOB);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(BOB);
        assertEq(BOB.balance, 1 ether);

        uint256 deposit = uint256(amount) + 1;
        _fund(deposit);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(BOB);
        assertEq(BOB.balance, 1 ether + deposit);
        assertEq(address(drop).balance, 0);
    }

    function _fund(uint256 amount) private {
        vm.deal(address(this), amount);
        (bool success,) = address(drop).call{value: amount}("");
        assertTrue(success);
    }

    function _assertUnused(uint256 index) private view {
        assertFalse(drop.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(claimant, address(0));
        assertEq(leaf, bytes32(0));
        assertEq(claimedAt, 0);
    }

    function _assertClaim(uint256 index, address expectedClaimant, uint256 expectedTime) private view {
        assertTrue(drop.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(claimant, expectedClaimant);
        assertEq(leaf, ROOT);
        assertEq(claimedAt, expectedTime);
    }
}

contract ReenteringOwner {
    bytes4 public reason;

    receive() external payable {
        TimeLockMerkleDropH17 vault = TimeLockMerkleDropH17(payable(msg.sender));
        try vault.sweepAfterExpiry(payable(address(this))) {
            revert("nested sweep succeeded");
        } catch (bytes memory data) {
            reason = bytes4(data);
        }
    }
}
