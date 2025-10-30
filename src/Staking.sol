// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "@openzeppelin/contracts/utils/Pausable.sol";
import "@openzeppelin/contracts/access/Ownable.sol";

/// @notice Users stake a pre-selected BEP-20 token to earn a fixed 1% daily ROI.
/// @dev Referral rewards (0.5% of deposit) are paid immediately from the contract balance.
///      ROI rewards can be claimed at most once per 24 hours and are also paid from the contract balance.
///      The owner must provision sufficient rewards via {depositRewards} for the system to operate smoothly.
contract Staking is ReentrancyGuard, Pausable, Ownable {
    using SafeERC20 for IERC20;

    /// @notice The token accepted for staking and used for all payouts.
    IERC20 public immutable STAKING_TOKEN;
    
    /// @notice Daily ROI in basis points (100 = 1%).
    uint256 public constant DAILY_ROI_RATE = 100;
    /// @notice Basis points denominator (10000 = 100%).
    uint256 public constant BASIS_POINTS = 10000;
    /// @notice Referral reward in basis points (50 = 0.5%).
    uint256 public constant REFERRAL_RATE = 50;
    /// @notice Minimum time between successive ROI claims.
    uint256 public constant CLAIM_INTERVAL = 24 hours;
    
    /// @notice Aggregate amount of tokens currently staked by all users.
    uint256 public totalStaked;
    /// @notice Cumulative rewards distributed (ROI + referrals).
    uint256 public totalRewardsDistributed;
    
    /// @notice Per-user stake state.
    struct StakeInfo {
        uint256 stakedAmount;
        uint256 lastClaimTime;
        uint256 totalClaimed;
        address referrer;
    }
    
    /// @dev Mapping from user address to their stake info.
    mapping(address => StakeInfo) public stakes;
    /// @dev Cumulative referral earnings by referrer.
    mapping(address => uint256) public referralEarnings;
    /// @dev List of referees per referrer.
    mapping(address => address[]) public referrals;
    
    /// @notice Emitted when a user stakes tokens.
    event Staked(address indexed user, uint256 amount, address indexed referrer, uint256 timestamp);
    /// @notice Emitted when a user claims ROI rewards.
    event RewardClaimed(address indexed user, uint256 amount, uint256 timestamp);
    /// @notice Emitted when a user unstakes and receives principal and possibly rewards.
    event Unstaked(address indexed user, uint256 stakedAmount, uint256 rewardAmount, uint256 timestamp);
    /// @notice Emitted upon paying a referral reward.
    event ReferralRewardPaid(address indexed referrer, address indexed referee, uint256 amount, uint256 timestamp);
    /// @notice Emitted when the owner withdraws excess funds (beyond backing for principal).
    event EmergencyWithdraw(address indexed user, uint256 amount, uint256 timestamp);
    /// @notice Emitted when the owner deposits reward funding into the contract.
    event RewardsDeposited(address indexed funder, uint256 amount, uint256 timestamp);
    
    /// @dev Reverts when the provided amount is zero.
    error ZeroAmount();
    /// @dev Reverts when the user has no stake but attempts actions requiring one.
    error InsufficientStake();
    /// @dev Reverts when attempting to claim before the claim interval has elapsed.
    error ClaimTooEarly();
    /// @dev Reverts when a user tries to set themselves as their own referrer.
    error SelfReferral();
    /// @dev Reverts when attempting to assign a referrer after the first stake was made.
    error ReferrerLocked();
    /// @dev Reverts when the contract balance cannot cover a payout.
    error InsufficientContractBalance();
    /// @dev Reverts when the provided referrer has no stake.
    error InvalidReferrer();
    /// @dev Reverts when requested emergency withdrawal exceeds available excess.
    error WithdrawExceedsExcess();
    
    /// @param _token The ERC20 token accepted for staking and used for rewards.
    constructor(address _token) Ownable(msg.sender) {
        require(_token != address(0), "Invalid token address");
        STAKING_TOKEN = IERC20(_token);
    }
    
    /// @notice Stake tokens to start accruing rewards.
    /// @dev If this is the user's first stake, their `lastClaimTime` is initialized.
    ///      If the user has an existing stake and 24h have passed, pending rewards are claimed automatically.
    ///      If a valid referrer is provided on the first stake, it is permanently recorded.
    /// @param _amount Amount of tokens to stake.
    /// @param _referrer Address of the referrer to credit for this user (only on first stake).
    function stake(uint256 _amount, address _referrer) external nonReentrant whenNotPaused {
        if (_amount == 0) revert ZeroAmount();
        if (_referrer == msg.sender) revert SelfReferral();
        
        StakeInfo storage userStake = stakes[msg.sender];
        
        if (userStake.stakedAmount == 0 && _referrer != address(0)) {
            if (stakes[_referrer].stakedAmount == 0) revert InvalidReferrer();
            userStake.referrer = _referrer;
            referrals[_referrer].push(msg.sender);
        } else if (userStake.stakedAmount > 0 && _referrer != address(0) && userStake.referrer == address(0)) {
            revert ReferrerLocked();
        }
        
        // Pull tokens first to prevent reentrancy surprises on state changes (transfer uses SafeERC20).
        STAKING_TOKEN.safeTransferFrom(msg.sender, address(this), _amount);
        
        if (userStake.stakedAmount > 0) {
            if (_canClaim(msg.sender)) {
                _claimRewards(msg.sender);
            }
        } else {
            userStake.lastClaimTime = block.timestamp;
        }
        
        userStake.stakedAmount += _amount;
        totalStaked += _amount;
        
        if (userStake.referrer != address(0)) {
            _payReferralReward(userStake.referrer, _amount);
        }
        
        emit Staked(msg.sender, _amount, userStake.referrer, block.timestamp);
    }

    /// @notice Unstake the entire principal. If 24 hours have elapsed, pending ROI is also paid.
    function unstake() external nonReentrant whenNotPaused {
        StakeInfo storage userStake = stakes[msg.sender];
        if (userStake.stakedAmount == 0) revert InsufficientStake();

        uint256 stakedAmount = userStake.stakedAmount;
        uint256 reward = _canClaim(msg.sender) ? pendingRewards(msg.sender) : 0;
        uint256 totalAmount = stakedAmount + reward;

        if (STAKING_TOKEN.balanceOf(address(this)) < totalAmount) revert InsufficientContractBalance();

        totalStaked -= stakedAmount;
        if (reward > 0) {
            userStake.totalClaimed += reward;
            totalRewardsDistributed += reward;
        }

        delete stakes[msg.sender];
        STAKING_TOKEN.safeTransfer(msg.sender, totalAmount);

        emit Unstaked(msg.sender, stakedAmount, reward, block.timestamp);
    }

    /// @notice Claim accumulated ROI rewards. Only allowed once per 24 hours.
    function claimRewards() external nonReentrant whenNotPaused {
        StakeInfo memory userStake = stakes[msg.sender];
        if (userStake.stakedAmount == 0) revert InsufficientStake();
        
        uint256 timeSinceLastClaim = block.timestamp - userStake.lastClaimTime;
        if (timeSinceLastClaim < CLAIM_INTERVAL) revert ClaimTooEarly();
        
        _claimRewards(msg.sender);
    }

    /// @notice Returns aggregate contract statistics.
    function getContractStats() external view returns (uint256 totalStaked_, uint256 totalRewardsDistributed_, uint256 contractBalance) {
        return (totalStaked, totalRewardsDistributed, STAKING_TOKEN.balanceOf(address(this)));
    }
    
    /// @notice Pause stake/claim/unstake operations. Callable by the owner.
    function pause() external onlyOwner { _pause(); }
    /// @notice Unpause stake/claim/unstake operations. Callable by the owner.
    function unpause() external onlyOwner { _unpause(); }
    
    /// @notice Fund the contract with reward tokens to cover future ROI and referral payouts.
    /// @param _amount Amount of tokens to deposit.
    function depositRewards(uint256 _amount) external onlyOwner {
        if (_amount == 0) revert ZeroAmount();
        STAKING_TOKEN.safeTransferFrom(msg.sender, address(this), _amount);
        emit RewardsDeposited(msg.sender, _amount, block.timestamp);
    }
    
    /// @notice Withdraw excess tokens beyond the backing for currently staked principal.
    /// @dev This function never withdraws users' principal; it only withdraws funds above `totalStaked`.
    /// @param _amount Amount to withdraw to the owner.
    function emergencyWithdrawExcess(uint256 _amount) external onlyOwner {
        uint256 contractBalance = STAKING_TOKEN.balanceOf(address(this));
        uint256 excess = contractBalance > totalStaked ? contractBalance - totalStaked : 0;
        if (_amount > excess) revert WithdrawExceedsExcess();
        
        STAKING_TOKEN.safeTransfer(owner(), _amount);
        emit EmergencyWithdraw(owner(), _amount, block.timestamp);
    }
    
    /// @dev Pays out pending ROI rewards to `_user`, updates accounting and last claim time.
    ///      Assumes 24h gating has already been checked by caller if applicable.
    function _claimRewards(address _user) private {
        StakeInfo storage userStake = stakes[_user];
        uint256 reward = pendingRewards(_user);
        
        if (reward > 0) {
            if (STAKING_TOKEN.balanceOf(address(this)) < reward) revert InsufficientContractBalance();
            
            userStake.totalClaimed += reward;
            userStake.lastClaimTime = block.timestamp;
            totalRewardsDistributed += reward;
            
            STAKING_TOKEN.safeTransfer(_user, reward);
            emit RewardClaimed(_user, reward, block.timestamp);
        }
    }

    /// @dev Computes and pays the referral reward to `_referrer` based on `_depositAmount`.
    function _payReferralReward(address _referrer, uint256 _depositAmount) private {
        uint256 referralReward = (_depositAmount * REFERRAL_RATE) / BASIS_POINTS;
        
        if (referralReward > 0) {
            if (STAKING_TOKEN.balanceOf(address(this)) < referralReward) revert InsufficientContractBalance();
            
            referralEarnings[_referrer] += referralReward;
            totalRewardsDistributed += referralReward;
            
            STAKING_TOKEN.safeTransfer(_referrer, referralReward);
            emit ReferralRewardPaid(_referrer, msg.sender, referralReward, block.timestamp);
        }
    }

    /// @notice View the pending ROI rewards for a user based on time elapsed since the last claim.
    /// @param _user The address of the user to query.
    /// @return The pending reward amount denominated in the staking token.
    function pendingRewards(address _user) public view returns (uint256) {
        StakeInfo memory userStake = stakes[_user];
        if (userStake.stakedAmount == 0) return 0;
        
        uint256 timeElapsed = block.timestamp - userStake.lastClaimTime;
        uint256 dailyReward = (userStake.stakedAmount * DAILY_ROI_RATE) / BASIS_POINTS;
        uint256 reward = (dailyReward * timeElapsed) / CLAIM_INTERVAL;
        return reward;
    }
    
    /// @notice Returns the user's full stake record and computed pending rewards.
    /// @param _user Address to query.
    /// @return stakedAmount Amount currently staked by the user.
    /// @return lastClaimTime Timestamp of the user's last reward claim.
    /// @return totalClaimed Cumulative rewards claimed by the user.
    /// @return referrer The user's recorded referrer (if any).
    /// @return pending Pending rewards as of the current block timestamp.
    function getUserStakeInfo(address _user) external view returns (
        uint256 stakedAmount, uint256 lastClaimTime, uint256 totalClaimed, address referrer, uint256 pending
    ) {
        StakeInfo memory userStake = stakes[_user];
        return (userStake.stakedAmount, userStake.lastClaimTime, userStake.totalClaimed, userStake.referrer, pendingRewards(_user));
    }
    
    /// @notice Returns referral count and total referral earnings for `_user`.
    function getReferralInfo(address _user) external view returns (uint256 referralCount, uint256 totalEarnings) {
        return (referrals[_user].length, referralEarnings[_user]);
    }
    
    /// @notice Returns the list of referees who used `_user` as referrer.
    function getUserReferrals(address _user) external view returns (address[] memory) {
        return referrals[_user];
    }
    
    /// @notice Time until the next claim becomes available for `_user`.
    /// @param _user Address to query.
    /// @return Number of seconds remaining; returns 0 if a claim is currently allowed or the user has no stake.
    function timeUntilNextClaim(address _user) external view returns (uint256) {
        StakeInfo memory userStake = stakes[_user];
        if (userStake.stakedAmount == 0) return 0;
        
        uint256 timeSinceLastClaim = block.timestamp - userStake.lastClaimTime;
        if (timeSinceLastClaim >= CLAIM_INTERVAL) return 0;
        
        return CLAIM_INTERVAL - timeSinceLastClaim;
    }

    /// @dev Helper: returns true if `_user` has a stake and 24 hours have elapsed since last claim.
    function _canClaim(address _user) private view returns (bool) {
        StakeInfo storage s = stakes[_user];
        if (s.stakedAmount == 0) return false;
        return block.timestamp - s.lastClaimTime >= CLAIM_INTERVAL;
    }
}
