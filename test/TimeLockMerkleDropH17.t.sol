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

    /// @dev The shipped contract with its real root. Nobody here holds a sibling path for that root.
    TimeLockMerkleDropH17 private drop;
    /// @dev The shipped runtime with only the 32-byte root literal replaced by the root of an
    /// eight-leaf sorted-pair tree, so that genuine sibling paths exist for the success tests.
    TimeLockMerkleDropH17 private vault;
    bytes32[8] private leaves;
    bytes32 private fixtureRoot;

    event DropClaimed(
        uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt
    );
    event Swept(address indexed to, uint256 amount);

    function setUp() public {
        drop = new TimeLockMerkleDropH17();
        for (uint256 i; i < 8; ++i) {
            leaves[i] = keccak256(bytes.concat(keccak256(abi.encode(i, address(uint160(0x1000 + i))))));
        }
        fixtureRoot = _levelUp(_levelUp(_levelUp(_leafLevel())))[0];
        vault = new TimeLockMerkleDropH17();
        _swapRoot(vault);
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
        assertFalse(drop.isLeafClaimed(ROOT));
        _assertUnused(drop, 0);
    }

    function test_FixtureIsShippedRuntimeWithOnlyRootReplaced() public view {
        // Putting the real root back restores the shipped runtime byte for byte.
        bytes memory fixture = address(vault).code;
        assertNotEq(keccak256(fixture), address(drop).codehash);
        assertGt(_replaceWord(fixture, fixtureRoot, ROOT), 0);
        assertEq(keccak256(fixture), address(drop).codehash);
        assertEq(vault.MERKLE_ROOT(), fixtureRoot);
        assertEq(vault.owner(), OWNER);
        for (uint256 i; i < 8; ++i) {
            assertTrue(vault.verifyLeaf(leaves[i], _proof(i)));
            assertFalse(drop.verifyLeaf(leaves[i], _proof(i)));
            assertFalse(vault.verifyLeaf(leaves[i], _proof(i ^ 1)));
        }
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
        assertFalse(vault.isWindowOpen());
        assertTrue(vault.verifyLeaf(leaves[0], _proof(0)));
        vm.expectRevert(TimeLockMerkleDropH17.NotYetUnlocked.selector);
        vault.claim(0, leaves[0], _proof(0));
        vm.expectRevert(TimeLockMerkleDropH17.NotYetUnlocked.selector);
        vault.claim(0, bytes32(0), new bytes32[](0));
        vm.expectRevert(TimeLockMerkleDropH17.NotYetUnlocked.selector);
        drop.claim(0, ROOT, new bytes32[](0));
        _assertUnused(vault, 0);
        assertFalse(vault.isLeafClaimed(leaves[0]));
    }

    function test_ClaimAtUnlockEmitsAndMovesNoFunds() public {
        vm.deal(address(this), 1 ether);
        (bool funded,) = address(vault).call{value: 1 ether}("");
        assertTrue(funded);
        vm.warp(OPEN);
        assertTrue(vault.isWindowOpen());
        vm.expectEmit(true, true, true, true, address(vault));
        emit DropClaimed(17, 0, ALICE, leaves[0], uint64(OPEN));
        vm.prank(ALICE);
        vault.claim(0, leaves[0], _proof(0));
        _assertClaim(0, ALICE, leaves[0], OPEN);
        assertEq(address(vault).balance, 1 ether);
        assertEq(ALICE.balance, 0);
        assertEq(vault.totalSupply(), 0);
    }

    function test_ClaimRejectsAttachedETH() public {
        vm.warp(OPEN);
        vm.deal(address(this), 1 ether);
        (bool success,) = address(vault).call{value: 1 ether}(abi.encodeCall(vault.claim, (1, leaves[1], _proof(1))));
        assertFalse(success);
        _assertUnused(vault, 1);
        assertFalse(vault.isLeafClaimed(leaves[1]));
        assertEq(address(vault).balance, 0);
    }

    function test_LastSecondSucceedsAndExpiryTakesPrecedence() public {
        vm.warp(EXPIRY - 1);
        assertTrue(vault.isWindowOpen());
        vm.prank(ALICE);
        vault.claim(17, leaves[3], _proof(3));
        _assertClaim(17, ALICE, leaves[3], EXPIRY - 1);

        vm.warp(EXPIRY);
        assertFalse(vault.isWindowOpen());
        vm.expectRevert(TimeLockMerkleDropH17.DropExpired.selector);
        vault.claim(18, leaves[4], _proof(4));
        vm.expectRevert(TimeLockMerkleDropH17.DropExpired.selector);
        vault.claim(17, bytes32(0), new bytes32[](0));
        _assertUnused(vault, 18);
        assertFalse(vault.isLeafClaimed(leaves[4]));
        _assertClaim(17, ALICE, leaves[3], EXPIRY - 1);
        assertTrue(vault.verifyLeaf(leaves[4], _proof(4)));
    }

    function test_DuplicatePrecedesProofCheckAndKeepsOriginalRecord() public {
        vm.warp(OPEN);
        vm.prank(ALICE);
        vault.claim(1, leaves[1], _proof(1));
        vm.warp(OPEN + 1);
        vm.startPrank(BOB);
        // A different, genuine leaf cannot displace the record at a used index.
        vm.expectRevert(TimeLockMerkleDropH17.AlreadyClaimed.selector);
        vault.claim(1, leaves[2], _proof(2));
        vm.expectRevert(TimeLockMerkleDropH17.AlreadyClaimed.selector);
        vault.claim(1, leaves[1], _proof(1));
        vm.expectRevert(TimeLockMerkleDropH17.AlreadyClaimed.selector);
        vault.claim(1, bytes32(0), new bytes32[](0));
        vm.stopPrank();
        _assertClaim(1, ALICE, leaves[1], OPEN);
        assertFalse(vault.isLeafClaimed(leaves[2]));
    }

    function test_LeafIsConsumedOnceAcrossIndicesAndCallers() public {
        vm.warp(OPEN);
        vm.prank(ALICE);
        vault.claim(0, leaves[0], _proof(0));
        assertTrue(vault.isLeafClaimed(leaves[0]));

        // The same leaf is refused at every other index, from its first submitter and from others.
        vm.prank(ALICE);
        vm.expectRevert(TimeLockMerkleDropH17.AlreadyClaimed.selector);
        vault.claim(1, leaves[0], _proof(0));
        vm.prank(BOB);
        vm.expectRevert(TimeLockMerkleDropH17.AlreadyClaimed.selector);
        vault.claim(type(uint256).max, leaves[0], _proof(0));
        // A used leaf reports AlreadyClaimed whatever path accompanies it.
        vm.expectRevert(TimeLockMerkleDropH17.AlreadyClaimed.selector);
        vault.claim(2, leaves[0], new bytes32[](0));
        _assertUnused(vault, 1);
        _assertUnused(vault, 2);
        _assertUnused(vault, type(uint256).max);

        // The refused indices stay available to the other leaves.
        vm.prank(BOB);
        vault.claim(1, leaves[1], _proof(1));
        _assertClaim(0, ALICE, leaves[0], OPEN);
        _assertClaim(1, BOB, leaves[1], OPEN);
    }

    function test_PublicRootWithEmptyPathIsRefused() public {
        bytes32[] memory none = new bytes32[](0);
        // The view is the specified OpenZeppelin call and stays true for the root itself.
        assertTrue(drop.verifyLeaf(ROOT, none));
        assertTrue(vault.verifyLeaf(fixtureRoot, none));

        vm.warp(OPEN);
        vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
        drop.claim(0, ROOT, none);
        vm.prank(ALICE);
        vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
        vault.claim(0, fixtureRoot, none);
        vm.warp(EXPIRY - 1);
        vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
        drop.claim(44, ROOT, none);
        _assertUnused(drop, 0);
        _assertUnused(drop, 44);
        _assertUnused(vault, 0);
        assertFalse(drop.isLeafClaimed(ROOT));
        assertFalse(vault.isLeafClaimed(fixtureRoot));
    }

    function testFuzz_RootAloneNeverClaims(uint256 index, address caller, uint32 offset) public {
        vm.warp(OPEN + (uint256(offset) % 1 days));
        bytes32[] memory none = new bytes32[](0);
        vm.startPrank(caller);
        vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
        drop.claim(index, ROOT, none);
        vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
        vault.claim(index, fixtureRoot, none);
        vm.stopPrank();
        _assertUnused(drop, index);
        _assertUnused(vault, index);
    }

    function test_InvalidPathsDoNotConsumeIndexOrLeaf() public {
        vm.warp(OPEN);
        bytes32[] memory proof = new bytes32[](2);
        proof[0] = bytes32(uint256(1));
        proof[1] = bytes32(type(uint256).max);
        assertFalse(drop.verifyLeaf(ROOT, proof));
        vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
        drop.claim(42, ROOT, proof);
        vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
        drop.claim(42, bytes32(0), new bytes32[](0));
        // A path that is genuine for another root proves nothing here.
        vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
        drop.claim(42, leaves[5], _proof(5));
        _assertUnused(drop, 42);

        // Another leaf's path, a truncated path and an overlong path all fail.
        vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
        vault.claim(42, leaves[5], _proof(6));
        bytes32[] memory full = _proof(5);
        bytes32[] memory short = new bytes32[](2);
        short[0] = full[0];
        short[1] = full[1];
        vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
        vault.claim(42, leaves[5], short);
        bytes32[] memory long = new bytes32[](4);
        long[0] = full[0];
        long[1] = full[1];
        long[2] = full[2];
        long[3] = fixtureRoot;
        vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
        vault.claim(42, leaves[5], long);
        vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
        vault.claim(42, leaves[5], new bytes32[](0));
        _assertUnused(vault, 42);
        assertFalse(vault.isLeafClaimed(leaves[5]));

        vault.claim(42, leaves[5], full);
        _assertClaim(42, address(this), leaves[5], OPEN);
    }

    function test_DistinctLeavesClaimAcrossCallersAndBitmapWords() public {
        vm.warp(OPEN);
        vm.prank(ALICE);
        vault.claim(255, leaves[0], _proof(0));
        _assertUnused(vault, 254);
        _assertUnused(vault, 256);
        vm.prank(BOB);
        vault.claim(256, leaves[1], _proof(1));
        vault.claim(type(uint256).max, leaves[7], _proof(7));
        _assertClaim(255, ALICE, leaves[0], OPEN);
        _assertClaim(256, BOB, leaves[1], OPEN);
        _assertClaim(type(uint256).max, address(this), leaves[7], OPEN);
        _assertUnused(vault, 0);
        assertFalse(vault.isLeafClaimed(leaves[2]));
    }

    /// @dev Documents what the proof does not cover: the path authenticates the leaf, not the sender
    /// or the index, so whoever submits a genuine pair first is the one recorded.
    function test_KnownLimit_FirstSubmitterOfAPairIsRecorded() public {
        vm.warp(OPEN);
        vm.prank(BOB);
        vault.claim(9, leaves[0], _proof(0));
        vm.prank(address(0x1000));
        vm.expectRevert(TimeLockMerkleDropH17.AlreadyClaimed.selector);
        vault.claim(0, leaves[0], _proof(0));
        _assertClaim(9, BOB, leaves[0], OPEN);
    }

    function testFuzz_ClaimWithinWindowIsolatesBits(uint256 index, uint32 offset, uint8 first, uint8 step) public {
        uint256 timestamp = OPEN + (uint256(offset) % 1 days);
        uint256 a = uint256(first) % 8;
        uint256 b = (a + 1 + (uint256(step) % 7)) % 8;
        uint256 c = (b + 1) % 8 == a ? (b + 2) % 8 : (b + 1) % 8;
        vm.warp(timestamp);
        assertTrue(vault.isWindowOpen());
        vm.prank(ALICE);
        vault.claim(index, leaves[a], _proof(a));

        // Toggle a bit within the same word, then the word number at the same bit offset.
        _assertUnused(vault, index ^ 1);
        _assertUnused(vault, index ^ 256);
        vm.prank(BOB);
        vault.claim(index ^ 1, leaves[b], _proof(b));
        _assertClaim(index, ALICE, leaves[a], timestamp);
        _assertClaim(index ^ 1, BOB, leaves[b], timestamp);
        _assertUnused(vault, index ^ 256);

        // A fresh leaf cannot reuse the index, and a used leaf cannot take a fresh index.
        vm.expectRevert(TimeLockMerkleDropH17.AlreadyClaimed.selector);
        vault.claim(index, leaves[c], _proof(c));
        vm.expectRevert(TimeLockMerkleDropH17.AlreadyClaimed.selector);
        vault.claim(index ^ 256, leaves[a], _proof(a));
        _assertUnused(vault, index ^ 256);
        assertFalse(vault.isLeafClaimed(leaves[c]));
    }

    function testFuzz_DeploymentAndClaimWindow(uint256 time) public {
        uint256 timestamp = bound(time, OPEN - 1 days, EXPIRY + 1 days);
        vm.warp(timestamp);
        TimeLockMerkleDropH17 fresh = new TimeLockMerkleDropH17{salt: bytes32(time)}();
        assertEq(fresh.owner(), OWNER);
        bool open = timestamp >= OPEN && timestamp < EXPIRY;
        assertEq(fresh.isWindowOpen(), open);
        if (timestamp < OPEN) vm.expectRevert(TimeLockMerkleDropH17.NotYetUnlocked.selector);
        else if (timestamp >= EXPIRY) vm.expectRevert(TimeLockMerkleDropH17.DropExpired.selector);
        else vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
        fresh.claim(0, ROOT, new bytes32[](0));
        assertFalse(fresh.isClaimed(0));

        // The same deployment with a root whose tree is known accepts a genuine path only in the window.
        _swapRoot(fresh);
        bytes32[] memory proof = _proof(6);
        if (timestamp < OPEN) vm.expectRevert(TimeLockMerkleDropH17.NotYetUnlocked.selector);
        if (timestamp >= EXPIRY) vm.expectRevert(TimeLockMerkleDropH17.DropExpired.selector);
        fresh.claim(0, leaves[6], proof);
        assertEq(fresh.isClaimed(0), open);
        assertEq(fresh.isLeafClaimed(leaves[6]), open);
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

    function _assertUnused(TimeLockMerkleDropH17 target, uint256 index) private view {
        assertFalse(target.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = target.claimRecord(index);
        assertEq(claimant, address(0));
        assertEq(leaf, bytes32(0));
        assertEq(claimedAt, 0);
    }

    function _assertClaim(uint256 index, address expectedClaimant, bytes32 expectedLeaf, uint256 expectedTime)
        private
        view
    {
        assertTrue(vault.isClaimed(index));
        assertTrue(vault.isLeafClaimed(expectedLeaf));
        (address claimant, bytes32 leaf, uint64 claimedAt) = vault.claimRecord(index);
        assertEq(claimant, expectedClaimant);
        assertEq(leaf, expectedLeaf);
        assertEq(claimedAt, expectedTime);
    }

    /// @dev Rewrites the root literal in place, keeping the address and its storage.
    function _swapRoot(TimeLockMerkleDropH17 target) private {
        bytes memory code = address(target).code;
        assertGt(_replaceWord(code, ROOT, fixtureRoot), 0);
        vm.etch(address(target), code);
        assertEq(target.MERKLE_ROOT(), fixtureRoot);
    }

    function _replaceWord(bytes memory code, bytes32 from, bytes32 to) private pure returns (uint256 swaps) {
        for (uint256 i; i + 32 <= code.length; ++i) {
            bytes32 word;
            assembly ("memory-safe") {
                word := mload(add(add(code, 32), i))
            }
            if (word == from) {
                assembly ("memory-safe") {
                    mstore(add(add(code, 32), i), to)
                }
                ++swaps;
            }
        }
    }

    function _pair(bytes32 a, bytes32 b) private pure returns (bytes32) {
        return a < b ? keccak256(abi.encode(a, b)) : keccak256(abi.encode(b, a));
    }

    function _leafLevel() private view returns (bytes32[] memory level) {
        level = new bytes32[](8);
        for (uint256 i; i < 8; ++i) {
            level[i] = leaves[i];
        }
    }

    function _levelUp(bytes32[] memory level) private pure returns (bytes32[] memory next) {
        next = new bytes32[](level.length / 2);
        for (uint256 i; i < next.length; ++i) {
            next[i] = _pair(level[2 * i], level[2 * i + 1]);
        }
    }

    /// @dev Sibling path of leaves[position], bottom up.
    function _proof(uint256 position) private view returns (bytes32[] memory proof) {
        bytes32[] memory level = _leafLevel();
        proof = new bytes32[](3);
        for (uint256 depth; depth < 3; ++depth) {
            proof[depth] = level[position ^ 1];
            level = _levelUp(level);
            position >>= 1;
        }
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
