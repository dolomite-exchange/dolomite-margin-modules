import { expect } from 'chai';
import { BigNumber, BigNumberish, utils } from 'ethers';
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
  const maxSpecifiedPercentage = 500_000; // 5% of BASE.
  const factorForNewSwipes = 14_000_000; // 1.4x BASE.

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

  function createSwipe(
    index: number,
    amount: BigNumberish,
    principalOutstanding: BigNumberish = amount,
    weeklyRevenue: BigNumberish = verifiedWeeklyRevenue,
  ): BigNumber {
    const swipePercentage = BigNumber.from(amount).mul(factorForNewSwipes).div(weeklyRevenue).div(52);
    // Match the contract's uint24 / uint64 / uint64 / uint32 / uint32 layout; isClosed is zero.
    return BigNumber.from(index)
      .or(BigNumber.from(amount).shl(24))
      .or(BigNumber.from(principalOutstanding).shl(88))
      .or(BigNumber.from(factorForNewSwipes).shl(152))
      .or(swipePercentage.shl(184));
  }

  describe('#authorizeSwipe', () => {
    it('should authorize a $100 swipe', async () => {
      const res = await ledger.authorizeSwipe(merchantId, 10000);
      expect((await res.wait()).status).to.equal(1);
    });
  });

  describe('#repay', () => {
    it('should repay after ten $100 swipes', async () => {
      const openSwipes: BigNumber[] = [];
      const swipeAmount = 10000; // $100 with 2 decimals
      for (let i = 0; i < 10; i++) {
        await ledger.authorizeSwipe(merchantId, swipeAmount);
        openSwipes.push(createSwipe(i, swipeAmount));
      }

      const repayAmount = (await ledger.getMerchantTotalSwipePercentage(merchantId))
        .mul(verifiedWeeklyRevenue).div(base);
      const res = await ledger.repay(merchantId, openSwipes, repayAmount);
      const receipt = await res.wait();
      expect(receipt.status).to.equal(1);
      console.log(`Repayment gas for the 10 $100 swipes at expected payment percentage: ${receipt.gasUsed.toString()}`);

      // Standard payments repay 192 cents per swipe; the two-cent excess repays one more cent on swipe zero.
      const updatedSwipes = openSwipes.map((_, index) => createSwipe(index, swipeAmount, index === 0 ? 9_807 : 9_808));
      await ledger.callStatic.repay(merchantId, updatedSwipes, 0);
      await expectThrow(ledger.repay(merchantId, openSwipes, 0), 'StewardsLedgerMemoryTest: Invalid open swipes');
    });

    it('should revert for an invalid open swipes array', async () => {
      await ledger.authorizeSwipe(merchantId, 100);
      const invalidSwipes = [createSwipe(1, 100)];

      await expectThrow(
        ledger.repay(merchantId, invalidSwipes, 140),
        'StewardsLedgerMemoryTest: Invalid open swipes',
      );
    });

    it('should reject a closed flag or nonzero unused upper bits', async () => {
      await ledger.authorizeSwipe(merchantId, 100);
      const packed = createSwipe(0, 100);
      for (const bit of [216, 217, 255]) {
        await expectThrow(
          ledger.repay(merchantId, [packed.or(BigNumber.from(1).shl(bit))], 0),
          'StewardsLedgerMemoryTest: Invalid open swipes',
        );
      }
      await ledger.callStatic.repay(merchantId, [packed], 0);
    });

    it('should exclude closed swipes and verify an unchanged tail after an underpayment', async () => {
      await ledger.authorizeSwipe(merchantId, 10_000);
      await ledger.authorizeSwipe(merchantId, 10_000);
      await ledger.repay(merchantId, [createSwipe(0, 10_000), createSwipe(1, 10_000)], 14_269);

      // The overpayment closes swipe zero; swipe one retains 9,808 cents of principal.
      await ledger.callStatic.repay(merchantId, [createSwipe(1, 10_000, 9_808)], 0);
      await ledger.authorizeSwipe(merchantId, 100);
      const remainingSwipes = [createSwipe(1, 10_000, 9_808), createSwipe(2, 100)];
      await ledger.repay(merchantId, remainingSwipes, 2);
      await ledger.callStatic.repay(merchantId, [createSwipe(1, 10_000, 9_807), createSwipe(2, 100)], 0);
    });

    it('should reset the hash after full repayment in either repayment pass', async () => {
      await ledger.authorizeSwipe(merchantId, 10_000);
      await ledger.repay(merchantId, [createSwipe(0, 10_000)], 14_000);
      await ledger.callStatic.repay(merchantId, [], 0);
      await expectThrow(
        ledger.repay(merchantId, [createSwipe(0, 10_000, 0).or(BigNumber.from(1).shl(216))], 0),
        'StewardsLedgerMemoryTest: Invalid open swipes',
      );

      await ledger.authorizeSwipe(merchantId, 100);
      // Raising revenue makes the standard payment large enough to close this swipe in the first pass.
      await ledger.ownerSetVerifiedWeeklyRevenue(merchantId, 1_000_000_000);
      await ledger.repay(merchantId, [createSwipe(1, 100)], 140);
      await ledger.callStatic.repay(merchantId, [], 0);
    });

    it('should preserve 64-bit amounts and 32-bit percentages while updating principal', async () => {
      const amount = BigNumber.from(2).pow(40).add(100);
      const weeklyRevenue = amount.mul(2);
      await ledger.ownerSetVerifiedWeeklyRevenue(merchantId, weeklyRevenue);
      await ledger.authorizeSwipe(merchantId, amount);

      const percentage = amount.mul(factorForNewSwipes).div(weeklyRevenue).div(52);
      const repayAmount = weeklyRevenue.mul(percentage).div(base);
      await ledger.repay(merchantId, [createSwipe(0, amount, amount, weeklyRevenue)], repayAmount);

      const remainingPrincipal = amount.sub(repayAmount.mul(base).div(factorForNewSwipes));
      await ledger.callStatic.repay(
        merchantId,
        [createSwipe(0, amount, remainingPrincipal, weeklyRevenue)],
        0,
      );
    });

    it.only('should measure repayment gas for a configurable number of $1 swipes', async () => {
      const numberOfSwipes = 5000;
      const swipeAmount = 100;
      const openSwipes: BigNumber[] = [];
      for (let i = 0; i < numberOfSwipes; i++) {
        await ledger.authorizeSwipe(merchantId, swipeAmount);
        openSwipes.push(createSwipe(i, swipeAmount));
      }

      const repayAmount = (await ledger.getMerchantTotalSwipePercentage(merchantId))
        .mul(verifiedWeeklyRevenue).div(base);

      const res = await ledger.repay(merchantId, openSwipes, repayAmount);
      const receipt = await res.wait();
      expect(receipt.status).to.equal(1);
      console.log(`${numberOfSwipes} swipes: ${Number(receipt.gasUsed.toString()).toLocaleString('en-US')} gas`);
    });
  });
});
