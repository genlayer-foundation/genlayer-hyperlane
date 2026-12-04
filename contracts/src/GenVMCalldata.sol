// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title GenVMCalldata
/// @notice Builds the `txCalldata` that GenLayer consensus expects for a call to an intelligent
/// contract method, the same bytes genlayer-js 2.2.0 sends:
///
///     txCalldata = RLP([ genvmCalldata, leaderOnly ])
///     genvmCalldata = calldata.encode({"": method, "args": [...]})
///
/// genlayer-js: `serialize([encode(makeCalldataObject(fn, args)), leaderOnly])`, where
/// `serialize` is viem `toRlp(items.map(toHex))`, so `leaderOnly = false` becomes the RLP item
/// 0x00. The GenVM calldata format writes each value as a ULEB128 number whose low 3 bits are a
/// type tag (1 = positive int, 3 = bytes, 4 = string, 5 = array, 6 = map); map keys are sorted
/// and written as length + UTF-8 bytes. `"" < "args"`, so the method key comes first.
///
/// Only the shapes this repo needs are implemented: non-negative integers, byte strings, strings.
/// Checked against genlayer-js output in `test/Inbox.t.sol` (test vectors).
library GenVMCalldata {
    uint256 internal constant TYPE_PINT = 1;
    uint256 internal constant TYPE_BYTES = 3;
    uint256 internal constant TYPE_STR = 4;
    uint256 internal constant TYPE_ARR = 5;
    uint256 internal constant TYPE_MAP = 6;

    /// ULEB128.
    function uleb(uint256 v) internal pure returns (bytes memory out) {
        out = new bytes(37); // ceil(256 / 7)
        uint256 n;
        do {
            uint256 b = v & 0x7f;
            v >>= 7;
            if (v != 0) b |= 0x80;
            out[n++] = bytes1(uint8(b));
        } while (v != 0);
        assembly {
            mstore(out, n)
        }
    }

    function typed(uint256 v, uint256 t) internal pure returns (bytes memory) {
        require(v < (1 << 253), "value too large");
        return uleb((v << 3) | t);
    }

    function uintValue(uint256 v) internal pure returns (bytes memory) {
        return typed(v, TYPE_PINT);
    }

    function bytesValue(bytes memory b) internal pure returns (bytes memory) {
        return bytes.concat(typed(b.length, TYPE_BYTES), b);
    }

    function stringValue(string memory s) internal pure returns (bytes memory) {
        return bytes.concat(typed(bytes(s).length, TYPE_STR), bytes(s));
    }

    /// `{"": method, "args": [encodedArgs...]}`; `encodedArgs` is the concatenation of
    /// `argCount` already-encoded values.
    function call(string memory method, uint256 argCount, bytes memory encodedArgs)
        internal
        pure
        returns (bytes memory)
    {
        return bytes.concat(
            typed(2, TYPE_MAP),
            uleb(0), // key ""
            stringValue(method),
            uleb(4),
            "args",
            typed(argCount, TYPE_ARR),
            encodedArgs
        );
    }

    /// RLP([genvmCalldata, leaderOnly=false]).
    function wrap(bytes memory genvmCalldata) internal pure returns (bytes memory) {
        bytes memory payload = bytes.concat(rlpBytes(genvmCalldata), hex"00");
        return bytes.concat(rlpLength(payload.length, 0xc0), payload);
    }

    function rlpBytes(bytes memory b) internal pure returns (bytes memory) {
        if (b.length == 1 && uint8(b[0]) < 0x80) return b;
        return bytes.concat(rlpLength(b.length, 0x80), b);
    }

    function rlpLength(uint256 len, uint8 offset) internal pure returns (bytes memory) {
        if (len <= 55) return abi.encodePacked(uint8(offset + len));
        uint256 lenLen;
        for (uint256 x = len; x != 0; x >>= 8) lenLen++;
        bytes memory be = new bytes(lenLen);
        for (uint256 i = 0; i < lenLen; i++) {
            be[lenLen - 1 - i] = bytes1(uint8(len >> (8 * i)));
        }
        return bytes.concat(abi.encodePacked(uint8(offset + 55 + lenLen)), be);
    }
}
