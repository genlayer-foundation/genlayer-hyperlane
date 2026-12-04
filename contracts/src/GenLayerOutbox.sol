// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IMailbox, addressToBytes32} from "./IHyperlane.sol";

/// @title GenLayerOutbox
/// @notice Deployed on GenLayer Chain. Turns a finalized external message from a GenLayer
/// intelligent contract into a Hyperlane message.
///
/// An intelligent contract (IC) calls `publish` through an external message. External messages
/// are executed by the IC's ghost contract only after the IC transaction is FINALIZED, and the
/// ghost has the IC's address, so `msg.sender` here is the IC address. The outbox writes that
/// address into the envelope, so a destination contract can tell which IC produced the outcome
/// even though the Hyperlane sender is always this outbox.
///
/// The outbox is permissionless: anyone may call it, but nobody can forge another caller's
/// address in the envelope. Destinations must pin the IC address they trust.
///
/// Dispatch never makes `publish` revert. If the attached value does not cover the Mailbox
/// fee, or dispatch fails, the envelope is stored and anyone can send it later with `relay`.
contract GenLayerOutbox {
    uint8 public constant ENVELOPE_VERSION = 1;

    IMailbox public immutable mailbox;

    struct Pending {
        uint32 destination;
        bytes32 recipient;
        bytes envelope;
    }

    /// Outbox sequence, also written into each envelope. Starts at 1.
    uint64 public sequence;
    /// Envelopes that were not dispatched yet, by sequence.
    mapping(uint64 => Pending) public pending;
    /// Unused value, withdrawable by the address named as `refundTo`.
    mapping(address => uint256) public refunds;

    event Published(
        uint64 indexed sequence, address indexed source, uint32 indexed destination, bytes32 recipient, bytes32 messageId
    );
    event Deferred(uint64 indexed sequence, address indexed source, uint32 indexed destination, bytes32 recipient);
    event Relayed(uint64 indexed sequence, bytes32 messageId);

    constructor(address mailbox_) {
        require(mailbox_.code.length != 0, "mailbox has no code");
        mailbox = IMailbox(mailbox_);
    }

    /// Envelope = abi.encode(uint8 version, address source, uint64 sequence, uint32 originChainId, bytes payload).
    function encodeEnvelope(address source, uint64 seq, bytes calldata payload) public view returns (bytes memory) {
        return abi.encode(ENVELOPE_VERSION, source, seq, uint32(block.chainid), payload);
    }

    function quote(uint32 destination, address recipient, bytes calldata payload) external view returns (uint256) {
        bytes memory envelope = encodeEnvelope(msg.sender, sequence + 1, payload);
        return mailbox.quoteDispatch(destination, addressToBytes32(recipient), envelope);
    }

    /// Called by an intelligent contract's ghost (or anyone). `msg.value` pays the Mailbox fee;
    /// any excess is credited to `refundTo`.
    function publish(uint32 destination, address recipient, bytes calldata payload, address refundTo)
        external
        payable
        returns (uint64 seq)
    {
        require(destination != 0 && recipient != address(0), "bad route");
        require(refundTo != address(0), "zero refund address");
        seq = ++sequence;
        bytes32 to = addressToBytes32(recipient);
        bytes memory envelope = encodeEnvelope(msg.sender, seq, payload);

        uint256 fee;
        try mailbox.quoteDispatch(destination, to, envelope) returns (uint256 f) {
            fee = f;
        } catch {
            fee = type(uint256).max;
        }
        if (fee <= msg.value) {
            try mailbox.dispatch{value: fee}(destination, to, envelope) returns (bytes32 messageId) {
                refunds[refundTo] += msg.value - fee;
                emit Published(seq, msg.sender, destination, to, messageId);
                return seq;
            } catch {}
        }
        refunds[refundTo] += msg.value;
        pending[seq] = Pending(destination, to, envelope);
        emit Deferred(seq, msg.sender, destination, to);
    }

    /// Permissionless: send a deferred envelope, paying the current fee. Excess goes back to the caller's refunds.
    function relay(uint64 seq) external payable returns (bytes32 messageId) {
        Pending memory p = pending[seq];
        require(p.envelope.length != 0, "nothing pending");
        delete pending[seq];
        uint256 fee = mailbox.quoteDispatch(p.destination, p.recipient, p.envelope);
        require(msg.value >= fee, "fee not covered");
        messageId = mailbox.dispatch{value: fee}(p.destination, p.recipient, p.envelope);
        refunds[msg.sender] += msg.value - fee;
        emit Relayed(seq, messageId);
    }

    function withdrawRefund(address payable to) external {
        uint256 amount = refunds[msg.sender];
        refunds[msg.sender] = 0;
        (bool ok,) = to.call{value: amount}("");
        require(ok, "refund failed");
    }
}
