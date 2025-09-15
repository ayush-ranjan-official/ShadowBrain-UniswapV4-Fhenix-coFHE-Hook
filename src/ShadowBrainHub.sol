// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IShadowBrainHub} from "./IShadowBrainHub.sol";

/// @title ShadowBrainHub - Implements UniBrainHub for automated onchain function execution
/// @notice Executes registered function calls when triggered by profitable swaps in UniBrain system
contract ShadowBrainHub is IShadowBrainHub {
    address public override shadowBrainHook;
    address public owner;

    AutomatedCall[] private _calls;

    // Counter for executed calls (successful low-level calls)
    uint256 public totalCallsExecuted;
    
    // UniBrain automation tracking
    uint256 public lastExecutionTime;
    uint256 public executionCount;

    event CallExecuted(address indexed target, uint256 value, uint256 executionId);
    event AutomationTriggered(uint256 indexed executionId, uint256 callsExecuted, uint256 timestamp);

    modifier onlyOwner() {
        require(msg.sender == owner, "Only owner");
        _;
    }

    modifier onlyHook() {
        require(msg.sender == shadowBrainHook, "Only hook can call");
        _;
    }

    constructor() {
        owner = msg.sender;
        lastExecutionTime = block.timestamp;
    }

    function setShadowBrainHook(address hook) external override onlyOwner {
        shadowBrainHook = hook;
    }

    function registerCall(address target, bytes calldata callData, uint256 value)
        external
        override
        onlyOwner
        returns (uint256 id)
    {
        _calls.push(AutomatedCall({target: target, callData: callData, value: value, enabled: true}));
        return _calls.length - 1;
    }

    function updateCall(uint256 id, bool enabled) external override onlyOwner {
        require(id < _calls.length, "Invalid id");
        _calls[id].enabled = enabled;
    }

    function getCall(uint256 id) external view override returns (AutomatedCall memory) {
        require(id < _calls.length, "Invalid id");
        return _calls[id];
    }

    function callsCount() external view override returns (uint256) {
        return _calls.length;
    }

    /// @notice Execute all registered calls - implements UniBrain automated function execution
    /// @dev Called by the hook when a profitable swap occurs, implementing the core UniBrain automation
    function executeCalls() external override onlyHook {
        uint256 currentExecutionId = ++executionCount;
        uint256 callsExecutedThisRound = 0;
        
        for (uint256 i = 0; i < _calls.length; i++) {
            AutomatedCall memory c = _calls[i];
            if (!c.enabled) continue;
            
            (bool ok, ) = c.target.call{value: c.value}(c.callData);
            require(ok, "Call failed");
            
            unchecked {
                totalCallsExecuted += 1;
                callsExecutedThisRound += 1;
            }
            
            emit CallExecuted(c.target, c.value, currentExecutionId);
        }
        
        lastExecutionTime = block.timestamp;
        emit AutomationTriggered(currentExecutionId, callsExecutedThisRound, block.timestamp);
    }

    /// @notice Get automation statistics
    function getAutomationStats() external view returns (
        uint256 totalExecutions,
        uint256 totalCalls,
        uint256 lastExecution,
        uint256 registeredCalls
    ) {
        return (executionCount, totalCallsExecuted, lastExecutionTime, _calls.length);
    }

    receive() external payable {}
}

