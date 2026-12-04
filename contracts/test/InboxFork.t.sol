// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {GenLayerInbox} from "../src/GenLayerInbox.sol";
import {FeesDistribution} from "../src/IGenLayerConsensus.sol";

interface VmFork {
    function envOr(string calldata, string calldata) external returns (string memory);
    function envOr(string calldata, address) external returns (address);
    function createSelectFork(string calldata) external returns (uint256);
    function prank(address) external;
    function deal(address, uint256) external;
    function etch(address, bytes calldata) external;
}

/// Foundry has no Arbitrum precompiles. The consensus contracts read ArbSys (0x64) for the L2
/// block number, which on Arbitrum equals block.number.
contract ArbSysStub {
    function arbBlockNumber() external view returns (uint256) {
        return block.number;
    }

    function arbBlockHash(uint256 n) external view returns (bytes32) {
        return blockhash(n);
    }

    function arbChainID() external view returns (uint256) {
        return block.chainid;
    }

    /// Value read from GenLayer Chain Testnet on 2026-12-04 (ArbOS 116 = 55 + 61).
    function arbOSVersion() external pure returns (uint256) {
        return 116;
    }
}

/// Runs the inbox against the LIVE GenLayer Chain Testnet consensus (Bradbury Phase 3) on a fork:
/// real Mailbox address, real ISM, real ghost, real FeeManager and ConsensusMain. Only the
/// Mailbox is impersonated (the ISM check is not exercised here).
///
///   GENLAYER_FORK_RPC=https://rpc.testnet-chain.genlayer.com forge test --match-contract InboxFork -vv
///
/// Skipped when GENLAYER_FORK_RPC is unset. FORK_TARGET_IC defaults to an IC that received
/// transactions on Phase 3 in Dec 2026.
/// ArbGasInfo (0x6c) stub with values read from GenLayer Chain Testnet on 2026-12-04.
contract ArbGasInfoStub {
    function getMaxTxGasLimit() external pure returns (uint256) {
        return 32_000_000;
    }

    function getMinimumGasPrice() external pure returns (uint256) {
        return 10_000_000;
    }

    function getPricesInWei() external pure returns (uint256, uint256, uint256, uint256, uint256, uint256) {
        return (0, 0, 200_000_000_000, 10_000_000, 0, 10_000_000);
    }

    function getL1BaseFeeEstimate() external pure returns (uint256) {
        return 0;
    }

    function getGasAccountingParams() external pure returns (uint256, uint256, uint256) {
        return (7_000_000, 32_000_000, 32_000_000);
    }
}

contract InboxForkTest {
    VmFork constant vm = VmFork(address(uint160(uint256(keccak256("hevm cheat code")))));

    address constant MAILBOX = 0x6Ee210B4c78D03cE422da56ccfA7f89e7bCfDc38;
    /// messageIdMultisig, Hyperlane's Base Sepolia validator 0x3c65…6e7c, 1 of 1 (already deployed).
    address constant ISM = 0x83C5D8d82cA30c0d45007BE15ce480674CAA3Cc7;
    uint32 constant BASE_SEPOLIA = 84532;
    bytes32 constant SENDER = bytes32(uint256(0xbeef));

    function testForwardOnLiveConsensus() public {
        string memory rpc = vm.envOr("GENLAYER_FORK_RPC", string(""));
        if (bytes(rpc).length == 0) return;
        vm.createSelectFork(rpc);
        vm.etch(address(0x64), address(new ArbSysStub()).code);
        vm.etch(address(0x6c), address(new ArbGasInfoStub()).code);
        address target = vm.envOr("FORK_TARGET_IC", address(0x99609545d458cCe960356e41A13DF8A0C63753cB));

        GenLayerInbox inbox = new GenLayerInbox(MAILBOX, ISM, address(this));
        inbox.setRoute(BASE_SEPOLIA, SENDER, target);

        // What genlayer-js 2.2.0 buildEstimatedFeesDistribution produces from the live fee
        // policy (GENPerTimeUnit 1, storageUnitPrice 2.5e8, gas price 1e7, 120% cap headroom).
        uint256[] memory rot = new uint256[](1);
        rot[0] = 3;
        inbox.setFeePolicy(FeesDistribution(100, 200, 0, 1e15, 0, 0, rot, 2, 3e8, 1.2e7), 3, 3600, 0.1 ether);

        (uint256 validators, uint256 fee) = inbox.quote(target);
        require(validators == 5, "validators");
        require(fee > 0 && fee < 0.1 ether, "fee");

        vm.deal(address(inbox), 1 ether);
        vm.prank(MAILBOX);
        inbox.handle(BASE_SEPOLIA, SENDER, "hello from Base Sepolia");

        require(inbox.pending(1).target == address(0), "deferred: consensus rejected the forward");
        require(address(inbox).balance == 1 ether - fee, "fee not paid");
    }
}
