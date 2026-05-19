# Security Notes

## English

This document describes the security assumptions, covered risks, and known limitations of the Vela protocol prototype.

Vela is a learning and portfolio project and is not production-ready.

---

## Scope

Vela is an ERC4626-based ETH/WETH collateral lending prototype.

The protocol includes:

- ETH deposit and WETH wrapping
- ERC4626 collateral shares
- USDC borrowing
- Debt shares and borrow index accounting
- Oracle-based collateral valuation
- LTV checks
- Liquidation threshold checks
- Liquidation bonus
- Dynamic close factor
- Repay cap
- Bad debt accounting

---

## Security Measures Implemented

### 1. Reentrancy Protection

External state-changing functions use `nonReentrant` where needed.

This helps reduce reentrancy risk around:

- ETH redemption
- Liquidation
- Token transfer flows

---

### 2. SafeERC20

The protocol uses OpenZeppelin `SafeERC20` for ERC20 transfers.

This helps handle tokens that do not return standard boolean values.

---

### 3. Oracle Validation

The protocol validates oracle price data.

Covered checks:

```solidity
price > 0
```

If the price is invalid, the protocol reverts.

---

### 4. Stale Price Check

The protocol checks whether the oracle price is stale.

If the price is older than the allowed stale window, borrowing and debt-sensitive operations revert.

This reduces the risk of using outdated collateral prices.

---

### 5. Max LTV Check

Borrowing is limited by max LTV.

Users cannot borrow more than the allowed percentage of their collateral value.

---

### 6. Liquidation Threshold Check

A user can only be liquidated when their debt exceeds the liquidation threshold.

Safe users cannot be liquidated.

---

### 7. Bad Debt Accounting

If a position becomes insolvent:

```solidity
currentDebtWad > collateralUsdWad
```

The protocol records bad debt instead of pretending the position can be normally liquidated.

The protocol:

- Burns remaining collateral shares
- Clears user debt shares
- Reduces total debt shares
- Records bad debt in `totalBadDebtWad`
- Records user-level bad debt in `badDebtWadOf[user]`

---

### 8. Repay Cap

When dynamic close factor allows a large liquidation, the liquidation bonus may exceed available collateral.

The protocol caps the repay amount so that:

```solidity
repayDebtWad + liquidationBonus <= collateralValue
```

This protects liquidators from repaying more debt than the collateral can cover.

---

### 9. Insufficient Liquidity Check

Before borrowing, the protocol checks whether it has enough USDC liquidity.

This avoids relying only on token transfer failure.

---

### 10. Constructor Address Validation

The constructor validates important addresses.

Zero addresses are rejected for:

- WETH
- USDC
- Price feed

---

## Known Limitations

### 1. Not Audited

This protocol has not been audited.

It should not be used with real funds.

---

### 2. Single Collateral Asset

The protocol only supports one collateral asset: WETH.

There is no multi-collateral risk framework.

---

### 3. Single Borrow Asset

The protocol only supports one borrow asset: USDC.

There is no multi-market accounting.

---

### 4. Mock Oracle in Tests

Tests use a mock Chainlink-style oracle.

Production oracle risks are not fully covered.

Examples:

- oracle manipulation
- delayed updates
- sequencer downtime
- cross-chain oracle issues
- fallback oracle failure

---

### 5. No Insurance Fund

The protocol records bad debt but does not yet have a reserve or insurance fund to absorb bad debt.

Future improvement:

```text
protocol reserve / insurance fund
```

---

### 6. No Governance

There is no governance or admin system for updating risk parameters.

Risk parameters are fixed in the contract.

---

### 7. No Pause Mechanism

There is no emergency pause mechanism.

In production, emergency controls may be needed for:

- oracle failure
- exploit response
- market emergency
- abnormal liquidation behavior

---

### 8. Limited Invariant Testing

The project includes unit tests and basic fuzz tests.

However, it does not yet include full invariant testing for all protocol states.

Future invariant examples:

- Total debt shares should match user debt shares
- Debt should never exceed allowed LTV after successful borrow
- Liquidations should reduce unsafe debt
- Bad debt accounting should not create negative accounting
- WETH accounting should match total ERC4626 assets

---

### 9. No MEV Protection

Liquidation logic does not include MEV mitigation.

Liquidators may compete through priority gas auctions or other MEV strategies.

---

### 10. No Upgradeability

The protocol is not upgradeable.

This keeps the prototype simpler but limits future migration options.

---

### 11. No Production Deployment

The protocol is not deployed to mainnet and should not be treated as production software.

---

## Testing Coverage

The project includes tests for:

- deposit
- borrow
- repay
- redeem
- liquidation
- bad debt
- dynamic close factor
- repay cap
- stale oracle
- invalid oracle price
- insufficient USDC liquidity
- fuzz borrow cases

Run tests:

```bash
forge test
```

---

## Recommended Future Improvements

Possible future security improvements:

- Add protocol reserve / insurance fund
- Add full invariant testing
- Add emergency pause mechanism
- Add governance or admin-controlled risk parameters
- Add oracle fallback logic
- Add more detailed event coverage
- Add liquidation preview function for keepers
- Add formalized risk parameter documentation
- Add external audit

---

# 中文

本文档说明 Vela 协议原型中的安全假设、已覆盖风险和当前限制。

