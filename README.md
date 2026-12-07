# Rock-Paper-Scissors on-chain (commit-reveal)

Two players who don't trust each other play Rock-Paper-Scissors for ETH with no referee. The contract is the judge.

## The problem

Everything on a blockchain is public. If player 1 writes "Rock", player 2 reads it and plays "Paper".

## The solution: commit-reveal

1. **Commit (sealed envelope).** Each player stores only `keccak256(contract, player, move, salt)`. With a random 32-byte salt, nobody can guess the move from the hash, and the player can't change the move later.
2. **Reveal (open envelopes).** After both commitments are in, each player sends `(move, salt)`. The contract recomputes the hash and rejects any mismatch.
3. **Judge.** When both moves are known, the contract applies the rules and credits the winner `2 × stake`, or refunds both on a draw.

```
player 1                     contract                     player 2
   │ createGame(hash1) + stake  │                             │
   │ ─────────────────────────▶ │                             │
   │                            │ ◀──────── joinGame(hash2) + stake
   │ reveal(move1, salt1)       │                             │
   │ ─────────────────────────▶ │ ◀──────── reveal(move2, salt2)
   │                            │ decide → pendingWithdrawals │
   │ withdraw()  ◀───────────── │ ─────────────▶ withdraw()    │
```

## Attacks and defences

| Attack | Defence |
|---|---|
| Read the opponent's move | Only a hash is stored. The salt makes brute-forcing the 3 possible moves impossible |
| Change the move after seeing the opponent's | The reveal must match the committed hash |
| Copy the opponent's hash, then reveal their move after they reveal (forced draw) | The player's address is part of the hash, so a copied hash can never be opened by someone else |
| Refuse to reveal after seeing you lost | Reveal deadline (`REVEAL_TIMEOUT = 1 hour`). After it, `claimTimeout` gives the whole pot to the player who revealed |
| Nobody joins | Player 1 can `cancelGame` and get the stake back |
| Re-entrancy / a winner contract that rejects ETH | Pull payments (`withdraw`) + CEI + lock. A failing payout can never block the other player |
| Replay in another deployment | The contract address is part of the hash |

**Important:** compute the commitment **off-chain** (`cast` as below, or ethers: `keccak256(AbiCoder.defaultAbiCoder().encode(["address","address","uint8","bytes32"], [rps, me, move, salt]))`). `makeCommitment` is a `view` helper, and calling it through a public RPC would show your move to the RPC provider. Use a fresh random salt for every game.

## Example with cast

```bash
SALT=$(cast keccak "my-random-secret-$(date +%s%N)")
# Move: 1 = Rock, 2 = Paper, 3 = Scissors
HASH=$(cast keccak $(cast abi-encode "f(address,address,uint8,bytes32)" $RPS $ME 1 $SALT))
cast send $RPS "createGame(address,bytes32)" 0x0000000000000000000000000000000000000000 $HASH --value 0.01ether
```

## Tests

```bash
./setup.sh
forge test -vvv
```

All 9 rule combinations, full games (win, loss, draw, zero stake), changing the move, wrong salt, outsider, double reveal, copied commitment, invite-only games, wrong stake, cancel, both timeout branches, re-entrancy on `withdraw`, and a fuzz test that every honest game pays out exactly the pot.

> If the course's starter file uses different names, the logic maps 1:1: commit → `createGame/joinGame`, reveal → `reveal`, judge → `decide/_settle`.
