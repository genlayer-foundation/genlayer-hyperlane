# v0.4.0
# { "Depends": "py-genlayer:kzybg95x1gn21dw72m7hyg0maaap04n4nx55j9yt6fkdqxtz6bz0" }
#
# TODO(verify): the Depends hash above is the one used by a contract live on GenLayer Chain
# Testnet in Dec 2026. Use the GenVM version your target network runs.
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
            body = gl.nondet.web.get(url, headers={"Accept": "application/json"}).body
            data = json.loads(body)
            if data.get("resolved") is not True or data.get("outcome") not in ("YES", "NO"):
                raise ValueError("not resolved")
            return data["outcome"]

        def agrees(result: gl.vm.Result) -> bool:
            return isinstance(result, gl.vm.Return) and read() == result.calldata

        outcome = gl.vm.run_nondet(read, agrees)
        self.outcome = outcome
        payload = gl.evm.encode(tuple[str], (outcome,))
        Outbox(self.outbox).emit(value=gl.message.value).publish(
            self.destination, self.recipient, payload, gl.message.sender_address
        )

    @gl.public.view
    def get_outcome(self) -> str:
        return self.outcome
