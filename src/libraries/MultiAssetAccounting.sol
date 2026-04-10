// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

library MultiAssetAccounting {
    // BPS: basis points 分母，当前这个库里主要作为统一精度保留位。
    uint256 internal constant BPS = 10_000;

    /*
        AssetState 是 Vault 对某种资产的总账。
        totalShares: 该资产池已经发行出去的总份额。
        idleAssets: 当前仍然留在 Vault 里、随时可提取的空闲资产。
        allocatedAssets: 已经划拨给外部模块、但仍属于该资产池的资产。
    */
    struct AssetState {
        uint256 totalShares;
        uint256 idleAssets;
        uint256 allocatedAssets;
    }

    /// @notice 计算某个资产池当前管理的总资产。
    /// @param state 资产池状态。
    /// @return idle + allocated 的总和。
    function totalAssets(AssetState storage state) internal view returns (uint256) {
        return state.idleAssets + state.allocatedAssets;
    }

    /// @notice 预估存入 amount 底层资产后，应铸造多少 shares。
    /// @dev 如果池子还是空的，则按 1:1 发 share。
    /// @param state 资产池状态。
    /// @param amount 计划存入的底层资产数量。
    /// @return shares 应铸造的份额数量。
    function previewDeposit(AssetState storage state, uint256 amount) internal view returns (uint256 shares) {
        uint256 managed = totalAssets(state);
        if (state.totalShares == 0 || managed == 0) return amount;
        return amount * state.totalShares / managed;
    }

    /// @notice 预估销毁 shares 后可以提走多少底层资产。
    /// @param state 资产池状态。
    /// @param shares 要销毁的份额数量。
    /// @return amount 对应可提取的底层资产数量。
    function previewWithdraw(AssetState storage state, uint256 shares) internal view returns (uint256 amount) {
        uint256 managed = totalAssets(state);
        if (state.totalShares == 0 || managed == 0) return 0;
        return shares * managed / state.totalShares;
    }

    /// @notice 计算某个资产池当前的利用率。
    /// @dev 利用率 = allocatedAssets / totalAssets。
    /// @param state 资产池状态。
    /// @return 利用率，精度 1e18。
    function utilizationRate(AssetState storage state) internal view returns (uint256) {
        uint256 managed = totalAssets(state);
        if (managed == 0) return 0;
        return state.allocatedAssets * 1e18 / managed;
    }
}
