// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {
    IMessageRecipient,
    IInterchainSecurityModule,
    ISpecifiesInterchainSecurityModule,
    addressToBytes32
} from "./IHyperlane.sol";

/// @title OutcomeReceiver
/// @notice Deployed on the destination EVM chain. Accepts outcomes from one GenLayer intelligent
/// contract, sent through one GenLayerOutbox on GenLayer Chain.
///
/// Checks, in order:
///  1. the caller is the local Mailbox (which has already run the ISM below);
///  2. the origin is the GenLayer Chain Hyperlane domain;
///  3. the Hyperlane sender is the GenLayerOutbox;
///  4. the envelope's source is the pinned intelligent contract address;
///  5. the outbox sequence is newer than the last one applied (messages can arrive out of order).
///
/// The ISM is set per recipient because a destination Mailbox's default ISM usually does not
/// include the GenLayer Chain validators. Use a message-ID multisig ISM listing them.
contract OutcomeReceiver is IMessageRecipient, ISpecifiesInterchainSecurityModule {
    address public immutable mailbox;
    uint32 public immutable originDomain;
    bytes32 public immutable outbox;
    address public immutable genlayerContract;
    IInterchainSecurityModule public immutable interchainSecurityModule;

    uint64 public lastSequence;
    bytes public lastPayload;

    event OutcomeReceived(uint64 indexed sequence, address indexed source, bytes payload);
    event StaleOutcomeIgnored(uint64 indexed sequence);

    constructor(address mailbox_, uint32 originDomain_, address outbox_, address genlayerContract_, address ism_) {
        require(mailbox_.code.length != 0, "mailbox has no code");
        require(ism_.code.length != 0, "ism has no code");
        require(originDomain_ != 0 && outbox_ != address(0) && genlayerContract_ != address(0), "bad route");
        mailbox = mailbox_;
        originDomain = originDomain_;
        outbox = addressToBytes32(outbox_);
        genlayerContract = genlayerContract_;
        interchainSecurityModule = IInterchainSecurityModule(ism_);
    }

    function handle(uint32 origin, bytes32 sender, bytes calldata message) external payable override {
        require(msg.sender == mailbox, "only mailbox");
        require(origin == originDomain, "unknown origin");
        require(sender == outbox, "unknown sender");
        (uint8 version, address source, uint64 seq,, bytes memory payload) =
            abi.decode(message, (uint8, address, uint64, uint32, bytes));
        require(version == 1, "unknown envelope version");
        require(source == genlayerContract, "unknown intelligent contract");
        if (seq <= lastSequence) {
            emit StaleOutcomeIgnored(seq);
            return;
        }
        lastSequence = seq;
        lastPayload = payload;
        emit OutcomeReceived(seq, source, payload);
    }
}
