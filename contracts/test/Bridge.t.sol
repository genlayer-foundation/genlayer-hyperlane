// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {GenLayerOutbox} from "../src/GenLayerOutbox.sol";
import {OutcomeReceiver} from "../src/OutcomeReceiver.sol";
import {IMessageRecipient, addressToBytes32} from "../src/IHyperlane.sol";

/// Stand-in Mailbox: charges a flat fee and delivers synchronously to a recipient on "another chain".
contract MockMailbox {
    uint32 public immutable localDomain;
    uint256 public fee;
    bytes32 public lastId;
    uint32 public lastDestination;
    bytes32 public lastRecipient;
    bytes public lastBody;
    address public lastSender;

    constructor(uint32 domain, uint256 fee_) {
        localDomain = domain;
        fee = fee_;
    }

    function setFee(uint256 fee_) external {
        fee = fee_;
    }

    function quoteDispatch(uint32, bytes32, bytes calldata) external view returns (uint256) {
        return fee;
    }

    function dispatch(uint32 d, bytes32 r, bytes calldata b) external payable returns (bytes32) {
        require(msg.value >= fee, "fee");
        lastDestination = d;
        lastRecipient = r;
        lastBody = b;
        lastSender = msg.sender;
        lastId = keccak256(abi.encode(d, r, b, block.number));
        return lastId;
    }

    function deliver(MockMailbox originMailbox, address recipient) external {
        IMessageRecipient(recipient).handle(
            originMailbox.localDomain(), addressToBytes32(originMailbox.lastSender()), originMailbox.lastBody()
        );
    }
}

contract MockIsm {
    function moduleType() external pure returns (uint8) {
        return 5;
    }
}

/// Plays the intelligent contract's ghost: an address that calls the outbox.
contract Ghost {
    function publish(GenLayerOutbox o, uint32 d, address r, bytes calldata p) external payable returns (uint64) {
        return o.publish{value: msg.value}(d, r, p, address(this));
    }

    receive() external payable {}
}

contract BridgeTest {
    uint32 constant GENLAYER = 4221;
    uint32 constant DEST = 84532;

    MockMailbox origin;
    MockMailbox dest;
    GenLayerOutbox outbox;
    Ghost ghost;
    Ghost stranger;
    OutcomeReceiver receiver;

    function setUp() public {
        origin = new MockMailbox(GENLAYER, 1 ether);
        dest = new MockMailbox(DEST, 0);
        outbox = new GenLayerOutbox(address(origin));
        ghost = new Ghost();
        stranger = new Ghost();
        receiver = new OutcomeReceiver(address(dest), GENLAYER, address(outbox), address(ghost), address(new MockIsm()));
    }

    function testPublishAndDeliver() public {
        ghost.publish{value: 1.5 ether}(outbox, DEST, address(receiver), abi.encode("YES"));
        require(outbox.refunds(address(ghost)) == 0.5 ether, "excess refunded");
        dest.deliver(origin, address(receiver));
        require(receiver.lastSequence() == 1, "sequence");
        require(keccak256(receiver.lastPayload()) == keccak256(abi.encode("YES")), "payload");
    }

    function testRejectsOtherSource() public {
        stranger.publish{value: 1 ether}(outbox, DEST, address(receiver), abi.encode("NO"));
        try dest.deliver(origin, address(receiver)) {
            revert("should have rejected");
        } catch Error(string memory reason) {
            require(keccak256(bytes(reason)) == keccak256("unknown intelligent contract"), reason);
        }
    }

    function testDeferThenRelay() public {
        ghost.publish{value: 0.1 ether}(outbox, DEST, address(receiver), abi.encode("LATER"));
        require(outbox.refunds(address(ghost)) == 0.1 ether, "value credited");
        (uint32 d,,) = outbox.pending(1);
        require(d == DEST, "stored");
        outbox.relay{value: 1 ether}(1);
        dest.deliver(origin, address(receiver));
        require(receiver.lastSequence() == 1, "delivered");
    }

    function testIgnoresStale() public {
        ghost.publish{value: 0}(outbox, DEST, address(receiver), abi.encode("FIRST")); // deferred, seq 1
        ghost.publish{value: 1 ether}(outbox, DEST, address(receiver), abi.encode("SECOND")); // seq 2
        dest.deliver(origin, address(receiver));
        outbox.relay{value: 1 ether}(1);
        dest.deliver(origin, address(receiver));
        require(receiver.lastSequence() == 2, "kept newest");
        require(keccak256(receiver.lastPayload()) == keccak256(abi.encode("SECOND")), "payload kept");
    }

    receive() external payable {}
}
