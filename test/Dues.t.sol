// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {Dues} from "../src/Dues.sol";

contract DuesTest is Test {
    Dues dues;
    address landlord = makeAddr("landlord");
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address carol = makeAddr("carol");

    uint256 constant SHARE = 1 ether;
    uint32 constant PERIOD = 30 days;

    function setUp() public {
        dues = new Dues();
        vm.deal(alice, 100 ether);
        vm.deal(bob, 100 ether);
        vm.deal(carol, 100 ether);
    }

    function _createGroup() internal returns (uint256 id) {
        vm.prank(landlord);
        id = dues.createGroup("Flat 4B rent", SHARE, PERIOD, 0);
    }

    function test_CreateGroup() public {
        uint256 id = _createGroup();
        (address collector, string memory name, uint256 share, uint32 period,,, bool active, uint256 count) =
            dues.getGroup(id);
        assertEq(collector, landlord);
        assertEq(name, "Flat 4B rent");
        assertEq(share, SHARE);
        assertEq(period, PERIOD);
        assertTrue(active);
        assertEq(count, 0);
    }

    function test_JoinDepositAndCollect() public {
        uint256 id = _createGroup();
        vm.prank(alice);
        dues.join{value: 3 ether}(id);
        vm.prank(bob);
        dues.join{value: 1 ether}(id);

        assertEq(dues.runway(id, alice), 3);
        assertEq(dues.runway(id, bob), 1);

        skip(PERIOD + 1);
        dues.collect(id); // anyone can crank

        assertEq(dues.claimable(landlord), 2 ether);
        (,, uint16 paidA, uint16 missedA, uint256 balA) = dues.memberOf(id, alice);
        assertEq(paidA, 1);
        assertEq(missedA, 0);
        assertEq(balA, 2 ether);
    }

    function test_MissedPaymentFlagged() public {
        uint256 id = _createGroup();
        vm.prank(alice);
        dues.join{value: 1 ether}(id);
        vm.prank(bob);
        dues.join(id); // no deposit

        skip(PERIOD + 1);
        vm.expectEmit(true, true, true, false);
        emit Dues.Missed(id, 1, bob);
        dues.collect(id);

        (,,, uint16 missedB,) = dues.memberOf(id, bob);
        assertEq(missedB, 1);
        assertEq(dues.claimable(landlord), 1 ether);
    }

    function test_CollectTooEarlyReverts() public {
        uint256 id = _createGroup();
        vm.prank(alice);
        dues.join{value: 1 ether}(id);
        vm.expectRevert(Dues.TooEarly.selector);
        dues.collect(id);
    }

    function test_MultiCycleCatchUp() public {
        uint256 id = _createGroup();
        vm.prank(alice);
        dues.join{value: 10 ether}(id);

        skip(3 * uint256(PERIOD) + 1);
        dues.collect(id);

        (,,,,, uint16 cycle,,) = dues.getGroup(id);
        assertEq(cycle, 3);
        assertEq(dues.claimable(landlord), 3 ether);
    }

    function test_ClaimPaysCollector() public {
        uint256 id = _createGroup();
        vm.prank(alice);
        dues.join{value: 2 ether}(id);
        skip(PERIOD + 1);
        dues.collect(id);

        uint256 before = landlord.balance;
        vm.prank(landlord);
        dues.claim();
        assertEq(landlord.balance - before, 1 ether);
        assertEq(dues.claimable(landlord), 0);
    }

    function test_WithdrawAnytime() public {
        uint256 id = _createGroup();
        vm.prank(alice);
        dues.join{value: 5 ether}(id);

        uint256 before = alice.balance;
        vm.prank(alice);
        dues.withdraw(id, 4 ether);
        assertEq(alice.balance - before, 4 ether);
        assertEq(dues.runway(id, alice), 1);
    }

    function test_LeaveRefundsBalance() public {
        uint256 id = _createGroup();
        vm.prank(alice);
        dues.join{value: 5 ether}(id);

        uint256 before = alice.balance;
        vm.prank(alice);
        dues.leave(id);
        assertEq(alice.balance - before, 5 ether);

        (,,,,,,, uint256 count) = dues.getGroup(id);
        assertEq(count, 0);
        (bool exists,,,,) = dues.memberOf(id, alice);
        assertFalse(exists);
    }

    function test_CloseGroupStopsCollections() public {
        uint256 id = _createGroup();
        vm.prank(alice);
        dues.join{value: 5 ether}(id);

        vm.prank(landlord);
        dues.closeGroup(id);

        skip(PERIOD + 1);
        vm.expectRevert(Dues.NotActive.selector);
        dues.collect(id);

        // member can still exit with funds
        vm.prank(alice);
        dues.withdraw(id, 5 ether);
    }

    function test_OnlyCollectorCanClose() public {
        uint256 id = _createGroup();
        vm.prank(alice);
        vm.expectRevert(Dues.NotCollector.selector);
        dues.closeGroup(id);
    }

    function test_CannotJoinTwice() public {
        uint256 id = _createGroup();
        vm.startPrank(alice);
        dues.join(id);
        vm.expectRevert(Dues.AlreadyMember.selector);
        dues.join(id);
        vm.stopPrank();
    }

    function test_CollectorCannotJoinOwnGroup() public {
        uint256 id = _createGroup();
        vm.deal(landlord, 1 ether);
        vm.prank(landlord);
        vm.expectRevert(Dues.BadParams.selector);
        dues.join(id);
    }

    function test_GroupsOfIndexes() public {
        uint256 id = _createGroup();
        vm.prank(alice);
        dues.join(id);
        (uint256[] memory joined,) = dues.groupsOf(alice);
        assertEq(joined.length, 1);
        assertEq(joined[0], id);
        (, uint256[] memory collecting) = dues.groupsOf(landlord);
        assertEq(collecting[0], id);
    }

    function test_FuzzDepositWithdraw(uint96 amt) public {
        vm.assume(amt > 0);
        uint256 id = _createGroup();
        vm.deal(alice, uint256(amt) * 2);
        vm.startPrank(alice);
        dues.join{value: amt}(id);
        dues.withdraw(id, amt);
        vm.stopPrank();
        (,,,, uint256 bal) = dues.memberOf(id, alice);
        assertEq(bal, 0);
    }
}
