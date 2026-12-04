# GenLayer Chain Hyperlane bridge

Use [Hyperlane](https://docs.hyperlane.xyz) with GenLayer Chain: send a GenLayer intelligent
contract's finalized outcome to any EVM chain, deliver a message from any Hyperlane chain to a
GenLayer intelligent contract ([Receiving messages on GenLayer](#receiving-messages-on-genlayer)),
move tokens with warp routes ([Token routes](#token-routes): GEN to Base, or your own token), run a
Hyperlane validator or relayer for GenLayer Chain, and (for private deployments) deploy Hyperlane
core yourself.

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

## Receiving messages on GenLayer

The inbound direction: a contract or wallet on another chain calls `Mailbox.dispatch`, a relayer
delivers the message to `GenLayerInbox` on GenLayer Chain, and the inbox submits a GenLayer
transaction that calls `handle_message(origin, sender, nonce, body)` on an intelligent contract.

```mermaid
sequenceDiagram
    participant S as Sender (Base Sepolia)
    participant OM as Mailbox (Base Sepolia)
    participant V as Hyperlane Base Sepolia validator
    participant R as Relayer (self-run)
    participant M as Mailbox (GenLayer Chain)
    participant ISM as Multisig ISM (GenLayer Chain)
    participant I as GenLayerInbox (GenLayer Chain)
    participant G as Ghost of the IC (same address as IC)
    participant C as ConsensusMain (Bradbury Phase 3)
    participant IC as Intelligent contract (GenVM)
    S->>OM: dispatch(4221, inbox, body)
    OM-->>V: merkle tree insertion, signed checkpoint (public GCS bucket)
    R->>V: read signature
    R->>M: process(metadata, message)
    M->>ISM: verify
    M->>I: handle(84532, sender, body)
    Note over I: route (origin, sender) -> IC; pays the GenLayer fee from its GEN balance
    I->>G: addTransaction(validators, rotations, txData, validUntil, fees){value: fee}
    G->>C: addTransaction(sender = inbox, recipient = ghost, ...)
    C-->>IC: consensus runs handle_message(origin, sender, nonce, body)
    Note over IC: gl.message.sender_address == inbox
```

```
 Base Sepolia                 GenLayer Chain (EVM)                                       GenVM
 ┌────────┐  ┌─────────┐      ┌─────────┐   ┌──────────────┐  addTransaction ┌───────┐   ┌────────────┐
 │ sender │─▶│ Mailbox │      │ Mailbox │──▶│ GenLayerInbox│────────────────▶│ ghost │──▶│ IC 0xABC   │
 └────────┘  └────┬────┘      └────▲────┘   │ route check, │  sender = inbox │ 0xABC │   │ checks     │
                  │ checkpoint     │ ISM    │ fee from own │                 └───────┘   │ sender ==  │
             validator ──GCS──▶ relayer     │ balance, or  │                 ConsensusMain│ inbox      │
                                            │ store+retry  │                              └────────────┘
                                            └──────────────┘
```

### What was verified (consensus v0.6.0, deployed as Bradbury Phase 3)

Source: the GenLayer consensus contracts, release v0.6.0 (the Bradbury Phase 3 deployment). The
ABIs used here match the public deployed artifacts in
[`genlayerlabs/genlayer-networks`](https://github.com/genlayerlabs/genlayer-networks)
`bradbury-phase-3/abi/`. The "Where" column names the contract and function in that release.

| Fact | Where |
|---|---|
| The ghost's `addTransaction(uint256 numOfInitialValidators, uint256 maxRotations, bytes txData, uint256 validUntil, FeesDistribution fees)` is payable, open to any caller, and calls `ConsensusMain.addTransaction{value: msg.value}` with `sender: msg.sender`, `recipient: address(this)`, `userValue: 0` | `GhostBlueprint.addTransaction` |
| CreationPhase trusts `params.sender` only when the caller of ConsensusMain (`originalCaller`) is a registered ghost (or MessagePayments, or a trusted relayer); otherwise the sender is `originalCaller`. Either way, an EVM contract calling addTransaction becomes the GenLayer sender: no EOA or `tx.origin` check | `CreationPhase` (sender resolution), `ConsensusHelpers` |
| `tx.origin` is recorded only as `txSigner`, "attribution only — never auth" | `ConsensusMainWithFees.addTransaction` |
| `msg.value` must cover `FeeManager.calculateRoundFees(fees, n, 0) + fees.totalMessageFees + userValue`; `n` must equal `getValidatorsPerRound(0)` (5 on Phase 3); leader/validator time units, execution budget and the three price caps must be non-zero | `ConsensusHelpers` (fee and parameter checks) |
| Transactions are rejected before epoch 2 and when the recipient is not a ghost | `CreationPhase` |
| `validUntil = 0` means no activation deadline | `ActivationPhase` |
| Fee refunds are pushed to the transaction origin (the inbox) with a 30,000 gas stipend, else credited for `withdrawPendingFeeRefund` | `TransactionFeesManager` (refund push, `withdrawPendingFeeRefund`) |
| `txCalldata` = `RLP([calldata.encode({"": method, "args": [...]}), leaderOnly])`, as genlayer-js 2.2.0 builds it; the Solidity encoder reproduces genlayer-js output byte for byte | genlayer-js `dist/index.js` `makeCalldataObject`, `serialize`; `contracts/test/Inbox.t.sol` vectors |
| The docs say `gl.message.sender_address` is the "immediate caller — EOA, EVM contract, or IC" | genlayer-docs `features/transaction-context.mdx:16` |
| End to end on a fork of GenLayer Chain Testnet (real Mailbox address, ghost, FeeManager, ConsensusMain): the forward succeeds, `TransactionManager` emits `TransactionCreated(txId, sender = inbox, recipient = IC)`, fee 0.004 GEN, ~2.2M gas | `contracts/test/InboxFork.t.sol` (needs ArbSys/ArbGasInfo stubs) |
| The core default ISM on GenLayer Chain Testnet is a routing ISM with one route, domain 8453 (Base mainnet); `module(84532)` reverts "No ISM found for origin: 84532". So the inbox names its own ISM | `cast call 0xD41dC94Ed9dA501993d08b41Ee8828989966acE6 "domains()(uint32[])"` |
| Hyperlane's own Base Sepolia validator set is `0x3c659E0FE8d01B80d7828b421630085777346e7c`, 1 of 1 (read from the Sepolia default ISM's route for 84532), announced at `gs://hyperlane-testnet4-validator-0/basesepolia` (public). A message-ID multisig ISM with exactly that set already exists on GenLayer Chain Testnet: `0x83C5D8d82cA30c0d45007BE15ce480674CAA3Cc7` (type 5, 1 of 1) | `cast` on 2026-12-04 |
| Base Sepolia `quoteDispatch` to domain 4221 returns 0 | `cast` on 2026-12-04 |

Verified live on 2026-12-04 (see [Verified live](#verified-live)): a Base Sepolia dispatch reached
`handle_message` through the inbox, and the IC saw the inbox as `gl.message.sender_address`.
The direct-mode tests cover the rejection paths:

```bash
cd intelligent-contract && pip install genlayer-test pytest
GENVM_VERSION=v0.6.0-rc17 pytest tests/direct -q
```

### Quickstart: Base Sepolia → GenLayer Chain Testnet (Bradbury Phase 3)

```bash
export DEPLOYER_KEY=...        # GEN on GenLayer Chain Testnet (deploy, configure, fund the inbox)
export ORIGIN_KEY=...          # ETH on Base Sepolia (dispatch); its address is the remote sender
export HYP_KEY=...             # GEN on GenLayer Chain Testnet (self-relay: Mailbox.process gas)

# 1. Inbox on GenLayer Chain (ISM default: Hyperlane's Base Sepolia validator, 1 of 1)
./scripts/deploy-contracts.sh inbox                       # note INBOX

# 2. Receiver IC on Bradbury Phase 3, constructor (inbox, trusted_origin, trusted_sender):
#    genlayer deploy --contract intelligent-contract/message_receiver.py \
#      --args $INBOX 84532 $(cast wallet address --private-key $ORIGIN_KEY)
#    (genlayer CLI 0.40.1, network testnet-bradbury). Wait until FINALIZED; note IC.

# 3. Route, fee policy, funds
./scripts/inbox-configure.sh route $INBOX 84532 $(cast wallet address --private-key $ORIGIN_KEY) $IC
FEE_MANAGER=0x8E8B6194020dB1CbEf9C6c9dcFeE8FfF1e5E33c3 ./scripts/inbox-configure.sh fees $INBOX
./scripts/inbox-configure.sh fund $INBOX 0.1ether         # ~0.004 GEN per message today
./scripts/inbox-configure.sh quote $INBOX $IC

# 4. Send and self-relay
./scripts/send-inbound-test.sh $INBOX "hello GenLayer"

# 5. Inbox emits Forwarded(nonce, IC, fee); after consensus, read the IC:
#    genlayer call $IC get_latest
```

If the inbox emits `Deferred(nonce, target, reason)` (balance too low, fee above
`maxFeePerMessage`, consensus rejected), fix the cause and call `retry(nonce)`; anyone may, and
may attach the fee as `msg.value`.

### Writing a receiving IC

- Implement `handle_message(self, origin: int, sender: bytes, nonce: int, body: bytes)` as a
  public write method. The method name is fixed in the inbox (`IC_METHOD`).
- Pin the inbox address at deploy time and reject `gl.message.sender_address != inbox`. This is
  the only proof that the call came through Hyperlane; anyone can call the IC directly.
- Check `origin` and `sender` too, so a wrong inbox route cannot reach you.
- `nonce` is the inbox's counter, unique per message. The inbox never forwards a nonce twice, but
  GenLayer transactions can finalize out of order: if order matters, carry your own sequence in
  `body`.
- `body` is raw bytes. For ABI-encoded payloads decode with `gl.evm.decode` (exported by the
  GenVM v0.6.0-rc17 standard library).

### Inbound security notes

- **ISM.** The inbox trusts its own ISM, not the Mailbox default (which on GenLayer Chain Testnet
  has no route for Base Sepolia). The testnet default is Hyperlane's single Base Sepolia
  validator, 1 of 1: whoever holds that key can forge any Base Sepolia message to your inbox.
  Fine for testing; for value-bearing routes use several independent validators for the origin,
  or an aggregation ISM with your own validator. `setInterchainSecurityModule` is owner-only:
  put the owner behind a multisig.
- **Relaying.** GenLayer Chain has no interchain gas paymaster. On 2026-12-04 a relayer we do
  not run (`0xD4d26b7A37E01255FC08b3c861b868876e74e9A5`) delivered `basesepolia → genlayertestnet`
  within 8 s and `genlayertestnet → basesepolia` within 49 s, unpaid; nothing promises it keeps
  doing so. Someone must pay GEN gas for
  `Mailbox.process` on GenLayer Chain: run a relayer with `--relayChains basesepolia,genlayertestnet`
  and a whitelist for your inbox as recipient, or self-relay with `hyperlane status --relay`.
- **Fees and griefing.** The inbox pays GenLayer fees from its balance, so every allowed sender
  can spend it. Only route senders you control, keep `maxFeePerMessage` tight and the balance
  small, and watch `Forwarded`. A sender that floods messages drains the balance; once empty,
  messages are stored (not lost) and wait for `retry`.
- **Gas.** `handle` reverts unless `forwardGas` (default 3M) is left, so a relayer cannot make
  the forward fail by under-supplying gas (eth_estimateGas would otherwise pick a gas limit at
  which the caught forward runs out). The forward used ~2.2M gas on a fork; raise `forwardGas`
  if your fee policy or the consensus contracts grow.
- **Replay.** The Mailbox delivers each message once. The inbox gives each one a new nonce and
  deletes it from storage before forwarding, so `retry` cannot forward it twice.
- **Deployments on one chain.** Bradbury Phase 3 and Clarke share chain 4221. The inbox calls
  the IC's ghost, whose owner is the ConsensusMain of the deployment that created it, so a route
  automatically goes to the right deployment. Fees are read from that deployment's FeeManager.
  The Clarke ABIs (`genlayer-networks` `clarke/abi/`) match, but Clarke is in epoch 0 until at
  least 2026-12-10 and CreationPhase rejects transactions before epoch 2, so Clarke-bound
  messages would be deferred until then.
- **Finality.** The GenLayer transaction is created when the Hyperlane message arrives; the IC's
  state change is final only when GenLayer finalizes it (appeals possible).

## Token routes

Tokens move between GenLayer Chain and other chains through Hyperlane
[warp routes](https://docs.hyperlane.xyz/docs/applications/warp-routes/overview): a router
contract on each chain, connected through the Mailboxes. A collateral router locks an existing
token, a native router locks the gas token, a synthetic router mints a wrapped copy.

### GEN between GenLayer Chain and Base

GEN is the native gas token of GenLayer Chain and a standard-bridge ERC-20 on Base. One warp route
per network connects the two:

| | `GEN/base-genlayer` (mainnet) | `GEN/basesepolia-genlayertestnet` (testnet) |
|---|---|---|
| GenLayer side | `EvmHypNative` `0x161a04366139f9FDA8a2A05Db589b9210b62920d` on `genlayer` | `EvmHypNative` `0xCB3A198F68d560C96383B076AfdB079538737A1E` on `genlayertestnet` |
| Base side | `EvmHypCollateral` `0xB2De2313A23112ba89e71423357B32BeaCfFFDB7` on `base` | `EvmHypCollateral` `0xCB3A198F68d560C96383B076AfdB079538737A1E` on `basesepolia` |
| GEN on Base (collateral) | `0xDcDd3A0425770Fea7f4D90FD8810e08FDe6b2CA9` | `0x11D020691eA5E7c3e3C681d14Eb4e82Acd04F571` |
| Owner (routers, ISMs, ProxyAdmins) | Safe `0xED5e…447E`, 3 of 5 | Safe `0x6fcb…9436`, 1 of 1 |
| ISM on each router | 3-of-3 aggregation: pausable ISM, rate-limited ISM (daily cap), domain-routing ISM with message-ID multisig | same |
| Signers, GenLayer → Base | GenLayer Chain validators, 2 of 2 | GenLayer Chain Testnet validator, 1 of 1 |
| Signers, Base → GenLayer | Hyperlane's Base validators, 3 of 5 | Hyperlane's Base Sepolia validator, 1 of 1 |
| Fee per transfer | 5 GEN on top of the amount (`LinearFee`, effectively flat) | same |

Base → GenLayer: the Base router locks GEN, and the GenLayer router pays out native GEN from the
balance it holds. GenLayer → Base: you send native GEN to the GenLayer router (as `msg.value`),
and the Base router releases locked GEN. Each router can only pay out what the other side has
locked, plus whatever liquidity it was seeded with.

The configs are proposed upstream in hyperlane-registry
[#1819](https://github.com/hyperlane-xyz/hyperlane-registry/pull/1819) and
[#1820](https://github.com/hyperlane-xyz/hyperlane-registry/pull/1820). Until they merge, this
repo carries copies in [`registry/deployments/warp_routes/GEN/`](registry/deployments/warp_routes/GEN)
(without the logo), so the CLI finds the route when you pass this registry:

```bash
. scripts/env.sh                                    # sets HYP_CLI and HYP_REGISTRIES

# Read the live route (no key)
$HYP_CLI warp read $HYP_REGISTRIES --warp-route-id GEN/basesepolia-genlayertestnet

# Quote: returns [interchain gas, amount + fee, extra]. Testnet, 1 GEN -> 6 GEN total.
cast call 0xCB3A198F68d560C96383B076AfdB079538737A1E \
  "quoteTransferRemote(uint32,bytes32,uint256)((address,uint256)[])" \
  84532 $(cast abi-encode "f(address)" <recipient>) 1000000000000000000 --rpc-url https://rpc.testnet-chain.genlayer.com

# Send 1 GEN from GenLayer Chain Testnet to Base Sepolia (amount in wei; the 5 GEN fee comes on top).
# --relay delivers the message yourself on the destination (needs ETH there for gas).
export HYP_KEY=...
$HYP_CLI warp send $HYP_REGISTRIES --warp-route-id GEN/basesepolia-genlayertestnet \
  --origin genlayertestnet --destination basesepolia --amount 1000000000000000000 \
  --recipient <address on Base Sepolia> --relay
```

The Base-side routers use only the MerkleTreeHook: no interchain gas is paid on Base for delivery
to GenLayer Chain, and GenLayer Chain has no gas paymaster. If no relayer picks up your transfer,
`--relay` (or `hyperlane status --relay`) delivers it, paying gas on the destination.

### A warp route for your own token

You deploy and own the routers; nobody has to approve anything. What GenLayer Chain needs that
most chains do not:

- **Set the ISM on both routers.** The default ISMs do not cover these pairs: on GenLayer Chain
  Testnet the default routing ISM has a route for Base (8453) only, and the Base Sepolia default
  ISM has none for 4221. Point each router at an existing message-ID multisig ISM for the
  *other* chain's validators:

  | Router on | Verifies messages from | ISM address | Signers |
  |---|---|---|---|
  | Base Sepolia | GenLayer Chain Testnet | `0xe2ca377D97a2232EC5e32407AD6F4Cf348300Fc0` | `0xDdbA…15EF`, 1 of 1 |
  | GenLayer Chain Testnet | Base Sepolia | `0x83C5D8d82cA30c0d45007BE15ce480674CAA3Cc7` | Hyperlane `0x3c65…6e7c`, 1 of 1 |
  | Base | GenLayer Chain | `0x269A2A99Bc60d4C911648BCbB78b588f3fb8912D` | `0xF523…9541`, `0xf3FA…Cdc2`, 2 of 2 |
  | GenLayer Chain | Base | `0x10cCA802E5Dee81bd20466034E9356b8805d0711` | Hyperlane's Base validators, 3 of 5 |

  For another chain, deploy one with `staticMessageIdMultisigIsmFactory` (see [Networks](#networks)).
- **Hook on the other chain.** Use that chain's `merkleTreeHook` (as the GEN route does) unless a
  relayer you pay through an interchain gas paymaster serves the route. Base Sepolia:
  `0x86fb9F1c124fB20ff130C41a79a432F770f67AFD`, Base: `0x19dc38aeae620380430C200a6E990D5Af5480117`.
  On GenLayer Chain leave `hook` out (the Mailbox default).
- **Relaying.** Plan who pays GEN gas for delivery on GenLayer Chain: `warp send --relay`, or a
  relayer ([Run a validator or relayer](#run-a-validator-or-relayer)) whitelisted to your routers.

Example deploy configs, checked against the CLI's schema (see below):

| File | Token lives on | Routers |
|---|---|---|
| [`warp/genlayertestnet-to-basesepolia-deploy.yaml`](warp/genlayertestnet-to-basesepolia-deploy.yaml) | GenLayer Chain Testnet (ERC-20) | collateral on `genlayertestnet`, synthetic on `basesepolia` |
| [`warp/basesepolia-to-genlayertestnet-deploy.yaml`](warp/basesepolia-to-genlayertestnet-deploy.yaml) | Base Sepolia (ERC-20) | collateral on `basesepolia`, synthetic on `genlayertestnet` |
| [`warp/genlayer-to-base-deploy.yaml`](warp/genlayer-to-base-deploy.yaml) | GenLayer Chain (ERC-20) | collateral on `genlayer`, synthetic on `base` |

Steps, with `@hyperlane-xyz/cli@46.0.0`:

```bash
. scripts/env.sh
export HYP_KEY=...                         # deployer: GEN on GenLayer Chain, ETH on the other chain

# 1. Config. Either copy an example (replace every 0xYour... placeholder; the CLI rejects them)
mkdir -p registry/deployments/warp_routes/MYT
cp warp/basesepolia-to-genlayertestnet-deploy.yaml \
   registry/deployments/warp_routes/MYT/basesepolia-genlayertestnet-deploy.yaml
#    or generate one interactively; without --out it is written into the registry
#    (then edit in the ISMs and hook above):
# $HYP_CLI warp init $HYP_REGISTRIES

# 2. Deploy both routers and enroll them with each other. Writes
#    registry/deployments/warp_routes/MYT/basesepolia-genlayertestnet-config.yaml
$HYP_CLI warp deploy $HYP_REGISTRIES --warp-route-id MYT/basesepolia-genlayertestnet

# 3. Check the chain matches the config, then send a test transfer and relay it yourself
$HYP_CLI warp check $HYP_REGISTRIES --warp-route-id MYT/basesepolia-genlayertestnet
$HYP_CLI warp send $HYP_REGISTRIES --warp-route-id MYT/basesepolia-genlayertestnet \
  --origin basesepolia --destination genlayertestnet --amount 1000000000000000000 --relay

# 4. Later changes (ISM, owner, fees): edit the deploy config, then
$HYP_CLI warp apply $HYP_REGISTRIES --warp-route-id MYT/basesepolia-genlayertestnet
```

Then transfer ownership of both routers and their ProxyAdmins to a multisig (`owner` and
`proxyAdmin.owner` in the config, then `warp apply`), and, if you want the route listed for
wallets and the Hyperlane UI, open a PR adding the `-config.yaml` and `-deploy.yaml` to
hyperlane-registry.

Security for value-bearing routes: the ISM is the whole trust model. A 1-of-1 multisig means one
key can mint on the synthetic side or drain the collateral. Do what the GEN route does: aggregate
the multisig with a pausable ISM and a rate-limited ISM (the GEN deploy configs in
`registry/deployments/warp_routes/GEN/` show the shape; `warp init --advanced` builds one).

What was checked (2026-12-04): the GEN route addresses, ISMs, hooks and fee quotes with `cast` on
all four chains; `warp read` of `GEN/basesepolia-genlayertestnet` from this registry; the
Base Sepolia → GenLayer Chain Testnet example (with a real token and owner) passes the CLI's config
validation and pre-flight checks in `warp deploy`, stopping only at gas (unfunded key); the
placeholders are rejected. Not run: a funded `warp deploy`, `warp send`, `warp check`, `warp apply`
against these chains.

## Repository layout

```
registry/chains/{genlayer,genlayertestnet}/   chain metadata + core addresses (Hyperlane registry format)
registry/deployments/warp_routes/GEN/         GEN warp routes to Base / Base Sepolia (copies of the upstream PRs)
warp/                                         example warp route deploy configs for your own token
core/core-config.example.yaml                 core config for a private deployment
core/genlayertestnet-core-read.yaml           `hyperlane core read` of the live testnet core
agents/docker-compose.yml                     validator + relayer (local keys or AWS KMS/S3)
agents/.env.example                           variable names for the agents
agents/aws/main.tf                            KMS signer keys, public checkpoint bucket, IAM roles
agents/aws/ecs-task-validator.json            ECS task sketch for the validator
contracts/                                    GenLayerOutbox, OutcomeReceiver, GenLayerInbox, Foundry tests
intelligent-contract/outcome_publisher.py     example IC that publishes a finalized outcome
intelligent-contract/message_receiver.py      example IC that receives messages from other chains
intelligent-contract/tests/direct/            direct-mode tests for message_receiver.py (genlayer-test)
scripts/                                      CLI wrappers (core read/deploy, agent config, send, check, deploy,
                                              inbox configure, send inbound test)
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

# 1. Contracts tests (add GENLAYER_FORK_RPC=https://rpc.testnet-chain.genlayer.com to also run
#    the inbox against the live testnet consensus on a fork)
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
#    Also pool GEN for the external message the call emits (genlayer-js fees
#    distribution.totalMessageFees; 0.05 GEN worked on 2026-12-04, smaller pools untested):
#    without it the emit is unfunded on fee-policy networks.
#    After finalization: outbox emits Published (or Deferred -> call relay(seq) with the fee),
#    a relayer delivers, OutcomeReceiver emits OutcomeReceived.
```

The runner header must be followed by a blank line: GenVM joins every leading comment line into
the header, so a comment directly under `# { "Depends": ... }` makes the deploy fail
(`contract header is not a valid runner.json`; `FINISHED_WITH_ERROR` on testnet).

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

### Verified live

2026-12-04, GenLayer Chain Testnet (4221, Bradbury Phase 3) and Base Sepolia (84532), one
throwaway testnet key for everything.

Inbound quickstart (Base Sepolia → GenLayer):

| Step | Address / tx | Result |
|---|---|---|
| `GenLayerInbox` (ISM `0x83C5…3Cc7`) | `0xa2Bb6bA1BC717DBeC0A4A60a75f8D6546c361184`, tx `0x6d2f6bd997dfc454d69c82e9911046dfc791c2338a7c34bf2bc1a042cebea690` | deployed |
| `message_receiver.py` (inbox, 84532, sender) | `0xc0C825B45C719830D0f13FFA62187A0A68032afc`, GenLayer tx `0x7dad150cf2b75cd5c5a0d18d013dbfba8a562dd529c57c5cfc8405f4cec94da4` | ACCEPTED in 24 s. The first attempt (`0x61a02eba…`) finished with an error: no blank line after the runner header (fixed) |
| `route`, `fees`, `fund 0.1ether` | `0x2a2951a6…29fe4`, `0x8c79e5b9…7be88`, `0x9539c3f8…ad0e3` | `quote` = 5 validators, 0.004 GEN |
| `send-inbound-test.sh` dispatch on Base Sepolia | `0x41c69dd80cb300c4af27020bb8c9a9051b644ad2c84c85b9ede841a2cb556c84` | message `0x98b95ac6…81f2`, dispatch fee 0 |
| `Mailbox.process` on 4221 (by relayer `0xD4d2…e9A5`, 8 s after dispatch) | `0x418c65f3feb54ecde6d90601745a2180d2fa2538ad8e13b60cee94ce99362b5f` | `Received`, `Forwarded(1, IC, 0.004 GEN)`, `TransactionCreated` |
| GenLayer tx run by GenVM | `0xc5dcb1628902ff835161098a0a286ac5293f6903c54c89f2b28eafc2f5e83437` | `FINISHED_WITH_RETURN`, ACCEPTED 23 s after the dispatch; `get_latest` = `{nonce 1, origin 84532, sender 0x…adfb…b4b2, body "hello GenLayer"}` |

Outbound quickstart (GenLayer → Base Sepolia):

| Step | Address / tx | Result |
|---|---|---|
| `GenLayerOutbox` | `0x0Eb1DFf047C25c0305a6c959A26E91E4d0C4a33C`, tx `0xbc963e871277c34c9cdf9df3d2b8cb5bb48d027aed5b48f3044b849b686c4ae4` | deployed |
| `outcome_publisher.py` (outbox, 84532, receiver precomputed, `source_url` a static JSON `{"resolved": true, "outcome": "YES"}`) | `0x94dcE4B672589a66e344AEcD240c86E42623Ef7D`, GenLayer tx `0xf622502000a443f518c9a948adeeaf87f67896da0d949e3c292bb4fb8e0d6a26` | ACCEPTED in 25 s |
| `OutcomeReceiver` on Base Sepolia | `0x15C4c683998AA226e9C75292513dEe9A467a0f7f`, tx `0x8d5690093b553fa543625353d8cf867e0a725bd8a44e894d06671c958fe5a1cd` | deployed |
| `resolve()`, 0.05 GEN message pool | GenLayer tx `0x26aba671eaa8eef5d636086e043ac7cc2ceeaa23e7273ea484d6b6fa5326b065` | `FINISHED_WITH_RETURN`, 1 message, ACCEPTED in 16 s |
| external message after FINALIZED (~29 min) | 4221 tx `0x821c83e4399cc3dcb26f0f49bf7024c9fe8a13ed63d25903c2e1283a1a754a3a` | outbox `Published`, Mailbox `Dispatch`, message `0x5d0a860b41ec748f33a3c38ecc7519db30f5758f43c2ba55f7c4355e34e79ffe` |
| `Mailbox.process` on Base Sepolia (relayer `0xD4d2…e9A5`, 49 s later) | `0x28b1e90f346aa2bde2aa5e127b73640304d1415268f27d3e5425d10cf2779993` | `OutcomeReceived`, payload `"YES"` |

TODO before production:
- Inbound: `message_receiver.py` passes `genvm-lint lint` and its direct-mode tests (genlayer-test
  0.30.2, `GENVM_VERSION=v0.6.0-rc17`, the GenVM the Phase 3 nodes run). `genvm-lint check`
  (linter 0.11.0) cannot load the `kzybg…` runner: the v0.6.0-rc17 bundle ships it as .zip and the
  linter looks for .tar. Direct mode runs the leader path only.
- Who runs relayer `0xD4d26b7A37E01255FC08b3c861b868876e74e9A5`, and whether it keeps serving
  both testnet routes; do not rely on it.
- Smallest message pool an external message needs (0.05 GEN worked).
- Local-mode validator flags (`--validator.key`, `--checkpointSyncer.type localStorage`,
  `--checkpointSyncer.path`) follow the Hyperlane docs but were not run here.
- Behaviour of a reverting external message on the ghost contract.
- `evm_version = cancun` in `foundry.toml` assumes the chain's ArbOS supports Cancun.
- Token routes: a funded run of `warp deploy`, `warp send` and `warp apply` with the example
  configs. Who relays the GEN routes today (Base-side hooks pay no interchain gas) is not
  documented here; `--relay` always works.

## License

MIT
