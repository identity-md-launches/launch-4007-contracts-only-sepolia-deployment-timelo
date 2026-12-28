# TimeLockMerkleDropH17

Secret Santa (#simsanta) for cee.wtf, hour 17 of 24. **Subfactorial Growth** — D2=1, D3=2, D4=9, D5=44.

The vault records the first successful submission at each index during a fixed 24-hour window. Claims cost only network gas and distribute no ETH or tokens. There is no protocol token, minting, fee, pause switch, proxy, upgrade path or ownership transfer.

## What a claim proves

**Anyone can consume any unused index while the window is open.** The specified verifier takes a caller-supplied `bytes32` and applies OpenZeppelin `MerkleProof.verify(proof, MERKLE_ROOT, leaf)`. It hashes sorted sibling pairs with Keccak-256. With no siblings, the computed value is the input itself, so the public root and an empty proof pass verification.

The contract never derives the leaf from the caller or index. A proof can be copied, submitted first by someone else, or reused at other indices. Even a leaf that encodes an address off chain has no enforced connection to the sender. The event records who submitted first. **Do not use it as evidence of eligibility or as authorization for rewards.** If the campaign needs exclusive allocations, resolve that requirement before launch. The deployed verifier cannot be changed.

## Sepolia deployment

| Parameter | Value |
| --- | --- |
| Chain | Sepolia, 11155111 |
| Application | `src/TimeLockMerkleDropH17.sol:TimeLockMerkleDropH17` |
| Constructor arguments / deployment value | `[]` / 0 wei |
| Fixed owner | `0x293a101C65A367263141E0F354f1c6fCD190CEf3` |
| `symbol()` / `totalSupply()` | `TLMD17` / `0` |
| `DROP_HOUR` | `17` |
| `UNLOCK_AT` (inclusive) | `1798711200` · 2026-12-31 10:00:00 UTC |
| `EXPIRES_AT` (exclusive for claims) | `1798797600` · 2027-01-01 10:00:00 UTC |
| `MERKLE_ROOT` | `0xc710bac58e013c001d51305b21b1fec19d4e6add5d94c9a8ac680b9842e567b5` |

The launch service deploys this single contract through its factory. The supplied launch owner is compiled in so neither factory nor transaction origin receives authority. Construction has no timestamp check, external dependency, initializer or linked library. Deployment during the window leaves only the remaining time. Deployment at or after expiry succeeds with claims permanently closed.

## After launch

- **Launch operator** — Confirm chain, runtime, owner, root and both timestamps at the deployed address before publishing it. Arrange independent review before entrusting funds to the contract. The launch service handles the manifest, broadcast and explorer verification.
- **Campaign operator** — Publish the intended indices, leaves and sibling paths. Check the campaign data against `verifyLeaf(leaf, proof)`, which is available at any time. No on-chain setting can repair an incorrect root.
- **Claimant** — Check `isWindowOpen()` and `isClaimed(index)`, then call `claim(index, leaf, proof)` with zero value. The block timestamp at inclusion controls acceptance. Checks run in order and revert with `NotYetUnlocked`, `DropExpired`, `AlreadyClaimed` or `InvalidProof`. A successful call sets one bit in a 256-index word and emits `DropClaimed` with hour, index and sender indexed. Read `claimRecord(index)` for the sender, leaf and timestamp in seconds. All three are zero before a claim.
- **Owner** — No funding is required. Plain ETH transfers are accepted at any time and create no refund rights. From `EXPIRES_AT` onward, only the fixed owner can call `sweepAfterExpiry(to)` to send the full balance to a payable destination. Zero and the vault itself are rejected. An empty balance is a no-op. A rejected transfer reverts the entire sweep, allowing a retry. Successful transfers emit `Swept`. Later ETH can be swept again. Keep control of the owner wallet, as there is no replacement or token recovery function.

## Reproduce locally

Foundry uses Solidity 0.8.24, Shanghai, 200 optimizer runs and `bytecode_hash = "none"`. With that compiler installed, all project dependencies are local. The repository includes the required OpenZeppelin Contracts 5.4.0 sources under `lib/openzeppelin-contracts` and Forge Standard Library 1.9.7 for tests under `lib/forge-std`, with their licenses. No keys, RPC, submodules or package installation are needed.

```sh
forge build
FOUNDRY_FUZZ_SEED=0x1f1c09a2bd6af6e89998203b285a302e44b46f4b3d4fe51e7eeb95288d7203ae forge test
forge fmt --check
```

The tests use `vm.warp` at both boundaries, exercise bitmap isolation, event fields, error precedence, withdrawals and an owner callback, and fuzz deployment time, indices and late deposits. For a longer run, append `--fuzz-runs 10000` to the test command. The brief supplied a root without a campaign tree or nonempty proof. Successful tests use that exact root and an empty path. Invalid-path tests cover both empty and nonempty paths.
