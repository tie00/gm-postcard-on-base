// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @title GMBase — Daily GM Wall on Base
/// @notice Say GM once per UTC day, build a streak, and leave a short
///         message on the public wall. Free to use; users pay only gas.
/// @dev No external imports, no owner, no fees, no admin functions.
///      Recent messages are kept in a fixed-size ring buffer (last 50)
///      so storage growth and gas stay bounded forever.
contract GMBase {
    /// @notice Maximum length of a GM message, in bytes.
    uint256 public constant MAX_MESSAGE_BYTES = 140;

    /// @notice How many recent GMs are kept on-chain for the wall.
    uint256 public constant WALL_SIZE = 50;

    struct GmEntry {
        address user;
        string message;
        uint256 streak;
        uint256 timestamp;
    }

    /// @notice Total GMs ever sent by everyone.
    uint256 public totalGMs;

    /// @notice Total unique addresses that have ever said GM.
    uint256 public totalUsers;

    /// @notice Last UTC day (timestamp / 1 days) each user said GM. 0 = never.
    mapping(address => uint256) public lastGmDay;

    /// @notice Current consecutive-day streak per user.
    mapping(address => uint256) public streak;

    /// @notice Best streak ever reached per user.
    mapping(address => uint256) public bestStreak;

    /// @notice Total GMs sent by each user.
    mapping(address => uint256) public userTotalGMs;

    /// @notice GMs received per X handle, keyed by keccak256(normalized handle).
    ///         Normalized = lowercase, no leading at-sign.
    mapping(bytes32 => uint256) public gmsReceivedByHandleHash;

    /// @notice Total directed GMs (gmTo) sent by each address.
    mapping(address => uint256) public gmsSentToPeople;

    /// @notice Total directed GMs ever sent.
    uint256 public totalGmsToPeople;

    // Last UTC day a sender GM'd a specific handle (anti-spam cooldown):
    // key = keccak256(abi.encode(sender, handleHash)).
    mapping(bytes32 => uint256) private _lastGmToDay;

    // Ring buffer of the most recent GMs. `wallHead` is the next slot
    // to write; `wallCount` caps at WALL_SIZE.
    GmEntry[WALL_SIZE] private _wall;
    uint256 private _wallHead;
    uint256 private _wallCount;

    event Gm(address indexed user, string message, uint256 streak, uint256 timestamp);

    /// @notice A directed GM to a person on X.
    event GmTo(address indexed from, string xHandle, string message, uint256 timestamp);

    error AlreadyGMedToday();
    error MessageTooLong();
    error InvalidHandle();
    error AlreadyGMedThisPersonToday();

    /// @notice Say GM for today (UTC). One GM per address per UTC day.
    /// @param message Short message for the wall (max 140 bytes, can be empty).
    function gm(string calldata message) external {
        if (bytes(message).length > MAX_MESSAGE_BYTES) revert MessageTooLong();

        uint256 today = block.timestamp / 1 days;
        uint256 last = lastGmDay[msg.sender];
        if (last == today) revert AlreadyGMedToday();

        uint256 newStreak;
        if (last == 0) {
            // First GM ever from this address.
            newStreak = 1;
            totalUsers += 1;
        } else if (last == today - 1) {
            // Said GM yesterday too: streak grows.
            newStreak = streak[msg.sender] + 1;
        } else {
            // Missed at least one day: streak restarts.
            newStreak = 1;
        }

        lastGmDay[msg.sender] = today;
        streak[msg.sender] = newStreak;
        if (newStreak > bestStreak[msg.sender]) {
            bestStreak[msg.sender] = newStreak;
        }
        userTotalGMs[msg.sender] += 1;
        totalGMs += 1;

        _wall[_wallHead] = GmEntry({
            user: msg.sender,
            message: message,
            streak: newStreak,
            timestamp: block.timestamp
        });
        _wallHead = (_wallHead + 1) % WALL_SIZE;
        if (_wallCount < WALL_SIZE) _wallCount += 1;

        emit Gm(msg.sender, message, newStreak, block.timestamp);
    }

    /// @notice Send a GM to a specific person on X — a handshake onchain.
    /// @dev Separate from the daily streak GM. Anti-spam: one GM per
    ///      sender→handle pair per UTC day. Handle is normalized
    ///      (leading at-sign stripped, lowercased) before counting.
    /// @param xHandle Recipient's X handle, with or without at-sign.
    /// @param message Short message (max 140 bytes, can be empty).
    function gmTo(string calldata xHandle, string calldata message) external {
        if (bytes(message).length > MAX_MESSAGE_BYTES) revert MessageTooLong();
        (string memory handle, bytes32 handleHash) = _normalizeHandle(xHandle);

        uint256 today = block.timestamp / 1 days;
        bytes32 pairKey = keccak256(abi.encode(msg.sender, handleHash));
        if (_lastGmToDay[pairKey] == today) revert AlreadyGMedThisPersonToday();
        _lastGmToDay[pairKey] = today;

        gmsReceivedByHandleHash[handleHash] += 1;
        gmsSentToPeople[msg.sender] += 1;
        totalGmsToPeople += 1;

        emit GmTo(msg.sender, handle, message, block.timestamp);
    }

    /// @notice How many GMs an X handle has received (any case, at-sign optional).
    function gmsReceivedFor(string calldata xHandle) external view returns (uint256) {
        (, bytes32 handleHash) = _normalizeHandle(xHandle);
        return gmsReceivedByHandleHash[handleHash];
    }

    /// @dev Normalize an X handle: strip one leading at-sign, lowercase A-Z,
    ///      require 1-15 chars of [a-z0-9_]. Reverts InvalidHandle otherwise.
    function _normalizeHandle(string calldata xHandle)
        internal
        pure
        returns (string memory handle, bytes32 handleHash)
    {
        bytes calldata raw = bytes(xHandle);
        uint256 start = (raw.length > 0 && raw[0] == "@") ? 1 : 0;
        uint256 len = raw.length - start;
        if (len == 0 || len > 15) revert InvalidHandle();

        bytes memory out = new bytes(len);
        for (uint256 i = 0; i < len; i++) {
            bytes1 c = raw[start + i];
            if (c >= "A" && c <= "Z") {
                c = bytes1(uint8(c) + 32); // to lowercase
            }
            bool ok = (c >= "a" && c <= "z") || (c >= "0" && c <= "9") || c == "_";
            if (!ok) revert InvalidHandle();
            out[i] = c;
        }
        handle = string(out);
        handleHash = keccak256(out);
    }

    /// @notice The most recent GMs, newest first.
    /// @param count How many to return (capped at what the wall holds).
    function getRecent(uint256 count) external view returns (GmEntry[] memory entries) {
        uint256 n = count < _wallCount ? count : _wallCount;
        entries = new GmEntry[](n);
        for (uint256 i = 0; i < n; i++) {
            // Walk backwards from the last written slot.
            uint256 idx = (_wallHead + WALL_SIZE - 1 - i) % WALL_SIZE;
            entries[i] = _wall[idx];
        }
    }

    /// @notice How many GMs the wall currently holds (max WALL_SIZE).
    function wallCount() external view returns (uint256) {
        return _wallCount;
    }

    /// @notice Current UTC day number, for frontends to compare with lastGmDay.
    function currentDay() external view returns (uint256) {
        return block.timestamp / 1 days;
    }

    /// @notice Everything a frontend needs about one user, in one call.
    /// @return lastDay Last UTC day they said GM (0 = never).
    /// @return currentStreak Their live streak (0 if it already lapsed).
    /// @return best Their best streak ever.
    /// @return total Their total GMs.
    /// @return canGmToday True if they have not said GM yet today (UTC).
    function userStats(address user)
        external
        view
        returns (
            uint256 lastDay,
            uint256 currentStreak,
            uint256 best,
            uint256 total,
            bool canGmToday
        )
    {
        lastDay = lastGmDay[user];
        uint256 today = block.timestamp / 1 days;
        // A streak is only "live" if the last GM was today or yesterday.
        currentStreak = (lastDay == today || lastDay + 1 == today) ? streak[user] : 0;
        best = bestStreak[user];
        total = userTotalGMs[user];
        canGmToday = lastDay != today;
    }
}
