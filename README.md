# GenLayer Chain Hyperlane bridge

Use [Hyperlane](https://docs.hyperlane.xyz) with GenLayer Chain: send a GenLayer intelligent
contract's finalized outcome to any EVM chain, run a Hyperlane validator or relayer for GenLayer
Chain, and (for private deployments) deploy Hyperlane core yourself.

Hyperlane core is already deployed on both public GenLayer chains. You do **not** need to deploy
core to use the bridge.

## Networks

| | GenLayer Chain Testnet | GenLayer Chain |
|---|---|---|
| Hyperlane chain name | `genlayertestnet` | `genlayer` |
| Chain ID = Hyperlane domain | `4221` | `42424242` |
| Stack | Arbitrum Nitro (Orbit) | Arbitrum Nitro (Orbit) |
| RPC | `https://rpc.testnet-chain.genlayer.com` | `https://rpc.chain.genlayer.com` |
| Explorer | `https://scan.testnet-chain.genlayer.com` | `https://scan.chain.genlayer.com` |
| Mailbox | `0x6Ee210B4c78D03cE422da56ccfA7f89e7bCfDc38` | `0x908804fF07e7c095743CE024c453F687e670Fb77` |
| ValidatorAnnounce | `0xD9f49f81e03521cF3B258BeED26aDaDAbDA370D4` | `0x502B97e52b145012F35b58874d9A2B16Ebb65A1f` |
| Announced validators | `0xDdbA11D7654D35750294515f6a708cF2E1A115EF` | `0xF523E9429A514b2F29Cf6162284c07768D679541`, `0xf3FAbB76CF357220AC141B9fbb563fc5a2F1Cdc2` |
| Core owner | Safe `0x6fcb38fA6978f0eE86c9C74C2BA8c0dcE73E9436` | Safe `0xED5e6ffDFCd6F3FD59C9f0b79c6033ecBe69447E` |
| Protocol fee | 0 | read with `scripts/core-read.sh` |
| Interchain gas paymaster | none | none |

All other core addresses are in [`registry/chains/`](registry/chains). They are the entries
proposed upstream in hyperlane-xyz/hyperlane-registry PRs
[#1819](https://github.com/hyperlane-xyz/hyperlane-registry/pull/1819) (`genlayer`) and
[#1820](https://github.com/hyperlane-xyz/hyperlane-registry/pull/1820) (`genlayertestnet`). Until
those merge, pass this repo's `registry/` to the CLI after the upstream one (the scripts do).
Values were checked on chain on 2026-12-03.

**Multisig ISMs for GenLayer-origin messages, already deployed on the destination:**

| Route | ISM (message-ID multisig) | Validators / threshold |
|---|---|---|
| GenLayer Chain Testnet → Base Sepolia | `0xe2ca377D97a2232EC5e32407AD6F4Cf348300Fc0` | `0xDdbA…15EF`, 1 of 1 |
| GenLayer Chain → Base | `0x269A2A99Bc60d4C911648BCbB78b588f3fb8912D` | `0xF523…9541`, `0xf3FA…Cdc2`, 2 of 2 |

For any other destination, deploy one with that chain's `staticMessageIdMultisigIsmFactory`
(`deploy(address[] validators, uint8 threshold)`; `getAddress` with the same arguments returns
the address first, so you can check whether it already exists).

## How an outcome leaves GenLayer

```mermaid
sequenceDiagram
    participant U as Caller
    participant IC as Intelligent contract (GenVM)
    participant G as Ghost contract (GenLayer Chain, same address as IC)
    participant O as GenLayerOutbox (GenLayer Chain)
    participant M as Mailbox (GenLayer Chain)
    participant V as Hyperlane validators
    participant R as Relayer
    participant DM as Mailbox (destination)
    participant ISM as Multisig ISM (destination)
    participant RX as OutcomeReceiver (destination)
    U->>IC: resolve() + GEN for the fee
    Note over IC: consensus, appeal window
    IC-->>G: external message (executed only when FINALIZED)
    G->>O: publish(destination, recipient, payload, refundTo)
    O->>M: dispatch(domain, recipient, envelope)
    M-->>V: merkle tree insertion
    V-->>V: sign checkpoint, publish to S3
    R->>V: read signatures
    R->>DM: process(metadata, message)
    DM->>ISM: verify(signatures)
    DM->>RX: handle(origin, sender=outbox, envelope)
```

ASCII version:

```
 GenVM                 GenLayer Chain (EVM, Arbitrum Orbit)            destination EVM chain
 ┌──────────┐ FINALIZED ┌───────┐   ┌────────────────┐   ┌─────────┐      ┌─────────┐  ┌──────────────┐
 │ IC 0xABC │──────────▶│ ghost │──▶│ GenLayerOutbox │──▶│ Mailbox │      │ Mailbox │─▶│OutcomeReceiver│
 └──────────┘ ext. msg  │ 0xABC │   │ envelope:      │   └────┬────┘      └────▲────┘  │ checks origin,│
                        └───────┘   │ (v, 0xABC, seq,│        │ checkpoints     │       │ outbox, 0xABC,│
                                    │  chainId, data)│   validators ──S3──▶ relayer   │ sequence      │
                                    └────────────────┘                     (ISM verify) └──────────────┘
```

What each step relies on, and how sure we are:

| Claim | Status |
|---|---|
| Every IC has a ghost contract on GenLayer Chain at the same address | Documented (GenLayer docs, "Messages → Ghost Contracts") |
| External messages (IC → EVM) run only after the transaction is finalized; `on='accepted'` is not supported for them | Documented (same page) |
| The ghost executes the call, so `msg.sender` at the EVM contract is the IC address | Documented; also relied on by a live testnet contract that allowlists verifier ghost addresses |
| `Contract(addr).emit(value=...).method(...)` attaches GEN to the external call | Used by a live testnet contract; the docs show `emit()` with optional value |
| A ghost existing does not mean the IC was deployed (a reverted deploy leaves an empty ghost) | Documented. Pin the IC address only after its deployment is finalized |
| What happens if the EVM call made by an external message reverts (retried? dropped?) | **Not documented.** The outbox therefore never reverts on dispatch problems: it stores the envelope and anyone can `relay` it later |
| Studio (local simulator) has no ghost contracts and no EVM calls | Documented. Test this path on GenLayer Chain Testnet |

## Repository layout

```
registry/chains/{genlayer,genlayertestnet}/   chain metadata + core addresses (Hyperlane registry format)
core/core-config.example.yaml                 core config for a private deployment
core/genlayertestnet-core-read.yaml           `hyperlane core read` of the live testnet core
agents/docker-compose.yml                     validator + relayer (local keys or AWS KMS/S3)
agents/.env.example                           variable names for the agents
agents/aws/main.tf                            KMS signer keys, public checkpoint bucket, IAM roles
agents/aws/ecs-task-validator.json            ECS task sketch for the validator
contracts/                                    GenLayerOutbox, OutcomeReceiver, Foundry tests
intelligent-contract/outcome_publisher.py     example IC that publishes a finalized outcome
scripts/                                      CLI wrappers (core read/deploy, agent config, send, check, deploy)
```

## Prerequisites

- Node 22+ (Hyperlane CLI `@hyperlane-xyz/cli@46.0.0`, run through `npx`; override with `HYP_CLI`)
- [Foundry](https://book.getfoundry.sh) for the contracts
- Docker for the agents; Terraform ≥ 1.5 and an AWS account for the AWS option
- GEN on GenLayer Chain (testnet faucet: `https://testnet-faucet.genlayer.foundation`)
- The GenLayer CLI or Studio to deploy the intelligent contract

Fetching the upstream registry from GitHub can be slow. Point the scripts at a local clone with
`HYP_UPSTREAM_REGISTRY=/path/to/hyperlane-registry`.

## Quickstart: send a GenLayer outcome to Base Sepolia

```bash
# 0. Check the setup (read-only)
./scripts/core-read.sh                       # writes core/genlayertestnet-core-read.yaml
./scripts/validator-check.sh 0xDdbA11D7654D35750294515f6a708cF2E1A115EF

# 1. Contracts tests
(cd contracts && forge test)

# 2. Outbox on GenLayer Chain Testnet
export DEPLOYER_KEY=...                      # funded with test GEN
./scripts/deploy-contracts.sh outbox         # note OUTBOX

# 3. Intelligent contract on GenLayer (Bradbury testnet), constructor:
#    (outbox=OUTBOX, destination=84532, recipient=<receiver, step 4>, source_url=<JSON endpoint>)
#    The receiver address must be known first, so either precompute it
#    (cast compute-address <deployer> --nonce <n>) or deploy the receiver first with the IC
#    address precomputed. Deploy with the GenLayer CLI; wait until the deploy is FINALIZED.

# 4. Receiver on Base Sepolia, trusting only that IC through that outbox
export DEST_RPC_URL=https://sepolia.base.org
export DEST_MAILBOX=0x6966b0E55883d49BFB24539356a2f8A673E02039
export DEST_ISM=0xe2ca377D97a2232EC5e32407AD6F4Cf348300Fc0
./scripts/deploy-contracts.sh receiver <IC address> <OUTBOX>

# 5. Call resolve() on the IC with enough GEN for the fee (GenLayerOutbox.quote; 0 today on testnet).
#    After finalization: outbox emits Published (or Deferred -> call relay(seq) with the fee),
#    a relayer delivers, OutcomeReceiver emits OutcomeReceived.
```

Delivery needs a relayer that serves the route. If none relays your messages, run your own
(below); with no gas paymaster on GenLayer Chain, a relayer chooses which messages it pays for.

## Run a validator or relayer

```bash
./scripts/agent-config.sh genlayertestnet basesepolia   # -> agents/config/agent-config.json
cp agents/.env.example agents/.env                        # fill in
docker compose -f agents/docker-compose.yml --profile local up   # dev: hex keys, local checkpoints
docker compose -f agents/docker-compose.yml --profile aws up     # KMS signer + S3 checkpoints
```

AWS: `agents/aws/main.tf` creates a secp256k1 KMS key per agent (only the agent's role may sign),
a public-read S3 bucket for checkpoints (SSE-S3, ACLs off), and the roles. Then:

1. `hyperlane validator address --key-id <alias> --region <region>` gives the validator address.
2. Fund that address with a little GEN on GenLayer Chain: the validator announces its storage
   location (`s3://<bucket>/<region>/<folder>`) on ValidatorAnnounce once, and signs nothing before.
3. Start the validator; `./scripts/validator-check.sh <address>` should show the announcement.

A new validator counts only after the ISM owners add it to the destination ISM (and to the core
default ISM, if used). Never rename the bucket or folder after announcing, never run two
validators with one key, and keep `prevent_destroy` on the key: its address is in other
chains' ISMs.

Relayer notes: `--gasPaymentEnforcement '[{"type":"none"}]'` is required because GenLayer Chain
has no interchain gas paymaster. That makes the relayer pay for every message it sees on
`--relayChains`; restrict it with a `--whitelist` matching list (for example your outbox as
`senderAddress`). TODO(verify): exact whitelist JSON against the Hyperlane agent config reference
before production.

## Deploy core yourself (private deployments only)

```bash
export HYP_KEY=...                             # deployer key
./scripts/core-deploy.sh <chain> core/core-config.example.yaml
```

Add your chain's `metadata.yaml` under `registry/chains/<chain>/` first (`hyperlane registry
init` creates one). Then transfer ownership to a multisig.

## Security notes

- **Finality.** Only a FINALIZED GenLayer result may leave. External messages already enforce
  this. Do not build relays that read `ACCEPTED` state: an appeal can overturn it.
- **Who signs.** The destination trusts the ISM, not GenLayer consensus. A message-ID multisig ISM
  with threshold *t* of *n* means any *t* validator keys can forge a GenLayer message to your
  recipient. Today the mainnet route uses 2 of 2 (both operators must be up; either can halt it)
  and the testnet route 1 of 1. Pick the ISM for your recipient deliberately; consider an
  aggregation with a pausable or rate-limited ISM for value-bearing messages.
- **Authenticate three things** in `handle`: `msg.sender == mailbox`, `origin == GenLayer domain`,
  `sender == outbox`, and then the envelope's `source == your IC`. The outbox is shared and
  permissionless; only the envelope source tells you which IC spoke.
- **Ordering and replay.** The Mailbox delivers each message once, but not in order. The envelope
  carries the outbox sequence; drop older ones if only the latest outcome matters.
- **Upgrades.** Core contracts and ISMs are owned by Safes. Watch ownership and ISM changes on both
  chains if your recipient relies on defaults.
- **Keys.** Agent keys belong in KMS. Static AWS credentials only when no role is available.

## Verified vs TODO

Verified on 2026-12-03: all addresses in the tables above (read on chain with `cast`), validator
announcements and storage locations, CLI commands and flags (`@hyperlane-xyz/cli@46.0.0`), the
validator's KMS/S3 flags (as run by a production GenLayer Chain validator), the relayer flags
(Hyperlane docs), and the contracts (Foundry tests with a mock Mailbox).

TODO before production:
- Local-mode validator flags (`--validator.key`, `--checkpointSyncer.type localStorage`,
  `--checkpointSyncer.path`) follow the Hyperlane docs but were not run here.
- `intelligent-contract/outcome_publisher.py` passes `genvm-lint lint`; full validation needs the
  GenVM SDK for its `Depends` hash. Test it end to end on testnet.
- Behaviour of a reverting external message on the ghost contract.
- `evm_version = cancun` in `foundry.toml` assumes the chain's ArbOS supports Cancun.

## License

MIT
