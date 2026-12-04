import { expect } from 'chai';
import { StewardsLedgerStorage, StewardsLedgerStorage__factory } from '../../src/types';
import { createContractWithAbi } from '../../src/utils/dolomite-utils';
import { revertToSnapshotAndCapture, snapshot } from '../utils';
import { expectThrow } from '../utils/assertions';

describe('StewardsLedgerStorageSimple', () => {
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
    it('should authorize a $100 swipe', async () => {
      const res = await ledger.authorizeSwipe(merchantId, 10_000);
      expect((await res.wait()).status).to.equal(1);
      expect((await ledger.getSwipe(merchantId, 0)).principalOutstanding).to.equal(10_000);
    });
  });

  describe('#repay', () => {
    it('should repay after ten $100 swipes', async () => {
      const swipeAmount = 10_000; // $100 with two decimals.
      for (let i = 0; i < 10; i++) {
        await ledger.authorizeSwipe(merchantId, swipeAmount);
      }

      const repayAmount = (await ledger.getMerchantTotalSwipePercentage(merchantId))
        .mul(verifiedWeeklyRevenue).div(base);
      const res = await ledger.repay(merchantId, repayAmount);
      const receipt = await res.wait();
      expect(receipt.status).to.equal(1);
      expect((await ledger.getMerchant(merchantId)).totalRepaidAmount).to.equal(repayAmount);
      console.log(`Repayment gas for the 10 $100 swipes at expected payment percentage: ${receipt.gasUsed.toString()}`);
    });

    it('should revert when repayment exceeds the stored balance', async () => {
      await ledger.authorizeSwipe(merchantId, 100); // $1 with a $1.40 payoff.

      // There is no caller-supplied open-swipes array to invalidate in the storage version.
      await expectThrow(
        ledger.repay(merchantId, 141),
        'StewardsLedgerStorage: Repayment exceeds balance',
      );
      expect((await ledger.getSwipe(merchantId, 0)).principalOutstanding).to.equal(100);
    });

    it.only('should measure repayment gas for a configurable number of $1 swipes', async () => {
      const numberOfSwipes = 150; // Change this to test gas; the current credit limit allows 1–9,285.
      const swipeAmount = 100;
      for (let i = 0; i < numberOfSwipes; i++) {
        await ledger.authorizeSwipe(merchantId, swipeAmount);
      }

      const repayAmount = (await ledger.getMerchantTotalSwipePercentage(merchantId))
        .mul(verifiedWeeklyRevenue).div(base);
      const res = await ledger.repay(merchantId, repayAmount);
      const receipt = await res.wait();
      expect(receipt.status).to.equal(1);
      expect((await ledger.getMerchant(merchantId)).totalRepaidAmount).to.equal(repayAmount);
      console.log(`Repayment gas for ${numberOfSwipes} $1 swipes: ${receipt.gasUsed.toString()}`);
    });
  });
});
