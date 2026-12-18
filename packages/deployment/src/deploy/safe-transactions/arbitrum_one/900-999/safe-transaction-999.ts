import { assertHardhatInvariant } from 'hardhat/internal/core/errors';
import { LiquidatorProxyV1__factory, RegistryProxy__factory } from '../../../../../../base/src/types';
import { getRegistryProxyConstructorParams } from '../../../../../../base/src/utils/constructors/dolomite';
import { getAndCheckSpecificNetwork } from '../../../../../../base/src/utils/dolomite-utils';
import { Network } from '../../../../../../base/src/utils/no-deps-constants';
import { getRealLatestBlockNumber } from '../../../../../../base/test/utils';
import { setupCoreProtocol } from '../../../../../../base/test/utils/setup';
import { deployContractAndSave } from '../../../../utils/deploy-utils';
import { doDryRunAndCheckDeployment, DryRunOutput, EncodedTransaction } from '../../../../utils/dry-run-utils';
import { encodeSetGlobalOperator } from '../../../../utils/encoding/dolomite-margin-core-encoder-utils';
import getScriptName from '../../../../utils/get-script-name';

const LIQUIDATOR_PROXY_V1_WITH_AMM_ADDRESS = '0xF61A26FF162685c22b880E568f607D0aEB41f1f2';
const LIQUIDATOR_PROXY_V2_WITH_EXTERNAL_LIQUIDITY_ADDRESS = '0xCC24cAA605375c011a4F7E6BE7f6C2a3e377F368';
const LIQUIDATOR_PROXY_V3_WITH_LIQUIDITY_TOKEN_ADDRESS = '0x0c35882B90bc7Da4d499553A8C681Ce4e17fCC02';

/**
 * This script encodes the following transactions:
 * - Remove old liquidators as global operators
 * - Deploy LiquidatorProxyV1 behind a RegistryProxy and add the proxy as a global operator
 */
async function main(): Promise<DryRunOutput<Network.ArbitrumOne>> {
  const network = await getAndCheckSpecificNetwork(Network.ArbitrumOne);
  const core = await setupCoreProtocol({ network, blockNumber: await getRealLatestBlockNumber(true, network) });

  const liquidatorProxyV1ImplementationAddress = await deployContractAndSave(
    'LiquidatorProxyV1',
    [
      core.config.network,
      core.liquidatorAssetRegistry.address,
      core.dolomiteRegistry.address,
      core.dolomiteMargin.address,
    ],
    'LiquidatorProxyV1ImplementationV1',
  );
  const liquidatorProxyV1Implementation = LiquidatorProxyV1__factory.connect(
    liquidatorProxyV1ImplementationAddress,
    core.hhUser1,
  );
  const initializationCalldata = await liquidatorProxyV1Implementation.populateTransaction.initialize();
  const liquidatorProxyV1Address = await deployContractAndSave(
    'RegistryProxy',
    getRegistryProxyConstructorParams(
      liquidatorProxyV1ImplementationAddress,
      initializationCalldata.data!,
      core.dolomiteMargin,
    ),
    'LiquidatorProxyV1',
  );
  const liquidatorProxyV1 = RegistryProxy__factory.connect(liquidatorProxyV1Address, core.hhUser1);
  const transactions: EncodedTransaction[] = [
    await encodeSetGlobalOperator(core, LIQUIDATOR_PROXY_V1_WITH_AMM_ADDRESS, false),
    await encodeSetGlobalOperator(core, LIQUIDATOR_PROXY_V2_WITH_EXTERNAL_LIQUIDITY_ADDRESS, false),
    await encodeSetGlobalOperator(core, LIQUIDATOR_PROXY_V3_WITH_LIQUIDITY_TOKEN_ADDRESS, false),
    await encodeSetGlobalOperator(core, liquidatorProxyV1Address, true),
  ];

  return {
    core,
    scriptName: getScriptName(__filename),
    upload: {
      transactions,
      chainId: network,
      addExecuteImmediatelyTransactions: true,
      version: '1.0',
      meta: {
        txBuilderVersion: '1.16.5',
        name: __filename,
      },
    },
    invariants: async () => {
      assertHardhatInvariant(
        (await liquidatorProxyV1.implementation()) === liquidatorProxyV1ImplementationAddress,
        'Liquidator proxy V1 must use the expected implementation',
      );
      assertHardhatInvariant(
        !(await core.dolomiteMargin.getIsGlobalOperator(LIQUIDATOR_PROXY_V1_WITH_AMM_ADDRESS)),
        'Old liquidator should not be global operator',
      );
      assertHardhatInvariant(
        !(await core.dolomiteMargin.getIsGlobalOperator(LIQUIDATOR_PROXY_V2_WITH_EXTERNAL_LIQUIDITY_ADDRESS)),
        'Old liquidator should not be global operator',
      );
      assertHardhatInvariant(
        !(await core.dolomiteMargin.getIsGlobalOperator(LIQUIDATOR_PROXY_V3_WITH_LIQUIDITY_TOKEN_ADDRESS)),
        'Old liquidator should not be global operator',
      );
      assertHardhatInvariant(
        await core.dolomiteMargin.getIsGlobalOperator(liquidatorProxyV1Address),
        'Liquidator proxy V1 must be a global operator',
      );
    },
  };
}

doDryRunAndCheckDeployment(main);
