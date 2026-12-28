# TimeLockMerkleDropH17

Secret Santa (#simsanta) for cee.wtf, hour 17 of 24. **Subfactorial Growth** — D2=1, D3=2, D4=9, D5=44.

The vault records the first successful submission at each index, and of each leaf, during a fixed 24-hour window. Claims cost only network gas and distribute no ETH or tokens. There is no protocol token, minting, fee, pause switch, proxy, upgrade path or ownership transfer.

## What a claim proves

A successful `claim(index, leaf, proof)` proves that the submitter presented a `bytes32` together with a nonempty sibling path that hashes up to `MERKLE_ROOT`, and that neither the index nor that `bytes32` had been used before. `verifyLeaf` is exactly OpenZeppelin `MerkleProof.verify(proof, MERKLE_ROOT, leaf)`, which hashes sorted sibling pairs with Keccak-256. `claim` adds two rules on top of it:

- **An empty path is refused with `InvalidProof`.** With no siblings the computed value is the input itself, so the public root would pass. `verifyLeaf(MERKLE_ROOT, [])` still returns `true` as a view. `claim` does not accept it.
- **Each leaf is accepted once.** After a claim, `isLeafClaimed(leaf)` is `true` and the same leaf reverts `AlreadyClaimed` at every index, from every sender.

These rules rest on two assumptions about the campaign tree, which the brief did not supply. Both hold for an ordinary Merkle drop, and neither can be changed after deployment:

1. **The tree has at least two leaves.** In a one-leaf tree the leaf is the root and its only path is empty, so no claim could ever succeed.
2. **Each leaf is meant to be claimed once.** A campaign that expects one leaf to be recorded at several indices gets only the first.

What the proof still does not cover:

- **Sender and index are not authenticated.** The contract does not know how leaves were encoded, so it cannot derive a leaf from the caller or the index. A leaf and its path are plaintext calldata. Whoever submits a genuine pair first, at any unused index, is recorded as the claimant, and the leaf is then spent. A holder whose pending transaction is copied and overtaken cannot claim that leaf again.
- **Interior nodes are accepted as leaves.** A node above the leaves verifies with the remaining suffix of a real path. Anyone who has seen one genuine path can submit its interior nodes, once each, at unused indices.

Both follow from the specified interface, where the caller supplies the leaf. Closing them needs the tree's leaf encoding or depth compiled in. **Do not treat `DropClaimed` or `claimRecord` as proof of who was eligible, and do not authorize rewards from them alone.** Match the recorded leaf against the published campaign list, and keep sibling paths private until their holders have claimed.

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
- **Campaign operator** — Confirm the tree behind the root has at least two leaves and that every leaf is meant to be claimed once. If either is false, do not launch this build. Give each holder their index, leaf and sibling path. Check every entry with `verifyLeaf(leaf, proof)`, which is available at any time, and check that every path is nonempty. Paths that are published openly can be submitted by anyone. No on-chain setting can repair an incorrect root.
- **Claimant** — Check `isWindowOpen()`, `isClaimed(index)` and `isLeafClaimed(leaf)`, then call `claim(index, leaf, proof)` with zero value. The block timestamp at inclusion controls acceptance. Checks run in order and revert with `NotYetUnlocked`, `DropExpired`, `AlreadyClaimed` (index or leaf already used) or `InvalidProof` (empty or wrong path). A successful call sets one bit in a 256-index word, marks the leaf used and emits `DropClaimed` with hour, index and sender indexed. Read `claimRecord(index)` for the sender, leaf and timestamp in seconds. All three are zero before a claim.
- **Owner** — No funding is required. Plain ETH transfers are accepted at any time and create no refund rights. From `EXPIRES_AT` onward, only the fixed owner can call `sweepAfterExpiry(to)` to send the full balance to a payable destination. Zero and the vault itself are rejected. An empty balance is a no-op. A rejected transfer reverts the entire sweep, allowing a retry. Successful transfers emit `Swept`. Later ETH can be swept again. Keep control of the owner wallet, as there is no replacement or token recovery function.

## Reproduce locally

Foundry uses Solidity 0.8.24, Shanghai, 200 optimizer runs and `bytecode_hash = "none"`. With that compiler installed, all project dependencies are local. The repository includes the required OpenZeppelin Contracts 5.4.0 sources under `lib/openzeppelin-contracts` and Forge Standard Library 1.9.7 for tests under `lib/forge-std`, with their licenses. No keys, RPC, submodules or package installation are needed.

```sh
forge build
FOUNDRY_FUZZ_SEED=0x1f1c09a2bd6af6e89998203b285a302e44b46f4b3d4fe51e7eeb95288d7203ae forge test
forge fmt --check
```

The tests use `vm.warp` at both boundaries, exercise bitmap isolation, event fields, error precedence, withdrawals and an owner callback, and fuzz deployment time, indices, leaves, callers and late deposits. For a longer run, append `--fuzz-runs 10000` to the test command.

The brief supplied a root without a campaign tree, so no genuine sibling path for the real root exists here. Against the real root the tests prove refusals only: the root with an empty path, wrong paths, and paths from another tree. Successful claims run on the shipped runtime with only the 32-byte root literal replaced, through `vm.etch`, by the root of an eight-leaf test tree. One test restores the literal and checks the result equals the shipped runtime byte for byte. No test covers a genuine path for the real root, an unbalanced tree, or a rejected interior node. The last is accepted, as described above.
