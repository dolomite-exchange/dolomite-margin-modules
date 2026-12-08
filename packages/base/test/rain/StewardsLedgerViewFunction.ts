import axios from 'axios';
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
    // Match the contract's uint24 index / uint64 amount / uint64 principal / uint32 factor / uint32 percentage.
    return BigNumber.from(index)
      .or(BigNumber.from(amount).shl(24))
      .or(BigNumber.from(principalOutstanding).shl(88))
      .or(BigNumber.from(factorForNewSwipes).shl(152))
      .or(swipePercentage.shl(184));
  }

  describe('#authorizeSwipe', () => {
    it('should authorize a $100 swipe', async () => {
      const res = await ledger.authorizeSwipe(merchantId, 10000);
      const receipt = await res.wait();
      const gasUsed = receipt.gasUsed.toNumber().toLocaleString('en-US');
    });

    it('should assign increasing indexes independently for each merchant', async () => {
      await ledger.ownerAddMerchant(verifiedWeeklyRevenue, maxSpecifiedPercentage, factorForNewSwipes);
      await ledger.authorizeSwipe(merchantId, 100);
      await ledger.authorizeSwipe(merchantId, 100);
      await ledger.authorizeSwipe(1, 100);

      const swipes = await ledger.callStatic.repay(merchantId, [createSwipe(0, 100), createSwipe(1, 100)], 0);
      expect(swipes[0]).to.equal(createSwipe(0, 100));
      expect(swipes[1]).to.equal(createSwipe(1, 100));
      const otherMerchantSwipes = await ledger.callStatic.repay(1, [createSwipe(0, 100)], 0);
      expect(otherMerchantSwipes[0]).to.equal(createSwipe(0, 100));

      await expectThrow(
        ledger.repay(merchantId, [createSwipe(1, 100), createSwipe(0, 100)], 0),
        'StewardsLedgerMemoryTest: Invalid open swipes',
      );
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

      // Standard payments repay 192 cents per swipe; the two-cent excess repays one more cent on swipe zero.
      const updatedSwipes = openSwipes.map((_, index) => createSwipe(index, swipeAmount, index === 0 ? 9_807 : 9_808));
      const returnedSwipes = await ledger.callStatic.repay(merchantId, openSwipes, repayAmount);
      expect(returnedSwipes.length).to.equal(updatedSwipes.length);
      returnedSwipes.forEach((packed, index) => expect(packed).to.equal(updatedSwipes[index]));

      const res = await ledger.repay(merchantId, openSwipes, repayAmount);
      const receipt = await res.wait();
      expect(receipt.status).to.equal(1);
      console.log(`Repayment gas for the 10 $100 swipes at expected payment percentage: ${receipt.gasUsed.toString()}`);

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

    it('should reject nonzero unused upper bits', async () => {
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
        ledger.repay(merchantId, [createSwipe(0, 10_000, 0)], 0),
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

    it('integration test', async () => {
      const swipeAmount = 10_000; // $100 with two decimals.
      const principalMask = BigNumber.from('0xffffffffffffffff');
      let nextSwipeIndex = 0;
      let openSwipes: BigNumber[] = [];

      function getPrincipal(packed: BigNumber): BigNumber {
        return packed.shr(88).and(principalMask);
      }

      async function addSwipes(count: number): Promise<void> {
        for (let i = 0; i < count; i++) {
          await ledger.authorizeSwipe(merchantId, swipeAmount);
          openSwipes.push(createSwipe(nextSwipeIndex++, swipeAmount));
        }
      }

      async function getStandardRepayment(): Promise<BigNumber> {
        return (await ledger.getMerchantTotalSwipePercentage(merchantId))
          .mul(verifiedWeeklyRevenue).div(base);
      }

      async function repay(amount: BigNumber): Promise<BigNumber[]> {
        const updatedSwipes = await ledger.callStatic.repay(merchantId, openSwipes, amount);
        const receipt = await (await ledger.repay(merchantId, openSwipes, amount)).wait();
        expect(receipt.status).to.equal(1);

        openSwipes = updatedSwipes.filter(packed => !getPrincipal(packed).isZero());
        await ledger.callStatic.repay(merchantId, openSwipes, 0);
        return updatedSwipes;
      }

      // 50 swipes, followed by a standard repayment using the merchant's total percentage.
      await addSwipes(50);
      expect(openSwipes.length).to.equal(50);
      await repay(await getStandardRepayment());
      expect(openSwipes.length).to.equal(50);
      openSwipes.forEach(packed => expect(getPrincipal(packed)).to.be.lt(swipeAmount));

      // Add 10 swipes, then cover the standard payments plus the oldest swipe's remaining payoff.
      await addSwipes(10);
      expect(openSwipes.length).to.equal(60);
      const standardRepayment = await getStandardRepayment();
      const oldestStandardPayment = BigNumber.from(verifiedWeeklyRevenue)
        .mul(openSwipes[0].shr(184).and(0xffffffff)).div(base);
      const oldestPrincipalAfterStandard = getPrincipal(openSwipes[0])
        .sub(oldestStandardPayment.mul(base).div(factorForNewSwipes));
      const overpayment = standardRepayment
        .add(oldestPrincipalAfterStandard.mul(factorForNewSwipes).div(base));
      expect(overpayment).to.be.gt(standardRepayment);

      const repaidSwipes = await repay(overpayment);
      const closedSwipes = repaidSwipes.filter(packed => getPrincipal(packed).isZero());
      expect(closedSwipes.length).to.equal(1);
      expect(closedSwipes[0].and(0xffffff)).to.equal(0);
      expect(openSwipes.length).to.equal(59);
      expect(openSwipes[0].and(0xffffff)).to.equal(1);

      // Add 10 more swipes and make another standard repayment with the updated open-swipes array.
      await addSwipes(10);
      expect(openSwipes.length).to.equal(69);
      expect(openSwipes[openSwipes.length - 1].and(0xffffff)).to.equal(69);
      const principalBeforeFinalRepayment = openSwipes.map(getPrincipal);
      await repay(await getStandardRepayment());
      expect(openSwipes.length).to.equal(69);
      openSwipes.forEach((packed, i) => {
        expect(packed.and(0xffffff)).to.equal(i + 1);
        expect(getPrincipal(packed)).to.be.lt(principalBeforeFinalRepayment[i]);
      });
    });

    it('should measure repayment gas for a configurable number of $1 swipes', async () => {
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
      const gasPriceWei = 24_946_896;
      let wethUsd = 1_546.99; // CoinGecko snapshot, 2026-12-04 20:00 UTC.

      const feeEth = utils.formatEther(receipt.gasUsed.mul(gasPriceWei));
      const feeUsd = Number(feeEth) * wethUsd;
      const gasUsed = receipt.gasUsed.toNumber().toLocaleString('en-US');
      console.log(`${numberOfSwipes} swipes -> ${gasUsed} gas -> $${feeUsd.toFixed(3)}`);
    });
  });
});
