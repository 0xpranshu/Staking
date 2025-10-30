// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "forge-std/Test.sol";
import "../src/Staking.sol";
import "../src/TestToken.sol";

contract StakingTest is Test {
    Staking public staking;
    TestToken public testToken;
    
    address public owner;
    address public user1;
    address public user2;
    address public user3;
    
    uint256 constant INITIAL_SUPPLY = 1_000_000 ether;
    uint256 constant STAKE_AMOUNT = 1000 ether;
    uint256 constant DAY_IN_SECONDS = 24 hours;
    
    event Staked(address indexed user, uint256 amount, address indexed referrer, uint256 timestamp);
    event RewardClaimed(address indexed user, uint256 amount, uint256 timestamp);
    event Unstaked(address indexed user, uint256 stakedAmount, uint256 rewardAmount, uint256 timestamp);
    event ReferralRewardPaid(address indexed referrer, address indexed referee, uint256 amount, uint256 timestamp);
    
    function setUp() public {
        owner = address(this);
        user1 = makeAddr("user1");
        user2 = makeAddr("user2");
        user3 = makeAddr("user3");
        
        testToken = new TestToken(INITIAL_SUPPLY);
        staking = new Staking(address(testToken));
        
        testToken.transfer(user1, 10_000 ether);
        testToken.transfer(user2, 10_000 ether);
        testToken.transfer(user3, 10_000 ether);
        
        uint256 rewardAmount = 100_000 ether;
        testToken.approve(address(staking), rewardAmount);
        staking.depositRewards(rewardAmount);
    }
    
    // ========== DEPLOYMENT TESTS ==========
    
    function test_DeploymentSetup() public {
        assertEq(address(staking.STAKING_TOKEN()), address(testToken));
        assertEq(staking.DAILY_ROI_RATE(), 100);
        assertEq(staking.REFERRAL_RATE(), 50);
        assertEq(staking.CLAIM_INTERVAL(), DAY_IN_SECONDS);
    }
    
    function test_InitialTotalStaked() public {
        (uint256 totalStaked,,) = staking.getContractStats();
        assertEq(totalStaked, 0);
    }
    
    // ========== STAKING TESTS ==========
    
    function test_UserCanStake() public {
        vm.startPrank(user1);
        testToken.approve(address(staking), STAKE_AMOUNT);
        
        vm.expectEmit(true, true, false, true);
        emit Staked(user1, STAKE_AMOUNT, address(0), block.timestamp);
        
        staking.stake(STAKE_AMOUNT, address(0));
        vm.stopPrank();
        
        (uint256 stakedAmount,,,,) = staking.getUserStakeInfo(user1);
        assertEq(stakedAmount, STAKE_AMOUNT);
    }
    
    function test_RevertWhen_StakingZeroAmount() public {
        vm.prank(user1);
        vm.expectRevert(Staking.ZeroAmount.selector);
        staking.stake(0, address(0));
    }
    
    function test_RevertWhen_SelfReferral() public {
        vm.startPrank(user1);
        testToken.approve(address(staking), STAKE_AMOUNT);
        
        vm.expectRevert(Staking.SelfReferral.selector);
        staking.stake(STAKE_AMOUNT, user1);
        vm.stopPrank();
    }
    
    function test_UpdateTotalStakedCorrectly() public {
        vm.startPrank(user1);
        testToken.approve(address(staking), STAKE_AMOUNT);
        staking.stake(STAKE_AMOUNT, address(0));
        vm.stopPrank();
        
        (uint256 totalStaked,,) = staking.getContractStats();
        assertEq(totalStaked, STAKE_AMOUNT);
    }
    
    function test_AllowMultipleStakesFromSameUser() public {
        vm.startPrank(user1);
        testToken.approve(address(staking), STAKE_AMOUNT * 2);
        
        staking.stake(STAKE_AMOUNT, address(0));
        staking.stake(STAKE_AMOUNT, address(0));
        vm.stopPrank();
        
        (uint256 stakedAmount,,,,) = staking.getUserStakeInfo(user1);
        assertEq(stakedAmount, STAKE_AMOUNT * 2);
    }
    
    // ========== REFERRAL SYSTEM TESTS ==========
    
    function test_SetReferrerOnFirstStake() public {
        vm.startPrank(user1);
        testToken.approve(address(staking), STAKE_AMOUNT);
        staking.stake(STAKE_AMOUNT, address(0));
        vm.stopPrank();
        
        vm.startPrank(user2);
        testToken.approve(address(staking), STAKE_AMOUNT);
        staking.stake(STAKE_AMOUNT, user1);
        vm.stopPrank();
        
        (,,,address referrer,) = staking.getUserStakeInfo(user2);
        assertEq(referrer, user1);
    }
    
    function test_PayReferralRewardImmediately() public {
        vm.startPrank(user1);
        testToken.approve(address(staking), STAKE_AMOUNT);
        staking.stake(STAKE_AMOUNT, address(0));
        vm.stopPrank();
        
        uint256 balanceBefore = testToken.balanceOf(user1);
        
        vm.startPrank(user2);
        testToken.approve(address(staking), STAKE_AMOUNT);
        staking.stake(STAKE_AMOUNT, user1);
        vm.stopPrank();
        
        uint256 balanceAfter = testToken.balanceOf(user1);
        uint256 expectedReward = (STAKE_AMOUNT * 50) / 10000;
        
        assertEq(balanceAfter - balanceBefore, expectedReward);
    }
    
    function test_EmitReferralRewardPaidEvent() public {
        vm.startPrank(user1);
        testToken.approve(address(staking), STAKE_AMOUNT);
        staking.stake(STAKE_AMOUNT, address(0));
        vm.stopPrank();
        
        uint256 expectedReward = (STAKE_AMOUNT * 50) / 10000;
        
        vm.startPrank(user2);
        testToken.approve(address(staking), STAKE_AMOUNT);
        
        vm.expectEmit(true, true, false, true);
        emit ReferralRewardPaid(user1, user2, expectedReward, block.timestamp);
        
        staking.stake(STAKE_AMOUNT, user1);
        vm.stopPrank();
    }
    
    function test_TrackReferralCountAndEarnings() public {
        vm.startPrank(user1);
        testToken.approve(address(staking), STAKE_AMOUNT);
        staking.stake(STAKE_AMOUNT, address(0));
        vm.stopPrank();
        
        vm.startPrank(user2);
        testToken.approve(address(staking), STAKE_AMOUNT);
        staking.stake(STAKE_AMOUNT, user1);
        vm.stopPrank();
        
        vm.startPrank(user3);
        testToken.approve(address(staking), STAKE_AMOUNT);
        staking.stake(STAKE_AMOUNT, user1);
        vm.stopPrank();
        
        (uint256 referralCount, uint256 totalEarnings) = staking.getReferralInfo(user1);
        assertEq(referralCount, 2);
        
        uint256 expectedTotal = (STAKE_AMOUNT * 50 * 2) / 10000;
        assertEq(totalEarnings, expectedTotal);
    }
    
    function test_RevertWhen_ReferrerHasNotStaked() public {
        vm.startPrank(user2);
        testToken.approve(address(staking), STAKE_AMOUNT);
        
        vm.expectRevert(Staking.InvalidReferrer.selector);
        staking.stake(STAKE_AMOUNT, user1);
        vm.stopPrank();
    }
    
    // ========== REWARD CLAIM TESTS ==========
    
    function test_CalculateCorrectPendingRewardsAfter24Hours() public {
        vm.startPrank(user1);
        testToken.approve(address(staking), STAKE_AMOUNT);
        staking.stake(STAKE_AMOUNT, address(0));
        vm.stopPrank();
        
        vm.warp(block.timestamp + DAY_IN_SECONDS);
        
        uint256 pending = staking.pendingRewards(user1);
        uint256 expectedReward = (STAKE_AMOUNT * 100) / 10000;
        
        assertEq(pending, expectedReward);
    }
    
    function test_AllowClaimAfter24Hours() public {
        vm.startPrank(user1);
        testToken.approve(address(staking), STAKE_AMOUNT);
        staking.stake(STAKE_AMOUNT, address(0));
        vm.stopPrank();
        
        vm.warp(block.timestamp + DAY_IN_SECONDS);
        
        uint256 balanceBefore = testToken.balanceOf(user1);
        
        vm.prank(user1);
        staking.claimRewards();
        
        uint256 balanceAfter = testToken.balanceOf(user1);
        uint256 expectedReward = (STAKE_AMOUNT * 100) / 10000;
        
        assertEq(balanceAfter - balanceBefore, expectedReward);
    }
    
    function test_RevertWhen_ClaimBefore24Hours() public {
        vm.startPrank(user1);
        testToken.approve(address(staking), STAKE_AMOUNT);
        staking.stake(STAKE_AMOUNT, address(0));
        vm.stopPrank();
        
        vm.warp(block.timestamp + DAY_IN_SECONDS - 1);
        
        vm.prank(user1);
        vm.expectRevert(Staking.ClaimTooEarly.selector);
        staking.claimRewards();
    }
    
    function test_ResetClaimTimerAfterClaiming() public {
        vm.startPrank(user1);
        testToken.approve(address(staking), STAKE_AMOUNT);
        staking.stake(STAKE_AMOUNT, address(0));
        vm.stopPrank();
        
        vm.warp(block.timestamp + DAY_IN_SECONDS);
        
        vm.prank(user1);
        staking.claimRewards();
        
        vm.prank(user1);
        vm.expectRevert(Staking.ClaimTooEarly.selector);
        staking.claimRewards();
    }
    
    function test_AllowMultipleClaimsOverTime() public {
        vm.startPrank(user1);
        testToken.approve(address(staking), STAKE_AMOUNT);
        staking.stake(STAKE_AMOUNT, address(0));
        vm.stopPrank();
        
        vm.warp(block.timestamp + DAY_IN_SECONDS);
        vm.prank(user1);
        staking.claimRewards();
        
        vm.warp(block.timestamp + DAY_IN_SECONDS);
        vm.prank(user1);
        staking.claimRewards();
        
        (,,uint256 totalClaimed,,) = staking.getUserStakeInfo(user1);
        uint256 expectedTotal = (STAKE_AMOUNT * 100 * 2) / 10000;
        
        assertEq(totalClaimed, expectedTotal);
    }
    
    function test_EmitRewardClaimedEvent() public {
        vm.startPrank(user1);
        testToken.approve(address(staking), STAKE_AMOUNT);
        staking.stake(STAKE_AMOUNT, address(0));
        vm.stopPrank();
        
        vm.warp(block.timestamp + DAY_IN_SECONDS);
        
        uint256 expectedReward = (STAKE_AMOUNT * 100) / 10000;
        
        vm.expectEmit(true, false, false, true);
        emit RewardClaimed(user1, expectedReward, block.timestamp);
        
        vm.prank(user1);
        staking.claimRewards();
    }
    
    // ========== UNSTAKING TESTS ==========
    
    function test_AllowUnstakingWithPendingRewards() public {
        vm.startPrank(user1);
        testToken.approve(address(staking), STAKE_AMOUNT);
        staking.stake(STAKE_AMOUNT, address(0));
        vm.stopPrank();
        
        vm.warp(block.timestamp + DAY_IN_SECONDS);
        
        uint256 balanceBefore = testToken.balanceOf(user1);
        
        vm.prank(user1);
        staking.unstake();
        
        uint256 balanceAfter = testToken.balanceOf(user1);
        uint256 expectedReward = (STAKE_AMOUNT * 100) / 10000;
        uint256 expectedTotal = STAKE_AMOUNT + expectedReward;
        
        assertEq(balanceAfter - balanceBefore, expectedTotal);
    }
    
    function test_ClearUserStakeDataAfterUnstaking() public {
        vm.startPrank(user1);
        testToken.approve(address(staking), STAKE_AMOUNT);
        staking.stake(STAKE_AMOUNT, address(0));
        vm.stopPrank();
        
        vm.prank(user1);
        staking.unstake();
        
        (uint256 stakedAmount,,,,) = staking.getUserStakeInfo(user1);
        assertEq(stakedAmount, 0);
    }
    
    function test_UpdateTotalStakedAfterUnstaking() public {
        vm.startPrank(user1);
        testToken.approve(address(staking), STAKE_AMOUNT);
        staking.stake(STAKE_AMOUNT, address(0));
        vm.stopPrank();
        
        vm.prank(user1);
        staking.unstake();
        
        (uint256 totalStaked,,) = staking.getContractStats();
        assertEq(totalStaked, 0);
    }
    
    function test_EmitUnstakedEvent() public {
        vm.startPrank(user1);
        testToken.approve(address(staking), STAKE_AMOUNT);
        staking.stake(STAKE_AMOUNT, address(0));
        vm.stopPrank();
        
        vm.warp(block.timestamp + DAY_IN_SECONDS);
        
        uint256 expectedReward = (STAKE_AMOUNT * 100) / 10000;
        
        vm.expectEmit(true, false, false, true);
        emit Unstaked(user1, STAKE_AMOUNT, expectedReward, block.timestamp);
        
        vm.prank(user1);
        staking.unstake();
    }
    
    function test_RevertWhen_UnstakeWithNoStake() public {
        vm.prank(user2);
        vm.expectRevert(Staking.InsufficientStake.selector);
        staking.unstake();
    }
    
    // ========== VIEW FUNCTION TESTS ==========
    
    function test_TimeUntilNextClaim() public {
        vm.startPrank(user1);
        testToken.approve(address(staking), STAKE_AMOUNT);
        staking.stake(STAKE_AMOUNT, address(0));
        vm.stopPrank();
        
        uint256 timeRemaining = staking.timeUntilNextClaim(user1);
        assertApproxEqAbs(timeRemaining, DAY_IN_SECONDS, 1);
    }
    
    function test_TimeUntilNextClaimZeroWhenAvailable() public {
        vm.startPrank(user1);
        testToken.approve(address(staking), STAKE_AMOUNT);
        staking.stake(STAKE_AMOUNT, address(0));
        vm.stopPrank();
        
        vm.warp(block.timestamp + DAY_IN_SECONDS);
        
        uint256 timeRemaining = staking.timeUntilNextClaim(user1);
        assertEq(timeRemaining, 0);
    }
    
    function test_GetContractStats() public {
        vm.startPrank(user1);
        testToken.approve(address(staking), STAKE_AMOUNT);
        staking.stake(STAKE_AMOUNT, address(0));
        vm.stopPrank();
        
        (uint256 totalStaked, uint256 totalRewardsDistributed,) = staking.getContractStats();
        assertEq(totalStaked, STAKE_AMOUNT);
        assertEq(totalRewardsDistributed, 0);
    }
    
    // ========== ADMIN FUNCTION TESTS ==========
    
    function test_OwnerCanPause() public {
        staking.pause();
        
        vm.startPrank(user1);
        testToken.approve(address(staking), STAKE_AMOUNT);
        
        vm.expectRevert("EnforcedPause()");
        staking.stake(STAKE_AMOUNT, address(0));
        vm.stopPrank();
    }
    
    function test_OwnerCanUnpause() public {
        staking.pause();
        staking.unpause();
        
        vm.startPrank(user1);
        testToken.approve(address(staking), STAKE_AMOUNT);
        staking.stake(STAKE_AMOUNT, address(0));
        vm.stopPrank();
        
        (uint256 stakedAmount,,,,) = staking.getUserStakeInfo(user1);
        assertEq(stakedAmount, STAKE_AMOUNT);
    }
    
    function test_RevertWhen_NonOwnerPauses() public {
        vm.prank(user1);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, address(user1)));
        staking.pause();
    }
    
    // ========== INTEGRATION TEST ==========
    
    function test_FullFlowDepositClaimUnstake() public {
        uint256 initialBalance = testToken.balanceOf(user1);
        
        vm.startPrank(user1);
        testToken.approve(address(staking), STAKE_AMOUNT);
        staking.stake(STAKE_AMOUNT, address(0));
        vm.stopPrank();
        
        vm.warp(block.timestamp + DAY_IN_SECONDS);
        vm.prank(user1);
        staking.claimRewards();
        
        vm.warp(block.timestamp + DAY_IN_SECONDS);
        
        vm.prank(user1);
        staking.unstake();
        
        uint256 finalBalance = testToken.balanceOf(user1);
        
        uint256 expectedGain = (STAKE_AMOUNT * 200) / 10000;
        assertEq(finalBalance - initialBalance, expectedGain);
    }
    
    // ========== FUZZ TESTS ==========
    
    function testFuzz_StakeAmount(uint256 amount) public {
        amount = bound(amount, 1 ether, 10_000 ether);
        
        testToken.transfer(user1, amount);
        
        vm.startPrank(user1);
        testToken.approve(address(staking), amount);
        staking.stake(amount, address(0));
        vm.stopPrank();
        
        (uint256 stakedAmount,,,,) = staking.getUserStakeInfo(user1);
        assertEq(stakedAmount, amount);
    }
    
    function testFuzz_RewardCalculation(uint256 timeElapsed) public {
        timeElapsed = bound(timeElapsed, 0, 365 days);
        
        vm.startPrank(user1);
        testToken.approve(address(staking), STAKE_AMOUNT);
        staking.stake(STAKE_AMOUNT, address(0));
        vm.stopPrank();
        
        vm.warp(block.timestamp + timeElapsed);
        
        uint256 pending = staking.pendingRewards(user1);
        uint256 dailyReward = (STAKE_AMOUNT * 100) / 10000;
        uint256 expectedReward = (dailyReward * timeElapsed) / DAY_IN_SECONDS;
        
        assertEq(pending, expectedReward);
    }

    function test_NoRewardOnRestakeBefore24Hours_AndNoTimerReset() public {
        // Initial stake
        vm.startPrank(user1);
        testToken.approve(address(staking), STAKE_AMOUNT * 2);
        staking.stake(STAKE_AMOUNT, address(0));
        vm.stopPrank();

        // Snapshot lastClaimTime right after first stake
        (, uint256 lastClaimTimeBefore,, ,) = staking.getUserStakeInfo(user1);

        // Advance some time less than 24h
        vm.warp(block.timestamp + (DAY_IN_SECONDS / 2));

        // Restake before 24h should NOT pay rewards and should NOT reset lastClaimTime
        uint256 balanceBefore = testToken.balanceOf(user1);
        vm.startPrank(user1);
        staking.stake(STAKE_AMOUNT, address(0));
        vm.stopPrank();
        uint256 balanceAfter = testToken.balanceOf(user1);

        // No reward transferred on restake before 24h
        assertEq(balanceBefore - balanceAfter, STAKE_AMOUNT);

        // lastClaimTime unchanged
        (, uint256 lastClaimTimeAfter,, ,) = staking.getUserStakeInfo(user1);
        assertEq(lastClaimTimeAfter, lastClaimTimeBefore);

        // Total staked increased by second stake
        (uint256 stakedAmount,, , ,) = staking.getUserStakeInfo(user1);
        assertEq(stakedAmount, STAKE_AMOUNT * 2);
    }

    function test_UnstakeBefore24Hours_PaysPrincipalOnly() public {
        // Stake
        vm.startPrank(user1);
        testToken.approve(address(staking), STAKE_AMOUNT);
        staking.stake(STAKE_AMOUNT, address(0));
        vm.stopPrank();

        // Warp < 24h
        vm.warp(block.timestamp + (DAY_IN_SECONDS - 1));

        // Unstake should pay only principal
        uint256 balanceBefore = testToken.balanceOf(user1);
        vm.prank(user1);
        staking.unstake();
        uint256 balanceAfter = testToken.balanceOf(user1);

        assertEq(balanceAfter - balanceBefore, STAKE_AMOUNT);

        // No remaining stake
        (uint256 stakedAmount,, , ,) = staking.getUserStakeInfo(user1);
        assertEq(stakedAmount, 0);
    }

    function test_RevertWhen_TryingToSetReferrerAfterFirstStake() public {
        // User stakes without a referrer
        vm.startPrank(user1);
        testToken.approve(address(staking), STAKE_AMOUNT);
        staking.stake(STAKE_AMOUNT, address(0));
        vm.stopPrank();

        // On second stake, attempting to set a referrer should revert with ReferrerLocked
        vm.startPrank(user1);
        testToken.approve(address(staking), STAKE_AMOUNT);
        vm.expectRevert(Staking.ReferrerLocked.selector);
        staking.stake(STAKE_AMOUNT, user2);
        vm.stopPrank();
    }
}
