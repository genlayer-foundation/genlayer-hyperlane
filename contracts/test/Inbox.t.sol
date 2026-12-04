// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {GenLayerInbox} from "../src/GenLayerInbox.sol";
import {FeesDistribution} from "../src/IGenLayerConsensus.sol";
import {addressToBytes32} from "../src/IHyperlane.sol";
import {MockIsm} from "./Bridge.t.sol";

interface Vm {
    function prank(address) external;
    function deal(address, uint256) external;
    function expectRevert(bytes calldata) external;
    function expectRevert() external;
    function etch(address, bytes calldata) external;
}

/// Plays ConsensusMain + AddressManager + FeeManager + TransactionFeesManager of one deployment.
contract MockConsensus {
    uint256 public fee = 0.004 ether;
    uint256 public validatorsPerRound = 5;
    uint256 public pendingRefund;
    mapping(address => bool) public isGhostContract;

    bool public reject;

    function setFee(uint256 f) external {
        fee = f;
    }

    function setReject(bool r) external {
        reject = r;
    }

    function register(address g) external {
        isGhostContract[g] = true;
    }

    function getAddressManager() external view returns (address) {
        return address(this);
    }

    function getAddressNonZero(string memory) external view returns (address) {
        return address(this);
    }

    function getValidatorsPerRound(uint256) external view returns (uint256) {
        return validatorsPerRound;
    }

    function calculateRoundFees(FeesDistribution memory, uint256 n, uint256) external view returns (uint256) {
        require(n == validatorsPerRound, "InvalidNumOfValidators");
        return fee;
    }

    function setPendingRefund() external payable {
        pendingRefund += msg.value;
    }

    function withdrawPendingFeeRefund() external {
        uint256 a = pendingRefund;
        pendingRefund = 0;
        (bool ok,) = msg.sender.call{value: a}("");
        require(ok);
    }

    /// Mirrors ConsensusHelpers.addTransactionWithFees: msg.value must cover the fees.
    function addTransaction(address sender, uint256 n, bytes memory, FeesDistribution memory f) external payable {
        require(!reject, "NonGenVMContract");
        require(msg.value >= fee + f.totalMessageFees, "InsufficientFees");
        require(n == validatorsPerRound, "InvalidNumOfValidators");
        lastSender = sender;
    }

    address public lastSender;
}

/// Plays an IC's ghost (GhostBlueprint): forwards to its owner with sender = msg.sender.
contract MockGhost {
    MockConsensus public immutable consensus;
    address public lastCaller;
    uint256 public lastValidators;
    uint256 public lastMaxRotations;
    bytes public lastTxData;
    uint256 public lastValidUntil;
    uint256 public lastValue;
    uint256 public calls;

    constructor(MockConsensus c) {
        consensus = c;
    }

    function owner() external view returns (address) {
        return address(consensus);
    }

    function addTransaction(uint256 n, uint256 maxRot, bytes memory txData, uint256 validUntil, FeesDistribution memory f)
        external
        payable
    {
        consensus.addTransaction{value: msg.value}(msg.sender, n, txData, f);
        lastCaller = msg.sender;
        lastValidators = n;
        lastMaxRotations = maxRot;
        lastTxData = txData;
        lastValidUntil = validUntil;
        lastValue = msg.value;
        calls++;
    }
}

