// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {BaseHook} from "v4-periphery/src/utils/BaseHook.sol";
import {Hooks} from "v4-core/libraries/Hooks.sol";
import {IHooks} from "v4-core/interfaces/IHooks.sol";
import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/types/PoolId.sol";
import {BalanceDelta} from "v4-core/types/BalanceDelta.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary, toBeforeSwapDelta} from "v4-core/types/BeforeSwapDelta.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ShadowBrainVault} from "./ShadowBrainVault.sol";
import {IShadowBrainHub} from "./IShadowBrainHub.sol";
import {DutchAuction} from "./DutchAuction.sol";
import {SwapParams} from "v4-core/types/PoolOperation.sol";
import {Currency, CurrencyLibrary} from "v4-core/types/Currency.sol";
import {CurrencySettler} from "@uniswap/v4-core/test/utils/CurrencySettler.sol";


/// @title ShadowBrainHook - Uniswap v4 Hook implementing Dutch Auctions
contract ShadowBrainHook is BaseHook {
    using PoolIdLibrary for PoolKey;
    using SafeERC20 for IERC20;
    using CurrencySettler for Currency;

    // State variables
    ShadowBrainVault public immutable vault;
    DutchAuction public immutable dutchAuction;
    IShadowBrainHub public hub;

    // Configuration
    uint256 public constant BASIS_POINTS = 10000;

    // Events
    event SwapWithPenalty(
        PoolId indexed poolId,
        address indexed user,
        uint256 penalty
    );
    event SwapWithBonus(
        PoolId indexed poolId,
        address indexed user,
        uint256 bonus
    );
    event AuctionAutoStarted(
        PoolId indexed poolId,
        uint256 timestamp
    );
    event UniBrainTriggered(
        PoolId indexed poolId,
        uint256 callsExecuted
    );

    constructor(IPoolManager _poolManager) BaseHook(_poolManager) {
        vault = new ShadowBrainVault();
        dutchAuction = new DutchAuction();
        // Authorize this hook to call auction functions
        dutchAuction.setAuthorizedCaller(address(this), true);
    }

    /// @notice Manually trigger auction check for a pool (external trigger system)
    function triggerAuctionCheck(PoolId poolId) external {
        _checkAndStartAuction(poolId);
    }

    /// @notice Batch trigger auction checks for multiple pools (gas efficient)
    function batchTriggerAuctionCheck(PoolId[] calldata poolIds) external {
        for (uint256 i = 0; i < poolIds.length; i++) {
            _checkAndStartAuction(poolIds[i]);
        }
    }

    /// @notice Internal function to check and start auctions as per UniBrain specification
    function _checkAndStartAuction(PoolId poolId) internal {
        // Check if auction should start based on time interval (30 minutes default)
        if (dutchAuction.shouldStartAuction(poolId)) {
            bool started = dutchAuction.startAuction(poolId);
            if (started) {
                // Auction started successfully - ready for automated execution
                emit AuctionAutoStarted(poolId, block.timestamp);
            }
        }
    }

    /// @notice Hook permissions
    function getHookPermissions()
        public
        pure
        override
        returns (Hooks.Permissions memory)
    {
        return
            Hooks.Permissions({
                beforeSwap: true,
                afterSwap: true,
                beforeInitialize: false,
                afterInitialize: false,
                beforeAddLiquidity: false,
                afterAddLiquidity: false,
                beforeRemoveLiquidity: false,
                afterRemoveLiquidity: false,
                beforeDonate: false,
                afterDonate: false,
                beforeSwapReturnDelta: true,
                afterSwapReturnDelta: false,
                afterAddLiquidityReturnDelta: false,
                afterRemoveLiquidityReturnDelta: false
            });
    }

    /// @notice Before swap hook - applies auction pricing and triggers automated auctions
    function _beforeSwap(
        address sender,
        PoolKey calldata key,
        SwapParams calldata params,
        bytes calldata hookData
    ) internal override returns (bytes4, BeforeSwapDelta, uint24) {
        PoolId poolId = key.toId();

        // Automated auction triggering as per UniBrain specification
        _checkAndStartAuction(poolId);

        // If no active auction, proceed normally
        if (!dutchAuction.isAuctionActive(poolId)) {
            return (
                BaseHook.beforeSwap.selector,
                BeforeSwapDeltaLibrary.ZERO_DELTA,
                0
            );
        }

        // Get current discount from auction contract
        int256 currentDiscount = dutchAuction.getCurrentDiscount(poolId);

        // Apply discount/penalty
        return _applyAuctionPricing(key, params, currentDiscount, sender);
    }

    /// @notice After swap hook - triggers UniBrain automation when auction becomes profitable
    function _afterSwap(
        address,
        PoolKey calldata key,
        SwapParams calldata params,
        BalanceDelta,
        bytes calldata
    ) internal override returns (bytes4, int128) {
        PoolId poolId = key.toId();

        // Implement UniBrain automated triggering mechanism
        if (dutchAuction.isAuctionActive(poolId)) {
            // Check if auction is now profitable (implements UniBrain specification)
            if (dutchAuction.isProfitable(poolId)) {
                // End the auction
                dutchAuction.endAuction(poolId);
                
                // Trigger automated operations as per UniBrain specification
                // This is where onchain function calls are automatically executed
                if (address(hub) != address(0)) {
                    // Execute sequential transaction calls to external contracts
                    try hub.executeCalls() {
                        uint256 callsExecuted = hub.totalCallsExecuted();
                        emit UniBrainTriggered(poolId, callsExecuted);
                    } catch {
                        // Best-effort trigger; do not revert if hub errors
                        // This ensures swap execution is not blocked by automation failures
                    }
                }
            }
        } else {
            // If no auction is active, check if we should start one automatically
            // This implements the UniBrain automated Dutch auction interval triggering
            if (dutchAuction.shouldStartAuction(poolId)) {
                dutchAuction.maybeStartAuction(poolId);
            }
        }

        return (IHooks.afterSwap.selector, 0);
    }

    /// @notice Get current discount for a pool (delegates to auction contract)
    function getCurrentDiscount(PoolId poolId) public view returns (int256) {
        return dutchAuction.getCurrentDiscount(poolId);
    }

    /// @notice Get swap quote showing current pricing
    function getSwapQuote(
        PoolKey calldata key,
        uint256 amountIn,
        bool zeroForOne
    )
        external
        view
        returns (
            uint256 amountOut,
            int256 currentDiscount,
            bool shouldWait,
            uint256 timeUntilProfitable
        )
    {
        PoolId poolId = key.toId();
        currentDiscount = dutchAuction.getCurrentDiscount(poolId);
        timeUntilProfitable = dutchAuction.getTimeUntilProfitable(poolId);

        // Calculate base amount (simplified - would use actual pool math in production)
        amountOut = amountIn; // 1:1 for simplicity

        // Apply discount
        if (currentDiscount < 0) {
            // Penalty - user gets less
            uint256 penalty = dutchAuction.calculatePenalty(poolId, amountIn);
            amountOut = amountIn - penalty;
            shouldWait = true;
        } else if (currentDiscount > 0) {
            // Bonus - user gets more
            uint256 bonus = dutchAuction.calculateBonus(poolId, amountIn);
            amountOut = amountIn + bonus;
            shouldWait = false;
            timeUntilProfitable = 0;
        }
    }

    /// @notice Apply auction pricing to swap
    function _applyAuctionPricing(
        PoolKey calldata key,
        SwapParams calldata params,
        int256 currentDiscount,
        address sender
    ) private returns (bytes4, BeforeSwapDelta, uint24) {
        uint256 amountSpecified = uint256(
            params.amountSpecified > 0
                ? params.amountSpecified
                : -params.amountSpecified
        );

        if (currentDiscount < 0) {
            // Apply penalty
            return _applyPenalty(key, amountSpecified, currentDiscount, sender, params);
        } else if (currentDiscount > 0) {
            // Apply bonus
            return _applyBonus(key, amountSpecified, currentDiscount, sender, params);
        }

        return (
            BaseHook.beforeSwap.selector,
            BeforeSwapDeltaLibrary.ZERO_DELTA,
            0
        );
    }

    /// @notice Apply penalty (take from user)
    function _applyPenalty(
        PoolKey calldata key,
        uint256 amountSpecified,
        int256 currentDiscount,
        address sender,
        SwapParams calldata params
    ) private returns (bytes4, BeforeSwapDelta, uint24) {
        uint256 penaltyAmount = (amountSpecified * uint256(-currentDiscount)) /
            BASIS_POINTS;

        // Determine specified/unspecified currencies for this swap
        (Currency specified, ) = _sortCurrencies(key, params);

        // Take penalty from PoolManager to the vault; sender will settle more input to the manager
        specified.take(poolManager, address(vault), penaltyAmount, false);
        vault.storePenalty(Currency.unwrap(specified), penaltyAmount);

        // Hook reports a positive specified delta equal to what it took
        BeforeSwapDelta delta = toBeforeSwapDelta(int128(int256(penaltyAmount)), 0);

        emit SwapWithPenalty(key.toId(), sender, penaltyAmount);

        return (BaseHook.beforeSwap.selector, delta, 0);
    }

    /// @notice Apply bonus (give to user)
    function _applyBonus(
        PoolKey calldata key,
        uint256 amountSpecified,
        int256 currentDiscount,
        address sender,
        SwapParams calldata params
    ) private returns (bytes4, BeforeSwapDelta, uint24) {
        uint256 bonusAmount = (amountSpecified * uint256(currentDiscount)) /
            BASIS_POINTS;

        // Determine specified/unspecified currencies for this swap
        (, Currency unspecified) = _sortCurrencies(key, params);

        address outputToken = Currency.unwrap(unspecified);

        // Check if vault has enough funds
        if (vault.getAvailableBalance(outputToken) >= bonusAmount) {
            // Settle bonus into PoolManager from the vault so manager can pay extra output
            // Requires the vault to have approved the hook to transferFrom
            unspecified.settle(poolManager, address(vault), bonusAmount, false);
            // Reduce vault reserves to reflect consumption
            vault.consumeBonus(outputToken, bonusAmount);

            // Report a negative unspecified delta (hook paid manager)
            BeforeSwapDelta delta = toBeforeSwapDelta(0, -int128(int256(bonusAmount)));

            emit SwapWithBonus(key.toId(), sender, bonusAmount);

            return (BaseHook.beforeSwap.selector, delta, 0);
        }

        // Not enough funds, proceed without bonus
        return (BaseHook.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, 0);
    }

    function _sortCurrencies(
        PoolKey calldata key,
        SwapParams calldata params
    ) internal pure returns (Currency specified, Currency unspecified) {
        (specified, unspecified) = (params.zeroForOne == (params.amountSpecified < 0))
            ? (key.currency0, key.currency1)
            : (key.currency1, key.currency0);
    }

    /// @notice Update auction configuration (delegates to auction contract)
    function updateDefaultConfig(DutchAuction.AuctionConfig calldata newConfig) external {
        // In production, add proper access control
        dutchAuction.updateDefaultConfig(newConfig);
    }

    /// @notice Set ShadowBrainHub address (owner-only in production)
    function setHub(address hubAddress) external {
        hub = IShadowBrainHub(hubAddress);
    }

    /// @notice Proxy function to set authorized caller on auction contract
    function setAuctionAuthorizedCaller(address caller, bool authorized) external {
        // In production, add proper access control
        dutchAuction.setAuthorizedCaller(caller, authorized);
    }

    /// @notice Proxy function to force end auction (for emergency situations)
    function forceEndAuction(PoolId poolId) external {
        // In production, add proper access control
        dutchAuction.forceEndAuction(poolId);
    }

    /// @notice Manual auction start (for testing) - delegates to auction contract
    function manualStartAuction(PoolId poolId) external {
        dutchAuction.startAuction(poolId);
    }

    /// @notice Get vault address
    function getVault() external view returns (address) {
        return address(vault);
    }

    /// @notice Transfer vault ownership (for testing)
    function transferVaultOwnership(address newOwner) external {
        vault.transferOwnership(newOwner);
    }

    /// @notice Get auction contract address
    function getAuctionContract() external view returns (address) {
        return address(dutchAuction);
    }

    /// @notice Get auction state (delegates to auction contract)
    function auctions(PoolId poolId) external view returns (
        bool active,
        uint256 startTime,
        DutchAuction.AuctionConfig memory config
    ) {
        (active, startTime, config, , ) = dutchAuction.getAuctionState(poolId);
    }

    /// @notice Get last execution time (delegates to auction contract)
    function lastExecution(PoolId poolId) external view returns (uint256) {
        return dutchAuction.lastExecution(poolId);
    }
}