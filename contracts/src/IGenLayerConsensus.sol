// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// Minimal GenLayer consensus interfaces used by GenLayerInbox. Signatures match
/// genlayerlabs/genlayer-consensus v0.6.0 (8805afba, deployed as Bradbury Phase 3):
///   contracts/interfaces/IFeeManager.sol            FeesDistribution, calculateRoundFees
///   contracts/ghost_contracts/GhostBlueprint.sol    addTransaction (ghost -> ConsensusMain)
///   contracts/ConsensusMainWithFees.sol             getAddressManager
///   contracts/fees/TransactionFeesManager.sol       withdrawPendingFeeRefund

struct FeesDistribution {
    uint256 leaderTimeunitsAllocation;
    uint256 validatorTimeunitsAllocation;
    uint256 appealRounds;
    uint256 executionBudgetPerRound;
    uint256 executionConsumed;
    uint256 totalMessageFees;
    uint256[] rotations;
    uint256 maxPriceGenPerTimeUnit;
    uint256 storageFeeMaxGasPrice;
    uint256 receiptFeeMaxGasPrice;
}

/// The ghost contract of an intelligent contract (same address as the IC). Its owner is the
/// ConsensusMain of the deployment that created it.
interface IGhost {
    function owner() external view returns (address);

    /// Forwards to ConsensusMain.addTransaction with sender = msg.sender (the caller of the
    /// ghost), recipient = the ghost, userValue = 0 and msg.value as the fee deposit.
    function addTransaction(
        uint256 numOfInitialValidators,
        uint256 maxRotations,
        bytes memory txData,
        uint256 validUntil,
        FeesDistribution memory feesDistribution
    ) external payable;
}

interface IConsensusMain {
    function getAddressManager() external view returns (address);

    function isGhostContract(address addr) external view returns (bool);
}

interface IAddressManager {
    function getAddressNonZero(string memory key) external view returns (address);
}

interface IFeeManager {
    function getValidatorsPerRound(uint256 round) external view returns (uint256);

    function calculateRoundFees(FeesDistribution memory feesDistribution, uint256 numOfInitialValidators, uint256 round)
        external
        view
        returns (uint256);
}

interface ITransactionFeesManager {
    function withdrawPendingFeeRefund() external;
}
