# INTEGRATIONS

Outward-facing surface of this repo: every system it talks to. Secrets appear by env var NAME
only. Internal structure is in README.md.

## Outbound

| # | Target | Transport | Auth (env var name) | Endpoint | Cadence | Degrades to | Source |
|---|---|---|---|---|---|---|---|
| 1 | Hyperlane registry (upstream) | HTTPS (GitHub API, via the CLI's registry proxy unless `--disableProxy`) | `GH_AUTH_TOKEN` (optional, CLI default) | `HYP_UPSTREAM_REGISTRY`, default `https://github.com/hyperlane-xyz/hyperlane-registry` | each CLI run | set `HYP_UPSTREAM_REGISTRY` to a local clone; this repo's `registry/` still supplies the GenLayer chains | `scripts/env.sh:6` |
| 2 | GenLayer Chain RPC (read) | JSON-RPC over HTTPS | none | from `registry/chains/<chain>/metadata.yaml` `rpcUrls` (`https://rpc.testnet-chain.genlayer.com`, `https://rpc.chain.genlayer.com`) | each CLI run | testnet metadata lists a second Conduit RPC; mainnet has one | `scripts/core-read.sh:6`, `scripts/validator-check.sh:6`, `scripts/agent-config.sh:9` |
| 3 | GenLayer Chain RPC (write: core deploy, test message) | JSON-RPC, signed txs | `HYP_KEY` | as #2 | manual | none; command fails | `scripts/core-deploy.sh:9`, `scripts/send-test-message.sh:12` |
| 4 | GenLayer Chain RPC (contract deploy) | JSON-RPC via `forge create` | `DEPLOYER_KEY` | `GENLAYER_RPC_URL`, default first `rpcUrls` entry | manual | none | `scripts/deploy-contracts.sh:13`, `:17` |
| 5 | Destination chain RPC (receiver deploy) | JSON-RPC via `forge create` | `DEPLOYER_KEY` | `DEST_RPC_URL` | manual | none | `scripts/deploy-contracts.sh:21` |
| 6 | Hyperlane Mailbox on GenLayer Chain | on-chain call `quoteDispatch`, `dispatch` | caller pays fee in GEN (`msg.value`) | Mailbox address from `registry/chains/<chain>/addresses.yaml` | per `publish` / `relay` | dispatch failure stores the envelope (`Deferred`); anyone calls `relay(seq)` later | `contracts/src/GenLayerOutbox.sol:74`, `:80`, `:98` |
| 7 | Hyperlane validator → GenLayer Chain | JSON-RPC (indexing + one-time `ValidatorAnnounce` tx) | AWS KMS signer: `VALIDATOR_KMS_ALIAS`, `AWS_REGION` (+ role, or `AWS_ACCESS_KEY_ID`/`AWS_SECRET_ACCESS_KEY`); local: `VALIDATOR_KEY` | chain `rpcUrls` from `agents/config/agent-config.json` (`CONFIG_FILES`) | continuous | stops signing; transfers from GenLayer wait until it catches up | `agents/docker-compose.yml:56`, `:65` (local `:19`) |
| 8 | Validator → S3 checkpoint bucket | HTTPS (S3 PutObject) | validator IAM role or AWS env credentials | `CHECKPOINT_BUCKET` / `CHECKPOINT_FOLDER` in `AWS_REGION` | each new checkpoint | relayers find no signatures; messages wait | `agents/docker-compose.yml:71` |
| 9 | Relayer → origin and destination RPCs | JSON-RPC, signed `process` txs | `RELAYER_KMS_ALIAS` + `AWS_REGION`, or `RELAYER_KEY` | chains in `RELAY_CHAINS` | continuous | deliveries pause and resume on restart | `agents/docker-compose.yml:79`, `:84`, `:88` (local `:37`, `:42`) |
| 10 | Relayer → validator checkpoint buckets | HTTPS (anonymous S3 GET/List) | none | storage locations announced on `ValidatorAnnounce` | continuous | message not deliverable until threshold signatures exist | unknown line: implicit agent behaviour, enabled by announcements |
| 11 | AWS (KMS, S3, IAM) via Terraform | AWS API | operator's AWS credentials (standard AWS provider chain) | `var.region` | manual apply | none | `agents/aws/main.tf:50`, `:127`, `:139` |
| 12 | Intelligent contract → HTTP source | GenVM `gl.nondet.web.get` | none | constructor `source_url` | per `resolve()` | validators disagree or fetch fails → transaction does not produce an outcome | `intelligent-contract/outcome_publisher.py:54` |
| 13 | Intelligent contract → GenLayerOutbox | GenLayer external message, executed by the IC's ghost after FINALIZED | IC address as `msg.sender` | outbox address (constructor) | per finalized `resolve()` | behaviour of a reverting external call is undocumented; the outbox does not revert on dispatch failure | `intelligent-contract/outcome_publisher.py:66` |
| 14 | Warp routers on GenLayer Chain and Base / Base Sepolia | JSON-RPC via the Hyperlane CLI (`warp read`, `deploy`, `send`, `check`, `apply`), signed txs except `read` | `HYP_KEY` | routers from `registry/deployments/warp_routes/<SYMBOL>/`; RPCs from the chain metadata (Base chains from the upstream registry) | manual | none; command fails. Undelivered transfers wait until someone relays (`warp send --relay`, `hyperlane status --relay`) | `registry/deployments/warp_routes/GEN/basesepolia-genlayertestnet-config.yaml:3`, `warp/basesepolia-to-genlayertestnet-deploy.yaml:7` |

## Inbound

| # | Source | Transport | Auth | Entry point | Source |
|---|---|---|---|---|---|
| 1 | Destination-chain Hyperlane Mailbox | on-chain `handle(origin, sender, message)` | `msg.sender == mailbox`, origin domain, sender == outbox, envelope source == pinned IC; signatures checked by the recipient's ISM | `OutcomeReceiver.handle` | `contracts/src/OutcomeReceiver.sol:48`, ISM `:29` |
| 2 | Anyone (IC ghosts, EOAs) | on-chain `publish` / `relay` | none (envelope records `msg.sender`) | `GenLayerOutbox` | `contracts/src/GenLayerOutbox.sol:62`, `:92` |
| 3 | Prometheus | HTTP metrics | none | validator `:9090`, relayer `:9091` | `agents/docker-compose.yml` |

## Environment variables (names only)

`HYP_CLI`, `HYP_UPSTREAM_REGISTRY`, `GENLAYER_CHAIN`, `GH_AUTH_TOKEN`, `HYP_KEY`, `DEPLOYER_KEY`,
`GENLAYER_RPC_URL`, `DEST_RPC_URL`, `DEST_MAILBOX`, `DEST_ISM`, `HYPERLANE_AGENT_IMAGE`,
`ORIGIN_CHAIN`, `RELAY_CHAINS`, `VALIDATOR_KEY`, `RELAYER_KEY`, `AWS_REGION`,
`VALIDATOR_KMS_ALIAS`, `RELAYER_KMS_ALIAS`, `CHECKPOINT_BUCKET`, `CHECKPOINT_FOLDER`,
`AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `CONFIG_FILES` (set inside the containers).
