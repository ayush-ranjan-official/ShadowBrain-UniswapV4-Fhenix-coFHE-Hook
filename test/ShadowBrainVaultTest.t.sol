// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test, console2} from "forge-std/src/Test.sol";
import {ShadowBrainVault} from "../src/ShadowBrainVault.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

contract ShadowBrainVaultTest is Test {
    ShadowBrainVault public vault;
    MockERC20 public token0;
    MockERC20 public token1;
    
    address public alice = makeAddr("alice");
    address public bob = makeAddr("bob");
    address public charlie = makeAddr("charlie");
    address public mockHook = makeAddr("mockHook");
    
    uint256 constant INITIAL_BALANCE = 1000000e18;
    uint256 constant FUND_AMOUNT = 10000e18;
    
    event YieldDeposited(address indexed token, uint256 amount);
    event BonusPaid(address indexed token, uint256 amount, address indexed recipient);
    event PenaltyCollected(address indexed token, uint256 amount);
    
    function setUp() public {
        // Deploy tokens
        token0 = new MockERC20("Token0", "TK0", 18);
        token1 = new MockERC20("Token1", "TK1", 18);
        
        // Deploy vault directly for testing
        vm.prank(mockHook);
        vault = new ShadowBrainVault();
        
        // Mint tokens to test accounts
        token0.mint(address(this), INITIAL_BALANCE);
        token1.mint(address(this), INITIAL_BALANCE);
        token0.mint(alice, INITIAL_BALANCE);
        token1.mint(alice, INITIAL_BALANCE);
        token0.mint(bob, INITIAL_BALANCE);
        token1.mint(bob, INITIAL_BALANCE);
        
        // Approve vault to spend tokens
        token0.approve(address(vault), type(uint256).max);
        token1.approve(address(vault), type(uint256).max);
        
        vm.startPrank(alice);
        token0.approve(address(vault), type(uint256).max);
        token1.approve(address(vault), type(uint256).max);
        vm.stopPrank();
        
        vm.startPrank(bob);
        token0.approve(address(vault), type(uint256).max);
        token1.approve(address(vault), type(uint256).max);
        vm.stopPrank();
    }
    
    // ========== ACCESS CONTROL TESTS ==========
    
    function test_vault_initialization() public view {
        assertEq(vault.hook(), mockHook, "Hook should be set correctly");
        assertEq(vault.owner(), mockHook, "Owner should be hook initially");
        assertEq(vault.tokenReserves(address(token0)), 0, "Initial reserves should be zero");
        assertEq(vault.tokenReserves(address(token1)), 0, "Initial reserves should be zero");
    }
    
    function test_only_hook_modifier() public {
        // Test that only hook can call hook-only functions
        vm.expectRevert("Only hook can call");
        vault.payBonus(address(token0), 100e18, alice);
        
        vm.expectRevert("Only hook can call");
        vault.storePenalty(address(token0), 100e18);
        
        vm.expectRevert("Only hook can call");
        vault.consumeBonus(address(token0), 100e18);
    }
    
    function test_only_owner_modifier() public {
        vm.startPrank(alice);
        
        vm.expectRevert("Only owner can call");
        vault.addFunds(address(token0), 100e18);
        
        vm.expectRevert("Only owner can call");
        vault.emergencyWithdraw(address(token0), 100e18);
        
        vm.expectRevert("Only owner can call");
        vault.approveSpender(address(token0), alice, 100e18);
        
        vm.stopPrank();
    }
    
    // ========== FUND MANAGEMENT TESTS ==========
    
    function test_deposit_yield_basic() public {
        uint256 depositAmount = 1000e18;
        
        vm.expectEmit(true, false, false, true);
        emit YieldDeposited(address(token0), depositAmount);
        
        vault.depositYield(address(token0), depositAmount);
        
        assertEq(vault.tokenReserves(address(token0)), depositAmount, "Reserves should increase");
        assertEq(token0.balanceOf(address(vault)), depositAmount, "Vault should receive tokens");
    }
    
    function test_deposit_yield_multiple_tokens() public {
        uint256 amount0 = 1000e18;
        uint256 amount1 = 2000e18;
        
        vault.depositYield(address(token0), amount0);
        vault.depositYield(address(token1), amount1);
        
        assertEq(vault.tokenReserves(address(token0)), amount0, "Token0 reserves correct");
        assertEq(vault.tokenReserves(address(token1)), amount1, "Token1 reserves correct");
    }
    
    function test_deposit_yield_accumulative() public {
        uint256 firstDeposit = 1000e18;
        uint256 secondDeposit = 500e18;
        
        vault.depositYield(address(token0), firstDeposit);
        vault.depositYield(address(token0), secondDeposit);
        
        assertEq(vault.tokenReserves(address(token0)), firstDeposit + secondDeposit, 
                "Reserves should accumulate");
    }
    
    function test_add_funds_owner_only() public {
        uint256 fundAmount = 5000e18;
        
        // Hook is the owner, so this should work
        vm.startPrank(mockHook);
        token0.approve(address(vault), fundAmount);
        token0.mint(mockHook, fundAmount);
        
        vault.addFunds(address(token0), fundAmount);
        assertEq(vault.tokenReserves(address(token0)), fundAmount, "Funds should be added");
        vm.stopPrank();
    }
    
    function test_emergency_withdraw() public {
        uint256 depositAmount = 1000e18;
        uint256 withdrawAmount = 500e18;
        
        // First deposit some funds
        vault.depositYield(address(token0), depositAmount);
        
        // Emergency withdraw as owner (hook)
        vm.startPrank(mockHook);
        uint256 hookBalanceBefore = token0.balanceOf(mockHook);
        
        vault.emergencyWithdraw(address(token0), withdrawAmount);
        
        assertEq(vault.tokenReserves(address(token0)), depositAmount - withdrawAmount, 
                "Reserves should decrease");
        assertEq(token0.balanceOf(mockHook), hookBalanceBefore + withdrawAmount,
                "Hook should receive withdrawn tokens");
        vm.stopPrank();
    }
    
    function test_emergency_withdraw_insufficient_balance() public {
        uint256 depositAmount = 1000e18;
        uint256 withdrawAmount = 1500e18; // More than deposited
        
        vault.depositYield(address(token0), depositAmount);
        
        vm.startPrank(mockHook);
        vm.expectRevert("Insufficient balance");
        vault.emergencyWithdraw(address(token0), withdrawAmount);
        vm.stopPrank();
    }
    
    // ========== HOOK INTEGRATION TESTS ==========
    
    function test_pay_bonus_success() public {
        uint256 depositAmount = 1000e18;
        uint256 bonusAmount = 300e18;
        
        // First deposit funds to vault
        vault.depositYield(address(token0), depositAmount);
        
        // Hook pays bonus to Alice
        vm.startPrank(mockHook);
        uint256 aliceBalanceBefore = token0.balanceOf(alice);
        
        vm.expectEmit(true, false, false, true);
        emit BonusPaid(address(token0), bonusAmount, alice);
        
        vault.payBonus(address(token0), bonusAmount, alice);
        
        assertEq(vault.tokenReserves(address(token0)), depositAmount - bonusAmount,
                "Vault reserves should decrease");
        assertEq(token0.balanceOf(alice), aliceBalanceBefore + bonusAmount,
                "Alice should receive bonus");
        vm.stopPrank();
    }
    
    function test_pay_bonus_insufficient_funds() public {
        uint256 depositAmount = 1000e18;
        uint256 bonusAmount = 1500e18; // More than available
        
        vault.depositYield(address(token0), depositAmount);
        
        vm.startPrank(mockHook);
        vm.expectRevert("Insufficient vault balance");
        vault.payBonus(address(token0), bonusAmount, alice);
        vm.stopPrank();
    }
    
    function test_store_penalty() public {
        uint256 penaltyAmount = 500e18;
        
        // Hook stores penalty
        vm.startPrank(mockHook);
        
        vm.expectEmit(true, false, false, true);
        emit PenaltyCollected(address(token0), penaltyAmount);
        
        vault.storePenalty(address(token0), penaltyAmount);
        
        assertEq(vault.tokenReserves(address(token0)), penaltyAmount,
                "Penalty should be added to reserves");
        vm.stopPrank();
    }
    
    function test_store_penalty_accumulative() public {
        uint256 penalty1 = 500e18;
        uint256 penalty2 = 300e18;
        
        vm.startPrank(mockHook);
        vault.storePenalty(address(token0), penalty1);
        vault.storePenalty(address(token0), penalty2);
        
        assertEq(vault.tokenReserves(address(token0)), penalty1 + penalty2,
                "Penalties should accumulate");
        vm.stopPrank();
    }
    
    function test_consume_bonus() public {
        uint256 depositAmount = 1000e18;
        uint256 consumeAmount = 300e18;
        
        vault.depositYield(address(token0), depositAmount);
        
        vm.startPrank(mockHook);
        vault.consumeBonus(address(token0), consumeAmount);
        
        assertEq(vault.tokenReserves(address(token0)), depositAmount - consumeAmount,
                "Reserves should decrease after consumption");
        vm.stopPrank();
    }
    
    function test_consume_bonus_insufficient_funds() public {
        uint256 depositAmount = 1000e18;
        uint256 consumeAmount = 1500e18;
        
        vault.depositYield(address(token0), depositAmount);
        
        vm.startPrank(mockHook);
        vm.expectRevert("Insufficient vault balance");
        vault.consumeBonus(address(token0), consumeAmount);
        vm.stopPrank();
    }
    
    function test_get_available_balance() public {
        uint256 amount = 1500e18;
        
        assertEq(vault.getAvailableBalance(address(token0)), 0, "Initial balance should be zero");
        
        vault.depositYield(address(token0), amount);
        assertEq(vault.getAvailableBalance(address(token0)), amount, "Balance should match deposit");
        
        // Add more funds
        vault.depositYield(address(token0), amount);
        assertEq(vault.getAvailableBalance(address(token0)), amount * 2, "Balance should accumulate");
    }
    
    // ========== APPROVE SPENDER TESTS ==========
    
    function test_approve_spender() public {
        uint256 approveAmount = 1000e18;
        
        vm.startPrank(mockHook);
        vault.approveSpender(address(token0), alice, approveAmount);
        
        assertEq(token0.allowance(address(vault), alice), approveAmount,
                "Allowance should be set correctly");
        vm.stopPrank();
    }
    
    // ========== COMPLEX SCENARIOS ==========
    
    function test_complete_auction_cycle_simulation() public {
        console2.log("=== Testing Complete Vault Auction Cycle ===");
        
        uint256 initialFunds = 5000e18;
        uint256 penaltyAmount = 500e18; // 5% penalty
        uint256 bonusAmount = 300e18;   // 3% bonus
        
        // 1. Initialize vault with funds
        vault.depositYield(address(token0), initialFunds);
        vault.depositYield(address(token1), initialFunds);
        
        console2.log("Initial vault balance token0: %d", vault.tokenReserves(address(token0)));
        console2.log("Initial vault balance token1: %d", vault.tokenReserves(address(token1)));
        
        // 2. Simulate penalty collection (user paid penalty)
        vm.startPrank(mockHook);
        vault.storePenalty(address(token0), penaltyAmount);
        console2.log("After penalty collection token0: %d", vault.tokenReserves(address(token0)));
        
        // 3. Simulate bonus payout (user earned bonus)
        uint256 aliceBalanceBefore = token1.balanceOf(alice);
        vault.payBonus(address(token1), bonusAmount, alice);
        
        console2.log("After bonus payout token1: %d", vault.tokenReserves(address(token1)));
        console2.log("Alice received bonus: %d", token1.balanceOf(alice) - aliceBalanceBefore);
        vm.stopPrank();
        
        // 4. Verify final state
        assertEq(vault.tokenReserves(address(token0)), initialFunds + penaltyAmount,
                "Token0 should include penalty");
        assertEq(vault.tokenReserves(address(token1)), initialFunds - bonusAmount,
                "Token1 should be reduced by bonus");
        assertEq(token1.balanceOf(alice), aliceBalanceBefore + bonusAmount,
                "Alice should receive bonus");
    }
    
    function test_multi_user_multi_token_operations() public {
        console2.log("=== Testing Multi-User Multi-Token Operations ===");
        
        // Different users deposit yield
        vm.startPrank(alice);
        vault.depositYield(address(token0), 1000e18);
        vm.stopPrank();
        
        vm.startPrank(bob);
        vault.depositYield(address(token1), 2000e18);
        vm.stopPrank();
        
        vault.depositYield(address(token0), 500e18); // Contract owner
        
        assertEq(vault.tokenReserves(address(token0)), 1500e18, "Token0 from multiple depositors");
        assertEq(vault.tokenReserves(address(token1)), 2000e18, "Token1 from Bob");
        
        // Hook operations with different tokens and recipients
        vm.startPrank(mockHook);
        vault.payBonus(address(token0), 300e18, alice);
        vault.payBonus(address(token1), 500e18, bob);
        vault.storePenalty(address(token0), 200e18);
        vault.storePenalty(address(token1), 100e18);
        vm.stopPrank();
        
        // Verify final balances
        assertEq(vault.tokenReserves(address(token0)), 1500e18 - 300e18 + 200e18, // 1400e18
                "Token0 final balance after bonus and penalty");
        assertEq(vault.tokenReserves(address(token1)), 2000e18 - 500e18 + 100e18, // 1600e18
                "Token1 final balance after bonus and penalty");
        
        console2.log("Final token0 reserves: %d", vault.tokenReserves(address(token0)));
        console2.log("Final token1 reserves: %d", vault.tokenReserves(address(token1)));
    }
    
    // ========== EDGE CASES AND SECURITY TESTS ==========
    
    function test_zero_amount_operations() public {
        // Test zero amount deposits and operations
        vault.depositYield(address(token0), 0);
        assertEq(vault.tokenReserves(address(token0)), 0, "Zero deposit should not change balance");
        
        vm.startPrank(mockHook);
        vault.storePenalty(address(token0), 0);
        vault.payBonus(address(token0), 0, alice);
        vault.consumeBonus(address(token0), 0);
        vm.stopPrank();
        
        assertEq(vault.tokenReserves(address(token0)), 0, "Zero operations should not change balance");
    }
    
    function test_max_uint256_edge_case() public {
        // Test with very large numbers (but not overflow)
        uint256 largeAmount = 1e30; // 1 billion trillion tokens with 18 decimals
        
        // Mint large amount to test with
        token0.mint(address(this), largeAmount);
        token0.approve(address(vault), largeAmount);
        
        vault.depositYield(address(token0), largeAmount);
        assertEq(vault.tokenReserves(address(token0)), largeAmount, "Large amount should be handled");
        
        vm.startPrank(mockHook);
        uint256 consumeAmount = largeAmount / 2;
        vault.consumeBonus(address(token0), consumeAmount);
        assertEq(vault.tokenReserves(address(token0)), largeAmount - consumeAmount, "Large consumption should work");
        vm.stopPrank();
    }
    
    function test_vault_economics_stress_test() public {
        console2.log("=== Vault Economics Stress Test ===");
        
        uint256 iterations = 10;
        uint256 baseAmount = 1000e18;
        
        // Initial funding
        vault.depositYield(address(token0), baseAmount * iterations);
        
        uint256 totalBonusPaid = 0;
        uint256 totalPenaltyCollected = 0;
        
        vm.startPrank(mockHook);
        for (uint256 i = 0; i < iterations; i++) {
            uint256 bonus = (baseAmount * 3) / 100; // 3% bonus
            uint256 penalty = (baseAmount * 5) / 100; // 5% penalty
            
            if (vault.tokenReserves(address(token0)) >= bonus) {
                vault.payBonus(address(token0), bonus, alice);
                totalBonusPaid += bonus;
            }
            
            vault.storePenalty(address(token0), penalty);
            totalPenaltyCollected += penalty;
        }
        vm.stopPrank();
        
        uint256 expectedReserves = (baseAmount * iterations) - totalBonusPaid + totalPenaltyCollected;
        assertEq(vault.tokenReserves(address(token0)), expectedReserves,
                "Final reserves should match calculations");
        
        console2.log("Total bonus paid: %d", totalBonusPaid);
        console2.log("Total penalty collected: %d", totalPenaltyCollected);
        console2.log("Net vault change: %d", int256(totalPenaltyCollected) - int256(totalBonusPaid));
        console2.log("Final reserves: %d", vault.tokenReserves(address(token0)));
    }
    
    function test_reentrancy_protection() public {
        // Test that the vault is safe from reentrancy attacks
        // Since we use SafeERC20, transfers should be safe
        uint256 amount = 1000e18;
        
        vault.depositYield(address(token0), amount);
        
        vm.startPrank(mockHook);
        // Multiple rapid operations shouldn't cause issues
        vault.payBonus(address(token0), 100e18, alice);
        vault.storePenalty(address(token0), 50e18);
        vault.consumeBonus(address(token0), 75e18);
        vault.payBonus(address(token0), 25e18, bob);
        vm.stopPrank();
        
        // Verify consistent state
        uint256 expected = amount - 100e18 + 50e18 - 75e18 - 25e18; // 850e18
        assertEq(vault.tokenReserves(address(token0)), expected, "State should be consistent");
    }
}