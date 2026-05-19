# Vela Protocol

## English

Vela is an ERC4626-based ETH/WETH collateral lending protocol prototype.

Users can deposit ETH, which is wrapped into WETH and represented as ERC4626 vault shares. Users can then borrow USDC against their collateral, repay debt, redeem collateral, or be liquidated when their position becomes unsafe.

This project is built as a DeFi learning and portfolio project, focusing on lending protocol accounting, liquidation logic, interest accrual, and bad debt handling.

---

## Core Features

- Deposit ETH and wrap it into WETH
- ERC4626 vault share accounting
- Borrow USDC against WETH collateral
- Debt accounting with `debtShares` and `borrowIndexWad`
- Dynamic borrow rate based on utilization
- LTV and liquidation threshold checks
- Normal liquidation with liquidation bonus
- Bad debt accounting
- Dynamic liquidation close factor
- Repay cap to prevent liquidator loss
- Foundry unit tests and fuzz tests

---

## Architecture Overview

### Asset Side

Users deposit ETH through:

```solidity
depositETH()
```

The protocol wraps ETH into WETH and mints ERC4626 shares to the user.

Key asset concepts:

```solidity
balanceOf(user)
```

User collateral shares.

```solidity
convertToAssets(balanceOf(user))
```

User collateral amount in WETH.

```solidity
_userCollateralUsdWad(user)
```

User collateral value in USD, using WAD precision.

---

### Debt Side

Debt is tracked using debt shares and a global borrow index.

```solidity
debtShares[user]
```

User debt shares.

```solidity
debtWad = debtShares[user] * borrowIndexWad / WAD
```

User actual debt amount in WAD.

```solidity
totalDebtShares
```

Total protocol debt shares.

```solidity
totalDebtWad = totalDebtShares * borrowIndexWad / WAD
```

Total protocol debt amount in WAD.

---

## Interest Model

Vela uses a utilization-based jump rate model.

The borrow rate depends on pool utilization:

- Below optimal utilization: lower slope
- Above optimal utilization: higher jump slope

Interest accrues through:

```solidity
_accrueInterest()
```

The global `borrowIndexWad` increases over time, and all user debt scales through the index.

---

## Liquidation

A user can be liquidated when their debt exceeds the liquidation threshold.

```solidity
currentDebtWad > liquidationThresholdWad
```

Normal liquidation flow:

1. Accrue interest
2. Check whether the user has debt
3. Check whether the user is unsafe
4. Check whether the user is in bad debt
5. Calculate close factor
6. Calculate repay amount
7. Cap repay amount if bonus would exceed collateral
8. Burn user collateral shares
9. Transfer USDC from liquidator
10. Send ETH collateral to liquidator
11. Reduce user debt shares and total debt shares

---

## Bad Debt Accounting

If a position becomes insolvent:

```solidity
currentDebtWad > collateralUsdWad
```

The protocol treats it as bad debt.

Bad debt handling:

- Burn all user collateral shares
- Clear user debt shares
- Reduce `totalDebtShares`
- Record protocol bad debt in `totalBadDebtWad`
- Record user-level bad debt in `badDebtWadOf[user]`

Key variables:

```solidity
uint256 public totalBadDebtWad;
mapping(address => uint256) public badDebtWadOf;
```

---

## Dynamic Close Factor

Vela V5 introduces a dynamic close factor.

Normal unsafe position:

```solidity
closeFactorBps = 5000; // 50%
```

Critical unsafe position:

```solidity
closeFactorBps = 10000; // 100%
```

The purpose is to allow more aggressive liquidation when a position is close to insolvency.

---

## Repay Cap

When close factor becomes 100%, full liquidation plus bonus may exceed the user's collateral.

To protect liquidators, Vela caps the repay amount:

```solidity
maxRepayWithBonusWad =
    collateralUsdWad * WAD / (WAD + LIQUIDATION_BONUS);
```

This ensures:

```solidity
repayDebtWad + liquidationBonus <= collateralValue
```

So the liquidator should not repay more debt than the collateral plus bonus can cover.

---

## Tests

The project uses Foundry.

Run tests:

```bash
forge test
```

Test coverage includes:

- ETH deposit
- Multiple deposits
- Borrow happy path
- Borrow max LTV boundary
- Borrow revert when exceeding LTV
- Borrow revert when oracle is stale
- Borrow revert when price is invalid
- Borrow revert when protocol has insufficient USDC liquidity
- Repay partial debt
- Repay all debt
- Repay max with capped repay
- Redeem collateral
- Redeem without debt when oracle is stale or invalid
- Normal liquidation
- Bad debt liquidation
- Dynamic close factor
- Repay cap
- Borrow fuzz tests

---

## Fuzz Tests

Fuzz tests include:

```solidity
testFuzz_Borrow_NeverExceedsMaxLTV
testFuzz_Borrow_Revert_WhenExceedsMaxLTV
```

These tests check that:

- Valid borrow amounts never exceed max LTV
- Borrowing above max LTV always reverts

---

## Limitations

This is a prototype and not production-ready.

Current limitations:

- Single collateral asset only
- Single borrow asset only
- Mock oracle in tests
- No governance
- No insurance fund
- No reserve fund
- No protocol fee distribution
- No upgradeability
- No audit
- Not deployed to production

---

# 中文

Vela 是一个基于 ERC4626 的 ETH/WETH 抵押借贷协议原型。

