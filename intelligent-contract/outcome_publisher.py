# v0.4.0
# { "Depends": "py-genlayer:kzybg95x1gn21dw72m7hyg0maaap04n4nx55j9yt6fkdqxtz6bz0" }

#
# The runner above (GenVM v0.6.0-rc17) deployed and ran on Bradbury Phase 3 on 2026-12-04. Use
# the GenVM version your target network runs. Keep the blank line under the header: GenVM reads
# every leading comment line as part of it.
#
# Example intelligent contract: resolves a yes/no question from a JSON endpoint and sends the
# FINALIZED outcome to an EVM chain through GenLayerOutbox + Hyperlane.
#
# The emit below is an external message. GenLayer only executes external messages after the
# transaction is finalized (on='finalized'; on='accepted' is not supported for them), so an
# outcome that is appealed and overturned never leaves GenLayer.

import json

import genlayer as gl
from genlayer.types import Address, u32

# Error taxonomy for failures inside the nondeterministic block (same prefixes as
# source-check). The validator compares a failed leader run against its own run by prefix:
#   [EXTERNAL]  deterministic outside refusal (source says "not resolved"): agree only on an
#               exact message match, so the transaction fails cleanly and can be retried later.
#   [TRANSIENT] flaky fetch / unparseable body: agree only when BOTH runs hit one.
ERROR_EXTERNAL = "[EXTERNAL]"
ERROR_TRANSIENT = "[TRANSIENT]"


def _error_text(err) -> str:
    """Message of a leader result or a raised UserError. GenVM v0.6 keeps a UserError's
    payload in `.data`; VMError and older SDKs use `.message`."""
    for attr in ("data", "message"):
        value = getattr(err, attr, None)
        if isinstance(value, str):
            return value
    return ""


@gl.evm.contract_interface
class Outbox:
    class View:
        pass

    class Write:
        def publish(self, destination: u32, recipient: Address, payload: bytes, refund_to: Address, /) -> None: ...


class OutcomePublisher(gl.contract.Contract):
    outbox: Address
    destination: u32
    recipient: Address
    source_url: str
    outcome: str

    def __init__(self, outbox: str, destination: int, recipient: str, source_url: str):
        self.outbox = Address(outbox)
        self.destination = u32(destination)
        self.recipient = Address(recipient)
        self.source_url = source_url
        self.outcome = ""

    @gl.public.write.payable
    def resolve(self) -> None:
        """Reads {"resolved": bool, "outcome": "YES"|"NO"} from source_url and publishes it.

        Attach enough GEN (gl.message.value) to cover the Hyperlane fee on GenLayer Chain
        (GenLayerOutbox.quote / Mailbox.quoteDispatch). If it is short, the outbox stores the
        envelope and anyone can send it later with GenLayerOutbox.relay.
        """
        url = self.source_url

        def read() -> str:
            try:
                body = gl.nondet.web.get(url, headers={"Accept": "application/json"}).body
                data = json.loads(body)
            except Exception as exc:
                raise gl.vm.UserError(f"{ERROR_TRANSIENT} fetch failed for {url}: {exc}")
            if not isinstance(data, dict):
                raise gl.vm.UserError(f"{ERROR_TRANSIENT} unexpected body from {url}")
            if data.get("resolved") is not True or data.get("outcome") not in ("YES", "NO"):
                raise gl.vm.UserError(f"{ERROR_EXTERNAL} not resolved")
            return data["outcome"]

        def agrees(result: gl.vm.Result) -> bool:
            try:
                mine = read()
            except gl.vm.UserError as exc:
                if isinstance(result, gl.vm.Return):
                    return False  # leader succeeded, validator errored -> disagree, rotate
                theirs, ours = _error_text(result), _error_text(exc)
                if ours.startswith(ERROR_EXTERNAL):
                    return ours == theirs
                return ours.startswith(ERROR_TRANSIENT) and theirs.startswith(ERROR_TRANSIENT)
            return isinstance(result, gl.vm.Return) and mine == result.calldata

        outcome = gl.vm.run_nondet(read, agrees)
        self.outcome = outcome
        payload = gl.evm.encode(tuple[str], (outcome,))
        Outbox(self.outbox).emit(value=gl.message.value).publish(
            self.destination, self.recipient, payload, gl.message.sender_address
        )

    @gl.public.view
    def get_outcome(self) -> str:
        return self.outcome
