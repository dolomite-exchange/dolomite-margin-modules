import { expect } from 'chai';
import { StewardsLedgerStorage, StewardsLedgerStorage__factory } from '../../src/types';
import { createContractWithAbi } from '../../src/utils/dolomite-utils';
import { revertToSnapshotAndCapture, snapshot } from '../utils';
import { expectThrow } from '../utils/assertions';

describe('StewardsLedgerStorage', () => {
  let snapshotId: string;
  let ledger: StewardsLedgerStorage;

  const merchantId = 0;
  const base = 10_000_000;
  const verifiedWeeklyRevenue = 500_000; // $5,000 with two decimals.
  const maxSpecifiedPercentage = 500_000; // 5% of BASE.
  const factorForNewSwipes = 14_000_000; // 1.4x BASE.

  before(async () => {
    ledger = await createContractWithAbi<StewardsLedgerStorage>(
      StewardsLedgerStorage__factory.abi,
      StewardsLedgerStorage__factory.bytecode,
      [],
    );
    await ledger.ownerAddMerchant(verifiedWeeklyRevenue, maxSpecifiedPercentage, factorForNewSwipes);
    snapshotId = await snapshot();
  });

  beforeEach(async () => {
    snapshotId = await revertToSnapshotAndCapture(snapshotId);
  });

  describe('#authorizeSwipe', () => {
    it('should store a $100 swipe and update the merchant', async () => {
      await ledger.authorizeSwipe(merchantId, 10_000);

      const swipe = await ledger.getSwipe(merchantId, 0);
      expect(swipe.index).to.equal(0);
      expect(swipe.amount).to.equal(10_000);
      expect(swipe.principalOutstanding).to.equal(10_000);
      expect(swipe.factorRate).to.equal(factorForNewSwipes);
      expect(swipe.swipePercentage).to.equal(5_384);
      expect(swipe.isClosed).to.be.false;

      const merchant = await ledger.getMerchant(merchantId);
      expect(merchant.outstandingPrincipal).to.equal(10_000);
      expect(merchant.numOpenSwipes).to.equal(1);
      expect(merchant.firstOpenSwipe).to.equal(0);
      expect(merchant.totalSwipePercentage).to.equal(5_384);
    });
  });

  describe('#repay', () => {
    it('should persist successive standard repayments across ten swipes', async () => {
      for (let i = 0; i < 10; i++) {
        await ledger.authorizeSwipe(merchantId, 10_000);
      }

      // Each swipe receives 269 cents, of which 192 cents repay principal.
      for (let payment = 1; payment <= 2; payment++) {
        await ledger.repay(merchantId, 2_690);

        for (let i = 0; i < 10; i++) {
          const swipe = await ledger.getSwipe(merchantId, i);
          expect(swipe.principalOutstanding).to.equal(10_000 - 192 * payment);
          expect(swipe.isClosed).to.be.false;
        }
        const merchant = await ledger.getMerchant(merchantId);
        expect(merchant.outstandingPrincipal).to.equal(100_000 - 1_920 * payment);
        expect(merchant.totalRepaidAmount).to.equal(2_690 * payment);
        expect(merchant.numOpenSwipes).to.equal(10);
        expect(merchant.firstOpenSwipe).to.equal(0);
        expect(merchant.totalSwipePercentage).to.equal(53_840);
      }
    });

    it('should stop when an underpayment is exhausted', async () => {
      await ledger.authorizeSwipe(merchantId, 10_000);
      await ledger.authorizeSwipe(merchantId, 10_000);
      await ledger.repay(merchantId, 100);

      expect((await ledger.getSwipe(merchantId, 0)).principalOutstanding).to.equal(9_929);
      expect((await ledger.getSwipe(merchantId, 1)).principalOutstanding).to.equal(10_000);
      const merchant = await ledger.getMerchant(merchantId);
      expect(merchant.outstandingPrincipal).to.equal(19_929);
      expect(merchant.totalRepaidAmount).to.equal(100);
      expect(merchant.firstOpenSwipe).to.equal(0);
      expect(merchant.numOpenSwipes).to.equal(2);
    });

    it('should reject excess repayment, close all swipes, and resume at newly appended swipes', async () => {
      await ledger.authorizeSwipe(merchantId, 10_000);
      await expectThrow(
        ledger.repay(merchantId, 14_001),
        'StewardsLedgerStorage: Repayment exceeds balance',
      );
      expect((await ledger.getSwipe(merchantId, 0)).principalOutstanding).to.equal(10_000);
      expect((await ledger.getMerchant(merchantId)).totalRepaidAmount).to.equal(0);

      await ledger.repay(merchantId, 14_000);
      const closedSwipe = await ledger.getSwipe(merchantId, 0);
      expect(closedSwipe.principalOutstanding).to.equal(0);
      expect(closedSwipe.isClosed).to.be.true;

      let merchant = await ledger.getMerchant(merchantId);
      expect(merchant.outstandingPrincipal).to.equal(0);
      expect(merchant.numOpenSwipes).to.equal(0);
      expect(merchant.totalSwipePercentage).to.equal(0);
      expect(merchant.firstOpenSwipe).to.equal(1);
      expect(merchant.totalRepaidAmount).to.equal(14_000);

      await ledger.repay(merchantId, 0);
      await expectThrow(
        ledger.repay(merchantId, 1),
        'StewardsLedgerStorage: Repayment exceeds balance',
      );

      await ledger.authorizeSwipe(merchantId, 10_000);
      expect((await ledger.getSwipe(merchantId, 1)).isClosed).to.be.false;
      expect((await ledger.getMerchant(merchantId)).firstOpenSwipe).to.equal(1);
      await ledger.repay(merchantId, 14_000);

      merchant = await ledger.getMerchant(merchantId);
      expect(merchant.firstOpenSwipe).to.equal(2);
      expect(merchant.numOpenSwipes).to.equal(0);
      expect(merchant.outstandingPrincipal).to.equal(0);
      expect(merchant.totalRepaidAmount).to.equal(28_000);
    });

    it('should skip closed gaps without moving past an earlier open swipe', async () => {
      // The one-cent swipe rounds to a zero standard payment and stays open initially.
      await ledger.authorizeSwipe(merchantId, 1);
      await ledger.authorizeSwipe(merchantId, 10_000);
      await ledger.authorizeSwipe(merchantId, 10_000);
      await ledger.ownerSetVerifiedWeeklyRevenue(merchantId, 1_000_000_000);
      await ledger.repay(merchantId, 14_000);

      expect((await ledger.getSwipe(merchantId, 0)).isClosed).to.be.false;
      expect((await ledger.getSwipe(merchantId, 1)).isClosed).to.be.true;
      expect((await ledger.getSwipe(merchantId, 2)).isClosed).to.be.false;
      let merchant = await ledger.getMerchant(merchantId);
      expect(merchant.firstOpenSwipe).to.equal(0);
      expect(merchant.numOpenSwipes).to.equal(2);
      expect(merchant.outstandingPrincipal).to.equal(10_001);
      expect(merchant.totalSwipePercentage).to.equal(5_384);

      // Close the third swipe, then use the remaining cent to close the first in the overpayment pass.
      await ledger.repay(merchantId, 14_001);
      for (let i = 0; i < 3; i++) {
        const swipe = await ledger.getSwipe(merchantId, i);
        expect(swipe.principalOutstanding).to.equal(0);
        expect(swipe.isClosed).to.be.true;
      }
      merchant = await ledger.getMerchant(merchantId);
      expect(merchant.firstOpenSwipe).to.equal(3);
      expect(merchant.numOpenSwipes).to.equal(0);
      expect(merchant.totalSwipePercentage).to.equal(0);
      expect(merchant.outstandingPrincipal).to.equal(0);
      expect(merchant.totalRepaidAmount).to.equal(28_001);
    });

    it('should close a swipe below its standard principal payment and apply the remainder', async () => {
      await ledger.authorizeSwipe(merchantId, 10_000);
      await ledger.authorizeSwipe(merchantId, 10_000);
      await ledger.repay(merchantId, 13_860);
      expect((await ledger.getSwipe(merchantId, 0)).principalOutstanding).to.equal(293);
      expect((await ledger.getSwipe(merchantId, 1)).principalOutstanding).to.equal(9_808);

      await ledger.ownerSetVerifiedWeeklyRevenue(merchantId, 1_000_000);
      // The first swipe's 293 cents of principal is below the new standard principal payment of 384 cents.
      await ledger.repay(merchantId, 1_076);
      expect((await ledger.getSwipe(merchantId, 0)).isClosed).to.be.true;
      expect((await ledger.getSwipe(merchantId, 1)).principalOutstanding).to.equal(9_333);
      const merchant = await ledger.getMerchant(merchantId);
      expect(merchant.firstOpenSwipe).to.equal(1);
      expect(merchant.numOpenSwipes).to.equal(1);
      expect(merchant.totalSwipePercentage).to.equal(5_384);
      expect(merchant.outstandingPrincipal).to.equal(9_333);
      expect(merchant.totalRepaidAmount).to.equal(14_936);
    });

    it('should measure storage repayment gas for a configurable number of $1 swipes', async () => {
      const numberOfSwipes = 1_000;
      const swipeAmount = 100;
      for (let i = 0; i < numberOfSwipes; i++) {
        await ledger.authorizeSwipe(merchantId, swipeAmount);
      }

      const repayAmount = (await ledger.getMerchantTotalSwipePercentage(merchantId))
        .mul(verifiedWeeklyRevenue).div(base);
      const receipt = await (await ledger.repay(merchantId, repayAmount)).wait();
      expect(receipt.status).to.equal(1);
      const merchant = await ledger.getMerchant(merchantId);
      expect(merchant.totalRepaidAmount).to.equal(repayAmount);

      let outstandingPrincipal = 0;
      let numOpenSwipes = 0;
      let totalSwipePercentage = 0;
      let firstOpenSwipe = numberOfSwipes;
      for (let i = 0; i < numberOfSwipes; i++) {
        const swipe = await ledger.getSwipe(merchantId, i);
        outstandingPrincipal += swipe.principalOutstanding.toNumber();
        if (!swipe.isClosed) {
          numOpenSwipes++;
          totalSwipePercentage += swipe.swipePercentage;
          firstOpenSwipe = Math.min(firstOpenSwipe, i);
        }
      }
      expect(merchant.outstandingPrincipal).to.equal(outstandingPrincipal);
      expect(merchant.numOpenSwipes).to.equal(numOpenSwipes);
      expect(merchant.totalSwipePercentage).to.equal(totalSwipePercentage);
      expect(merchant.firstOpenSwipe).to.equal(firstOpenSwipe);
      console.log(`Storage repayment gas for ${numberOfSwipes} $1 swipes: ${receipt.gasUsed.toString()}`);
    });
  });
});