用户可以存入 ETH，协议会将 ETH wrap 成 WETH，并给用户铸造 ERC4626 vault shares。用户可以用这些 WETH collateral 借出 USDC，也可以 repay、redeem，或者在仓位不安全时被 liquidate。

这个项目主要用于 DeFi 学习和作品集展示，重点是 lending protocol 的 accounting、清算逻辑、利息累积和坏账处理。

---

## 核心功能

- 存入 ETH，并 wrap 成 WETH
- ERC4626 vault shares 记账
- 使用 WETH collateral 借出 USDC
- 使用 `debtShares` 和 `borrowIndexWad` 记录债务
- 基于 utilization 的动态借款利率
- LTV 和 liquidation threshold 检查
- 带 liquidation bonus 的正常清算
- 坏账记录
- 动态 close factor
- repay cap，避免清算人亏损
- Foundry 单元测试和 fuzz 测试

---

## 架构说明

### 资产线

用户通过：

```solidity
depositETH()
```

存入 ETH。

协议将 ETH wrap 成 WETH，并给用户铸造 ERC4626 shares。

核心资产概念：

```solidity
balanceOf(user)
```

用户持有的 collateral shares。

```solidity
convertToAssets(balanceOf(user))
```

用户 shares 对应的 WETH 数量。

```solidity
_userCollateralUsdWad(user)
```

用户抵押物的 USD 价值，使用 WAD 精度。

---

### 债务线

债务使用 debt shares 和全局 borrow index 记录。

```solidity
debtShares[user]
```

用户债务份额。

```solidity
debtWad = debtShares[user] * borrowIndexWad / WAD
```

用户实际债务金额，WAD 精度。

```solidity
totalDebtShares
```

协议总债务 shares。

```solidity
totalDebtWad = totalDebtShares * borrowIndexWad / WAD
```

协议总债务金额，WAD 精度。

---

## 利息模型

Vela 使用基于 utilization 的 jump rate model。

借款利率根据资金池利用率变化：

- 低于 optimal utilization：使用较低 slope
- 高于 optimal utilization：进入 jump rate 区间

利息通过下面函数累积：

```solidity
_accrueInterest()
```

全局 `borrowIndexWad` 会随时间增长，所有用户债务都会通过这个 index 放大。

---

## 清算逻辑

当用户债务超过 liquidation threshold 时，可以被清算。

```solidity
currentDebtWad > liquidationThresholdWad
```

正常清算流程：

1. 累积利息
2. 检查用户是否有债务
3. 检查用户是否已经不安全
4. 检查是否进入坏账
5. 计算 close factor
6. 计算本次 repay amount
7. 如果 bonus 超过 collateral，cap repay amount
8. burn 用户 collateral shares
9. 从清算人收 USDC
10. 把 ETH collateral 发给清算人
11. 减少用户 debt shares 和 totalDebtShares

---

## 坏账处理

如果用户仓位已经资不抵债：

```solidity
currentDebtWad > collateralUsdWad
```

协议会进入 bad debt branch。

坏账处理包括：

- burn 用户全部 collateral shares
- 清空用户 debt shares
- 减少 `totalDebtShares`
- 将协议坏账记录到 `totalBadDebtWad`
- 将用户坏账记录到 `badDebtWadOf[user]`

核心变量：

```solidity
uint256 public totalBadDebtWad;
mapping(address => uint256) public badDebtWadOf;
```

---

## 动态 Close Factor

Vela V5 增加了动态 close factor。

普通不安全仓位：

```solidity
closeFactorBps = 5000; // 50%
```

严重不安全仓位：

```solidity
closeFactorBps = 10000; // 100%
```

这样可以在仓位接近坏账时允许更高比例清算。

---

## Repay Cap

当 close factor 变成 100% 时，如果再加上 5% liquidation bonus，可能会超过用户剩余 collateral。

为了避免清算人亏损，Vela 会 cap 本次 repay amount：

```solidity
maxRepayWithBonusWad =
    collateralUsdWad * WAD / (WAD + LIQUIDATION_BONUS);
```

这样可以保证：

```solidity
repayDebtWad + liquidationBonus <= collateralValue
```

清算人不会还了过多 USDC，但拿不到足够 collateral。

---

## 测试

项目使用 Foundry。

运行测试：

```bash
forge test
```

测试覆盖包括：

- ETH deposit
- 多次 deposit
- borrow happy path
- 最大 LTV 边界
- 超过 LTV revert
- oracle stale revert
- invalid price revert
- 协议 USDC 流动性不足 revert
- 部分 repay
- 全额 repay
- repay max capped repay
- redeem collateral
- 无债务时 oracle stale / invalid 仍可 redeem
- 正常 liquidation
- bad debt liquidation
- dynamic close factor
- repay cap
- borrow fuzz tests

---

## Fuzz 测试

当前 fuzz tests：

```solidity
testFuzz_Borrow_NeverExceedsMaxLTV
testFuzz_Borrow_Revert_WhenExceedsMaxLTV
```

它们检查：

- 合法 borrow 不会超过 max LTV
- 超过 max LTV 的 borrow 一定 revert

---

## 项目限制

这是学习和作品集项目，不是生产级协议。

当前限制：

- 只支持单一 collateral asset
- 只支持单一 borrow asset
- 测试中使用 mock oracle
- 没有 governance
- 没有 insurance fund
- 没有 reserve fund
- 没有协议收入分配
- 没有 upgradeability
- 没有 audit
- 没有部署到生产环境
