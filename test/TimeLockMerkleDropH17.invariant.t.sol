// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH17 as Drop} from "src/TimeLockMerkleDropH17.sol";

abstract contract Hour17Scenario is Test {
    uint256 internal constant OPEN = 1_798_711_200;
    uint256 internal constant EXPIRY = 1_798_797_600;
    bytes32 internal constant ROOT = 0xc710bac58e013c001d51305b21b1fec19d4e6add5d94c9a8ac680b9842e567b5;
    address internal constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    address payable internal constant ALICE = payable(address(0xA11CE));
    address payable internal constant BOB = payable(address(0xB0B));

    // A small domain produces repeated attempts and lets us check untouched neighbors after every call.
    uint256[6] internal indices = [uint256(0), 1, 254, 255, 256, type(uint256).max];
}

contract Hour17Handler is Hour17Scenario {
    struct FirstClaim {
        address claimant;
        uint256 time;
    }

    Drop private immutable drop;
    mapping(uint256 => FirstClaim) public firstClaim;
    uint256 public deposited;
    mapping(address => uint256) public paid;

    // Keep failures observable even when the invariant runner tolerates handler reverts.
    bool public depositFailed;
    bool public wrongClaimResult;
    bool public wrongSweepResult;

    constructor(Drop vault) {
        drop = vault;
    }

    function advanceTime(uint32 seed) external {
        uint256 time = vm.getBlockTimestamp();
        if (time < OPEN) {
            vm.warp(OPEN);
        } else if (time < EXPIRY - 1) {
            uint256 next = time + bound(seed, 2 hours, 6 hours);
            vm.warp(next < EXPIRY ? next : EXPIRY - 1);
        } else if (time == EXPIRY - 1) {
            vm.warp(EXPIRY);
        } else {
            vm.warp(time + bound(seed, 1, 1 days));
        }
    }

    function deposit(uint96 seed) external {
        uint256 amount = bound(seed, 1 wei, 100 ether);
        vm.deal(address(this), amount);
        (bool sent,) = address(drop).call{value: amount}("");
        if (!sent) depositFailed = true;
        deposited += amount;
    }

    function claim(uint8 choice, bool asAlice, bool valid) external {
        uint256 index = indices[choice % indices.length];
        address actor = asAlice ? ALICE : BOB;
        bytes32 leaf = valid ? ROOT : bytes32(0);
        bytes4 error;
        if (block.timestamp < OPEN) error = Drop.NotYetUnlocked.selector;
        else if (block.timestamp >= EXPIRY) error = Drop.DropExpired.selector;
        else if (firstClaim[index].claimant != address(0)) error = Drop.AlreadyClaimed.selector;
        else if (!valid) error = Drop.InvalidProof.selector;

        bytes memory data = abi.encodeCall(drop.claim, (index, leaf, new bytes32[](0)));
        if (!_matches(actor, data, error)) wrongClaimResult = true;
        if (error == 0) firstClaim[index] = FirstClaim(actor, block.timestamp);
    }

    function sweep(bool asOwner, uint8 choice) external {
        // The handler rejects ETH, so a failed payout can be followed by a retry to either actor.
        address payable to = choice % 3 == 0 ? ALICE : choice % 3 == 1 ? BOB : payable(address(this));
        uint256 outstanding = deposited - paid[ALICE] - paid[BOB];
        bytes4 error;
        if (!asOwner) error = Drop.NotOwner.selector;
        else if (block.timestamp < EXPIRY) error = Drop.DropNotExpired.selector;
        else if (to == address(this) && outstanding != 0) error = Drop.SweepFailed.selector;

        bytes memory data = abi.encodeCall(drop.sweepAfterExpiry, (to));
        if (!_matches(asOwner ? OWNER : ALICE, data, error)) wrongSweepResult = true;
        if (error == 0) paid[to] += outstanding;
    }

    function _matches(address sender, bytes memory data, bytes4 expectedError) private returns (bool) {
        vm.prank(sender);
        (bool ok, bytes memory result) = address(drop).call(data);
        if (expectedError == 0) return ok && result.length == 0;
        return !ok && result.length == 4 && bytes4(result) == expectedError;
    }
}

/// forge-config: default.invariant.runs = 256
/// forge-config: default.invariant.depth = 64
contract TimeLockMerkleDropH17InvariantTest is Hour17Scenario {
    Drop private drop;
    Hour17Handler private handler;

    function setUp() public {
        vm.warp(OPEN - 1);
        drop = new Drop();
        handler = new Hour17Handler(drop);
        targetContract(address(handler));
    }

    function invariant_OnlyAuthorizedSweepsMoveDeposits() public view {
        assertFalse(handler.depositFailed(), "deposit rejected");
        assertFalse(handler.wrongSweepResult(), "unexpected sweep result");
        assertEq(drop.owner(), OWNER);
        assertEq(drop.totalSupply(), 0);
        assertEq(ALICE.balance, handler.paid(ALICE));
        assertEq(BOB.balance, handler.paid(BOB));
        assertEq(address(drop).balance + ALICE.balance + BOB.balance, handler.deposited());
    }

    function invariant_BitmapAndRecordsMatchFirstValidClaims() public view {
        assertFalse(handler.wrongClaimResult(), "unexpected claim result");
        assertEq(drop.isWindowOpen(), block.timestamp >= OPEN && block.timestamp < EXPIRY);
        for (uint256 i; i < indices.length; ++i) {
            uint256 index = indices[i];
            (address expected, uint256 time) = handler.firstClaim(index);
            (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
            bool used = expected != address(0);
            assertEq(drop.isClaimed(index), used);
            assertEq(claimant, expected);
            assertEq(leaf, used ? ROOT : bytes32(0));
            assertEq(claimedAt, time);
        }
    }

    function afterInvariant() public {
        // Every sequence must leave the full remainder recoverable once the window closes.
        if (vm.getBlockTimestamp() < EXPIRY) vm.warp(EXPIRY);
        handler.sweep(true, 0);
        assertEq(address(drop).balance, 0);
        invariant_OnlyAuthorizedSweepsMoveDeposits();
        invariant_BitmapAndRecordsMatchFirstValidClaims();
    }
}
