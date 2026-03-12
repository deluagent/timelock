// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test, console} from "forge-std/Test.sol";
import {Timelock} from "../src/Timelock.sol";

/// @dev Simple target contract for testing execution
contract Target {
    uint256 public value;
    function setValue(uint256 v) external { value = v; }
}

contract TimelockTest is Test {
    Timelock tl;
    Target   target;

    address admin = makeAddr("admin");
    uint256 constant DELAY = 2 days;

    function setUp() public {
        tl     = new Timelock(admin, DELAY);
        target = new Target();
    }

    function _queue(uint256 eta) internal returns (bytes32 txHash) {
        vm.prank(admin);
        txHash = tl.queueTransaction(
            address(target), 0, "setValue(uint256)", abi.encode(42), eta
        );
    }

    function test_Deployment() public view {
        assertEq(tl.admin(), admin);
        assertEq(tl.delay(), DELAY);
    }

    function test_QueueAndExecute() public {
        uint256 eta = block.timestamp + DELAY + 1;
        bytes32 txHash = _queue(eta);

        assertTrue(tl.queuedTransactions(txHash));

        vm.warp(eta);
        vm.prank(admin);
        tl.executeTransaction(address(target), 0, "setValue(uint256)", abi.encode(42), eta);

        assertEq(target.value(), 42);
        assertFalse(tl.queuedTransactions(txHash)); // consumed
    }

    function test_CannotExecuteBeforeEta() public {
        uint256 eta = block.timestamp + DELAY + 1;
        _queue(eta);

        vm.prank(admin);
        vm.expectRevert(abi.encodeWithSelector(Timelock.NotReady.selector, eta, block.timestamp));
        tl.executeTransaction(address(target), 0, "setValue(uint256)", abi.encode(42), eta);
    }

    function test_CannotExecuteAfterGracePeriod() public {
        uint256 eta = block.timestamp + DELAY + 1;
        _queue(eta);

        uint256 gracePeriod = tl.GRACE_PERIOD(); // read BEFORE prank (would consume it)
        vm.warp(eta + gracePeriod + 1);
        vm.prank(admin);
        vm.expectRevert(abi.encodeWithSelector(Timelock.Expired.selector, eta, eta + gracePeriod));
        tl.executeTransaction(address(target), 0, "setValue(uint256)", abi.encode(42), eta);
    }

    function test_CancelTransaction() public {
        uint256 eta = block.timestamp + DELAY + 1;
        bytes32 txHash = _queue(eta);

        vm.prank(admin);
        tl.cancelTransaction(address(target), 0, "setValue(uint256)", abi.encode(42), eta);

        assertFalse(tl.queuedTransactions(txHash));

        // Cannot execute cancelled tx
        vm.warp(eta);
        vm.prank(admin);
        vm.expectRevert(Timelock.NotQueued.selector);
        tl.executeTransaction(address(target), 0, "setValue(uint256)", abi.encode(42), eta);
    }

    function test_EtaTooEarlyReverts() public {
        uint256 badEta = block.timestamp + DELAY - 1; // 1 second too early
        vm.prank(admin);
        vm.expectRevert(abi.encodeWithSelector(Timelock.EtaTooEarly.selector, badEta, block.timestamp + DELAY));
        tl.queueTransaction(address(target), 0, "setValue(uint256)", abi.encode(42), badEta);
    }

    function test_NonAdminCannotQueue() public {
        vm.prank(makeAddr("rando"));
        vm.expectRevert(Timelock.NotAdmin.selector);
        tl.queueTransaction(address(target), 0, "setValue(uint256)", abi.encode(42), block.timestamp + DELAY + 1);
    }

    function test_AdminTransfer() public {
        address newAdmin = makeAddr("newAdmin");

        // Queue setPendingAdmin via timelock itself
        uint256 eta = block.timestamp + DELAY + 1;
        vm.prank(admin);
        tl.queueTransaction(address(tl), 0, "setPendingAdmin(address)", abi.encode(newAdmin), eta);

        vm.warp(eta);
        vm.prank(admin);
        tl.executeTransaction(address(tl), 0, "setPendingAdmin(address)", abi.encode(newAdmin), eta);

        assertEq(tl.pendingAdmin(), newAdmin);

        vm.prank(newAdmin);
        tl.acceptAdmin();
        assertEq(tl.admin(), newAdmin);
    }

    function test_CannotExecuteUnqueued() public {
        uint256 eta = block.timestamp + DELAY + 1;
        vm.warp(eta);
        vm.prank(admin);
        vm.expectRevert(Timelock.NotQueued.selector);
        tl.executeTransaction(address(target), 0, "setValue(uint256)", abi.encode(42), eta);
    }
}
