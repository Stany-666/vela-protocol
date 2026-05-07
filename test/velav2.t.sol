// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "../src/vela.sol";
import "./mocks/MockUSDC.sol";
import "./mocks/MockWETH.sol";
import "./mocks/MockAggregatorV3.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";

contract version2Test is Test {
    Vela vela;
    MockUSDC usdc;
    MockWETH weth;
    MockAggregatorV3 feed;

    address alice = makeAddr("alice");
    address bob = makeAddr("bob"); // liquidator

    function setUp() public {
        usdc = new MockUSDC();
        weth = new MockWETH();

        // 价格：ETH/USD = 2000（注意：你合约把 answer 当成“已经是 WAD”来用）
        // 所以我们直接喂 2000e18
        feed = new MockAggregatorV3(int256(2000e8));

        vela = new Vela(
            IWETH(address(weth)),
            IERC20(address(usdc)),
            address(feed)
        );

        // 给合约准备放贷资金（否则 borrow 会因为合约没 USDC revert）
        usdc.mint(address(vela), 1_000_000e6); // 100万 USDC

        // 给 alice / bob 一些 ETH
        vm.deal(alice, 100 ether);
        vm.deal(bob, 100 ether);

        // 给 bob 一些 USDC 用于清算时 transferFrom
        usdc.mint(bob, 1_000_000e6);
        vm.prank(bob);
        usdc.approve(address(vela), type(uint256).max);
    }

    function test_depositETH_HappyPath() external {
        vm.startPrank(alice);
        uint256 shares = vela.depositETH{value: 10 ether}();
        assertEq(shares, 10 ether);
        assertEq(vela.balanceOf(alice), 10 ether);
        assertEq(vela.convertToAssets(shares), 10 ether);
        vm.stopPrank();
    }

    function test_DepositETH_Revert_WhenAmountIsZero() external {
        vm.prank(alice);
        vm.expectRevert(Vela.AmountMustBeGreaterThanZero.selector);
        vela.depositETH{value: 0 ether}();
    }

    function test_DepositETH_MultipleDeposits() external {
        vm.startPrank(alice);

        uint256 shares1 = vela.depositETH{value: 10 ether}();
        assertEq(shares1, 10 ether);
        assertEq(vela.balanceOf(alice), 10 ether);
        assertEq(vela.convertToAssets(vela.balanceOf(alice)), 10 ether);

        uint256 shares2 = vela.depositETH{value: 20 ether}();
        assertEq(shares2, 20 ether);
        assertEq(vela.balanceOf(alice), 30 ether);
        assertEq(vela.convertToAssets(vela.balanceOf(alice)), 30 ether);
        assertEq(weth.balanceOf(address(vela)), 30 ether);

        vm.stopPrank();
    }

    function test_Borrow_HappyPath() external {
        vm.startPrank(alice);

        vela.depositETH{value: 10 ether}();
        vela.borrow(10_000e6);

        assertEq(usdc.balanceOf(alice), 10_000e6);
        assertGt(vela.debtShares(alice), 0);
        assertGt(vela.totalDebtShares(), 0);
        assertEq(vela.debtShares(alice), 10_000e18);
        assertEq(vela.totalDebtShares(), 10_000e18);

        vm.stopPrank();
    }

    function test_Borrow_Revert_WhenAmountIsZero() external {
        vm.startPrank(alice);

        vela.depositETH{value: 10 ether}();

        vm.expectRevert(Vela.AmountMustBeGreaterThanZero.selector);
        vela.borrow(0);

        vm.stopPrank();
    }

    function test_Borrow_Revert_WhenBeyondMaxLTV() external {
        vm.startPrank(alice);

        vela.depositETH{value: 10 ether}();
        vm.expectRevert(Vela.Beyondthesafetyline.selector);
        vela.borrow(15_000e6 + 1);

        vm.stopPrank();
    }

    function test_Borrow_Boundary_MaxBorrow_Success() external {
        vm.startPrank(alice);

        vela.depositETH{value: 10 ether}();
        vela.borrow(15_000e6);

        assertEq(usdc.balanceOf(alice), 15_000e6);
        assertGt(vela.debtShares(alice), 0);
        assertGt(vela.totalDebtShares(), 0);
        assertEq(vela.debtShares(alice), 15_000e18);
        assertEq(vela.totalDebtShares(), 15_000e18);

        vm.stopPrank();
    }

    function test_Borrow_Revert_WhenPriceIsStale() external {
        vm.startPrank(alice);

        vela.depositETH{value: 10 ether}();

        vm.warp(5000);
        feed.setStale(block.timestamp - 3601);

        vm.expectRevert(Vela.StalePrice.selector);
        vela.borrow(1e6);

        vm.stopPrank();
    }

    function test_Borrow_Revert_WhenPriceIsInvalid() external {
        vm.startPrank(alice);

        vela.depositETH{value: 10 ether}();

        feed.setAnswer(0);

        vm.expectRevert(Vela.InvalidPrice.selector);
        vela.borrow(1e6);

        vm.stopPrank();
    }

    function test_Borrow_Revert_WhenNotEnoughUsdc() external {
        uint256 poolBalance = usdc.balanceOf(address(vela));
        vm.prank(alice);
        vm.expectRevert(Vela.InsufficientLiquidity.selector);
        vela.borrow(poolBalance + 1);
    }

    // Here we calculate the minimum collateral needed to avoid LTV revert,
    // so this test also verifies decimal handling for USDC / price / WAD.
    function test_GetBorrowRate_AboveKink() external {
        uint256 poolUsdc = usdc.balanceOf(address(vela));

        // 借走池子 91%
        uint256 borrowAmount = (poolUsdc * 9100) / 10000; // USDC 6 decimals

        // price feed 是 8 decimals，转 WAD
        uint256 priceWad = uint256(feed.answer()) * 1e10;

        // borrow USDC 6 decimals -> WAD
        uint256 borrowWad = borrowAmount * 1e12;

        // 需要的抵押 USD 价值 = borrow / maxLTV
        uint256 requiredCollateralUsdWad = (borrowWad * 10000) /
            vela.maxLtvBps();

        // USD 价值转 ETH 数量
        uint256 collateralEth = (requiredCollateralUsdWad * 1e18) / priceWad;
        collateralEth += 1 ether;
        vm.deal(alice, collateralEth);

        vm.startPrank(alice);
        vela.depositETH{value: collateralEth}();
        vela.borrow(borrowAmount);
        vm.stopPrank();

        uint256 rate = vela.getBorrowRate();

        assertGt(rate, vela.SLOPE_1());
        assertLt(rate, vela.SLOPE_1() + vela.SLOPE_2());
    }

    function test_GetBorrowRate_BelowKink() external {
        uint256 poolUsdc = usdc.balanceOf(address(vela));
        uint256 borrowAmount = (poolUsdc * 5000) / 10000; // 50%, below kink

        vm.startPrank(alice);
        vm.deal(alice, 2_000 ether);
        vela.depositETH{value: 2_000 ether}();
        vela.borrow(borrowAmount);
        vm.stopPrank();

        uint256 rate = vela.getBorrowRate();

        assertGt(rate, vela.BASE_RATE());
        assertLt(rate, vela.SLOPE_1());
    }

    //写到 repay 的 test。 4 月 18 凌晨 00：39。

    //4月 21 中午 1 2：20 开始：

    function test_Repay_HappyPath() external {
        vm.startPrank(alice);
        vela.depositETH{value: 10 ether}();
        vela.borrow(10_000e6);
        uint256 beforeRepayShares = vela.debtShares(alice);
        uint256 beforeRepayUsdc = usdc.balanceOf(alice);
        uint256 beforeTotalDebtShares = vela.totalDebtShares();
        usdc.approve(address(vela), type(uint256).max);
        vela.repay(3_000e6);
        assertLt(vela.debtShares(alice), beforeRepayShares);
        assertLt(vela.totalDebtShares(), beforeTotalDebtShares);
        assertLt(usdc.balanceOf(alice), beforeRepayUsdc);
        vm.stopPrank();
    }

    function test_Repay_Revert_WhenAmountIsZero() external {
        vm.startPrank(alice);
        vela.depositETH{value: 10 ether}();
        vela.borrow(10_000e6);

        vm.expectRevert(Vela.AmountMustBeGreaterThanZero.selector);
        vela.repay(0);

        vm.stopPrank();
    }

    function test_Repay_AllDebt_Success() external {
        vm.startPrank(alice);
        vela.depositETH{value: 10 ether}();
        vela.borrow(10_000e6);

        usdc.approve(address(vela), type(uint256).max);
        vela.repay(10_000e6);
        assertEq(vela.debtShares(alice), 0);
        assertEq(vela.totalDebtShares(), 0);
        assertEq(usdc.balanceOf(alice), 0);
        vm.stopPrank();
    }

    //test_Repay_CapsToCurrentDebt_WhenAmountExceedsDebt
    function test_Repay_CapsToCurrentDebt_WhenAmountExceedsDebt() external {
        vm.startPrank(alice);
        vela.depositETH{value: 10 ether}();
        vela.borrow(10_000e6);
        usdc.approve(address(vela), type(uint256).max);
        vela.repay(10_000e6 + 3);
        assertEq(vela.debtShares(alice), 0);
        assertEq(vela.totalDebtShares(), 0);
        assertEq(usdc.balanceOf(alice), 0);
        vm.stopPrank();
    }

    function test_Repay_Revert_WhenNoDebt() external {
        vm.startPrank(alice);
        vela.depositETH{value: 10 ether}();
        vm.expectRevert(Vela.NoDebtToRepay.selector);
        vela.repay(1e6);
        vm.stopPrank();
    }

    // test_RedeemETH_AllCollateral_Success_WhenNoDebt

    function test_RedeemETH_HappyPath() external {
        vm.startPrank(alice);

        vela.depositETH{value: 10 ether}();
        vela.redeemETH(6 ether);

        assertEq(vela.balanceOf(alice), 4 ether);
        assertEq(vela.convertToAssets(vela.balanceOf(alice)), 4 ether);
        assertEq(weth.balanceOf(address(vela)), 4 ether);

        vm.stopPrank();
    }

    function test_RedeemETH_Revert_WhenAmountIsZero() external {
        vm.prank(alice);
        vm.expectRevert(Vela.AmountMustBeGreaterThanZero.selector);
        vela.redeemETH(0);
    }

    function test_RedeemETH_Revert_WhenExceedsShareBalance() external {
        vm.startPrank(alice);

        vela.depositETH{value: 10 ether}();
        vm.expectRevert();
        vela.redeemETH(11 ether);

        vm.stopPrank();
    }

    function test_RedeemETH_Revert_WhenHealthFactorWouldBreak() external {
        vm.startPrank(alice);

        vela.depositETH{value: 10 ether}();
        vela.borrow(13000e6);
        vm.expectRevert();
        vela.redeemETH(5 ether);

        vm.stopPrank();
    }

    function test_RedeemETH_AllCollateral_Success_WhenNoDebt() external {
        vm.startPrank(alice);

        vela.depositETH{value: 10 ether}();
        vela.redeemETH(10 ether);

        assertEq(vela.balanceOf(alice), 0);
        assertEq(vela.convertToAssets(vela.balanceOf(alice)), 0 ether);
        assertEq(weth.balanceOf(address(vela)), 0);

        vm.stopPrank();
    }

    function test_RedeemETH_NoDebt_Success_WhenOracleIsStale() external {
        vm.startPrank(alice);

        vela.depositETH{value: 10 ether}();
        // 让 oracle 变 stale
        vm.warp(10_000);
        feed.setStale(block.timestamp - 3601);

        vela.redeemETH(10 ether);

        assertEq(vela.balanceOf(alice), 0);
        assertEq(vela.convertToAssets(vela.balanceOf(alice)), 0 ether);
        assertEq(weth.balanceOf(address(vela)), 0);

        vm.stopPrank();
    }

    function test_RedeemETH_NoDebt_Success_WhenOracleInvalid() external {
        vm.startPrank(alice);

        vela.depositETH{value: 10 ether}();
        // 让 oracle 变 invalid
        feed.setAnswer(0);

        vela.redeemETH(10 ether);

        assertEq(vela.balanceOf(alice), 0);
        assertEq(vela.convertToAssets(vela.balanceOf(alice)), 0 ether);
        assertEq(weth.balanceOf(address(vela)), 0);

        vm.stopPrank();
    }

    // test_Liquidate_Revert_WhenUserHasNoDebt
    // test_Liquidate_Revert_WhenUserIsSafe
    // test_Liquidate_HappyPath_WhenUserBecomesUnsafe
    // test_Liquidate_ReducesDebtShares
    // test_Liquidate_BurnsCollateralShares

    function test_Liquidate_Revert_WhenUserHasNoDebt() external {
        vm.prank(bob);
        vm.expectRevert(Vela.NoDebtToLiquidate.selector);
        vela.liquidate(alice);
    }

    function test_Liquidate_Revert_WhenUserIsSafe() external {
        vm.startPrank(alice);
        vela.depositETH{value: 10 ether}();
        vela.borrow(5000e6);
        vm.stopPrank();
        vm.prank(bob);
        vm.expectRevert();
        vela.liquidate(alice);
    }

    // function test_Liquidate_Revert_WhenBadDebtPosition() external {
    //     vm.startPrank(alice);
    //     vela.depositETH{value: 10 ether}();
    //     vela.borrow(10000e6);
    //     vm.stopPrank();

    //     feed.setAnswer(500e8);

    //     vm.prank(bob);
    //     vm.expectRevert(Vela.BadDebtPosition.selector);
    //     vela.liquidate(alice);
    // }

    function test_Liquidate_HappyPath_WhenUserBecomesUnsafe() external {
        vm.startPrank(alice);
        vela.depositETH{value: 10 ether}();
        vela.borrow(10000e6);
        vm.stopPrank();

        uint256 beforeAliceDebtShares = vela.debtShares(alice);
        uint256 beforeAliceShares = vela.balanceOf(alice);
        uint256 beforeTotalDebtShares = vela.totalDebtShares();
        uint256 beforeBobEth = bob.balance;

        feed.setAnswer(int256(1100e8));

        vm.startPrank(bob);
        usdc.approve(address(vela), type(uint256).max);
        vela.liquidate(alice);
        vm.stopPrank();

        //我要证明：价格下跌后，alice 可以被 bob 清算，而且 alice 债务和抵押都会下降
        assertLt(vela.debtShares(alice), beforeAliceDebtShares);
        assertLt(vela.balanceOf(alice), beforeAliceShares);
        assertLt(vela.totalDebtShares(), beforeTotalDebtShares);
        assertGt(bob.balance, beforeBobEth);
    }

    function test_Liquidate_BadDebt_HandlesPosition() external {
        vm.startPrank(alice);
        vela.depositETH{value: 10 ether}();
        vela.borrow(10000e6);
        vm.stopPrank();

        feed.setAnswer(500e8);

        vela.liquidate(alice);

        assertEq(vela.debtShares(alice), 0); // 债务清0
        assertEq(vela.balanceOf(alice), 0); // 资产清0
        assertGt(vela.totalBadDebtWad(), 0); // 总坏账增加;
        assertGt(vela.badDebtWadOf(alice), 0); // 个人坏账增加;
        assertEq(vela.totalDebtShares(), 0); //协议借款减少;
    }

    function testFuzz_Borrow_NeverExceedsMaxLTV(
        uint256 depositAmount,
        uint256 borrowAmount
    ) external {
        depositAmount = bound(depositAmount, 1 ether, 100 ether);
        uint256 priceWad = uint256(feed.answer()) * 1e10;
        uint256 collateralUsdWad = (depositAmount * priceWad) / 1e18;
        uint256 maxBorrowWad = (collateralUsdWad * vela.maxLtvBps()) / 10000;
        uint256 maxBorrowUsdc = maxBorrowWad / 1e12;
        borrowAmount = bound(borrowAmount, 1e6, maxBorrowUsdc);

        vm.startPrank(alice);
        vela.depositETH{value: depositAmount}();
        vela.borrow(borrowAmount);
        vm.stopPrank();
        uint256 actualDebtWad = (vela.debtShares(alice) *
            vela.borrowIndexWad()) / 1e18;

        assertLe(actualDebtWad, maxBorrowWad);
    }

    function testFuzz_Borrow_Revert_WhenExceedsMaxLTV(
        uint256 depositAmount,
        uint256 borrowAmount
    ) external {
        depositAmount = bound(depositAmount, 1 ether, 100 ether);
        uint256 priceWad = uint256(feed.answer()) * 1e10;
        uint256 collateralUsdWad = (depositAmount * priceWad) / 1e18;
        uint256 maxBorrowWad = (collateralUsdWad * vela.maxLtvBps()) / 10000;
        uint256 maxBorrowUsdc = maxBorrowWad / 1e12;
        borrowAmount = bound(borrowAmount, maxBorrowUsdc + 1, 1_000_000e6);

        vm.startPrank(alice);
        vela.depositETH{value: depositAmount}();
        vm.expectRevert(Vela.Beyondthesafetyline.selector);
        vela.borrow(borrowAmount);
        vm.stopPrank();
    }

    function test_GetCloseFactorBps_Returns50Percent_WhenAboveCritical()
        external
    {
        vm.startPrank(alice);
        vela.depositETH{value: 10 ether}();
        // 10eth = 20000usdc Ltv:15000
        vela.borrow(10000e6);
        vm.stopPrank();

        assertEq(vela._getCloseFactorBps(alice), 5000);
    }

    function test_GetCloseFactorBps_Returns100Percent_WhenAboveCritical()
        external
    {
        vm.startPrank(alice);
        vela.depositETH{value: 10 ether}();
        // 10eth = 20000usdc Ltv:15000
        vela.borrow(9600e6);
        vm.stopPrank();

        feed.setAnswer(int256(1000e8));

        assertEq(vela._getCloseFactorBps(alice), 10000);
    }

    function test_GetCloseFactorBps_Returns50Percent_WhenExactlyCritical()
        external
    {
        vm.startPrank(alice);
        vela.depositETH{value: 10 ether}();
        vela.borrow(10000e6);
        vm.stopPrank();
        // 让 collateral value = debt / 95%
        // 10,000 / 0.95 = 10,526.315789 USD
        // 10 ETH price = 1,052.6315789
        feed.setAnswer(105263157895); // 1052.63157895e8

        assertEq(vela._getCloseFactorBps(alice), 5000);
    }

    function test_Liquidate_CapsRepay_WhenBonusWouldExceedCollateral()
        external
    {
        vm.startPrank(alice);
        vela.depositETH{value: 10 ether}();
        vela.borrow(10_000e6);
        vm.stopPrank();
        //现在的状态是 资产=10*2000=20000
        feed.setAnswer(1000e8);
        //价格下跌, 资产=10*10000=10000
        //判断:repayDebtWad=maxRepayWithBonusWad;
        uint256 preDebtShares = vela.debtShares(alice);
        uint256 preCollateral = vela.balanceOf(alice);
        uint256 preTotalDebtShares = vela.totalDebtShares();
        vm.prank(bob);
        vela.liquidate(alice);

        assertGt(vela.debtShares(alice), 0);
        assertLt(vela.debtShares(alice), preDebtShares);
        assertLt(vela.balanceOf(alice), preCollateral);
        assertLt(vela.totalDebtShares(), preTotalDebtShares);
    }
}
