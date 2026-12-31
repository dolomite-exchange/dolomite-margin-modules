import { parseEther } from 'ethers/lib/utils';
import { CamelotV3PriceOracleWithModifiers__factory, IAlgebraV3Pool__factory } from 'packages/oracles/src/types';
import { GRAIL_USDC_V3_POOL_MAP } from '../../../../../../base/src/utils/constants';
import { getAndCheckSpecificNetwork } from '../../../../../../base/src/utils/dolomite-utils';
import { Network, ONE_BI } from '../../../../../../base/src/utils/no-deps-constants';
import { getRealLatestBlockNumber } from '../../../../../../base/test/utils';
import { setupCoreProtocol } from '../../../../../../base/test/utils/setup';
import { deployContractAndSave } from '../../../../utils/deploy-utils';
import { doDryRunAndCheckDeployment, DryRunOutput, EncodedTransaction } from '../../../../utils/dry-run-utils';
import { encodeSetSupplyCap } from '../../../../utils/encoding/dolomite-margin-core-encoder-utils';
import {
  encodeInsertCamelotTwapV3Oracle,
  encodeInsertConstantPriceOracleV3,
} from '../../../../utils/encoding/oracle-encoder-utils';
import getScriptName from '../../../../utils/get-script-name';
import { printPriceForVisualCheck } from '../../../../utils/invariant-utils';

const THIRTY_MINS = 60 * 30;

/**
 * This script encodes the following transactions:
 * - Deploys CamelotPriceOracleWithModifiers
 * - Pauses DPX
 * - Updates oracles for JONES, PREMIA, and GRAIL
 */
async function main(): Promise<DryRunOutput<Network.ArbitrumOne>> {
  const network = await getAndCheckSpecificNetwork(Network.ArbitrumOne);
  const core = await setupCoreProtocol({
    network,
    blockNumber: await getRealLatestBlockNumber(true, network),
  });

  const camelotWithModifiersAddress = await deployContractAndSave(
    'CamelotV3PriceOracleWithModifiers',
    [core.dolomiteRegistry.address, core.dolomiteMargin.address],
    'CamelotTWAPPriceOracleV3WithModifiersV1',
  );
  await deployContractAndSave(
    'PancakeV3PriceOracleWithModifiers',
    [core.dolomiteRegistry.address, core.dolomiteMargin.address],
    'UniswapTWAPPriceOracleV3WithModifiersV1',
  );
  (core as any).camelotTwapPriceOracleV3 = CamelotV3PriceOracleWithModifiers__factory.connect(
    camelotWithModifiersAddress,
    core.hhUser1,
  );

  const transactions: EncodedTransaction[] = [
    ...(await encodeInsertConstantPriceOracleV3(core, core.tokens.dpx, parseEther(`${0.000001}`), undefined)),
    ...(await encodeInsertConstantPriceOracleV3(core, core.tokens.jones, parseEther(`${0.01}`), undefined)),
    ...(await encodeInsertConstantPriceOracleV3(core, core.tokens.premia, parseEther(`${0.002}`), undefined)),
    ...(await encodeInsertCamelotTwapV3Oracle(core as any, core.tokens.grail, {
      tokenPool: IAlgebraV3Pool__factory.connect(GRAIL_USDC_V3_POOL_MAP[network], core.hhUser1),
      observationInterval: THIRTY_MINS,
      minPrice: parseEther('0.01'),
      maxPrice: parseEther('12'),
      tokenPair: core.tokens.usdc,
    })),
    await encodeSetSupplyCap(core, core.marketIds.grail, ONE_BI),
  ];

  return {
    core,
    upload: {
      transactions,
      addExecuteImmediatelyTransactions: true,
      chainId: core.network,
      version: '1.0',
      meta: {
        txBuilderVersion: '1.16.5',
        name: __filename,
      },
    },
    scriptName: getScriptName(__filename),
    invariants: async () => {
      await printPriceForVisualCheck(core, core.tokens.dpx);
      await printPriceForVisualCheck(core, core.tokens.jones);
      await printPriceForVisualCheck(core, core.tokens.premia);
      await printPriceForVisualCheck(core, core.tokens.grail);
    },
  };
}

doDryRunAndCheckDeployment(main);
