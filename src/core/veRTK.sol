// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "../access/Ownable.sol";
import {IRTKToken} from "../interfaces/IRTKToken.sol";
import {IveRTK} from "../interfaces/IveRTK.sol";
import {SafeTransfer} from "../libraries/SafeTransfer.sol";

contract veRTK is Ownable, IveRTK {
    using SafeTransfer for address;

    /*
        veRTK 的设计目标是把“持币权力”改造成“锁仓权力”。

        中文直觉：
        - 不是你手里有多少 RTK，就天然拥有多少治理权
        - 而是你愿意锁多久、锁多少，才能获得更高的权重

        这背后的经济逻辑是：
        - 长期参与者比短期投机者更适合控制协议参数
        - 锁仓把流通盘变少，会增强代币价格支撑
        - 锁仓还能把治理、费用分红、业务折扣连接成飞轮

        当前实现采用线性衰减模型。
    */
    uint256 public constant MAX_LOCK_DURATION = 4 * 365 days;
    uint256 public constant MIN_BOOST = 1e18;
    uint256 public constant MAX_BOOST = 2.5e18;

    /*
        LockPosition 表示一个独立锁仓 NFT/仓位。
        owner: 这个锁仓属于谁。
        amount: 锁进去的 RTK 数量。
        start: 锁仓开始时间。
        end: 锁仓到期时间。
        withdrawn: 是否已经提走，提走后这个仓位不再计入 ve 权重。
    */
    struct LockPosition {
        address owner;
        uint256 amount;
        uint256 start;
        uint256 end;
        bool withdrawn;
    }

    // rtk: 被锁定的底层资产。
    IRTKToken public immutable rtk;
    // nextTokenId: 下一个锁仓仓位编号，自增。
    uint256 public nextTokenId;

    // locks: tokenId => 锁仓详情。
    mapping(uint256 => LockPosition) public locks;
    // userLocks: 用户名下持有哪些锁仓 tokenId。
    mapping(address => uint256[]) internal userLocks;

    event Locked(address indexed user, uint256 indexed tokenId, uint256 amount, uint256 end);
    event Increased(uint256 indexed tokenId, uint256 amount);
    event Extended(uint256 indexed tokenId, uint256 newEnd);
    event Withdrawn(uint256 indexed tokenId, address indexed user, uint256 amount);

    error InvalidDuration();
    error NotLockOwner();
    error LockNotExpired();
    error LockWithdrawn();

    /// @notice 初始化 veRTK，并绑定底层 RTK 代币。
    /// @param initialOwner owner 地址。
    /// @param rtk_ 底层 RTK 地址。
    constructor(address initialOwner, IRTKToken rtk_) Ownable(initialOwner) {
        rtk = rtk_;
    }

    function lock(uint256 amount, uint256 duration) external returns (uint256 tokenId) {
        if (duration == 0 || duration > MAX_LOCK_DURATION) revert InvalidDuration();
        tokenId = ++nextTokenId;
        locks[tokenId] = LockPosition({
            owner: msg.sender,
            amount: amount,
            start: block.timestamp,
            end: block.timestamp + duration,
            withdrawn: false
        });
        userLocks[msg.sender].push(tokenId);
        address(rtk).safeTransferFrom(msg.sender, address(this), amount);
        emit Locked(msg.sender, tokenId, amount, block.timestamp + duration);
    }

    function increase(uint256 tokenId, uint256 amount) external {
        LockPosition storage position = _requireActiveOwner(tokenId);
        position.amount += amount;
        address(rtk).safeTransferFrom(msg.sender, address(this), amount);
        emit Increased(tokenId, amount);
    }

    function extend(uint256 tokenId, uint256 newDuration) external {
        LockPosition storage position = _requireActiveOwner(tokenId);
        uint256 newEnd = block.timestamp + newDuration;
        if (newDuration == 0 || newDuration > MAX_LOCK_DURATION || newEnd <= position.end) revert InvalidDuration();
        position.end = newEnd;
        emit Extended(tokenId, newEnd);
    }

    function withdraw(uint256 tokenId) external {
        LockPosition storage position = _requireActiveOwner(tokenId);
        if (block.timestamp < position.end) revert LockNotExpired();
        position.withdrawn = true;
        address(rtk).safeTransfer(msg.sender, position.amount);
        emit Withdrawn(tokenId, msg.sender, position.amount);
    }

    function boostFactor(address user) external view returns (uint256) {
        /*
            boost 的设计目的不是精确定价，而是做“长期承诺奖励”。

            当前实现思路：
            1. 先统计用户所有未到期锁仓的 amount
            2. 再统计这些锁仓的 ve 权重
            3. 用 ve / amount 的比值反推出 boost

            近似理解：

                ratio = totalVe / totalAmount
                boost = 1x + f(ratio)

            这里的 f(ratio) 被限制在最多 1.5x 的额外增益，
            因此最终 boost 被限制在：

                [1.0x, 2.5x]

            中文理解：
            - 没锁仓，接近 1x
            - 锁仓时间越长、越接近满锁，boost 越高
        */
        uint256 totalAmount;
        uint256 totalVe;
        uint256[] storage ids = userLocks[user];
        for (uint256 i = 0; i < ids.length; ++i) {
            LockPosition storage position = locks[ids[i]];
            if (position.withdrawn || block.timestamp >= position.end) continue;
            totalAmount += position.amount;
            totalVe += _votingPower(position);
        }
        if (totalAmount == 0) return MIN_BOOST;
        uint256 ratio = totalVe * 1e18 / totalAmount;
        uint256 boost = MIN_BOOST + (ratio * 15e17 / 1e18);
        return boost > MAX_BOOST ? MAX_BOOST : boost;
    }

    function balanceOf(address user) external view returns (uint256 votingPower_) {
        uint256[] storage ids = userLocks[user];
        for (uint256 i = 0; i < ids.length; ++i) {
            LockPosition storage position = locks[ids[i]];
            if (position.withdrawn || block.timestamp >= position.end) continue;
            votingPower_ += _votingPower(position);
        }
    }

    function userTokenIds(address user) external view returns (uint256[] memory) {
        return userLocks[user];
    }

    function votingPower(uint256 tokenId) external view returns (uint256) {
        LockPosition storage position = locks[tokenId];
        if (position.withdrawn || block.timestamp >= position.end) return 0;
        return _votingPower(position);
    }

    function _votingPower(LockPosition storage position) internal view returns (uint256) {
        /*
            这是 ve 模型的最核心公式：

                votingPower = amount * remaining / MAX_LOCK_DURATION

            中文解释：
            - amount 越大，权重越大
            - 剩余锁仓时间越长，权重越大
            - 随着时间流逝，remaining 变小，权重线性衰减

            为什么用线性衰减：
            - 容易理解
            - 容易链上实现
            - 治理上足够稳定
        */
        uint256 remaining = position.end - block.timestamp;
        return position.amount * remaining / MAX_LOCK_DURATION;
    }

    function _requireActiveOwner(uint256 tokenId) internal view returns (LockPosition storage position) {
        position = locks[tokenId];
        if (position.owner != msg.sender) revert NotLockOwner();
        if (position.withdrawn) revert LockWithdrawn();
    }
}
