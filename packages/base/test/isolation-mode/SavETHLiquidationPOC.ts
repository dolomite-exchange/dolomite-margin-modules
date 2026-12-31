import { BigNumber } from 'ethers';
import { parseEther } from 'ethers/lib/utils';
import { MAX_UINT_256_BI, Network, ZERO_BI } from '../../src/utils/no-deps-constants';
import { revertToSnapshotAndCapture, snapshot } from '../utils';
import { CoreProtocolArbitrumOne } from '../utils/core-protocols/core-protocol-arbitrum-one';
import { setupCoreProtocol } from '../utils/setup';
import { getLiquidateIsolationModeZapPath } from '../utils/zap-utils';

const savETHFactoryAddress = '0x51Bc8E41cBEc0AA97EC07C73597829c70b2eED46';
const vaultAddressHoldingToken = '0xcD518b638cf13b1D34254450D6a04B99e1A61A5d';
const accountNumber = BigNumber.from('53264919444065800630378449995957791948804378668562658363339934982136627737463');

describe('SavUSDIsolationModeLiquidation', () => {
  let core: CoreProtocolArbitrumOne;
  let snapshotId: string;

  before(async () => {
    core = await setupCoreProtocol({
      blockNumber: 529_505_000,
      network: Network.ArbitrumOne
    });

    snapshotId = await snapshot();
  });

  beforeEach(async () => {
    snapshotId = await revertToSnapshotAndCapture(snapshotId);
  });

  it.only('should liquidate the USDC debt after the dsavUSD price drops', async () => {
    const currentPrice = await core.dolomiteMargin.getMarketPrice(core.marketIds.dSavEth);
    await core.testEcosystem?.testPriceOracle.setPrice(savETHFactoryAddress, currentPrice.value.div(6).mul(5));
    await core.dolomiteMargin.connect(core.governance).ownerSetPriceOracle(core.marketIds.dSavEth, core.testEcosystem!.testPriceOracle.address);

    // console.log(await core.dolomiteMargin.getAccountValues({ owner: vaultAddressHoldingToken, number: accountNumber }));

    // await core.liquidatorAssetRegistry.ownerAddLiquidatorToAssetWhitelist(core.marketIds.dSavEth, core.liquidatorProxyV6.address);
    // await core.liquidatorProxyV6.ownerSetMarketToPartialLiquidationSupported([core.marketIds.dSavEth], [true]);

      const zapParams = await getLiquidateIsolationModeZapPath(
        [core.marketIds.dSavEth, core.marketIds.savEth, core.marketIds.weth],
        [MAX_UINT_256_BI, parseEther('1702'), parseEther('1350')],
        { address: '0x991c93eeC7956FffaA9ad2Bccc415A0Bb27E6826' } as any,
        core,
      );
      await core.liquidatorProxyV6.connect(core.hhUser2).liquidate({
        solidAccount: { owner: core.hhUser2.address, number: 0 },
        liquidAccount: { owner: vaultAddressHoldingToken, number: accountNumber },
        marketIdsPath: zapParams.marketIdsPath,
        inputAmountWei: zapParams.inputAmountWei,
        minOutputAmountWei: MAX_UINT_256_BI,
        tradersPath: zapParams.tradersPath,
        makerAccounts: zapParams.makerAccounts,
        expirationTimestamp: ZERO_BI,
        withdrawAllReward: false,
      });
  });
});
