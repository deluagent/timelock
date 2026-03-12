// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title Timelock
/// @notice Governance delay contract. Queued transactions must wait `delay` seconds
///         before they can be executed. Gives the community time to react to changes.
///
/// @dev Used by DAOs to prevent rug pulls. Pattern:
///   1. Admin queues a transaction (with future eta = block.timestamp + delay)
///   2. Community has `delay` seconds to review and exit if they disagree
///   3. After eta, anyone can execute the queued transaction
///   4. Transactions expire after `GRACE_PERIOD` (stale proposals auto-cancel)
///
/// @dev The tx hash = keccak256(target, value, signature, data, eta)
///      Same call at a different eta = different tx hash = new queue entry.
///
/// @dev Real usage: Compound's Governor Bravo + Timelock, Uniswap governance,
///      MakerDAO MCD. Every serious DeFi protocol has a timelock on admin functions.
contract Timelock {

    // ─── Constants ────────────────────────────────────────────────────────────
    uint256 public constant GRACE_PERIOD   = 14 days;
    uint256 public constant MINIMUM_DELAY  = 2 days;
    uint256 public constant MAXIMUM_DELAY  = 30 days;

    // ─── State ────────────────────────────────────────────────────────────────
    address public admin;
    address public pendingAdmin;
    uint256 public delay;

    mapping(bytes32 => bool) public queuedTransactions;

    // ─── Events ───────────────────────────────────────────────────────────────
    event NewDelay(uint256 indexed newDelay);
    event NewAdmin(address indexed newAdmin);
    event NewPendingAdmin(address indexed newPendingAdmin);
    event QueueTransaction(bytes32 indexed txHash, address indexed target, uint256 value, string signature, bytes data, uint256 eta);
    event CancelTransaction(bytes32 indexed txHash, address indexed target, uint256 value, string signature, bytes data, uint256 eta);
    event ExecuteTransaction(bytes32 indexed txHash, address indexed target, uint256 value, string signature, bytes data, uint256 eta);

    // ─── Errors ───────────────────────────────────────────────────────────────
    error NotAdmin();
    error NotPendingAdmin();
    error DelayOutOfRange(uint256 delay, uint256 min, uint256 max);
    error EtaTooEarly(uint256 eta, uint256 minEta);
    error NotQueued();
    error NotReady(uint256 eta, uint256 current);
    error Expired(uint256 eta, uint256 expiry);
    error ExecutionFailed(bytes returnData);

    constructor(address admin_, uint256 delay_) {
        if (delay_ < MINIMUM_DELAY || delay_ > MAXIMUM_DELAY) {
            revert DelayOutOfRange(delay_, MINIMUM_DELAY, MAXIMUM_DELAY);
        }
        admin = admin_;
        delay = delay_;
    }

    receive() external payable {}

    // ─── Admin ────────────────────────────────────────────────────────────────

    function setDelay(uint256 delay_) external {
        if (msg.sender != address(this)) revert NotAdmin(); // must go through timelock
        if (delay_ < MINIMUM_DELAY || delay_ > MAXIMUM_DELAY) {
            revert DelayOutOfRange(delay_, MINIMUM_DELAY, MAXIMUM_DELAY);
        }
        delay = delay_;
        emit NewDelay(delay_);
    }

    function setPendingAdmin(address pendingAdmin_) external {
        if (msg.sender != address(this)) revert NotAdmin();
        pendingAdmin = pendingAdmin_;
        emit NewPendingAdmin(pendingAdmin_);
    }

    function acceptAdmin() external {
        if (msg.sender != pendingAdmin) revert NotPendingAdmin();
        admin = pendingAdmin;
        pendingAdmin = address(0);
        emit NewAdmin(admin);
    }

    // ─── Queue ────────────────────────────────────────────────────────────────

    /// @notice Queue a transaction to execute after the delay.
    /// @param target Contract to call
    /// @param value ETH to send
    /// @param signature Function signature (e.g., "transfer(address,uint256)")
    /// @param data ABI-encoded calldata (excluding selector)
    /// @param eta Earliest execution timestamp (must be >= now + delay)
    function queueTransaction(
        address target,
        uint256 value,
        string calldata signature,
        bytes calldata data,
        uint256 eta
    ) external returns (bytes32) {
        if (msg.sender != admin) revert NotAdmin();
        uint256 minEta = block.timestamp + delay;
        if (eta < minEta) revert EtaTooEarly(eta, minEta);

        bytes32 txHash = _txHash(target, value, signature, data, eta);
        queuedTransactions[txHash] = true;

        emit QueueTransaction(txHash, target, value, signature, data, eta);
        return txHash;
    }

    // ─── Cancel ───────────────────────────────────────────────────────────────

    function cancelTransaction(
        address target,
        uint256 value,
        string calldata signature,
        bytes calldata data,
        uint256 eta
    ) external {
        if (msg.sender != admin) revert NotAdmin();
        bytes32 txHash = _txHash(target, value, signature, data, eta);
        if (!queuedTransactions[txHash]) revert NotQueued();

        queuedTransactions[txHash] = false;
        emit CancelTransaction(txHash, target, value, signature, data, eta);
    }

    // ─── Execute ──────────────────────────────────────────────────────────────

    /// @notice Execute a queued transaction after the eta has passed.
    function executeTransaction(
        address target,
        uint256 value,
        string calldata signature,
        bytes calldata data,
        uint256 eta
    ) external payable returns (bytes memory) {
        if (msg.sender != admin) revert NotAdmin();

        bytes32 txHash = _txHash(target, value, signature, data, eta);
        if (!queuedTransactions[txHash]) revert NotQueued();
        if (block.timestamp < eta) revert NotReady(eta, block.timestamp);
        if (block.timestamp > eta + GRACE_PERIOD) revert Expired(eta, eta + GRACE_PERIOD);

        queuedTransactions[txHash] = false;

        // Build calldata: selector + data (or just data if no signature)
        bytes memory callData;
        if (bytes(signature).length == 0) {
            callData = data;
        } else {
            callData = abi.encodePacked(bytes4(keccak256(bytes(signature))), data);
        }

        (bool ok, bytes memory returnData) = target.call{value: value}(callData);
        if (!ok) revert ExecutionFailed(returnData);

        emit ExecuteTransaction(txHash, target, value, signature, data, eta);
        return returnData;
    }

    // ─── Internal ─────────────────────────────────────────────────────────────

    function _txHash(
        address target,
        uint256 value,
        string calldata signature,
        bytes calldata data,
        uint256 eta
    ) internal pure returns (bytes32) {
        return keccak256(abi.encode(target, value, signature, data, eta));
    }

    function getTxHash(
        address target,
        uint256 value,
        string calldata signature,
        bytes calldata data,
        uint256 eta
    ) external pure returns (bytes32) {
        return keccak256(abi.encode(target, value, signature, data, eta));
    }
}
