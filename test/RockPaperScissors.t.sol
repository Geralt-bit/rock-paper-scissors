// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {RockPaperScissors} from "../src/RockPaperScissors.sol";

contract RockPaperScissorsTest is Test {
    RockPaperScissors internal rps;
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal eve = makeAddr("eve");

    bytes32 internal constant SALT_A = keccak256("alice secret salt");
    bytes32 internal constant SALT_B = keccak256("bob secret salt");
    uint256 internal constant STAKE = 1 ether;

    RockPaperScissors.Move internal constant ROCK = RockPaperScissors.Move.Rock;
    RockPaperScissors.Move internal constant PAPER = RockPaperScissors.Move.Paper;
    RockPaperScissors.Move internal constant SCISSORS = RockPaperScissors.Move.Scissors;

    function setUp() public {
        rps = new RockPaperScissors();
        vm.deal(alice, 100 ether);
        vm.deal(bob, 100 ether);
        vm.deal(eve, 100 ether);
    }

    // ------------------------------------------------------------ helpers

    function _commit(address p, RockPaperScissors.Move m, bytes32 salt) internal view returns (bytes32) {
        // same formula as the contract, computed independently ("off-chain")
        return keccak256(abi.encode(address(rps), p, m, salt));
    }

    function _start(RockPaperScissors.Move m1, RockPaperScissors.Move m2) internal returns (uint256 id) {
        vm.prank(alice);
        id = rps.createGame{value: STAKE}(address(0), _commit(alice, m1, SALT_A));
        vm.prank(bob);
        rps.joinGame{value: STAKE}(id, _commit(bob, m2, SALT_B));
    }

    function _play(RockPaperScissors.Move m1, RockPaperScissors.Move m2) internal returns (uint256 id) {
        id = _start(m1, m2);
        vm.prank(alice);
        rps.reveal(id, m1, SALT_A);
        vm.prank(bob);
        rps.reveal(id, m2, SALT_B);
    }

    function _stage(uint256 id) internal view returns (RockPaperScissors.Stage stage) {
        (,,,,,,,, stage,) = rps.games(id);
    }

    function _winner(uint256 id) internal view returns (address winner) {
        (,,,,,,,,, winner) = rps.games(id);
    }

    // ------------------------------------------------------------ rules

    function test_Decide_AllNineCombinations() public view {
        // rows = player 1, columns = player 2: Rock, Paper, Scissors
        uint8[3][3] memory expected = [[uint8(0), 2, 1], [uint8(1), 0, 2], [uint8(2), 1, 0]];
        for (uint8 i = 1; i <= 3; i++) {
            for (uint8 j = 1; j <= 3; j++) {
                assertEq(
                    rps.decide(RockPaperScissors.Move(i), RockPaperScissors.Move(j)),
                    expected[i - 1][j - 1]
                );
            }
        }
    }

    function test_CommitmentHelperMatchesOffchainFormula() public view {
        assertEq(rps.makeCommitment(alice, ROCK, SALT_A), _commit(alice, ROCK, SALT_A));
        assertTrue(_commit(alice, ROCK, SALT_A) != _commit(alice, PAPER, SALT_A));
        assertTrue(_commit(alice, ROCK, SALT_A) != _commit(bob, ROCK, SALT_A));
    }

    // ------------------------------------------------------------ full games

    function test_FullGame_PaperBeatsRock_WinnerTakesPot() public {
        uint256 id = _play(ROCK, PAPER);
        assertEq(uint8(_stage(id)), uint8(RockPaperScissors.Stage.Finished));
        assertEq(_winner(id), bob);
        assertEq(rps.pendingWithdrawals(bob), 2 * STAKE);
        assertEq(rps.pendingWithdrawals(alice), 0);

        uint256 before = bob.balance;
        vm.prank(bob);
        rps.withdraw();
        assertEq(bob.balance, before + 2 * STAKE);
        assertEq(address(rps).balance, 0);
    }

    function test_FullGame_ScissorsBeatPaper() public {
        uint256 id = _play(SCISSORS, PAPER);
        assertEq(_winner(id), alice);
        assertEq(rps.pendingWithdrawals(alice), 2 * STAKE);
    }

    function test_FullGame_Draw_RefundsBoth() public {
        uint256 id = _play(SCISSORS, SCISSORS);
        assertEq(_winner(id), address(0));
        assertEq(rps.pendingWithdrawals(alice), STAKE);
        assertEq(rps.pendingWithdrawals(bob), STAKE);
    }

    function test_FullGame_FreePlayWithoutStake() public {
        vm.prank(alice);
        uint256 id = rps.createGame(address(0), _commit(alice, ROCK, SALT_A));
        vm.prank(bob);
        rps.joinGame(id, _commit(bob, SCISSORS, SALT_B));
        vm.prank(bob);
        rps.reveal(id, SCISSORS, SALT_B);
        vm.prank(alice);
        rps.reveal(id, ROCK, SALT_A);
        assertEq(_winner(id), alice);
    }

    // ------------------------------------------------------------ cheating attempts

    function test_Reveal_CannotChangeMove() public {
        uint256 id = _start(ROCK, PAPER);
        vm.prank(alice);
        vm.expectRevert("commitment mismatch");
        rps.reveal(id, SCISSORS, SALT_A); // alice saw nothing but tries another move
    }

    function test_Reveal_WrongSaltFails() public {
        uint256 id = _start(ROCK, PAPER);
        vm.prank(alice);
        vm.expectRevert("commitment mismatch");
        rps.reveal(id, ROCK, SALT_B);
    }

    function test_Reveal_OutsiderAndDoubleRevealFail() public {
        uint256 id = _start(ROCK, PAPER);
        vm.prank(eve);
        vm.expectRevert("not a player");
        rps.reveal(id, ROCK, SALT_A);

        vm.prank(alice);
        rps.reveal(id, ROCK, SALT_A);
        vm.prank(alice);
        vm.expectRevert("already revealed");
        rps.reveal(id, ROCK, SALT_A);
    }

    function test_Reveal_InvalidMove() public {
        uint256 id = _start(ROCK, PAPER);
        vm.prank(alice);
        vm.expectRevert("invalid move");
        rps.reveal(id, RockPaperScissors.Move.None, SALT_A);
    }

    function test_CopiedCommitmentIsUseless() public {
        // Bob copies Alice's hash hoping to reveal her move after she does (forcing a draw).
        bytes32 c = _commit(alice, ROCK, SALT_A);
        vm.prank(alice);
        uint256 id = rps.createGame{value: STAKE}(address(0), c);
        vm.prank(bob);
        vm.expectRevert("commitment reused");
        rps.joinGame{value: STAKE}(id, c);

        // even a different-looking copy fails, because the hash is bound to the player's address
        vm.prank(bob);
        rps.joinGame{value: STAKE}(id, _commit(alice, ROCK, SALT_A) ^ bytes32(uint256(1)));
        vm.prank(alice);
        rps.reveal(id, ROCK, SALT_A);
        vm.prank(bob);
        vm.expectRevert("commitment mismatch");
        rps.reveal(id, ROCK, SALT_A); // Bob now knows Alice's move and salt, but cannot use them
    }

    // ------------------------------------------------------------ joining

    function test_Join_Rules() public {
        vm.prank(alice);
        uint256 id = rps.createGame{value: STAKE}(bob, _commit(alice, ROCK, SALT_A));

        vm.prank(alice);
        vm.expectRevert("cannot play yourself");
        rps.joinGame{value: STAKE}(id, _commit(alice, PAPER, SALT_B));

        vm.prank(eve);
        vm.expectRevert("not invited");
        rps.joinGame{value: STAKE}(id, _commit(eve, PAPER, SALT_B));

        vm.prank(bob);
        vm.expectRevert("wrong stake");
        rps.joinGame{value: STAKE - 1}(id, _commit(bob, PAPER, SALT_B));

        vm.prank(bob);
        rps.joinGame{value: STAKE}(id, _commit(bob, PAPER, SALT_B));

        vm.prank(eve);
        vm.expectRevert("wrong stage");
        rps.joinGame{value: STAKE}(id, _commit(eve, PAPER, SALT_B));
    }

    function test_Cancel_BeforeJoin() public {
        vm.prank(alice);
        uint256 id = rps.createGame{value: STAKE}(address(0), _commit(alice, ROCK, SALT_A));
        vm.prank(bob);
        vm.expectRevert("not player 1");
        rps.cancelGame(id);

        vm.prank(alice);
        rps.cancelGame(id);
        assertEq(rps.pendingWithdrawals(alice), STAKE);
        assertEq(uint8(_stage(id)), uint8(RockPaperScissors.Stage.Cancelled));

        vm.prank(bob);
        vm.expectRevert("wrong stage");
        rps.joinGame{value: STAKE}(id, _commit(bob, PAPER, SALT_B));
    }

    // ------------------------------------------------------------ timeouts

    function test_Timeout_PlayerWhoRefusesToRevealLoses() public {
        uint256 id = _start(ROCK, SCISSORS);
        vm.prank(alice);
        rps.reveal(id, ROCK, SALT_A);
        // Bob sees he lost and stays silent

        vm.expectRevert("reveal period not over");
        rps.claimTimeout(id);

        vm.warp(block.timestamp + rps.REVEAL_TIMEOUT() + 1);
        vm.prank(bob);
        vm.expectRevert("reveal period over");
        rps.reveal(id, SCISSORS, SALT_B);

        rps.claimTimeout(id); // anyone may call it
        assertEq(_winner(id), alice);
        assertEq(rps.pendingWithdrawals(alice), 2 * STAKE);
        assertEq(rps.pendingWithdrawals(bob), 0);
    }

    function test_Timeout_NobodyRevealed_RefundsBoth() public {
        uint256 id = _start(ROCK, SCISSORS);
        vm.warp(block.timestamp + rps.REVEAL_TIMEOUT() + 1);
        rps.claimTimeout(id);
        assertEq(rps.pendingWithdrawals(alice), STAKE);
        assertEq(rps.pendingWithdrawals(bob), STAKE);
        vm.expectRevert("wrong stage");
        rps.claimTimeout(id);
    }

    // ------------------------------------------------------------ payouts

    function test_Withdraw_NothingAndReentrancy() public {
        vm.prank(eve);
        vm.expectRevert("nothing to withdraw");
        rps.withdraw();

        ReentrantPlayer attacker = new ReentrantPlayer(rps);
        vm.deal(address(attacker), STAKE);
        uint256 id = attacker.create(_commit(address(attacker), ROCK, SALT_A), STAKE);
        // a second, honest game keeps extra ETH in the contract
        _start(PAPER, PAPER);
        vm.prank(bob);
        rps.joinGame{value: STAKE}(id, _commit(bob, SCISSORS, SALT_B));
        attacker.reveal(id, ROCK, SALT_A);
        vm.prank(bob);
        rps.reveal(id, SCISSORS, SALT_B);

        attacker.withdraw();
        assertTrue(attacker.attempted());
        assertFalse(attacker.reentrySucceeded());
        assertEq(address(attacker).balance, 2 * STAKE);
        assertEq(address(rps).balance, 2 * STAKE, "the other game's stakes are safe");
    }

    // ------------------------------------------------------------ fuzz

    function testFuzz_HonestGameAlwaysPaysOutTheWholePot(uint8 a, uint8 b, bytes32 saltA, bytes32 saltB, uint96 stake)
        public
    {
        RockPaperScissors.Move m1 = RockPaperScissors.Move(bound(a, 1, 3));
        RockPaperScissors.Move m2 = RockPaperScissors.Move(bound(b, 1, 3));
        uint256 s = bound(stake, 0, 10 ether);

        vm.prank(alice);
        uint256 id = rps.createGame{value: s}(address(0), _commit(alice, m1, saltA));
        vm.prank(bob);
        rps.joinGame{value: s}(id, _commit(bob, m2, saltB));
        vm.prank(alice);
        rps.reveal(id, m1, saltA);
        vm.prank(bob);
        rps.reveal(id, m2, saltB);

        assertEq(rps.pendingWithdrawals(alice) + rps.pendingWithdrawals(bob), 2 * s);
        assertEq(address(rps).balance, 2 * s);
    }
}

/// @dev Player contract that tries to withdraw twice by re-entering from receive().
contract ReentrantPlayer {
    RockPaperScissors internal rps;
    bool public attempted;
    bool public reentrySucceeded;

    constructor(RockPaperScissors r) {
        rps = r;
    }

    function create(bytes32 commitment, uint256 stake) external returns (uint256) {
        return rps.createGame{value: stake}(address(0), commitment);
    }

    function reveal(uint256 id, RockPaperScissors.Move m, bytes32 salt) external {
        rps.reveal(id, m, salt);
    }

    function withdraw() external {
        rps.withdraw();
    }

    receive() external payable {
        if (attempted) return;
        attempted = true;
        try rps.withdraw() {
            reentrySucceeded = true;
        } catch {}
    }
}
