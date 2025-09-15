// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

// Basic types for testing - exported at file level
type euint32 is uint256;
type inEuint32 is uint256;

// Fallback implementation for testing when Fhenix FHE is not available
library FHETestFallback {    
    function asEuint32(uint32 value) internal pure returns (euint32) {
        // Simple obfuscation for testing
        return euint32.wrap(uint256(value) ^ 0xDEADBEEF);
    }
    
    function asEuint32(inEuint32 value) internal pure returns (euint32) {
        return euint32.wrap(inEuint32.unwrap(value));
    }
    
    function add(euint32 a, euint32 b) internal pure returns (euint32) {
        uint256 aVal = euint32.unwrap(a) ^ 0xDEADBEEF;
        uint256 bVal = euint32.unwrap(b) ^ 0xDEADBEEF;
        return euint32.wrap((aVal + bVal) ^ 0xDEADBEEF);
    }
    
    function sub(euint32 a, euint32 b) internal pure returns (euint32) {
        uint256 aVal = euint32.unwrap(a) ^ 0xDEADBEEF;
        uint256 bVal = euint32.unwrap(b) ^ 0xDEADBEEF;
        return euint32.wrap((aVal - bVal) ^ 0xDEADBEEF);
    }
    
    function mul(euint32 a, euint32 b) internal pure returns (euint32) {
        uint256 aVal = euint32.unwrap(a) ^ 0xDEADBEEF;
        uint256 bVal = euint32.unwrap(b) ^ 0xDEADBEEF;
        return euint32.wrap((aVal * bVal) ^ 0xDEADBEEF);
    }
    
    function div(euint32 a, euint32 b) internal pure returns (euint32) {
        uint256 aVal = euint32.unwrap(a) ^ 0xDEADBEEF;
        uint256 bVal = euint32.unwrap(b) ^ 0xDEADBEEF;
        return euint32.wrap((aVal / bVal) ^ 0xDEADBEEF);
    }
    
    function rem(euint32 a, euint32 b) internal pure returns (euint32) {
        uint256 aVal = euint32.unwrap(a) ^ 0xDEADBEEF;
        uint256 bVal = euint32.unwrap(b) ^ 0xDEADBEEF;
        return euint32.wrap((aVal % bVal) ^ 0xDEADBEEF);
    }
    
    function decrypt(euint32 value) internal pure returns (uint32) {
        return uint32(euint32.unwrap(value) ^ 0xDEADBEEF);
    }
}