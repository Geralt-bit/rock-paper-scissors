// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @title RockPaperScissors — a fair two-player game using commit-reveal
/// @notice 1) commit: each player stores keccak256(contract, player, move, salt), a "sealed envelope".
///         2) reveal: each player opens the envelope with (move, salt); the contract re-hashes and compares.
///         3) the contract is the judge and pays the winner. A player who refuses to reveal loses by timeout.
contract RockPaperScissors {
    enum Move {
        None,
        Rock,
        Paper,
        Scissors
    }

    enum Stage {
        None, // the game id does not exist
        WaitingForPlayer2, // player 1 committed and staked
        Revealing, // both committed, waiting for reveals
        Finished,
        Cancelled
    }

    struct Game {
        address player1;
        address player2; // address(0) at creation = anyone may join
        uint256 stake; // wei each player puts in
        bytes32 commit1;
        bytes32 commit2;
        Move move1;
        Move move2;
        uint64 revealDeadline;
        Stage stage;
        address winner; // address(0) for a draw / refund
    }

    uint256 public constant REVEAL_TIMEOUT = 1 hours;

    uint256 public gameCount; // ids start at 1
    mapping(uint256 => Game) public games;
    mapping(address => uint256) public pendingWithdrawals; // pull payments

    bool private _locked;

    event GameCreated(uint256 indexed id, address indexed player1, address indexed invited, uint256 stake);
    event GameJoined(uint256 indexed id, address indexed player2, uint64 revealDeadline);
    event MoveRevealed(uint256 indexed id, address indexed player, Move move);
    event GameFinished(uint256 indexed id, address indexed winner, Move move1, Move move2);
    event GameTimedOut(uint256 indexed id, address indexed winner);
    event GameCancelled(uint256 indexed id);
    event Withdrawn(address indexed player, uint256 amount);

    modifier nonReentrant() {
        require(!_locked, "reentrant call");
        _locked = true;
        _;
        _locked = false;
    }

    modifier inStage(uint256 id, Stage stage) {
        require(games[id].stage == stage, "wrong stage");
        _;
    }

    // ------------------------------------------------------------ helpers

    /// @notice Computes the commitment for a move. Call it OFF-CHAIN (e.g. with ethers / cast); a fresh random
    ///         32-byte salt is required, otherwise the 3 possible moves can be brute-forced from the hash.
    /// @dev The player's address and this contract's address are part of the hash, so a commitment
    ///      cannot be copied by the opponent or replayed in another deployment.
    /// @param player The address that will reveal.
    /// @param move Rock, Paper or Scissors.
    /// @param salt Secret random value.
    /// @return The commitment hash.
    function makeCommitment(address player, Move move, bytes32 salt) public view returns (bytes32) {
        return keccak256(abi.encode(address(this), player, move, salt));
    }

    // ------------------------------------------------------------ phase 1: commit

    /// @notice Opens a game with your sealed move. `msg.value` is the stake the opponent must match.
    /// @param invited Opponent allowed to join, or address(0) for an open game.
    /// @param commitment makeCommitment(msg.sender, move, salt).
    /// @return id The game id.
    function createGame(address invited, bytes32 commitment) external payable returns (uint256 id) {
        require(commitment != bytes32(0), "empty commitment");
        require(invited != msg.sender, "cannot invite yourself");

        id = ++gameCount;
        Game storage g = games[id];
        g.player1 = msg.sender;
        g.player2 = invited;
        g.stake = msg.value;
        g.commit1 = commitment;
        g.stage = Stage.WaitingForPlayer2;

        emit GameCreated(id, msg.sender, invited, msg.value);
    }

    /// @notice Joins a game with your sealed move and the same stake. Starts the reveal timer.
    /// @param id Game id.
    /// @param commitment makeCommitment(msg.sender, move, salt).
    function joinGame(uint256 id, bytes32 commitment) external payable inStage(id, Stage.WaitingForPlayer2) {
        Game storage g = games[id];
        require(msg.sender != g.player1, "cannot play yourself");
        require(g.player2 == address(0) || g.player2 == msg.sender, "not invited");
        require(msg.value == g.stake, "wrong stake");
        require(commitment != bytes32(0), "empty commitment");
        require(commitment != g.commit1, "commitment reused");

        g.player2 = msg.sender;
        g.commit2 = commitment;
        g.revealDeadline = uint64(block.timestamp + REVEAL_TIMEOUT);
        g.stage = Stage.Revealing;

        emit GameJoined(id, msg.sender, g.revealDeadline);
    }

    /// @notice Player 1 can take the stake back while nobody has joined yet.
    /// @param id Game id.
    function cancelGame(uint256 id) external inStage(id, Stage.WaitingForPlayer2) {
        Game storage g = games[id];
        require(msg.sender == g.player1, "not player 1");
        g.stage = Stage.Cancelled;
        pendingWithdrawals[g.player1] += g.stake;
        emit GameCancelled(id);
    }

    // ------------------------------------------------------------ phase 2: reveal

    /// @notice Opens your envelope. When both moves are revealed the game is settled immediately.
    /// @param id Game id.
    /// @param move The move you committed to.
    /// @param salt The salt you used in the commitment.
    function reveal(uint256 id, Move move, bytes32 salt) external inStage(id, Stage.Revealing) {
        Game storage g = games[id];
        require(block.timestamp <= g.revealDeadline, "reveal period over");
        require(move != Move.None, "invalid move");

        bytes32 expected = makeCommitment(msg.sender, move, salt);
        if (msg.sender == g.player1) {
            require(g.move1 == Move.None, "already revealed");
            require(expected == g.commit1, "commitment mismatch");
            g.move1 = move;
        } else if (msg.sender == g.player2) {
            require(g.move2 == Move.None, "already revealed");
            require(expected == g.commit2, "commitment mismatch");
            g.move2 = move;
        } else {
            revert("not a player");
        }
        emit MoveRevealed(id, msg.sender, move);

        if (g.move1 != Move.None && g.move2 != Move.None) {
            _settle(id, g);
        }
    }

    /// @notice After the reveal deadline: if only one player revealed, they win the whole pot.
    ///         If nobody revealed, both stakes are refunded. Anyone can call it.
    /// @param id Game id.
    function claimTimeout(uint256 id) external inStage(id, Stage.Revealing) {
        Game storage g = games[id];
        require(block.timestamp > g.revealDeadline, "reveal period not over");

        g.stage = Stage.Finished;
        bool r1 = g.move1 != Move.None;
        bool r2 = g.move2 != Move.None;
        address winner;
        if (r1 && !r2) {
            winner = g.player1;
            pendingWithdrawals[winner] += 2 * g.stake;
        } else if (r2 && !r1) {
            winner = g.player2;
            pendingWithdrawals[winner] += 2 * g.stake;
        } else {
            // nobody revealed (both revealed is impossible here: the game would already be Finished)
            pendingWithdrawals[g.player1] += g.stake;
            pendingWithdrawals[g.player2] += g.stake;
        }
        g.winner = winner;
        emit GameTimedOut(id, winner);
    }

    // ------------------------------------------------------------ phase 3: the judge

    /// @notice Pure game rules.
    /// @return 0 = draw, 1 = player 1 wins, 2 = player 2 wins.
    function decide(Move m1, Move m2) public pure returns (uint8) {
        require(m1 != Move.None && m2 != Move.None, "invalid move");
        if (m1 == m2) return 0;
        // Rock(1) < Paper(2) < Scissors(3) < Rock(1): the move "one step ahead" wins.
        return (uint8(m1) % 3) + 1 == uint8(m2) ? 2 : 1;
    }

    function _settle(uint256 id, Game storage g) private {
        g.stage = Stage.Finished;
        uint8 result = decide(g.move1, g.move2);
        if (result == 0) {
            pendingWithdrawals[g.player1] += g.stake;
            pendingWithdrawals[g.player2] += g.stake;
        } else {
            address winner = result == 1 ? g.player1 : g.player2;
            g.winner = winner;
            pendingWithdrawals[winner] += 2 * g.stake;
        }
        emit GameFinished(id, g.winner, g.move1, g.move2);
    }

    // ------------------------------------------------------------ payouts

    /// @notice Withdraws all your winnings and refunds (pull-payment pattern).
    function withdraw() external nonReentrant {
        uint256 amount = pendingWithdrawals[msg.sender];
        require(amount > 0, "nothing to withdraw");
        pendingWithdrawals[msg.sender] = 0;
        emit Withdrawn(msg.sender, amount);
        (bool ok,) = payable(msg.sender).call{value: amount}("");
        require(ok, "transfer failed");
    }
}