contract InboxTest {
    Vm constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint32 constant BASE_SEPOLIA = 84532;
    address constant MAILBOX = address(0xA11CE);
    bytes32 constant SENDER = bytes32(uint256(uint160(0x1111111111111111111111111111111111111111)));

    MockConsensus consensus;
    MockGhost ghost;
    GenLayerInbox inbox;

    function setUp() public {
        vm.etch(MAILBOX, hex"00");
        consensus = new MockConsensus();
        ghost = new MockGhost(consensus);
        consensus.register(address(ghost));
        inbox = new GenLayerInbox(MAILBOX, address(new MockIsm()), address(this));
        inbox.setRoute(BASE_SEPOLIA, SENDER, address(ghost));
        inbox.setFeePolicy(_fees(), 3, 3600, 0.01 ether);
        vm.deal(address(this), 10 ether);
        (bool ok,) = address(inbox).call{value: 1 ether}("");
        require(ok);
    }

    function _fees() internal pure returns (FeesDistribution memory f) {
        uint256[] memory rot = new uint256[](1);
        rot[0] = 3;
        f = FeesDistribution(100, 200, 0, 1e15, 0, 0, rot, 2, 3e8, 2e7);
    }

    function _deliver(bytes memory body) internal {
        vm.prank(MAILBOX);
        inbox.handle(BASE_SEPOLIA, SENDER, body);
    }

    function testForwardsToGhostWithInboxAsSender() public {
        _deliver("hello");
        require(ghost.calls() == 1, "not forwarded");
        require(ghost.lastCaller() == address(inbox), "ghost caller");
        require(consensus.lastSender() == address(inbox), "consensus sender");
        require(ghost.lastValue() == 0.004 ether, "fee");
        require(ghost.lastValidators() == 5, "validators");
        require(ghost.lastMaxRotations() == 3, "rotations");
        require(ghost.lastValidUntil() == block.timestamp + 3600, "validUntil");
        require(
            keccak256(ghost.lastTxData())
                == keccak256(
                    hex"f846b84316007468616e646c655f6d657373616765046172677325a1a32983020000000000000000000000001111111111111111111111111111111111111111092b68656c6c6f00"
                ),
            "txData"
        );
        require(inbox.nonce() == 1, "nonce");
        require(inbox.pending(1).target == address(0), "still pending");
        require(address(inbox).balance == 1 ether - 0.004 ether, "balance");
    }

    /// Vectors produced by genlayer-js 2.2.0:
    /// toRlp([toHex(calldata.encode(makeCalldataObject("handle_message", args))), toHex(false)])
    function testCalldataMatchesGenlayerJs() public view {
        bytes memory body = new bytes(200);
        for (uint256 i = 0; i < 200; i++) {
            body[i] = 0xcd;
        }
        bytes memory got = inbox.encodeTxData(BASE_SEPOLIA, bytes32(type(uint256).max / 255 * 0xab), 300, body);
        bytes memory want = bytes.concat(
            hex"f9010cb9010816007468616e646c655f6d657373616765046172677325a1a3298302",
            bytes32(type(uint256).max / 255 * 0xab),
            hex"e112c30c",
            body,
            hex"00"
        );
        require(keccak256(got) == keccak256(want), "long vector");

        got = inbox.encodeTxData(1, bytes32(0), 65536, "");
        want =
            hex"f841b83e16007468616e646c655f6d65737361676504617267732509830200000000000000000000000000000000000000000000000000000000000000008180200300";
        require(keccak256(got) == keccak256(want), "empty body vector");
    }

    function testOnlyMailbox() public {
        vm.expectRevert(abi.encodeWithSelector(GenLayerInbox.NotMailbox.selector));
        inbox.handle(BASE_SEPOLIA, SENDER, "x");
    }

    function testUnknownOriginOrSenderReverts() public {
        vm.prank(MAILBOX);
        vm.expectRevert(abi.encodeWithSelector(GenLayerInbox.UnknownRoute.selector, uint32(1), SENDER));
        inbox.handle(1, SENDER, "x");
        vm.prank(MAILBOX);
        vm.expectRevert(abi.encodeWithSelector(GenLayerInbox.UnknownRoute.selector, BASE_SEPOLIA, bytes32(uint256(2))));
        inbox.handle(BASE_SEPOLIA, bytes32(uint256(2)), "x");
    }

    function testDisabledRouteReverts() public {
        inbox.setRoute(BASE_SEPOLIA, SENDER, address(0));
        vm.prank(MAILBOX);
        vm.expectRevert(abi.encodeWithSelector(GenLayerInbox.UnknownRoute.selector, BASE_SEPOLIA, SENDER));
        inbox.handle(BASE_SEPOLIA, SENDER, "x");
    }

    function testDefersWhenFeeAboveCapThenRetryAfterCapRaised() public {
        consensus.setFee(0.02 ether);
        _deliver("a");
        require(ghost.calls() == 0, "forwarded");
        require(inbox.pending(1).target == address(ghost), "not stored");
        inbox.setFeePolicy(_fees(), 3, 0, 0.05 ether);
        inbox.retry(1);
        require(ghost.calls() == 1 && ghost.lastValue() == 0.02 ether, "retry");
        require(ghost.lastValidUntil() == 0, "no deadline");
        vm.expectRevert(abi.encodeWithSelector(GenLayerInbox.NothingPending.selector, uint64(1)));
        inbox.retry(1);
    }

    function testDefersWhenUnfundedAndAnyoneCanPayRetry() public {
        inbox.withdraw(payable(address(0xBEEF)), address(inbox).balance);
        _deliver("b");
        require(ghost.calls() == 0, "forwarded");
        address stranger = address(0xCAFE);
        vm.deal(stranger, 1 ether);
        vm.prank(stranger);
        inbox.retry{value: 0.004 ether}(1);
        require(ghost.calls() == 1, "retry");
    }

    function testDefersWhenConsensusRejects() public {
        consensus.setReject(true);
        _deliver("c");
        require(ghost.calls() == 0, "forwarded");
        require(inbox.pending(1).body.length == 1, "body");
        require(address(inbox).balance == 1 ether, "fee spent");
        consensus.setReject(false);
        inbox.retry(1);
        require(ghost.calls() == 1, "retry");
    }

    function testRetryFailsLoudly() public {
        inbox.setFeePolicy(_fees(), 3, 0, 0);
        _deliver("d");
        vm.expectRevert(abi.encodeWithSelector(GenLayerInbox.FeeAboveCap.selector, 0.004 ether, 0));
        inbox.retry(1);
    }

    function testRevertsWhenRelayerGivesTooLittleGas() public {
        vm.prank(MAILBOX);
        (bool ok,) = address(inbox).call{gas: 1_000_000}(
            abi.encodeCall(inbox.handle, (BASE_SEPOLIA, SENDER, bytes("x")))
        );
        require(!ok, "accepted with too little gas");
        require(inbox.nonce() == 0, "nonce moved");
    }

    function testForwardFromSelfOnlySelf() public {
        vm.expectRevert(abi.encodeWithSelector(GenLayerInbox.OnlySelf.selector));
        inbox.forwardFromSelf(1);
    }

    function testNoncesIncrease() public {
        _deliver("1");
        _deliver("2");
        require(inbox.nonce() == 2 && ghost.calls() == 2, "nonces");
    }

    function testOwnerOnly() public {
        address stranger = address(0xCAFE);
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(GenLayerInbox.NotOwner.selector));
        inbox.setRoute(BASE_SEPOLIA, SENDER, address(ghost));
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(GenLayerInbox.NotOwner.selector));
        inbox.setInterchainSecurityModule(address(ghost));
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(GenLayerInbox.NotOwner.selector));
        inbox.withdraw(payable(stranger), 1);
    }

    function testRouteTargetMustBeGhost() public {
        MockGhost notRegistered = new MockGhost(consensus);
        vm.expectRevert(bytes("target is not a ghost"));
        inbox.setRoute(BASE_SEPOLIA, SENDER, address(notRegistered));
    }

    function testIsmSetter() public {
        address ism = address(new MockIsm());
        inbox.setInterchainSecurityModule(ism);
        require(address(inbox.interchainSecurityModule()) == ism, "ism");
        vm.expectRevert(bytes("ism has no code"));
        inbox.setInterchainSecurityModule(address(0x1234));
    }

    function testClaimConsensusRefund() public {
        consensus.setPendingRefund{value: 0.5 ether}();
        uint256 before = address(inbox).balance;
        inbox.claimConsensusRefund(address(ghost));
        require(address(inbox).balance == before + 0.5 ether, "refund");
    }

    function testOwnershipTwoStep() public {
        inbox.transferOwnership(address(0xCAFE));
        require(inbox.owner() == address(this), "changed early");
        vm.prank(address(0xCAFE));
        inbox.acceptOwnership();
        require(inbox.owner() == address(0xCAFE), "owner");
    }

    receive() external payable {}
}
