# Dues.

**Recurring shared expenses, settled onchain — no more chasing.**

Built for the Spark hackathon (BuildAnything) on Monad Testnet.

## The problem

I split recurring costs with my roommates — rent, wifi, streaming. Every month the same ritual: one person fronts the bill, then spends days chasing everyone else. Splitwise records who owes what, but it doesn't *move money*; the nagging is still on you.

## The solution

Dues turns a shared bill into a standing order between friends:

1. **The person who pays the bill creates a group** — sets the share per member and the cadence (weekly, monthly, ...).
2. **Members join and escrow funds in their own vault.** The money stays theirs: withdraw or leave at any time.
3. **When the bill is due, anyone cranks `collect()`** — the contract pulls one share from every vault in a single transaction and credits the collector.
4. **Missed a top-up?** The contract records it (`Missed` event + counters) so accountability is public within the group. No awkward texts needed.

Monad makes this design practical: 400ms blocks and near-zero fees mean tiny recurring pulls (even 5-minute demo cycles) cost effectively nothing.

## Architecture

```
web/index.html          single-file frontend (ethers v6, no build step)
src/Dues.sol            the whole protocol, one contract
test/Dues.t.sol         14 Foundry tests incl. fuzz
```

`Dues.sol` design notes:

- **Per-member vaults, pull-payments.** Collections never touch member wallets directly — only pre-escrowed vault balances. No token approvals, no drain risk.
- **Pull-over-push for the collector.** Collections credit `claimable[collector]`; the collector calls `claim()`. A malicious/reverting collector can never brick a group.
- **Bounded catch-up.** If several periods elapse, `collect()` processes up to 12 cycles in one call.
- **Self-custody guarantees.** `withdraw()` and `leave()` work at all times, including on closed groups.
- Reentrancy guard + checks-effects-interactions on every external transfer.

## Contract

| | |
|---|---|
| Network | Monad Testnet (chain id 10143) |
| Address | `0x446Ee7209ccEF98B3EBfcA5732F9F1B9A8733759` |
| Explorer | https://testnet.monadvision.com/address/0x446Ee7209ccEF98B3EBfcA5732F9F1B9A8733759 |

## Run locally

```bash
# tests
forge test

# frontend — any static server
cd web && python3 -m http.server 8000
```

Wallet setup: add Monad Testnet (the app offers to add/switch the chain automatically) and grab MON from https://faucet.monad.xyz.

## Demo flow (3 min)

1. Wallet A creates "Flat 4B — rent", 0.1 MON share, 5-minute cadence (demo option).
2. Wallets B and C join with group ID 1, each depositing 0.3 MON.
3. Wait 5 minutes — the "Collect now" button lights up. Anyone clicks it: two shares pulled in one tx.
4. Wallet A claims earnings. Wallet C withdraws unused escrow to show self-custody.
5. Let a cycle pass with an empty vault to show the public "missed" flag.
