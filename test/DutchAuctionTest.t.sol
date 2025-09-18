// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

// Foundry libraries
import {Test} from "forge-std/Test.sol";
import {console} from "forge-std/console.sol";

import {Deployers} from "@uniswap/v4-core/test/utils/Deployers.sol";
import {PoolSwapTest} from "v4-core/test/PoolSwapTest.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {SwapParams, ModifyLiquidityParams} from "v4-core/types/PoolOperation.sol";

import {PoolManager} from "v4-core/PoolManager.sol";
import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";

import {PoolId, PoolIdLibrary} from "v4-core/types/PoolId.sol";
import {Currency, CurrencyLibrary} from "v4-core/types/Currency.sol";
import {StateLibrary} from "v4-core/libraries/StateLibrary.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";

import {Hooks} from "v4-core/libraries/Hooks.sol";
import {TickMath} from "v4-core/libraries/TickMath.sol";

import {ShadowBrainHook} from "../src/ShadowBrainHook.sol";
import {ShadowBrainVault} from "../src/ShadowBrainVault.sol";
import {DutchAuction} from "../src/DutchAuction.sol";
import {FheEnabled} from "../util/FheHelper.sol";

contract DutchAuctionTest is Test, Deployers, FheEnabled {
    using StateLibrary for IPoolManager;
    using PoolIdLibrary for PoolKey;

    // Test tokens
    Currency token0;
    Currency token1;

    ShadowBrainHook hook;
    ShadowBrainVault vault;
    DutchAuction auctionContract;
    PoolId poolId;

    // Test constants
    uint256 constant INITIAL_BALANCE = 100e18;
    uint256 constant LIQUIDITY_AMOUNT = 100e18;
    uint256 constant SWAP_AMOUNT = 10e18;

    function setUp() public {
        console.log("=== Starting DutchAuction Test Setup ===");

        // Required to mock FHE operations - do not forget to call this function
        // *****************************************************
        initializeFhe();
        // *****************************************************

        // Deploy v4 core contracts
        deployFreshManagerAndRouters();
        console.log(".. Deployed fresh manager and routers");

        // Deploy two test tokens
        (token0, token1) = deployMintAndApprove2Currencies();
        console.log(".. Deployed and minted test tokens");

        // Deploy our hook with correct flags
        uint160 flags = uint160(
            Hooks.BEFORE_SWAP_FLAG |
                Hooks.AFTER_SWAP_FLAG |
                Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG
        );
        address hookAddress = address(flags);

        console.log("Deploying hook to address:", hookAddress);
        deployCodeTo("ShadowBrainHook.sol", abi.encode(manager), hookAddress);
        hook = ShadowBrainHook(hookAddress);
        vault = ShadowBrainVault(hook.getVault());
        auctionContract = DutchAuction(hook.getAuctionContract());

        console.log(".. Deployed ShadowBrainHook at:", address(hook));
        console.log(".. Deployed DutchAuction at:", address(auctionContract));
        console.log(".. Vault deployed at:", address(vault));

        // Grant test contract permission via hook proxy function
        hook.setAuctionAuthorizedCaller(address(this), true);
        console.log(".. Test contract authorized on auction contract");

        // Approve hook to spend tokens
        MockERC20(Currency.unwrap(token0)).approve(address(hook), type(uint256).max);
        MockERC20(Currency.unwrap(token1)).approve(address(hook), type(uint256).max);
        MockERC20(Currency.unwrap(token0)).approve(address(vault), type(uint256).max);
        MockERC20(Currency.unwrap(token1)).approve(address(vault), type(uint256).max);
        
        // Allow hook to spend from vault when settling bonus into PoolManager
        vm.prank(address(hook));
        vault.approveSpender(Currency.unwrap(token1), address(hook), type(uint256).max);
        vm.prank(address(hook));
        vault.approveSpender(Currency.unwrap(token0), address(hook), type(uint256).max);
        console.log(".. Approved hook and vault to spend tokens");

        // Initialize pool
        (key, poolId) = initPool(token0, token1, hook, 3000, SQRT_PRICE_1_1);
        console.log(".. Initialized pool with ID:", uint256(PoolId.unwrap(poolId)));

        // Add liquidity
        _addLiquidity();
        console.log(".. Added initial liquidity to pool");

        _fundVault();

        console.log("=== Setup Complete ===\n");
    }

    function _addLiquidity() private {
        // Add liquidity in different ranges for better testing
        int24[3] memory tickLowers = [int24(-60), int24(-120), TickMath.minUsableTick(60)];
        int24[3] memory tickUppers = [int24(60), int24(120), TickMath.maxUsableTick(60)];
        for (uint256 i = 0; i < 3; i++) {
            modifyLiquidityRouter.modifyLiquidity(
                key,
                ModifyLiquidityParams({
                    tickLower: tickLowers[i],
                    tickUpper: tickUppers[i],
                    liquidityDelta: int256(LIQUIDITY_AMOUNT),
                    salt: bytes32(0)
                }),
                ZERO_BYTES
            );
        }
    }

    function _fundVault() private {
        uint256 fundAmount = 100e18;
        vault.depositYield(Currency.unwrap(token0), fundAmount);
        vault.depositYield(Currency.unwrap(token1), fundAmount);
    }

    // ===== DUTCH AUCTION SPECIFIC TESTS =====

    function test_auction_authorization() public {
        console.log("\n=== Testing Auction Authorization ===");
        
        // Test that unauthorized addresses cannot call auction functions
        address unauthorized = address(0x123);
        
        vm.startPrank(unauthorized);
        
        // Should revert for unauthorized caller
        vm.expectRevert(DutchAuction.Unauthorized.selector);
        auctionContract.startAuction(poolId);
        console.log(".. Unauthorized address cannot start auction");
        
        vm.expectRevert(DutchAuction.Unauthorized.selector);
        auctionContract.endAuction(poolId);
        console.log(".. Unauthorized address cannot end auction");
        
        vm.stopPrank();
        
        // Test owner can set authorization through hook proxy
        address newAuthorized = address(0x456);
        hook.setAuctionAuthorizedCaller(newAuthorized, true);
        
        vm.prank(newAuthorized);
        assertTrue(auctionContract.startAuction(poolId));
        console.log(".. Newly authorized address can start auction");
        
        // Remove authorization
        hook.setAuctionAuthorizedCaller(newAuthorized, false);
        
        vm.prank(newAuthorized);
        vm.expectRevert(DutchAuction.Unauthorized.selector);
        auctionContract.startAuction(poolId);
        console.log(".. Authorization can be revoked");
    }

    function test_auction_config_validation() public {
        console.log("\n=== Testing Auction Config Validation ===");
        
        // Test invalid configurations
        DutchAuction.AuctionConfig memory invalidConfig1 = DutchAuction.AuctionConfig({
            startDiscount: -1000,
            reserveDiscount: 800,
            baseDecayRate: 0, // Invalid: zero decay rate
            duration: 1800
        });
        
        vm.expectRevert(DutchAuction.InvalidConfig.selector);
        hook.updateDefaultConfig(invalidConfig1);
        console.log(".. Zero decay rate rejected");
        
        DutchAuction.AuctionConfig memory invalidConfig2 = DutchAuction.AuctionConfig({
            startDiscount: -1000,
            reserveDiscount: 800,
            baseDecayRate: 30,
            duration: 0 // Invalid: zero duration
        });
        
        vm.expectRevert(DutchAuction.InvalidConfig.selector);
        hook.updateDefaultConfig(invalidConfig2);
        console.log(".. Zero duration rejected");
        
        DutchAuction.AuctionConfig memory invalidConfig3 = DutchAuction.AuctionConfig({
            startDiscount: 1000, // Invalid: start > reserve
            reserveDiscount: 800,
            baseDecayRate: 30,
            duration: 1800
        });
        
        vm.expectRevert(DutchAuction.InvalidConfig.selector);
        hook.updateDefaultConfig(invalidConfig3);
        console.log(".. Start discount > reserve discount rejected");
    }

    function test_auction_with_custom_config() public {
        console.log("\n=== Testing Auction with Custom Config ===");
        
        // Create custom config with different parameters
        DutchAuction.AuctionConfig memory customConfig = DutchAuction.AuctionConfig({
            startDiscount: -2000, // -20%
            reserveDiscount: 1500, // +15%
            baseDecayRate: 100, // Faster decay
            duration: 600 // 10 minutes
        });
        
        // Start auction with custom config
        vm.prank(address(hook));
        assertTrue(auctionContract.startAuctionWithConfig(poolId, customConfig));
        console.log(".. Auction started with custom config");
        
        // Verify custom config is being used
        int256 initialDiscount = auctionContract.getCurrentDiscount(poolId);
        assertEq(initialDiscount, customConfig.startDiscount);
        console.log(".. Custom start discount applied:", initialDiscount);
        
        // Test faster decay rate
        vm.warp(block.timestamp + 10); // 10 seconds
        int256 discountAfter10s = auctionContract.getCurrentDiscount(poolId);
        int256 expectedDiscount = customConfig.startDiscount + int256(customConfig.baseDecayRate * 10);
        assertEq(discountAfter10s, expectedDiscount);
        console.log(".. Custom decay rate working correctly");
        
        // Test shorter duration
        vm.warp(block.timestamp + 600); // Total 610 seconds (past duration)
        int256 finalDiscount = auctionContract.getCurrentDiscount(poolId);
        assertEq(finalDiscount, customConfig.reserveDiscount);
        console.log(".. Custom duration working correctly");
    }

    function test_auction_state_queries() public {
        console.log("\n=== Testing Auction State Queries ===");
        
        // Initially no auction
        assertFalse(auctionContract.isAuctionActive(poolId));
        assertFalse(auctionContract.isProfitable(poolId));
        assertEq(auctionContract.getCurrentDiscount(poolId), 0);
        assertEq(auctionContract.getTimeUntilProfitable(poolId), 0);
        console.log(".. Initial state queries correct");
        
        // Start auction
        vm.prank(address(hook));
        auctionContract.startAuction(poolId);
        
        assertTrue(auctionContract.isAuctionActive(poolId));
        assertFalse(auctionContract.isProfitable(poolId));
        assertTrue(auctionContract.getCurrentDiscount(poolId) < 0);
        assertTrue(auctionContract.getTimeUntilProfitable(poolId) > 0);
        console.log(".. Active penalty phase queries correct");
        
        // Move to profitable phase
        vm.warp(block.timestamp + 40 minutes);
        
        assertTrue(auctionContract.isAuctionActive(poolId));
        assertTrue(auctionContract.isProfitable(poolId));
        assertTrue(auctionContract.getCurrentDiscount(poolId) > 0);
        assertEq(auctionContract.getTimeUntilProfitable(poolId), 0);
        console.log(".. Active profitable phase queries correct");
        
        // End auction
        vm.prank(address(hook));
        auctionContract.endAuction(poolId);
        
        assertFalse(auctionContract.isAuctionActive(poolId));
        assertFalse(auctionContract.isProfitable(poolId));
        assertEq(auctionContract.getCurrentDiscount(poolId), 0);
        assertEq(auctionContract.getTimeUntilProfitable(poolId), 0);
        console.log(".. Ended auction queries correct");
    }

    function test_penalty_and_bonus_calculations() public {
        console.log("\n=== Testing Penalty and Bonus Calculations ===");
        
        uint256 testAmount = 1000e18;
        
        // Start auction
        vm.prank(address(hook));
        auctionContract.startAuction(poolId);
        
        // Test penalty calculation during penalty phase
        uint256 penalty = auctionContract.calculatePenalty(poolId, testAmount);
        uint256 bonus = auctionContract.calculateBonus(poolId, testAmount);
        
        assertTrue(penalty > 0);
        assertEq(bonus, 0);
        console.log(".. Penalty phase calculations correct - penalty:", penalty);
        
        // Move to bonus phase
        vm.warp(block.timestamp + 40 minutes);
        
        penalty = auctionContract.calculatePenalty(poolId, testAmount);
        bonus = auctionContract.calculateBonus(poolId, testAmount);
        
        assertEq(penalty, 0);
        assertTrue(bonus > 0);
        console.log(".. Bonus phase calculations correct - bonus:", bonus);
        
        // Test with no active auction
        vm.prank(address(hook));
        auctionContract.endAuction(poolId);
        
        penalty = auctionContract.calculatePenalty(poolId, testAmount);
        bonus = auctionContract.calculateBonus(poolId, testAmount);
        
        assertEq(penalty, 0);
        assertEq(bonus, 0);
        console.log(".. No auction calculations correct");
    }

    function test_auction_time_calculations() public {
        console.log("\n=== Testing Auction Time Calculations ===");
        
        // Test time until next auction
        uint256 timeUntilNext = auctionContract.getTimeUntilNextAuction(poolId);
        assertEq(timeUntilNext, 0); // Should be 0 initially
        console.log(".. Initial time until next auction:", timeUntilNext);
        
        // Start and end an auction to set lastExecution
        vm.prank(address(hook));
        auctionContract.startAuction(poolId);
        vm.prank(address(hook));
        auctionContract.endAuction(poolId);
        
        timeUntilNext = auctionContract.getTimeUntilNextAuction(poolId);
        assertEq(timeUntilNext, 30 minutes); // Should be full interval
        console.log(".. Time until next auction after ending:", timeUntilNext);
        
        // Move time forward partially
        vm.warp(block.timestamp + 15 minutes);
        timeUntilNext = auctionContract.getTimeUntilNextAuction(poolId);
        assertEq(timeUntilNext, 15 minutes); // Should be remaining time
        console.log(".. Time until next auction after 15 minutes:", timeUntilNext);
        
        // Move past interval
        vm.warp(block.timestamp + 20 minutes); // Total 35 minutes
        timeUntilNext = auctionContract.getTimeUntilNextAuction(poolId);
        assertEq(timeUntilNext, 0); // Should be 0, ready for next auction
        console.log(".. Time until next auction after interval passed:", timeUntilNext);
    }

    function test_auction_state_details() public {
        console.log("\n=== Testing Auction State Details ===");
        
        // Test inactive auction state
        (
            bool active,
            uint256 startTime,
            DutchAuction.AuctionConfig memory config,
            uint256 timeElapsed,
            int256 currentDiscount
        ) = auctionContract.getAuctionState(poolId);
        
        assertFalse(active);
        assertEq(startTime, 0);
        assertEq(timeElapsed, 0);
        assertEq(currentDiscount, 0);
        console.log(".. Inactive state details correct");
        
        // Start auction and test active state
        uint256 auctionStartTime = block.timestamp;
        vm.prank(address(hook));
        auctionContract.startAuction(poolId);
        
        (active, startTime, config, timeElapsed, currentDiscount) = auctionContract.getAuctionState(poolId);
        
        assertTrue(active);
        assertEq(startTime, auctionStartTime);
        assertEq(timeElapsed, 0);
        assertTrue(currentDiscount < 0);
        assertEq(config.startDiscount, -500); // Cost-efficient penalty
        assertEq(config.reserveDiscount, 300); // Cost-efficient bonus
        console.log(".. Active state details correct");
        
        // Move time forward and test again (use reasonable time to test decay)
        vm.warp(block.timestamp + 5 minutes);
        
        (active, startTime, config, timeElapsed, currentDiscount) = auctionContract.getAuctionState(poolId);
        
        assertTrue(active);
        assertEq(startTime, auctionStartTime);
        assertEq(timeElapsed, 5 minutes);
        // With reasonable decay rate: -500 + (1 * 300) = -200 (still penalty, as expected)
        assertTrue(currentDiscount < 0); // After 5 minutes, should still be penalty phase
        assertTrue(currentDiscount > -500); // But less penalty than start
        console.log(".. State after time progression correct");
    }

    function test_force_end_auction() public {
        console.log("\n=== Testing Force End Auction ===");
        
        // Start auction
        auctionContract.startAuction(poolId);
        assertTrue(auctionContract.isAuctionActive(poolId));
        console.log(".. Auction started");
        
        // Test that non-hook cannot force end directly
        vm.prank(address(0x123));
        vm.expectRevert(DutchAuction.Unauthorized.selector);
        auctionContract.forceEndAuction(poolId);
        console.log(".. Non-owner cannot force end auction");
        
        // Hook can force end through proxy
        hook.forceEndAuction(poolId);
        assertFalse(auctionContract.isAuctionActive(poolId));
        console.log(".. Hook can force end auction");
        
        // Force ending inactive auction should not revert
        hook.forceEndAuction(poolId);
        console.log(".. Force ending inactive auction doesn't revert");
    }

    function test_ownership_transfer() public {
        console.log("\n=== Testing Ownership Transfer ===");
        
        // Test that non-authorized callers cannot set other authorized callers
        address nonAuthorized = address(0x123);
        
        vm.prank(nonAuthorized);
        vm.expectRevert(DutchAuction.Unauthorized.selector);
        auctionContract.setAuthorizedCaller(address(0x456), true);
        console.log(".. Non-owner cannot set authorized callers");
        
        // Test that hook (owner) can set authorized callers through proxy
        hook.setAuctionAuthorizedCaller(address(0x789), true);
        console.log(".. Hook owner can set authorized callers");
        
        // Test with invalid config still fails
        DutchAuction.AuctionConfig memory invalidConfig = DutchAuction.AuctionConfig({
            startDiscount: -1000,
            reserveDiscount: 800,
            baseDecayRate: 0,
            duration: 1800
        });
        
        vm.expectRevert(DutchAuction.InvalidConfig.selector);
        hook.updateDefaultConfig(invalidConfig);
        console.log(".. Config validation still works");
    }

    function test_auction_prevents_double_start() public {
        console.log("\n=== Testing Auction Prevents Double Start ===");
        
        // Start first auction
        vm.prank(address(hook));
        assertTrue(auctionContract.startAuction(poolId));
        console.log(".. First auction started successfully");
        
        // Try to start second auction while first is active
        vm.prank(address(hook));
        assertFalse(auctionContract.startAuction(poolId));
        console.log(".. Second auction start rejected while first is active");
        
        // Same for custom config
        DutchAuction.AuctionConfig memory config = DutchAuction.AuctionConfig({
            startDiscount: -1500,
            reserveDiscount: 1000,
            baseDecayRate: 50,
            duration: 900
        });
        
        vm.prank(address(hook));
        assertFalse(auctionContract.startAuctionWithConfig(poolId, config));
        console.log(".. Custom config auction start also rejected");
        
        // End auction and try again
        vm.prank(address(hook));
        auctionContract.endAuction(poolId);
        
        vm.prank(address(hook));
        assertTrue(auctionContract.startAuction(poolId));
        console.log(".. Auction can start again after ending previous one");
    }

    function test_auction_duration_cap() public {
        console.log("\n=== Testing Auction Duration Cap ===");
        
        // Start auction
        vm.prank(address(hook));
        auctionContract.startAuction(poolId);
        
        // Move time way past auction duration
        vm.warp(block.timestamp + 2 hours); // Much longer than 30 minute default
        
        // Discount should be capped at reserve discount
        int256 discount = auctionContract.getCurrentDiscount(poolId);
        assertEq(discount, 300); // Should be cost-efficient reserve discount
        console.log(".. Discount capped at reserve value after duration:", discount);
        
        // Should still be profitable
        assertTrue(auctionContract.isProfitable(poolId));
        console.log(".. Still profitable after duration exceeded");
    }

    function test_should_start_auction_logic() public {
        console.log("\n=== Testing Should Start Auction Logic ===");
        
        // Initially should start (no previous execution, so lastExecution is 0)
        assertTrue(auctionContract.shouldStartAuction(poolId));
        console.log(".. Should start initially (no previous execution)");
        
        // Start and end an auction to set lastExecution
        auctionContract.startAuction(poolId);
        auctionContract.endAuction(poolId);
        
        // Should not start immediately after ending
        assertFalse(auctionContract.shouldStartAuction(poolId));
        console.log(".. Should not start immediately after ending");
        
        // Should not start before interval passes
        vm.warp(block.timestamp + 29 minutes);
        assertFalse(auctionContract.shouldStartAuction(poolId));
        console.log(".. Should not start before interval");
        
        // Should start after interval passes
        vm.warp(block.timestamp + 2 minutes); // Total 31 minutes
        assertTrue(auctionContract.shouldStartAuction(poolId));
        console.log(".. Should start after interval");
        
        // Start auction, should not start again while active
        auctionContract.startAuction(poolId);
        assertFalse(auctionContract.shouldStartAuction(poolId));
        console.log(".. Should not start while auction is active");
    }
}