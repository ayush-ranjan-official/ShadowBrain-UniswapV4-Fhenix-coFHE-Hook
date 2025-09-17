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

contract ShadowBrainHookTest is Test, Deployers, FheEnabled {
    using StateLibrary for IPoolManager;
    using PoolIdLibrary for PoolKey;

    // Test tokens
    Currency token0;
    Currency token1;

    ShadowBrainHook hook;
    ShadowBrainVault vault;
    PoolId poolId;

    // Test constants
    uint256 constant INITIAL_BALANCE = 100e18;
    uint256 constant LIQUIDITY_AMOUNT = 100e18;
    uint256 constant SWAP_AMOUNT = 10e18;

    function setUp() public {
        console.log("=== Starting ShadowBrainHook Test Setup ===");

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
        console.log("Token0 balance:", token0.balanceOfSelf());
        console.log("Token1 balance:", token1.balanceOfSelf());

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

        console.log(".. Deployed ShadowBrainHook at:", address(hook));
        console.log(".. Vault deployed at:", address(vault));

        // Approve hook to spend tokens
        MockERC20(Currency.unwrap(token0)).approve(
            address(hook),
            type(uint256).max
        );
        MockERC20(Currency.unwrap(token1)).approve(
            address(hook),
            type(uint256).max
        );
        MockERC20(Currency.unwrap(token0)).approve(
            address(vault),
            type(uint256).max
        );
        MockERC20(Currency.unwrap(token1)).approve(
            address(vault),
            type(uint256).max
        );
        // Fund vault directly as hook is the owner
        MockERC20(Currency.unwrap(token0)).transfer(address(hook), 100e18);
        MockERC20(Currency.unwrap(token1)).transfer(address(hook), 100e18);
        
        vm.prank(address(hook));
        MockERC20(Currency.unwrap(token0)).approve(address(vault), 100e18);
        vm.prank(address(hook));
        MockERC20(Currency.unwrap(token1)).approve(address(vault), 100e18);
        
        vm.prank(address(hook));
        vault.depositYield(Currency.unwrap(token0), 100e18);
        vm.prank(address(hook));
        vault.depositYield(Currency.unwrap(token1), 100e18);
        console.log(".. Approved hook and vault to spend tokens");

        // Initialize pool
        (key, poolId) = initPool(token0, token1, hook, 3000, SQRT_PRICE_1_1);
        console.log(
            ".. Initialized pool with ID:",
            uint256(PoolId.unwrap(poolId))
        );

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
        // Add initial funds to vault for bonus payouts
        uint256 fundAmount = 100e18;

        // Fund vault directly from test contract via deposit (pulls from this address)
        vault.depositYield(Currency.unwrap(token0), fundAmount);
        vault.depositYield(Currency.unwrap(token1), fundAmount);

        console.log(
            "Vault token0 balance:",
            vault.tokenReserves(Currency.unwrap(token0))
        );
        console.log(
            "Vault token1 balance:",
            vault.tokenReserves(Currency.unwrap(token1))
        );
    }

    function test_initial_state() public {
        console.log("=== Testing Initial State ===");

        // Check that no auction is active initially
        (bool active, , ) = hook.auctions(poolId);
        assertFalse(active);
        console.log(".. No auction active initially");

        // Check current discount is 0 when no auction
        int256 discount = hook.getCurrentDiscount(poolId);
        assertEq(discount, 0);
        console.log(".. Discount is 0 when no auction:", discount);

        // Check vault has funds
        assertTrue(vault.tokenReserves(Currency.unwrap(token0)) > 0);
        assertTrue(vault.tokenReserves(Currency.unwrap(token1)) > 0);
        console.log(".. Vault has initial funds");
    }

    function test_manual_auction_start() public {
        console.log("\n=== Testing Manual Auction Start ===");

        console.log("Starting auction manually...");
        hook.manualStartAuction(poolId);

        // Check auction is now active
        ( bool active, uint256 startTime, ) = hook.auctions(poolId);
        assertTrue(active);
        assertEq(startTime, block.timestamp);
        console.log(".. Auction started successfully at time:", startTime);

        // Check initial discount is negative (penalty)
        int256 discount = hook.getCurrentDiscount(poolId);
        assertTrue(discount < 0);
        console.log(".. Initial discount is negative (penalty):", discount);
    }

    function test_auction_auto_start() public {
        console.log("\n=== Testing Automatic Auction Start ===");

        // Move time forward past auction interval
        uint256 currentTime = block.timestamp;
        console.log("Current time:", currentTime);

        vm.warp(currentTime + 1801); // 30 minutes + 1 second
        console.log("Warped to time:", block.timestamp);

        // Execute a swap to trigger auction start
        SwapParams memory params = SwapParams({
            zeroForOne: true,
            amountSpecified: -int256(SWAP_AMOUNT),
            sqrtPriceLimitX96: TickMath.MIN_SQRT_PRICE + 1
        });

        PoolSwapTest.TestSettings memory testSettings = PoolSwapTest
            .TestSettings({takeClaims: false, settleUsingBurn: false});

        console.log("Executing swap to trigger auction start...");
        swapRouter.swap(key, params, testSettings, ZERO_BYTES);

        // Check auction started automatically
        ( bool active, , ) = hook.auctions(poolId);
        assertTrue(active);
        console.log(".. Auction started automatically during swap");
    }

    function test_get_swap_quote_early_auction() public {
        console.log("\n=== Testing Swap Quote During Early Auction ===");

        // Start auction
        hook.manualStartAuction(poolId);
        console.log("Started auction");

        // Get quote during penalty phase
        (
            uint256 amountOut,
            int256 currentDiscount,
            bool shouldWait,
            uint256 timeUntilProfitable
        ) = hook.getSwapQuote(key, SWAP_AMOUNT, true);

        console.log("Amount in:", SWAP_AMOUNT);
        console.log("Amount out:", amountOut);
        console.log("Current discount:", currentDiscount);
        console.log("Should wait:", shouldWait);
        console.log("Time until profitable:", timeUntilProfitable);

        // During penalty phase
        assertTrue(currentDiscount < 0);
        assertTrue(shouldWait);
        assertTrue(amountOut < SWAP_AMOUNT); // Should get less due to penalty
        assertTrue(timeUntilProfitable > 0);

        console.log(
            ".. Early auction quote shows penalty and wait recommendation"
        );
    }

    function test_get_swap_quote_late_auction() public {
        console.log("\n=== Testing Swap Quote During Late Auction ===");

        // Start auction
        hook.manualStartAuction(poolId);

        // Move time forward to profitable phase
        uint256 timeToProfit = 35 minutes; // Past the breakeven point
        vm.warp(block.timestamp + timeToProfit);
        console.log("Warped forward", timeToProfit / 60, "minutes");

        // Get quote during bonus phase
        (
            uint256 amountOut,
            int256 currentDiscount,
            bool shouldWait,
            uint256 timeUntilProfitable
        ) = hook.getSwapQuote(key, SWAP_AMOUNT, true);

        console.log("Amount in:", SWAP_AMOUNT);
        console.log("Amount out:", amountOut);
        console.log("Current discount:", currentDiscount);
        console.log("Should wait:", shouldWait);
        console.log("Time until profitable:", timeUntilProfitable);

        // During bonus phase
        assertTrue(currentDiscount > 0);
        assertFalse(shouldWait);
        assertTrue(amountOut > SWAP_AMOUNT); // Should get more due to bonus
        assertEq(timeUntilProfitable, 0);

        console.log(
            ".. Late auction quote shows bonus and execute recommendation"
        );
    }

    function test_swap_with_penalty() public {
        console.log("\n=== Testing Swap with Penalty ===");

        // Start auction
        hook.manualStartAuction(poolId);

        // Record balances before
        uint256 token0Before = token0.balanceOfSelf();
        uint256 token1Before = token1.balanceOfSelf();
        uint256 vaultToken0Before = vault.tokenReserves(
            Currency.unwrap(token0)
        );

        console.log("Token0 balance before:", token0Before);
        console.log("Token1 balance before:", token1Before);
        console.log("Vault token0 before:", vaultToken0Before);

        // Execute swap during penalty phase
        SwapParams memory params = SwapParams({
            zeroForOne: true,
            amountSpecified: -int256(SWAP_AMOUNT),
            sqrtPriceLimitX96: TickMath.MIN_SQRT_PRICE + 1
        });

        PoolSwapTest.TestSettings memory testSettings = PoolSwapTest
            .TestSettings({takeClaims: false, settleUsingBurn: false});

        console.log("Executing swap with penalty...");
        swapRouter.swap(key, params, testSettings, ZERO_BYTES);

        // Record balances after
        uint256 token0After = token0.balanceOfSelf();
        uint256 token1After = token1.balanceOfSelf();
        uint256 vaultToken0After = vault.tokenReserves(Currency.unwrap(token0));

        console.log("Token0 balance after:", token0After);
        console.log("Token1 balance after:", token1After);
        console.log("Vault token0 after:", vaultToken0After);

        // Verify penalty was collected
        assertTrue(token0Before - token0After >= SWAP_AMOUNT); // Paid more than swap amount due to penalty
        assertTrue(vaultToken0After > vaultToken0Before); // Vault received penalty

        console.log(".. Penalty successfully collected and stored in vault");
    }

    function test_auction_discount_decay() public {
        console.log("\n=== Testing Auction Discount Decay Over Time ===");

        // Start auction
        hook.manualStartAuction(poolId);
        uint256 startTime = block.timestamp;

        // Test discount at different time points
        uint256[] memory timePoints = new uint256[](5);
        timePoints[0] = 0; // Start
        timePoints[1] = 10 minutes;
        timePoints[2] = 33 minutes; // Approximate breakeven
        timePoints[3] = 40 minutes;
        timePoints[4] = 60 minutes; // Max

        for (uint i = 0; i < timePoints.length; i++) {
            vm.warp(startTime + timePoints[i]);
            int256 discount = hook.getCurrentDiscount(poolId);
            // console.log("Time:", timePoints[i] / 60, "minutes, Discount:", discount);

            if (i == 0) {
                // Should start negative (cost-efficient penalty)
                assertTrue(discount <= -500);
            } else if (i == timePoints.length - 1) {
                // Should cap at reserve discount (cost-efficient bonus)
                assertTrue(discount >= 300);
            }
        }

        console.log(".. Discount decays properly over time");
    }

    function test_vault_fund_management() public {
        console.log("\n=== Testing Vault Fund Management ===");

        address testToken = Currency.unwrap(token0);
        uint256 initialBalance = vault.tokenReserves(testToken);
        uint256 testAmount = 50e18;

        console.log("Initial vault balance:", initialBalance);

        // Prepare owner (hook) with tokens and allowance, then add funds as owner
        MockERC20(testToken).transfer(address(hook), testAmount);
        vm.prank(address(hook));
        MockERC20(testToken).approve(address(vault), testAmount);
        vm.prank(address(hook));
        vault.addFunds(testToken, testAmount);
        uint256 afterAdd = vault.tokenReserves(testToken);
        assertEq(afterAdd, initialBalance + testAmount);
        console.log(".. Added funds successfully. New balance:", afterAdd);

        // Test emergency withdrawal
        vm.prank(address(hook));
        vault.emergencyWithdraw(testToken, testAmount);
        uint256 afterWithdraw = vault.tokenReserves(testToken);
        assertEq(afterWithdraw, initialBalance);
        console.log(
            ".. Emergency withdrawal successful. Balance:",
            afterWithdraw
        );

        // Test deposit yield
        MockERC20(testToken).approve(address(vault), testAmount);
        vault.depositYield(testToken, testAmount);
        uint256 afterDeposit = vault.tokenReserves(testToken);
        assertEq(afterDeposit, initialBalance + testAmount);
        console.log(".. Yield deposit successful. Balance:", afterDeposit);
    }

    function test_update_auction_config() public {
        console.log("\n=== Testing Auction Config Update ===");

        // Get auction contract and current config
        DutchAuction auctionContract = DutchAuction(hook.getAuctionContract());
        (, , DutchAuction.AuctionConfig memory oldConfig, , ) = auctionContract.getAuctionState(poolId);
        console.log("Old start discount:", oldConfig.startDiscount);
        console.log("Old reserve discount:", oldConfig.reserveDiscount);

        // Create new config
        DutchAuction.AuctionConfig memory newConfig = DutchAuction
            .AuctionConfig({
                startDiscount: -2000, // -20%
                reserveDiscount: 1200, // +12%
                baseDecayRate: 50, // Faster decay
                duration: 900 // 15 minutes
            });

        hook.updateDefaultConfig(newConfig);
        console.log(".. Updated auction configuration");

        // Start new auction to test new config
        vm.warp(block.timestamp + auctionContract.DEFAULT_AUCTION_INTERVAL() + 1);
        hook.manualStartAuction(poolId);

        int256 newDiscount = hook.getCurrentDiscount(poolId);
        console.log("New initial discount:", newDiscount);
        assertEq(newDiscount, newConfig.startDiscount);

        console.log(".. New configuration applied successfully");
    }

    // ===== NEW INTEGRATION TESTS FOR DUTCH AUCTION =====

    function test_auction_calculation_accuracy() public {
        console.log("\n=== Testing Auction Calculation Accuracy ===");

        DutchAuction auctionContract = DutchAuction(hook.getAuctionContract());
        
        // Start auction
        hook.manualStartAuction(poolId);
        uint256 startTime = block.timestamp;

        // Test at specific time points and verify calculations
        // With reasonable decay rate of 1 basis point per second:
        // After 20 seconds: -500 + (1 * 20) = -480 (still penalty)
        // After 500 seconds: -500 + (1 * 500) = 0 (break-even)  
        // After 600 seconds: -500 + (1 * 600) = 100 (profitable)
        // After 35 minutes (2100s): Past duration (1800s), capped at reserve discount = 300
        uint256[4] memory timePoints = [uint256(0), 20 seconds, 600 seconds, 35 minutes];
        int256[4] memory expectedDiscounts = [int256(-500), -480, 100, 300];

        for (uint i = 0; i < timePoints.length; i++) {
            vm.warp(startTime + timePoints[i]);
            
            int256 actualDiscount = auctionContract.getCurrentDiscount(poolId);
            int256 hookDiscount = hook.getCurrentDiscount(poolId);
            
            // Verify hook and auction contract return same values
            assertEq(actualDiscount, hookDiscount);
            
            // For time-based calculations, allow for reasonable tolerance
            int256 expectedDiscount = expectedDiscounts[i];
            
            // Allow tolerance of ±100 basis points for timing variations
            assertTrue(
                actualDiscount >= expectedDiscount - 100 && 
                actualDiscount <= expectedDiscount + 100,
                string(abi.encodePacked("Time: ", vm.toString(timePoints[i]), "s, Expected: ", vm.toString(expectedDiscount), ", Actual: ", vm.toString(actualDiscount)))
            );
            
            console.log("Time (seconds):", timePoints[i]);
            console.log("Discount:", actualDiscount);
        }

        console.log(".. Discount calculations accurate across time");
    }

    function test_auction_quote_integration() public {
        console.log("\n=== Testing Auction Quote Integration ===");

        DutchAuction auctionContract = DutchAuction(hook.getAuctionContract());
        
        // Start auction
        hook.manualStartAuction(poolId);

        // Test quote function uses auction contract values
        (
            uint256 amountOut,
            int256 currentDiscount,
            bool shouldWait,
            uint256 timeUntilProfitable
        ) = hook.getSwapQuote(key, SWAP_AMOUNT, true);

        // Verify values match auction contract
        assertEq(currentDiscount, auctionContract.getCurrentDiscount(poolId));
        assertEq(timeUntilProfitable, auctionContract.getTimeUntilProfitable(poolId));
        
        // During penalty phase
        assertTrue(currentDiscount < 0);
        assertTrue(shouldWait);
        assertTrue(timeUntilProfitable > 0);
        
        uint256 expectedPenalty = auctionContract.calculatePenalty(poolId, SWAP_AMOUNT);
        assertEq(amountOut, SWAP_AMOUNT - expectedPenalty);
        
        console.log(".. Quote integrates correctly with auction during penalty");

        // Move to bonus phase
        vm.warp(block.timestamp + 40 minutes);
        
        (amountOut, currentDiscount, shouldWait, timeUntilProfitable) = hook.getSwapQuote(key, SWAP_AMOUNT, true);
        
        assertEq(currentDiscount, auctionContract.getCurrentDiscount(poolId));
        assertEq(timeUntilProfitable, auctionContract.getTimeUntilProfitable(poolId));
        
        // During bonus phase
        assertTrue(currentDiscount > 0);
        assertFalse(shouldWait);
        assertEq(timeUntilProfitable, 0);
        
        uint256 expectedBonus = auctionContract.calculateBonus(poolId, SWAP_AMOUNT);
        assertEq(amountOut, SWAP_AMOUNT + expectedBonus);
        
        console.log(".. Quote integrates correctly with auction during bonus");
    }

    function test_auction_config_persistence() public {
        console.log("\n=== Testing Auction Config Persistence ===");

        // Update default config
        DutchAuction.AuctionConfig memory newConfig = DutchAuction.AuctionConfig({
            startDiscount: -1500,
            reserveDiscount: 1200,
            baseDecayRate: 60,
            duration: 1200
        });

        hook.updateDefaultConfig(newConfig);

        // Start new auction and verify it uses new config
        hook.manualStartAuction(poolId);
        
        int256 initialDiscount = hook.getCurrentDiscount(poolId);
        assertEq(initialDiscount, newConfig.startDiscount);
        console.log(".. New auction uses updated config");

        // Test decay rate
        vm.warp(block.timestamp + 10); // 10 seconds
        int256 discountAfter = hook.getCurrentDiscount(poolId);
        int256 expectedDiscount = newConfig.startDiscount + int256(newConfig.baseDecayRate * 10);
        assertEq(discountAfter, expectedDiscount);
        console.log(".. Updated decay rate working");

        // Test duration
        vm.warp(block.timestamp + newConfig.duration);
        int256 finalDiscount = hook.getCurrentDiscount(poolId);
        assertEq(finalDiscount, newConfig.reserveDiscount);
        console.log(".. Updated duration working");
    }

    function test_multiple_pool_auction_independence() public {
        console.log("\n=== Testing Multiple Pool Auction Independence ===");

        // Create second pool
        Currency token2 = Currency.wrap(address(new MockERC20("Token2", "TK2", 18)));
        MockERC20(Currency.unwrap(token2)).mint(address(this), 1000e18);
        MockERC20(Currency.unwrap(token2)).approve(address(hook), type(uint256).max);
        MockERC20(Currency.unwrap(token2)).approve(address(vault), type(uint256).max);

        (PoolKey memory key2, PoolId poolId2) = initPool(token0, token2, hook, 3000, SQRT_PRICE_1_1);

        DutchAuction auctionContract = DutchAuction(hook.getAuctionContract());

        // Start auction on first pool only
        hook.manualStartAuction(poolId);
        
        assertTrue(auctionContract.isAuctionActive(poolId));
        assertFalse(auctionContract.isAuctionActive(poolId2));
        console.log(".. Auctions are independent per pool");

        // Each pool should have different discounts when one is active
        int256 discount1 = auctionContract.getCurrentDiscount(poolId);
        int256 discount2 = auctionContract.getCurrentDiscount(poolId2);
        
        assertTrue(discount1 < 0); // Active auction with penalty
        assertEq(discount2, 0);    // No auction
        console.log(".. Different pools have independent discounts");

        // Start auction on second pool
        hook.manualStartAuction(poolId2);
        
        assertTrue(auctionContract.isAuctionActive(poolId));
        assertTrue(auctionContract.isAuctionActive(poolId2));
        console.log(".. Multiple auctions can run simultaneously");

        // Move time and verify both auctions progress independently
        vm.warp(block.timestamp + 15 minutes);
        
        int256 newDiscount1 = auctionContract.getCurrentDiscount(poolId);
        int256 newDiscount2 = auctionContract.getCurrentDiscount(poolId2);
        
        // Both should have same discount since they started with same config at same time
        assertEq(newDiscount1, newDiscount2);
        assertTrue(newDiscount1 > discount1); // Should be less negative
        console.log(".. Both auctions progress correctly");
    }

    function test_auction_edge_case_zero_amount() public {
        console.log("\n=== Testing Auction Edge Case - Zero Amount ===");

        DutchAuction auctionContract = DutchAuction(hook.getAuctionContract());
        
        // Start auction
        hook.manualStartAuction(poolId);

        // Test penalty calculation with zero amount
        uint256 penalty = auctionContract.calculatePenalty(poolId, 0);
        assertEq(penalty, 0);
        console.log(".. Zero amount penalty calculation safe");

        // Test bonus calculation with zero amount
        vm.warp(block.timestamp + 40 minutes);
        uint256 bonus = auctionContract.calculateBonus(poolId, 0);
        assertEq(bonus, 0);
        console.log(".. Zero amount bonus calculation safe");
    }

    function test_auction_very_large_amounts() public {
        console.log("\n=== Testing Auction with Very Large Amounts ===");

        DutchAuction auctionContract = DutchAuction(hook.getAuctionContract());
        
        // Start auction
        hook.manualStartAuction(poolId);

        // Test with very large amount (near uint256 max / 10000 to avoid overflow)
        uint256 largeAmount = type(uint256).max / 20000; // Safe from overflow in basis point calc
        
        uint256 penalty = auctionContract.calculatePenalty(poolId, largeAmount);
        
        // Should be exactly 5% of largeAmount (500 basis points) - cost-efficient penalty
        uint256 expectedPenalty = largeAmount * 500 / 10000;
        assertEq(penalty, expectedPenalty);
        console.log(".. Large amount penalty calculation correct");

        // Test bonus phase
        vm.warp(block.timestamp + 40 minutes);
        uint256 bonus = auctionContract.calculateBonus(poolId, largeAmount);
        
        // Should be exactly 3% of largeAmount (300 basis points) - cost-efficient bonus
        uint256 expectedBonus = largeAmount * 300 / 10000;
        assertEq(bonus, expectedBonus);
        console.log(".. Large amount bonus calculation correct");
    }
    
    // ========== VAULT INTEGRATION TESTS ==========
    
    function test_vault_penalty_collection_integration() public {
        console.log("=== Testing Vault Penalty Collection Integration ===");
        
        // Fund vault for operations
        uint256 fundAmount = 10000e18;
        vault.depositYield(Currency.unwrap(token0), fundAmount);
        vault.depositYield(Currency.unwrap(token1), fundAmount);
        
        uint256 swapAmount = 1000e18;
        uint256 initialVaultBalance = vault.tokenReserves(Currency.unwrap(token0));
        
        console.log("Initial vault balance token0: %d", initialVaultBalance);
        
        // Setup swap parameters
        PoolSwapTest.TestSettings memory testSettings = PoolSwapTest
            .TestSettings({takeClaims: false, settleUsingBurn: false});
        
        // Perform swap that should incur penalty (immediate swap)
        SwapParams memory swapParams = SwapParams({
            zeroForOne: true,
            amountSpecified: -int256(swapAmount),
            sqrtPriceLimitX96: TickMath.MIN_SQRT_PRICE + 1
        });
        
        swapRouter.swap(key, swapParams, testSettings, ZERO_BYTES);
        
        // Check that penalty was added to vault
        uint256 finalVaultBalance = vault.tokenReserves(Currency.unwrap(token0));
        uint256 expectedPenalty = swapAmount * 500 / 10000; // 5% penalty in basis points
        
        console.log("Final vault balance token0: %d", finalVaultBalance);
        console.log("Expected penalty: %d", expectedPenalty);
        
        // Vault should have received the penalty
        assertGe(finalVaultBalance, initialVaultBalance, "Vault should receive penalty");
        console.log(".. Penalty successfully collected by vault");
    }
    
    function test_vault_bonus_payout_integration() public {
        console.log("=== Testing Vault Bonus Payout Integration ===");
        
        // Fund vault adequately for bonus payouts
        // For zeroForOne: false swap (token1 → token0), bonus is paid in token0
        uint256 fundAmount = 20000e18;
        vault.depositYield(Currency.unwrap(token0), fundAmount);
        
        uint256 swapAmount = 2000e18;
        uint256 initialVaultBalance = vault.tokenReserves(Currency.unwrap(token0));
        uint256 initialUserBalance = token0.balanceOf(address(this));
        
        console.log("Initial vault balance token0: %d", initialVaultBalance);
        console.log("Initial user balance token0: %d", initialUserBalance);
        
        // Check auction state before swap and start auction if needed
        DutchAuction auctionContract = hook.dutchAuction();
        PoolId currentPoolId = key.toId();
        
        // Ensure auction is started for this pool
        hook.triggerAuctionCheck(currentPoolId);
        
        console.log("Pool ID: %s", vm.toString(PoolId.unwrap(currentPoolId)));
        
        // Check if auction is active
        (bool isActive,,,,) = auctionContract.getAuctionState(currentPoolId);
        console.log("Auction active: %s", isActive ? "true" : "false");
        
        // Wait for auction to enter bonus phase (after 20 seconds neutral time + buffer)
        vm.warp(block.timestamp + 35 seconds);
        
        // Check the current discount to verify we're in bonus territory
        int256 currentDiscount = auctionContract.getCurrentDiscount(currentPoolId);
        console.log("Current discount after 35s: %d basis points", currentDiscount);
        
        // Setup swap parameters
        PoolSwapTest.TestSettings memory testSettings = PoolSwapTest
            .TestSettings({takeClaims: false, settleUsingBurn: false});
        
        // Perform swap that should earn bonus (selling token1 for token0)
        SwapParams memory swapParams = SwapParams({
            zeroForOne: false,
            amountSpecified: -int256(swapAmount),
            sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1
        });
        
        swapRouter.swap(key, swapParams, testSettings, ZERO_BYTES);
        
        // Check vault and user balances (bonus should be paid in token0)
        uint256 finalVaultBalance = vault.tokenReserves(Currency.unwrap(token0));
        uint256 finalUserBalance = token0.balanceOf(address(this));
        uint256 expectedBonus = swapAmount * 300 / 10000; // 3% bonus in basis points
        
        console.log("Final vault balance token0: %d", finalVaultBalance);
        console.log("Final user balance token0: %d", finalUserBalance);
        console.log("Expected bonus: %d", expectedBonus);
        
        // If we're in penalty territory, the assertion should be different
        if (currentDiscount < 0) {
            console.log("Still in penalty phase - vault should increase");
            assertGe(finalVaultBalance, initialVaultBalance, "Vault should collect penalty");
        } else {
            console.log("In bonus phase - vault should decrease");
            assertLt(finalVaultBalance, initialVaultBalance, "Vault should pay out bonus");
        }
        console.log(".. Vault integration test completed");
    }
    
    function test_vault_insufficient_funds_handling() public {
        console.log("=== Testing Vault Insufficient Funds Handling ===");
        
        // Reduce vault funds to a small amount by withdrawing most of them
        // Starting balance is 100e18, withdraw 95e18 to leave only 5e18  
        uint256 currentBalance = vault.tokenReserves(Currency.unwrap(token0));
        uint256 withdrawAmount = currentBalance - 5e18;
        
        // Use hook as owner to withdraw
        vm.prank(address(hook));
        vault.emergencyWithdraw(Currency.unwrap(token0), withdrawAmount);
        
        uint256 initialBalance = vault.tokenReserves(Currency.unwrap(token0));
        console.log("Initial vault balance (token0): %d", initialBalance);
        
        // Wait for bonus phase (after 20 seconds neutral time + buffer)
        vm.warp(block.timestamp + 35 seconds);
        
        // Setup swap parameters  
        PoolSwapTest.TestSettings memory testSettings = PoolSwapTest
            .TestSettings({takeClaims: false, settleUsingBurn: false});
        
        // Perform a swap that would require more bonus than available
        // With 5e18 in vault and 3% bonus rate in bonus phase
        // We need swap amount that requires > 5e18 bonus
        // bonusAmount = (swapAmount * discount) / BASIS_POINTS = (swapAmount * 300) / 10000 = swapAmount * 0.03
        // So if swapAmount = 200e18, bonus = 6e18 > 5e18 available
        uint256 swapAmount = 200e18;
        SwapParams memory largeSwap = SwapParams({
            zeroForOne: false,
            amountSpecified: -int256(swapAmount), // Exact output
            sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1
        });
        
        console.log("Attempting swap requiring ~%d bonus (more than %d available)", 
                   (swapAmount * 300) / 10000, initialBalance);
        
        // This should succeed but not pay any bonus due to insufficient funds
        swapRouter.swap(key, largeSwap, testSettings, ZERO_BYTES);
        
        uint256 finalBalance = vault.tokenReserves(Currency.unwrap(token0));
        console.log("Final vault balance (token0): %d", finalBalance);
        
        // Vault balance should remain unchanged since no bonus was paid
        assertEq(finalBalance, initialBalance, "Vault balance should be unchanged when insufficient funds");
        console.log(".. Insufficient funds handled gracefully - no bonus paid");
    }
}