// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

interface IWETH is IERC20 {
    function deposit() external payable;
    function withdraw(uint256 wad) external;
}

interface AggregatorV3Interface {
    function latestRoundData()
        external
        view
        returns (
            uint80 roundId,
            int256 answer, // 这里的 answer 就是我们要的价格
            uint256 startedAt,
            uint256 updatedAt,
            uint256 answeredInRound
        );
}

contract Vela is ERC4626, ReentrancyGuard {
    receive() external payable {
        if (msg.sender != address(weth)) revert ETHTransferFailed();
    }

    using SafeERC20 for IERC20;

    error AmountMustBeGreaterThanZero();
    error StalePrice();
    error InvalidPrice();
    error InvalidAddress();
    error InsufficientCollateral(uint256 available, uint256 required);
    error ExceedsMaxLTV(uint256 totalDebtInUsd, uint256 maxAllowedInUsd);
    error RepayAmountExceedsDebt(uint256 amount, uint256 currentDebt);
    error UserIsSafe(uint256 debtInUsd, uint256 thresholdInUsd);
    error NoDebtToLiquidate();
    error ETHTransferFailed();
    error Beyondthesafetyline();
    error NoDebtToRepay();
    // error BadDebtPosition();
    error InsufficientLiquidity();
    error NotBadDebtPosition();
    error InsufficientCollateralForBonus();

    uint256 internal constant WAD = 1e18;
    uint256 internal constant SECONDS_PER_YEAR = 31_536_000;
    uint256 public constant STALE_PRICE_WINDOW = 1 hours;
    uint256 public borrowIndexWad; //借款的利息系数
    uint256 public lastAccrualTimestamp; //最后更新时间
    uint256 public totalDebtShares; //总贷款shares
    mapping(address => uint256) public debtShares; //这是贷款shares; shares = usdcAmount6 *1e12 / indexWAD;
    // --- 动态分段利率模型参数 (Jump Rate Model) ---
    uint256 public constant BASE_RATE = 0; // 基础利率：0%
    uint256 public constant OPTIMAL_UTILIZATION = 0.90e18; // 最佳利用率 (拐点)：90%
    uint256 public constant SLOPE_1 = 0.04e18; // 第一段最高利率：4%
    uint256 public constant SLOPE_2 = 0.60e18; // 第二段最高惩罚利率：60%
    uint256 public constant CRITICAL_LTV_BPS = 9500;

    //删除：uint256 public aprWad; //年利率

    // 5% 清算奖励 (WAD精度)
    uint256 public constant LIQUIDATION_BONUS = 0.05e18;

    AggregatorV3Interface public immutable priceFeed;
    IWETH public immutable weth;
    IERC20 public immutable usdcToken;
    uint256 public maxLtvBps = 7500;
    uint256 public liqThresholdBps = 8000;
    uint256 public totalBadDebtWad; //协议累计坏账金额
    mapping(address => uint256) public badDebtWadOf; //记录每个用户的坏账

    event DepositETH(address indexed user, uint256 amount, uint256 shares);
    event Borrowed(address indexed user, uint256 usdcAmount);
    event Redeem(address indexed user, uint256 shares, uint256 assets);
    event Repay(address indexed user, uint256 amount);
    event Liquidated(
        address indexed user,
        address indexed liquidator,
        uint256 collateral,
        uint256 debtAmount
    );
    event BadDebtRecorded(
        address indexed user,
        uint256 debtWad,
        uint256 collateralUsdWad,
        uint256 badDebtWad
    );

    constructor(
        IWETH _weth,
        IERC20 _usdc,
        address _priceFeed
    ) ERC4626(_weth) ERC20("Vela WETH Share", "vwETH") {
        if (
            address(_weth) == address(0) ||
            address(_usdc) == address(0) ||
            _priceFeed == address(0)
        ) revert InvalidAddress();
        weth = _weth;
        usdcToken = _usdc;
        priceFeed = AggregatorV3Interface(_priceFeed);
        borrowIndexWad = WAD;
        lastAccrualTimestamp = block.timestamp;
        //删除：aprWad = 0.10e18;
    }

    /// @notice 计算当前资金利用率 (WAD精度)
    function _getUtilization() internal view returns (uint256) {
        uint256 totalCash = usdcToken.balanceOf(address(this)) * 1e12;

        if (totalDebtShares == 0) {
            return 0;
        }

        uint256 currentTotalDebtWad = (totalDebtShares * borrowIndexWad) / WAD;
        return (currentTotalDebtWad * WAD) / (totalCash + currentTotalDebtWad);
    }

    /// @notice 获取当前的动态借款年化利率 (WAD精度)
    function getBorrowRate() public view returns (uint256) {
        uint256 utilization = _getUtilization();

        if (utilization <= OPTIMAL_UTILIZATION) {
            uint256 ratioWad = (utilization * WAD) / OPTIMAL_UTILIZATION;
            return BASE_RATE + ((ratioWad * SLOPE_1) / WAD);
        } else {
            uint256 excessUtilization = utilization - OPTIMAL_UTILIZATION;
            uint256 maxExcess = WAD - OPTIMAL_UTILIZATION;
            uint256 jumpRatioWad = (excessUtilization * WAD) / maxExcess;
            return BASE_RATE + SLOPE_1 + ((jumpRatioWad * SLOPE_2) / WAD);
        }
    }

    function _usdcToWad(uint256 usdcAmount) internal pure returns (uint256) {
        return usdcAmount * 1e12;
    }

    function _min(uint256 a, uint256 b) internal pure returns (uint256) {
        return a < b ? a : b;
    }

    function _userCollateralUsdWad(
        address user
    ) internal view returns (uint256) {
        uint256 collateralAssets = convertToAssets(balanceOf(user));
        return (collateralAssets * _getEthPriceWad()) / WAD;
    }

    function _debtAmountFromShares(
        uint256 shares
    ) internal view returns (uint256) {
        return (shares * borrowIndexWad) / WAD;
    }

    function _maxBorrowUsdWad(address user) internal view returns (uint256) {
        return (_userCollateralUsdWad(user) * maxLtvBps) / 10000;
    }

    /// @notice Returns the latest ETH price in WAD format and reverts if the oracle data is stale or invalid.
    function _getEthPriceWad() internal view returns (uint256) {
        (, int256 price, , uint256 updatedAt, ) = priceFeed.latestRoundData(); //解构写法,只要pirce和时间
        if (block.timestamp - updatedAt >= STALE_PRICE_WINDOW)
            revert StalePrice();
        if (price <= 0) revert InvalidPrice();
        uint256 priceWad = uint256(price) * 1e10;
        return priceWad;
    } //获取最新ETH的价格,单位是WAD

    /// @notice Deposits ETH, wraps it into WETH, and mints vault shares to the sender.
    /// @return shares The amount of vault shares minted.
    function depositETH() external payable returns (uint256) {
        if (msg.value == 0) revert AmountMustBeGreaterThanZero();
        uint256 shares = previewDeposit(msg.value); //这是4626自带的计算shares函数
        weth.deposit{value: msg.value}(); //这是把ETH转给WETH,会得到WEHT(ERC20),1:1汇率
        _mint(msg.sender, shares);
        emit DepositETH(msg.sender, msg.value, shares);
        return shares;
    } //重点: vwETH 是“凭证份额”(shares) , ETH,WETH是“资产”(assets)

    /// @notice Accrues interest on outstanding debt by updating the global borrow index.
    function _accrueInterest() internal {
        uint256 dt = block.timestamp - lastAccrualTimestamp;
        if (totalDebtShares == 0) {
            lastAccrualTimestamp = block.timestamp;
            return;
        } //检查合约没有借款时,更新这个lasttime;之后return;

        uint256 currentAprWad = getBorrowRate();

        uint256 factorWad = WAD + (currentAprWad * dt) / SECONDS_PER_YEAR;

        borrowIndexWad = (borrowIndexWad * factorWad) / WAD;
        lastAccrualTimestamp = block.timestamp;
    }

    /// @notice Borrows USDC against the sender's deposited collateral, accrues interest, and reverts if the borrow would exceed the maximum LTV.
    function borrow(uint256 usdcAmount) external nonReentrant {
        if (usdcAmount == 0) revert AmountMustBeGreaterThanZero();

        //检查合约有没有足够的usdc;
        if (usdcToken.balanceOf(address(this)) < usdcAmount) {
            revert InsufficientLiquidity();
        }

        _accrueInterest();

        uint256 borrowAmountWad = _usdcToWad(usdcAmount);
        uint256 newDebtShares = (borrowAmountWad * WAD) / borrowIndexWad;
        uint256 newTotalDebtShares = debtShares[msg.sender] + newDebtShares;

        uint256 collateralUsdWad = _userCollateralUsdWad(msg.sender);
        uint256 newDebtWad = _debtAmountFromShares(newTotalDebtShares);

        if (newDebtWad > (collateralUsdWad * maxLtvBps) / 10000) {
            revert Beyondthesafetyline();
        }

        debtShares[msg.sender] = newTotalDebtShares;
        totalDebtShares += newDebtShares;

        usdcToken.safeTransfer(msg.sender, usdcAmount);
        emit Borrowed(msg.sender, usdcAmount);
    }

    function redeemETH(
        uint256 _vethShares
    ) external nonReentrant returns (uint256) {
        if (_vethShares == 0) revert AmountMustBeGreaterThanZero();

        uint256 shareBalance = balanceOf(msg.sender);
        if (_vethShares > shareBalance) {
            revert InsufficientCollateral(shareBalance, _vethShares);
        }
        //user没有debt的情况下直接赎回,不依赖 oracle
        if (debtShares[msg.sender] == 0) {
            uint256 assets = convertToAssets(_vethShares);
            _burn(msg.sender, _vethShares);
            //在WETH中取回ETH
            IWETH(address(asset())).withdraw(assets);
            //转给用户
            (bool success, ) = msg.sender.call{value: assets}("");
            if (!success) revert ETHTransferFailed();
            emit Redeem(msg.sender, _vethShares, assets);
            return assets;
        }

        //风控检查
        _accrueInterest();
        //看有多少
        uint256 remainingShares = shareBalance - _vethShares;
        uint256 remainingCollateralInUsdWAD = (convertToAssets(
            remainingShares
        ) * _getEthPriceWad()) / WAD;
        uint256 requiredCollateralInUsdWAD = (debtShares[msg.sender] *
            borrowIndexWad *
            10000) / (maxLtvBps * WAD);

        if (requiredCollateralInUsdWAD > remainingCollateralInUsdWAD) {
            revert InsufficientCollateral(
                remainingCollateralInUsdWAD,
                requiredCollateralInUsdWAD
            );
        }

        uint256 actualAssets = convertToAssets(_vethShares);
        _burn(msg.sender, _vethShares);

        //在WETH中取回ETH
        IWETH(address(asset())).withdraw(actualAssets);
        //转给用户
        (bool success, ) = msg.sender.call{value: actualAssets}("");
        if (!success) revert ETHTransferFailed();
        emit Redeem(msg.sender, _vethShares, actualAssets);
        return actualAssets;
    }
    /** 
    redeem 就是user把质押物取回.
    
    **/

    function repay(uint256 repayAmountUsdc) external nonReentrant {
        if (repayAmountUsdc == 0) revert AmountMustBeGreaterThanZero();

        _accrueInterest();

        uint256 repayAmountWad = repayAmountUsdc * 1e12;
        uint256 userDebtShares = debtShares[msg.sender];
        uint256 currentDebtWad = (debtShares[msg.sender] * borrowIndexWad) /
            WAD;

        if (currentDebtWad == 0) revert NoDebtToRepay();

        uint256 actualRepayWad = repayAmountWad < currentDebtWad
            ? repayAmountWad
            : currentDebtWad;

        uint256 actualRepayUsdc = (actualRepayWad + 1e12 - 1) / 1e12;

        usdcToken.safeTransferFrom(msg.sender, address(this), actualRepayUsdc);

        if (actualRepayWad == currentDebtWad) {
            debtShares[msg.sender] = 0;
            totalDebtShares -= userDebtShares;
        } else {
            uint256 sharesToBurn = (actualRepayWad * WAD) / borrowIndexWad;
            debtShares[msg.sender] -= sharesToBurn;
            totalDebtShares -= sharesToBurn;
        }

        emit Repay(msg.sender, actualRepayUsdc);
    }

    function _handleBadDebtPosition(address _user) internal {
        uint256 userDebtShares = debtShares[_user];
        uint256 currentDebtWad = (userDebtShares * borrowIndexWad) / WAD;
        uint256 collateralUsdWad = _userCollateralUsdWad(_user);

        if (currentDebtWad <= collateralUsdWad) {
            revert NotBadDebtPosition();
        }

        uint256 userShareBalance = balanceOf(_user);
        uint256 badDebtWad = currentDebtWad - collateralUsdWad;
        //更新状态
        _burn(_user, userShareBalance); // 没收抵押物
        debtShares[_user] = 0; // 债务清0
        totalDebtShares -= userDebtShares; // 减总债务
        totalBadDebtWad += badDebtWad; // 坏账增加
        badDebtWadOf[_user] += badDebtWad; // 个人坏账增加

        emit BadDebtRecorded(
            _user,
            currentDebtWad,
            collateralUsdWad,
            badDebtWad
        );
    }

    // 对比debt和collateral 来决定因子.
    function _getCloseFactorBps(address _user) public view returns (uint256) {
        uint256 userDebtShares = debtShares[_user];
        uint256 currentDebtWad = (userDebtShares * borrowIndexWad) / WAD; //debt USDC
        uint256 collateralUsdWad = _userCollateralUsdWad(_user); // asset USDC

        uint256 boundaryLine = (collateralUsdWad * CRITICAL_LTV_BPS) / 10000;

        if (currentDebtWad <= boundaryLine) {
            return 5000;
        }

        return 10000;
    }

    function _executeLiquidation(
        address user,
        uint256 collateralSharesToBurn,
        uint256 repayDebtUsdc,
        uint256 collateralToSeize,
        uint256 debtSharesToBurn
    ) internal {
        _burn(user, collateralSharesToBurn);
        usdcToken.safeTransferFrom(msg.sender, address(this), repayDebtUsdc);

        weth.withdraw(collateralToSeize);
        (bool success, ) = msg.sender.call{value: collateralToSeize}("");
        if (!success) revert ETHTransferFailed();

        debtShares[user] -= debtSharesToBurn;
        totalDebtShares -= debtSharesToBurn;
    }

    function liquidate(address _user) external nonReentrant {
        _accrueInterest();

        if (debtShares[_user] == 0) revert NoDebtToLiquidate();

        uint256 userShareBalance = balanceOf(_user);
        uint256 currentDebtWad = (debtShares[_user] * borrowIndexWad) / WAD;
        uint256 collateralUsdWad = _userCollateralUsdWad(_user);
        uint256 liquidationThresholdWad = (collateralUsdWad * liqThresholdBps) /
            10000;

        if (currentDebtWad <= liquidationThresholdWad) {
            revert UserIsSafe(currentDebtWad, liquidationThresholdWad);
        }

        if (currentDebtWad > collateralUsdWad) {
            _handleBadDebtPosition(_user);
            return;
        }

        uint256 targetRepayDebtWad = (currentDebtWad *
            _getCloseFactorBps(_user)) / 10000; //根据因子这次清掉多少债
        uint256 maxRepayWithBonusWad = (collateralUsdWad * WAD) /
            (WAD + LIQUIDATION_BONUS); // 最高能够清多少,加上bonus不能超asset;
        uint256 repayDebtWad = _min(targetRepayDebtWad, maxRepayWithBonusWad);

        uint256 debtSharesToBurn = (repayDebtWad * WAD) / borrowIndexWad; //对应扣多少债务份额

        uint256 baseCollateral = (repayDebtWad * WAD) / _getEthPriceWad();
        uint256 collateralToSeize = ((baseCollateral *
            (WAD + LIQUIDATION_BONUS)) / WAD); //清算人拿走多少 ETH/WETH

        uint256 collateralSharesToBurn = convertToShares(collateralToSeize);

        uint256 repayDebtUsdc = (repayDebtWad + 1e12 - 1) / 1e12;

        if (collateralSharesToBurn > userShareBalance) {
            revert InsufficientCollateralForBonus();
        }

        _executeLiquidation(
            _user,
            collateralSharesToBurn,
            repayDebtUsdc,
            collateralToSeize,
            debtSharesToBurn
        );
        // _burn(_user, collateralSharesToBurn);
        // usdcToken.safeTransferFrom(msg.sender, address(this), repayDebtUsdc);

        // weth.withdraw(collateralToSeize);
        // (bool success, ) = msg.sender.call{value: collateralToSeize}("");
        // if (!success) revert ETHTransferFailed();

        // debtShares[_user] -= debtSharesToBurn;
        // totalDebtShares -= debtSharesToBurn;

        emit Liquidated(_user, msg.sender, collateralToSeize, repayDebtUsdc);
    }
}
