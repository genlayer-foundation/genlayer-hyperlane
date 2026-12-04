// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// Minimal Hyperlane v3 interfaces used by this repo. Signatures match
/// hyperlane-xyz/hyperlane-monorepo solidity/contracts/interfaces.

interface IMailbox {
    function localDomain() external view returns (uint32);

    function delivered(bytes32 messageId) external view returns (bool);

    function dispatch(uint32 destinationDomain, bytes32 recipientAddress, bytes calldata messageBody)
        external
        payable
        returns (bytes32 messageId);

    function quoteDispatch(uint32 destinationDomain, bytes32 recipientAddress, bytes calldata messageBody)
        external
        view
        returns (uint256 fee);
}

interface IMessageRecipient {
    function handle(uint32 origin, bytes32 sender, bytes calldata message) external payable;
}

interface IInterchainSecurityModule {
    function moduleType() external view returns (uint8);

    function verify(bytes calldata metadata, bytes calldata message) external returns (bool);
}

/// A recipient that names its own ISM. The destination Mailbox uses it instead of its default ISM.
interface ISpecifiesInterchainSecurityModule {
    function interchainSecurityModule() external view returns (IInterchainSecurityModule);
}

function addressToBytes32(address a) pure returns (bytes32) {
    return bytes32(uint256(uint160(a)));
}