Vela 是一个学习和作品集项目，不是生产级协议。

---

## 范围

Vela 是一个基于 ERC4626 的 ETH/WETH 抵押借贷协议原型。

协议包含：

- ETH deposit 和 WETH wrap
- ERC4626 collateral shares
- USDC borrow
- debt shares 和 borrow index accounting
- 基于 oracle 的抵押品估值
- LTV 检查
- liquidation threshold 检查
- liquidation bonus
- dynamic close factor
- repay cap
- bad debt accounting

---

## 已实现的安全措施

### 1. Reentrancy 保护

关键外部状态修改函数使用 `nonReentrant`。

主要用于降低以下流程中的重入风险：

- ETH redeem
- liquidation
- token transfer

---

### 2. SafeERC20

协议使用 OpenZeppelin `SafeERC20` 处理 ERC20 转账。

这样可以更安全地兼容一些非标准 ERC20。

---

### 3. Oracle 价格检查

协议会检查 oracle 返回价格是否有效。

核心检查：

```solidity
price > 0
```

如果价格无效，协议会 revert。

---

### 4. Stale Price 检查

协议会检查 oracle 价格是否过期。

如果价格超过允许的 stale window，借款和依赖债务健康度的操作会 revert。

这样可以减少使用过期价格导致的风险。

---

### 5. Max LTV 检查

borrow 会受到 max LTV 限制。

用户不能借出超过抵押品允许比例的 USDC。

---

### 6. Liquidation Threshold 检查

只有当用户债务超过 liquidation threshold 时，才可以被清算。

安全用户不能被清算。

---

### 7. Bad Debt Accounting

如果用户仓位资不抵债：

```solidity
currentDebtWad > collateralUsdWad
```

协议会记录坏账，而不是假装可以正常清算。

协议会：

- burn 用户剩余 collateral shares
- 清空用户 debt shares
- 减少 total debt shares
- 将坏账记录到 `totalBadDebtWad`
- 将用户坏账记录到 `badDebtWadOf[user]`

---

### 8. Repay Cap

当 dynamic close factor 允许更大比例清算时，liquidation bonus 可能超过用户剩余 collateral。

协议会 cap repay amount，保证：

```solidity
repayDebtWad + liquidationBonus <= collateralValue
```

这样可以避免清算人还了过多 USDC，却拿不到足够 collateral。

---

### 9. 流动性检查

borrow 前协议会检查自身是否有足够 USDC liquidity。

这样错误更明确，不依赖 ERC20 transfer 自己失败。

---

### 10. 构造函数地址检查

构造函数会检查关键地址是否为零地址。

包括：

- WETH
- USDC
- Price feed

---

## 当前限制

### 1. 未审计

协议没有经过审计。

不能用于真实资金。

---

### 2. 单一抵押资产

协议目前只支持 WETH 作为 collateral。

没有多抵押资产风险模型。

---

### 3. 单一借款资产

协议目前只支持 USDC 作为 borrow asset。

没有多市场 accounting。

---

### 4. 测试使用 Mock Oracle

测试中使用 Chainlink 风格的 mock oracle。

生产环境 oracle 风险没有完整覆盖。

例如：

- oracle manipulation
- price update delay
- sequencer downtime
- cross-chain oracle issue
- fallback oracle failure

---

### 5. 没有 Insurance Fund

协议目前会记录坏账，但还没有 reserve / insurance fund 来吸收坏账。

未来可以增加：

```text
protocol reserve / insurance fund
```

---

### 6. 没有 Governance

协议没有 governance 或 admin 系统来调整风险参数。

当前风险参数固定在合约中。

---

### 7. 没有 Pause 机制

协议没有 emergency pause。

生产协议可能需要紧急暂停机制处理：

- oracle failure
- exploit response
- market emergency
- abnormal liquidation behavior

---

### 8. Invariant 测试有限

项目有单元测试和基础 fuzz 测试。

但还没有完整 invariant testing。

未来 invariant 示例：

- total debt shares 应该等于所有用户 debt shares 汇总
- borrow 成功后债务不应超过 max LTV
- liquidation 应该降低 unsafe debt
- bad debt accounting 不应产生错误账簿
- WETH accounting 应该和 ERC4626 total assets 匹配

---

### 9. 没有 MEV 保护

协议没有针对 liquidation MEV 做保护。

清算人之间可能会通过 priority gas auction 等方式竞争。

---

### 10. 没有 Upgradeability

协议没有 upgradeability。

这让原型更简单，但也限制了未来迁移能力。

---

### 11. 没有生产部署

协议没有部署到主网，也不应视为生产级软件。

---

## 测试覆盖

当前测试包括：

- deposit
- borrow
- repay
- redeem
- liquidation
- bad debt
- dynamic close factor
- repay cap
- stale oracle
- invalid oracle price
- insufficient USDC liquidity
- borrow fuzz cases

运行测试：

```bash
forge test
```

---

## 后续安全改进方向

未来可以继续改进：

- 增加 protocol reserve / insurance fund
- 增加完整 invariant testing
- 增加 emergency pause
- 增加 governance 或 admin risk parameter 控制
- 增加 oracle fallback
- 增加更完整 event coverage
- 增加 liquidation preview function
- 增加正式 risk parameter 文档
- 进行外部审计
