import { expect } from 'chai';
import { StewardsLedgerViewFunction, StewardsLedgerViewFunction__factory } from '../../src/types';
import { createContractWithAbi } from '../../src/utils/dolomite-utils';
import { revertToSnapshotAndCapture, snapshot } from '../utils';
import { expectThrow } from '../utils/assertions';

describe('StewardsLedgerViewFunction', () => {
  let snapshotId: string;
  let ledger: StewardsLedgerViewFunction;

  const merchantId = 0;
  const base = 10_000_000;
  const verifiedWeeklyRevenue = 500_000; // $5000 with 2 decimals
  const maxSpecifiedPercentage = 500_000; // 5% in BIPS.
  const factorForNewSwipes = 14_000_000; // 1.4x in BIPS.

  before(async () => {
    ledger = await createContractWithAbi<StewardsLedgerViewFunction>(
      StewardsLedgerViewFunction__factory.abi,
      StewardsLedgerViewFunction__factory.bytecode,
      [],
    );
    await ledger.ownerAddMerchant(verifiedWeeklyRevenue, maxSpecifiedPercentage, factorForNewSwipes);

    snapshotId = await snapshot();
  });

  beforeEach(async () => {
    snapshotId = await revertToSnapshotAndCapture(snapshotId);
  });

  function createSwipe(index: number, amount: number): StewardsLedgerViewFunction.SwipeStruct {
    return {
      index,
      amount,
      principalOutstanding: amount,
      factorRate: factorForNewSwipes,
      swipePercentage: Math.floor(amount * factorForNewSwipes / verifiedWeeklyRevenue / 52),
      isClosed: false,
    };
  }

  describe('#authorizeSwipe', () => {
    it('should authorize a $100 swipe', async () => {
      const res = await ledger.authorizeSwipe(merchantId, 10000);
      expect((await res.wait()).status).to.equal(1);
    });
  });

  describe('#repay', () => {
    it('should repay after ten $100 swipes', async () => {
      const openSwipes: StewardsLedgerViewFunction.SwipeStruct[] = [];
      const swipeAmount = 10000; // $100 with 2 decimals
      for (let i = 0; i < 10; i++) {
        await ledger.authorizeSwipe(merchantId, swipeAmount);
        openSwipes.push(createSwipe(i, swipeAmount));
      }

      const repayAmount = (await ledger.getMerchantTotalSwipePercentage(merchantId)).mul(verifiedWeeklyRevenue).div(base);
      const res = await ledger.repay(merchantId, openSwipes, repayAmount);
      const receipt = await res.wait();
      expect(receipt.status).to.equal(1);
      console.log(`Repayment gas for the 10 $100 swipes at expected payment percentage: ${receipt.gasUsed.toString()}`);
    });

    it('should revert for an invalid open swipes array', async () => {
      await ledger.authorizeSwipe(merchantId, 100);
      const invalidSwipes = [{ ...createSwipe(0, 100), index: 1 }];

      await expectThrow(
        ledger.repay(merchantId, invalidSwipes, 140),
        'StewardsLedgerMemoryTest: Invalid open swipes',
      );
    });

    it.only('should measure repayment gas for a configurable number of $1 swipes', async () => {
      const numberOfSwipes = 5000; // Change this to test gas; the current credit limit allows 1–9,285.
      const swipeAmount = 100;
      const openSwipes: StewardsLedgerViewFunction.SwipeStruct[] = [];
      for (let i = 0; i < numberOfSwipes; i++) {
        await ledger.authorizeSwipe(merchantId, swipeAmount);
        openSwipes.push(createSwipe(i, swipeAmount));
      }

      const repayAmount = (await ledger.getMerchantTotalSwipePercentage(merchantId)).mul(verifiedWeeklyRevenue).div(base);
      console.log('repayAmount: ', repayAmount);

      const res = await ledger.repay(merchantId, openSwipes, repayAmount);
      const receipt = await res.wait();
      expect(receipt.status).to.equal(1);
      console.log(`Repayment gas for ${numberOfSwipes} $1 swipes: ${receipt.gasUsed.toString()}`);
    });
  });
});
