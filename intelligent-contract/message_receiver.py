# v0.4.0
# { "Depends": "py-genlayer:kzybg95x1gn21dw72m7hyg0maaap04n4nx55j9yt6fkdqxtz6bz0" }

#
# The runner above (GenVM v0.6.0-rc17) deployed and ran on Bradbury Phase 3 on 2026-12-04. Use
# the GenVM version your target network runs. Keep the blank line under the header: GenVM reads
# every leading comment line as part of it.
#
# Example intelligent contract that receives Hyperlane messages from other chains through
# GenLayerInbox (contracts/src/GenLayerInbox.sol) on GenLayer Chain.
#
# GenLayerInbox calls the IC's ghost `addTransaction`, which submits a GenLayer transaction with
# sender = the inbox. So `gl.message.sender_address` is the inbox address here, and that is the
# only check that proves a call came through Hyperlane: pin the inbox at deploy time.
# The inbox has already checked the Hyperlane origin domain and sender against its route table;
# this contract checks them again so a misconfigured inbox route cannot reach it.

import genlayer as gl
from genlayer.storage import TreeMap
from genlayer.types import Address, u256


class MessageReceiver(gl.contract.Contract):
    inbox: Address
    trusted_origin: u256
    trusted_sender: str  # 0x-prefixed lowercase hex of the 32-byte Hyperlane sender
    # inbox nonce -> received message, as "<origin>|<sender hex>|<body hex>"
    messages: TreeMap[u256, str]
    count: u256
    last_nonce: u256

    def __init__(self, inbox: str, trusted_origin: int, trusted_sender: str):
        """trusted_sender: the remote sender as 32 bytes hex (an EVM address left-padded with zeros)."""
        self.inbox = Address(inbox)
        self.trusted_origin = u256(trusted_origin)
        self.trusted_sender = _normalize_sender(trusted_sender)
        self.count = u256(0)
        self.last_nonce = u256(0)

    @gl.public.write
    def handle_message(self, origin: int, sender: bytes, nonce: int, body: bytes) -> None:
        if gl.message.sender_address != self.inbox:
            raise gl.vm.UserError("[EXPECTED] caller is not the inbox")
        if origin != int(self.trusted_origin):
            raise gl.vm.UserError("[EXPECTED] untrusted origin")
        if len(sender) != 32 or "0x" + sender.hex() != self.trusted_sender:
            raise gl.vm.UserError("[EXPECTED] untrusted sender")
        key = u256(nonce)
        if key in self.messages:
            # The inbox never reuses a nonce; ignore duplicates instead of failing.
            return
        self.messages[key] = f"{origin}|0x{sender.hex()}|0x{body.hex()}"
        self.count = u256(int(self.count) + 1)
        if nonce > int(self.last_nonce):
            self.last_nonce = key

    @gl.public.view
    def get_message(self, nonce: int) -> dict:
        raw = self.messages.get(u256(nonce), "")
        if raw == "":
            return {}
        origin, sender, body = raw.split("|")
        return {"nonce": nonce, "origin": int(origin), "sender": sender, "body": body}

    @gl.public.view
    def get_latest(self) -> dict:
        return self.get_message(int(self.last_nonce))

    @gl.public.view
    def get_count(self) -> int:
        return int(self.count)


def _normalize_sender(s: str) -> str:
    h = s.lower().removeprefix("0x")
    if len(h) == 40:
        h = "0" * 24 + h
    if len(h) != 64:
        raise gl.vm.UserError("[EXPECTED] trusted_sender must be 20 or 32 bytes hex")
    bytes.fromhex(h)
    return "0x" + h
