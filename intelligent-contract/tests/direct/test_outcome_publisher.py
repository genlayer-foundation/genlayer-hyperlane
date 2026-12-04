"""Direct-mode tests for outcome_publisher.py error handling (genlayer-test). Run from
intelligent-contract/:

    pytest tests/direct -v

Only the paths that fail before the outbox emit are covered here; the emit itself is
exercised end to end on a network.
"""

import json
from pathlib import Path

CONTRACT = str(Path(__file__).resolve().parents[2] / "outcome_publisher.py")
URL = "https://example.org/outcome.json"
URL_RE = r"https://example\.org/outcome\.json"


def _deploy(direct_vm, direct_deploy, direct_owner):
    direct_vm.sender = direct_owner
    return direct_deploy(CONTRACT, "0x" + "22" * 20, 84532, "0x" + "11" * 20, URL)


def test_unresolved_source_raises_external_error(direct_vm, direct_deploy, direct_owner):
    c = _deploy(direct_vm, direct_deploy, direct_owner)
    direct_vm.mock_web(URL_RE, {"status": 200, "body": json.dumps({"resolved": False})})
    with direct_vm.expect_revert("[EXTERNAL] not resolved"):
        c.resolve()
    assert c.get_outcome() == ""


def test_unparseable_body_raises_transient_error(direct_vm, direct_deploy, direct_owner):
    c = _deploy(direct_vm, direct_deploy, direct_owner)
    direct_vm.mock_web(URL_RE, {"status": 200, "body": "<html>not json</html>"})
    with direct_vm.expect_revert("[TRANSIENT]"):
        c.resolve()


def test_validator_compares_errors_by_prefix(direct_vm, direct_deploy, direct_owner):
    c = _deploy(direct_vm, direct_deploy, direct_owner)
    resolved = {"status": 200, "body": json.dumps({"resolved": True, "outcome": "YES"})}
    direct_vm.mock_web(URL_RE, resolved)
    # A successful leader run captures the validator; the outbox emit afterwards is not
    # what this test is about, so a direct-mode failure there is ignored.
    try:
        c.resolve()
    except Exception:
        pass
    assert direct_vm.run_validator(leader_result="YES") is True
    assert direct_vm.run_validator(leader_result="NO") is False

    # The validator now sees an unresolved source.
    direct_vm.clear_mocks()
    direct_vm.mock_web(URL_RE, {"status": 200, "body": json.dumps({"resolved": False})})
    # [EXTERNAL]: agree only on the exact message.
    assert direct_vm.run_validator(leader_error=Exception("[EXTERNAL] not resolved")) is True
    assert direct_vm.run_validator(leader_error=Exception("[EXTERNAL] other")) is False
    # Leader hit a transient failure, validator a deterministic refusal: disagree.
    assert direct_vm.run_validator(leader_error=Exception("[TRANSIENT] fetch failed")) is False
    # Leader claims an outcome the validator cannot reproduce: disagree.
    assert direct_vm.run_validator(leader_result="YES") is False

    # Both runs hit a transient failure: agree, so the tx fails and can be re-sent.
    direct_vm.clear_mocks()
    direct_vm.mock_web(URL_RE, {"status": 200, "body": "<html>not json</html>"})
    assert direct_vm.run_validator(leader_error=Exception("[TRANSIENT] fetch failed")) is True
