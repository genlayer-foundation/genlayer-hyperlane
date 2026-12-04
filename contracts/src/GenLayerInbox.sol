// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IMessageRecipient, IInterchainSecurityModule, ISpecifiesInterchainSecurityModule} from "./IHyperlane.sol";
import {
    FeesDistribution,
    IGhost,
    IConsensusMain,
    IAddressManager,
    IFeeManager,
    ITransactionFeesManager
} from "./IGenLayerConsensus.sol";
import {GenVMCalldata} from "./GenVMCalldata.sol";

/// @title GenLayerInbox
/// @notice Deployed on GenLayer Chain. Receives Hyperlane messages from other chains and turns
/// each one into a GenLayer transaction on an intelligent contract (IC).
///
/// Flow: remote sender -> remote Mailbox.dispatch -> relayer -> GenLayer Chain Mailbox.process
/// -> this ISM verifies -> `handle` -> IC ghost `addTransaction` -> GenLayer consensus runs
/// `<IC>.handle_message(origin, sender, nonce, body)`.
///
/// Authentication, in order:
///  1. `msg.sender == mailbox` (the Mailbox has already run `interchainSecurityModule`);
///  2. `(origin, sender)` is a route the owner enabled; the route names the target IC;
///  3. the IC sees `gl.message.sender_address == this inbox`, because the ghost passes
///     `sender: msg.sender` to ConsensusMain and CreationPhase trusts a ghost-provided sender.
///     The IC must pin this inbox address and reject other callers.
///
/// Fees: GenLayer consensus charges the submitter of `addTransaction` (`msg.value` must cover
/// `FeeManager.calculateRoundFees(fees, validators, 0) + fees.totalMessageFees`). Relayers send
/// no value with `process`, so the inbox pays from its own GEN balance, which anyone can top
/// up and the owner can withdraw. Unused fees are refunded by consensus to the transaction
/// origin, which is this inbox.
///
/// Forwarding never makes `handle` revert (a revert would leave the Hyperlane message
/// undelivered and stuck with the relayer). If forwarding fails (no balance, fee above the
/// cap, consensus rejects), the message is stored and anyone can `retry` it, optionally
/// paying the fee.
contract GenLayerInbox is IMessageRecipient, ISpecifiesInterchainSecurityModule {

    uint8 public constant VERSION = 1;
    /// IC method called for every message: handle_message(origin: int, sender: bytes, nonce: int, body: bytes).
    string public constant IC_METHOD = "handle_message";

    address public immutable mailbox;

    address public owner;
    address public pendingOwner;
    IInterchainSecurityModule public interchainSecurityModule;

    /// origin domain => Hyperlane sender (bytes32) => target IC (its ghost address). Zero = not allowed.
    mapping(uint32 => mapping(bytes32 => address)) public routes;

    /// Fee policy sent with every addTransaction. Build it off chain with genlayer-js
    /// `estimateTransactionFeesForWrite` against the target IC, then `setFeePolicy`.
    FeesDistribution internal _fees;
    uint256 public maxRotations;
    /// Seconds a created transaction may wait for activation; 0 = no deadline.
    uint256 public validity;
    /// Upper bound for the GEN paid per message from the inbox balance; guards against a fee
    /// policy or price change draining the balance.
    uint256 public maxFeePerMessage;
    /// Gas `handle` requires before it tries to forward. Without it, eth_estimateGas on
    /// Mailbox.process finds the cheapest gas at which the outer call still succeeds, which is
    /// one where the caught forward runs out of gas, so every relayed message would be deferred.
    /// A live forward used ~2.2M gas on a fork of Bradbury Phase 3 (Dec 2026).
    uint256 public forwardGas = 3_000_000;

    struct Message {
        address target;
        uint32 origin;
        bytes32 sender;
        bytes body;
    }

    /// Inbox nonce, one per accepted message, passed to the IC. Starts at 1.
    uint64 public nonce;
    /// Messages not forwarded yet, by inbox nonce.
    mapping(uint64 => Message) internal _pending;

    event Received(uint64 indexed nonce, uint32 indexed origin, bytes32 indexed sender, address target);
    event Forwarded(uint64 indexed nonce, address indexed target, uint256 fee);
    event Deferred(uint64 indexed nonce, address indexed target, bytes reason);
    event RouteSet(uint32 indexed origin, bytes32 indexed sender, address target);
    event IsmSet(address ism);
    event FeePolicySet(uint256 maxRotations, uint256 validity, uint256 maxFeePerMessage);
    event ForwardGasSet(uint256 gas);
    event Funded(address indexed from, uint256 amount);
    event Withdrawn(address indexed to, uint256 amount);
    event OwnershipTransferStarted(address indexed previousOwner, address indexed newOwner);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    error NotOwner();
    error NotMailbox();
    error UnknownRoute(uint32 origin, bytes32 sender);
    error NothingPending(uint64 nonce);
    error FeeAboveCap(uint256 fee, uint256 cap);
    error InsufficientBalance(uint256 fee, uint256 balance);
    error OnlySelf();
    error InsufficientGas(uint256 left, uint256 required);

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    constructor(address mailbox_, address ism_, address owner_) {
        require(mailbox_.code.length != 0, "mailbox has no code");
        require(ism_.code.length != 0, "ism has no code");
        require(owner_ != address(0), "zero owner");
        mailbox = mailbox_;
        interchainSecurityModule = IInterchainSecurityModule(ism_);
        owner = owner_;
        emit OwnershipTransferred(address(0), owner_);
        emit IsmSet(ism_);
    }

    /// Receives fee top-ups and consensus refunds (TransactionFeesManager pushes refunds with a
    /// 30,000 gas stipend and falls back to a pull credit; see `claimConsensusRefund`).
    receive() external payable {
        emit Funded(msg.sender, msg.value);
    }

    // ------------------------------------------------------------------ Hyperlane

    function handle(uint32 origin, bytes32 sender, bytes calldata body) external payable override {
        if (msg.sender != mailbox) revert NotMailbox();
        address target = routes[origin][sender];
        if (target == address(0)) revert UnknownRoute(origin, sender);
        if (msg.value != 0) emit Funded(msg.sender, msg.value);

        uint64 n = ++nonce;
        _pending[n] = Message(target, origin, sender, body);
        emit Received(n, origin, sender, target);

        // Make the relayer supply enough gas for the forward (see `forwardGas`).
        if (gasleft() < forwardGas) revert InsufficientGas(gasleft(), forwardGas);
        // External self-call so a failure rolls back only the forwarding attempt.
        try this.forwardFromSelf(n) {}
        catch (bytes memory reason) {
            emit Deferred(n, target, reason);
        }
    }

    // ------------------------------------------------------------------ forwarding

    /// Permissionless: forward a stored message. `msg.value` is added to the inbox balance
    /// first, so anyone can pay for a stuck message. Reverts if forwarding fails.
    function retry(uint64 n) external payable {
        if (msg.value != 0) emit Funded(msg.sender, msg.value);
        _forward(n);
    }

    /// Internal entry for the try/catch in `handle`.
    function forwardFromSelf(uint64 n) external {
        if (msg.sender != address(this)) revert OnlySelf();
        _forward(n);
    }

    function _forward(uint64 n) internal {
        Message memory m = _pending[n];
        if (m.target == address(0)) revert NothingPending(n);
        delete _pending[n];

        (uint256 validators, uint256 fee) = quote(m.target);
        if (fee > maxFeePerMessage) revert FeeAboveCap(fee, maxFeePerMessage);
        if (fee > address(this).balance) revert InsufficientBalance(fee, address(this).balance);

        uint256 validUntil = validity == 0 ? 0 : block.timestamp + validity;
        IGhost(m.target).addTransaction{value: fee}(
            validators, maxRotations, encodeTxData(m.origin, m.sender, n, m.body), validUntil, _fees
        );
        emit Forwarded(n, m.target, fee);
    }

    /// GenLayer txCalldata for `handle_message(origin, sender, nonce, body)`.
    function encodeTxData(uint32 origin, bytes32 sender, uint64 n, bytes memory body)
        public
        pure
        returns (bytes memory)
    {
        bytes memory args = bytes.concat(
            GenVMCalldata.uintValue(origin),
            GenVMCalldata.bytesValue(abi.encodePacked(sender)),
            GenVMCalldata.uintValue(n),
            GenVMCalldata.bytesValue(body)
        );
        return GenVMCalldata.wrap(GenVMCalldata.call(IC_METHOD, 4, args));
    }

    /// Validators for round 0 and the GEN the next forward to `target` costs, read from the
    /// FeeManager of the consensus deployment that owns the target's ghost.
    function quote(address target) public view returns (uint256 validators, uint256 fee) {
        IFeeManager fm = IFeeManager(_registry(target).getAddressNonZero("FeeManager"));
        validators = fm.getValidatorsPerRound(0);
        fee = fm.calculateRoundFees(_fees, validators, 0) + _fees.totalMessageFees;
    }

    /// Permissionless: pull consensus fee refunds that could not be pushed to this inbox.
    function claimConsensusRefund(address target) external {
        ITransactionFeesManager(_registry(target).getAddressNonZero("TransactionFeesManager"))
            .withdrawPendingFeeRefund();
    }

    function _registry(address target) internal view returns (IAddressManager) {
        return IAddressManager(IConsensusMain(IGhost(target).owner()).getAddressManager());
    }

    // ------------------------------------------------------------------ views

    function pending(uint64 n) external view returns (Message memory) {
        return _pending[n];
    }

    function feePolicy() external view returns (FeesDistribution memory) {
        return _fees;
    }

    // ------------------------------------------------------------------ owner

    /// Enable (target != 0) or disable (target == 0) messages from `sender` on `origin`.
    /// `target` must be the address of a deployed, FINALIZED intelligent contract.
    function setRoute(uint32 origin, bytes32 sender, address target) external onlyOwner {
        require(origin != 0 && sender != bytes32(0), "bad route");
        if (target != address(0)) {
            require(IConsensusMain(IGhost(target).owner()).isGhostContract(target), "target is not a ghost");
        }
        routes[origin][sender] = target;
        emit RouteSet(origin, sender, target);
    }

    function setInterchainSecurityModule(address ism) external onlyOwner {
        require(ism.code.length != 0, "ism has no code");
        interchainSecurityModule = IInterchainSecurityModule(ism);
        emit IsmSet(ism);
    }

    function setFeePolicy(
        FeesDistribution calldata fees,
        uint256 maxRotations_,
        uint256 validity_,
        uint256 maxFeePerMessage_
    ) external onlyOwner {
        _fees = fees;
        maxRotations = maxRotations_;
        validity = validity_;
        maxFeePerMessage = maxFeePerMessage_;
        emit FeePolicySet(maxRotations_, validity_, maxFeePerMessage_);
    }

    /// Gas `handle` must have left before forwarding. Keep it below the chain's max tx gas.
    function setForwardGas(uint256 gas) external onlyOwner {
        forwardGas = gas;
        emit ForwardGasSet(gas);
    }

    function withdraw(address payable to, uint256 amount) external onlyOwner {
        (bool ok,) = to.call{value: amount}("");
        require(ok, "withdraw failed");
        emit Withdrawn(to, amount);
    }

    function transferOwnership(address newOwner) external onlyOwner {
        pendingOwner = newOwner;
        emit OwnershipTransferStarted(owner, newOwner);
    }

    function acceptOwnership() external {
        require(msg.sender == pendingOwner, "not pending owner");
        emit OwnershipTransferred(owner, msg.sender);
        owner = msg.sender;
        pendingOwner = address(0);
    }
}
