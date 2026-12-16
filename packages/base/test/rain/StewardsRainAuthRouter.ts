import { expect } from 'chai';
import { BigNumber, BigNumberish, utils } from 'ethers';
import { StewardsRainAuthRouter, StewardsRainAuthRouter__factory } from '../../src/types';
import { createContractWithAbi, depositIntoDolomiteMargin } from '../../src/utils/dolomite-utils';
import { BYTES_ZERO, Network } from '../../src/utils/no-deps-constants';
import { revertToSnapshotAndCapture, snapshot } from '../utils';
import { expectEvent, expectThrow } from '../utils/assertions';
import { CoreProtocolArbitrumOne } from '../utils/core-protocols/core-protocol-arbitrum-one';
import { setupCoreProtocol, setupWETHBalance } from '../utils/setup';

const merchantId = 0;
const base = 10_000_000;
const verifiedWeeklyRevenue = 500_000; // $5000 with 2 decimals
const maxSpecifiedPercentage = 500_000; // 5% of BASE.
const factorForNewSwipes = 14_000_000; // 1.4x BASE.
const hundred_dollar_swipe = 10_000;

describe('StewardsRainAuthRouter', () => {

  let snapshotId: string;

  let core: CoreProtocolArbitrumOne;
  let authRouter: StewardsRainAuthRouter;
  const authCounters = new Map<string, number>();

  before(async () => {
    core = await setupCoreProtocol({
      network: Network.ArbitrumOne,
      blockNumber: 532_418_000,
    });

    authRouter = await createContractWithAbi<StewardsRainAuthRouter>(
      StewardsRainAuthRouter__factory.abi,
      StewardsRainAuthRouter__factory.bytecode,
      [core.marketIds.usdc, core.dolomiteRegistry.address, core.dolomiteMargin.address],
    );
    await authRouter['initialize(address,address,address,uint256)'](
      core.hhUser1.address, // relayer
      core.hhUser3.address, // rainFloat
      core.hhUser1.address, // stewardsVaultOwner
      0,
    );
    await authRouter.ownerConfigureMerchant(
      merchantId,
      verifiedWeeklyRevenue,
      maxSpecifiedPercentage,
      factorForNewSwipes,
      true,
    );

    snapshotId = await snapshot();
  });

  beforeEach(async () => {
    snapshotId = await revertToSnapshotAndCapture(snapshotId);
    authCounters.clear();
  });

  function createAuthId(id: BigNumberish): string {
    const merchantKey = BigNumber.from(id).toString();
    const counter = authCounters.get(merchantKey) ?? 0;
    authCounters.set(merchantKey, counter + 1);
    return utils.keccak256(
      utils.defaultAbiCoder.encode(['uint256', 'uint256'], [id, counter]),
    );
  }

  function createSwipe(
    swipeId: number,
    amount: BigNumberish,
    principalOutstanding: BigNumberish = amount,
    factorOutstanding: BigNumberish = BigNumber.from(amount).mul(factorForNewSwipes - base).div(base),
    weeklyRevenue: BigNumberish = verifiedWeeklyRevenue,
  ): BigNumber {
    const swipePercentage = BigNumber.from(amount).mul(factorForNewSwipes).div(weeklyRevenue).div(52);
    // Match PackedSwipes: uint24 swipeId, three uint48 amounts, uint32 factor rate, uint32 percentage.
    return BigNumber.from(swipeId)
      .or(BigNumber.from(amount).shl(24))
      .or(BigNumber.from(principalOutstanding).shl(72))
      .or(BigNumber.from(factorOutstanding).shl(120))
      .or(BigNumber.from(factorForNewSwipes).shl(168))
      .or(swipePercentage.shl(200));
  }

  function hashSwipes(swipes: BigNumberish[]): string {
    return swipes.reduce<string>(
      (hash, swipe) => utils.keccak256(utils.defaultAbiCoder.encode(['bytes32', 'uint256'], [hash, swipe])),
      BYTES_ZERO,
    );
  }

  describe('#constructor', () => {
    it('should work normally', async () => {
      expect(await authRouter.USDC_MARKET_ID()).to.eq(core.marketIds.usdc);
      expect(await authRouter.DOLOMITE_REGISTRY()).to.eq(core.dolomiteRegistry.address);
      expect(await authRouter.DOLOMITE_MARGIN()).to.eq(core.dolomiteMargin.address);
    });
  });

  describe('#initialize', () => {
    it('should work normally', async () => {

    });
  });

  describe('#fundAuth', () => {
    it('should work normally', async () => {
      const authId = createAuthId(merchantId);
      const authHash = utils.id('auth-payload');

      const res = await authRouter.connect(core.hhUser1).fundAuth(authId, merchantId, hundred_dollar_swipe, authHash);
      await expectEvent(authRouter, res, 'AuthFunded', {
        authId,
        merchantId,
        authHash,
        amount: hundred_dollar_swipe,
      });

      const auth = await authRouter.authRecords(authId);
      expect(auth.status).to.eq(2); // AuthStatus.APPROVED
      expect(auth.reason).to.eq(0); // DeclineReason.NONE
      expect(auth.merchantId).to.eq(merchantId);
      expect(auth.amount).to.eq(hundred_dollar_swipe);
      expect(auth.authHash).to.eq(authHash);
      expect(auth.paramsHash).to.eq(utils.keccak256(
        utils.defaultAbiCoder.encode(['uint256', 'uint256', 'bytes32'], [merchantId, hundred_dollar_swipe, authHash]),
      ));

      const merchant = await authRouter.merchants(merchantId);
      expect(merchant.existingHolds).to.eq(hundred_dollar_swipe);
      expect(merchant.outstandingPrincipal).to.eq(0);
      expect(merchant.currentTotalSwipePercentage).to.eq(0);
      expect(merchant.swipesCounter).to.eq(0);
      expect(merchant.openSwipesHash).to.eq(BYTES_ZERO);
    });

    it('should fail if not enough available credit', async () => {
      const authId1 = createAuthId(merchantId);
      const authHash = utils.id('auth-payload');
      const amount = BigNumber.from('800000'); // $8,000

      await authRouter.connect(core.hhUser1).fundAuth(authId1, merchantId, amount, authHash);

      const authId2 = createAuthId(merchantId);
      await authRouter.connect(core.hhUser1).fundAuth(authId2, merchantId, amount, authHash);

      const auth = await authRouter.authRecords(authId2);
      expect(auth.status).to.eq(1); // AuthStatus.DECLINED
      expect(auth.reason).to.eq(1); // DeclineReason.INSUFFICIENT_BALANCE
    });
  });

  describe('#settleTransaction', () => {
    it('should work normally with held transaction', async () => {

    });

    it('should work normally to force settlement', async () => {

    });
  });

  describe('#repay', () => {

  });
});
