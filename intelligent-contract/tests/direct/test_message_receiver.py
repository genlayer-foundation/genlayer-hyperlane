"""Direct-mode tests for message_receiver.py (genlayer-test). Run from intelligent-contract/:

    pytest tests/direct -v
"""

from pathlib import Path

CONTRACT = str(Path(__file__).resolve().parents[2] / "message_receiver.py")
ORIGIN = 84532
SENDER = bytes.fromhex("00" * 12 + "11" * 20)


def _hex(addr) -> str:
    if hasattr(addr, "as_hex"):
        return addr.as_hex
    return "0x" + bytes(addr).hex()


def _deploy(direct_vm, direct_deploy, direct_owner, inbox):
    direct_vm.sender = direct_owner
    return direct_deploy(CONTRACT, _hex(inbox), ORIGIN, "0x" + "11" * 20)


def test_stores_message_from_inbox(direct_vm, direct_deploy, direct_owner, direct_alice):
    c = _deploy(direct_vm, direct_deploy, direct_owner, direct_alice)
    direct_vm.sender = direct_alice
    c.handle_message(ORIGIN, SENDER, 1, b"hello")
    assert c.get_count() == 1
    m = c.get_message(1)
    assert m["origin"] == ORIGIN
    assert m["sender"] == "0x" + SENDER.hex()
    assert m["body"] == "0x" + b"hello".hex()
    assert c.get_latest()["nonce"] == 1


def test_rejects_other_caller(direct_vm, direct_deploy, direct_owner, direct_alice, direct_bob):
    c = _deploy(direct_vm, direct_deploy, direct_owner, direct_alice)
    direct_vm.sender = direct_bob
    with direct_vm.expect_revert("caller is not the inbox"):
        c.handle_message(ORIGIN, SENDER, 1, b"x")


def test_rejects_untrusted_origin_and_sender(direct_vm, direct_deploy, direct_owner, direct_alice):
    c = _deploy(direct_vm, direct_deploy, direct_owner, direct_alice)
    direct_vm.sender = direct_alice
    with direct_vm.expect_revert("untrusted origin"):
        c.handle_message(1, SENDER, 1, b"x")
    with direct_vm.expect_revert("untrusted sender"):
        c.handle_message(ORIGIN, b"\x22" * 32, 1, b"x")


def test_duplicate_nonce_ignored(direct_vm, direct_deploy, direct_owner, direct_alice):
    c = _deploy(direct_vm, direct_deploy, direct_owner, direct_alice)
    direct_vm.sender = direct_alice
    c.handle_message(ORIGIN, SENDER, 2, b"a")
    c.handle_message(ORIGIN, SENDER, 2, b"b")
    c.handle_message(ORIGIN, SENDER, 1, b"c")
    assert c.get_count() == 2
    assert c.get_message(2)["body"] == "0x61"
    assert c.get_latest()["nonce"] == 2
