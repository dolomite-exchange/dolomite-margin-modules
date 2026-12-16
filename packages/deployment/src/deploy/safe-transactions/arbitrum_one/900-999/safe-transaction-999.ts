import { assertHardhatInvariant } from 'hardhat/internal/core/errors';
import { getAndCheckSpecificNetwork } from '../../../../../../base/src/utils/dolomite-utils';
import { Network } from '../../../../../../base/src/utils/no-deps-constants';
import { getRealLatestBlockNumber } from '../../../../../../base/test/utils';
import { setupCoreProtocol } from '../../../../../../base/test/utils/setup';
import { prettyPrintEncodedDataWithTypeSafety } from '../../../../utils/encoding/base-encoder-utils';
import { doDryRunAndCheckDeployment, DryRunOutput, EncodedTransaction } from '../../../../utils/dry-run-utils';
import getScriptName from '../../../../utils/get-script-name';
import { encodeSetGlobalOperator } from 'packages/deployment/src/utils/encoding/dolomite-margin-core-encoder-utils';
import {
  deployContractAndSave,
  getMaxDeploymentVersionNameByDeploymentKey,
} from 'packages/deployment/src/utils/deploy-utils';
import { parseEther } from 'ethers/lib/utils';
import { RegistryProxy__factory } from 'packages/base/src/types';

const LIQUIDATOR_PROXY_V1_WITH_AMM_ADDRESS = '0xF61A26FF162685c22b880E568f607D0aEB41f1f2';
const LIQUIDATOR_PROXY_V2_WITH_EXTERNAL_LIQUIDITY_ADDRESS = '0xCC24cAA605375c011a4F7E6BE7f6C2a3e377F368';
const LIQUIDATOR_PROXY_V3_WITH_LIQUIDITY_TOKEN_ADDRESS = '0x0c35882B90bc7Da4d499553A8C681Ce4e17fCC02';

const PARTIAL_LIQUIDATION_THRESHOLD = parseEther('.95');
const DOLOMITE_RAKE = parseEther('.1');

/**
 * This script encodes the following transactions:
 * - Deploy a new DolomiteRegistry implementation and upgrade the registry proxy
 * - Set the partial liquidation threshold and Dolomite rake
 * - Deploy a new LiquidatorProxyV6 implementation and upgrade its proxy
 * - Remove old liquidators as global operators
 * - Deploy LiquidatorProxyV1 and add it as a global operator
 */
async function main(): Promise<DryRunOutput<Network.ArbitrumOne>> {
  const network = await getAndCheckSpecificNetwork(Network.ArbitrumOne);
  const core = await setupCoreProtocol({ network, blockNumber: await getRealLatestBlockNumber(true, network) });

  const dolomiteRegistryImplementationAddress = await deployContractAndSave(
    'DolomiteRegistryImplementation',
    [],
    getMaxDeploymentVersionNameByDeploymentKey('DolomiteRegistryImplementation', 17),
  );
  const liquidatorProxyLibAddress = await deployContractAndSave(
    'LiquidatorProxyLib',
    [],
    getMaxDeploymentVersionNameByDeploymentKey('LiquidatorProxyLib', 1),
  );
  const liquidatorProxyV6ImplementationAddress = await deployContractAndSave(
    'LiquidatorProxyV6',
    [
      network,
      core.expiry.address,
      core.dolomiteMargin.address,
      core.dolomiteRegistry.address,
      core.liquidatorAssetRegistry.address,
    ],
    getMaxDeploymentVersionNameByDeploymentKey('LiquidatorProxyV6Implementation', 3),
    { ...core.libraries.genericTraderProxyV2Lib, LiquidatorProxyLib: liquidatorProxyLibAddress },
  );

  const liquidatorProxyV1Address = await deployContractAndSave(
    'LiquidatorProxyV1',
    [
      core.config.network,
      core.liquidatorAssetRegistry.address,
      core.dolomiteRegistry.address,
      core.dolomiteMargin.address,
    ],
  );
  const liquidatorProxyV6RegistryProxy = RegistryProxy__factory.connect(
    core.liquidatorProxyV6.address,
    core.hhUser1,
  );

  const transactions: EncodedTransaction[] = [
    await prettyPrintEncodedDataWithTypeSafety(
      core,
      core,
      'dolomiteRegistryProxy',
      'upgradeTo',
      [dolomiteRegistryImplementationAddress],
    ),
    await prettyPrintEncodedDataWithTypeSafety(
      core,
      core,
      'dolomiteRegistry',
      'ownerSetPartialLiquidationThreshold',
      [{ value: PARTIAL_LIQUIDATION_THRESHOLD }],
    ),
    await prettyPrintEncodedDataWithTypeSafety(
      core,
      core,
      'dolomiteRegistry',
      'ownerSetDolomiteRake',
      [{ value: DOLOMITE_RAKE }],
    ),
    await prettyPrintEncodedDataWithTypeSafety(
      core,
      { liquidatorProxy: liquidatorProxyV6RegistryProxy },
      'liquidatorProxy',
      'upgradeTo',
      [liquidatorProxyV6ImplementationAddress],
    ),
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
        (await core.dolomiteRegistryProxy.implementation()) === dolomiteRegistryImplementationAddress,
        'Invalid dolomite registry implementation',
      );
      assertHardhatInvariant(
        (await liquidatorProxyV6RegistryProxy.implementation()) === liquidatorProxyV6ImplementationAddress,
        'Invalid liquidator proxy V6 implementation',
      );
      assertHardhatInvariant(
        (await core.dolomiteRegistry.partialLiquidationThreshold()).value.eq(PARTIAL_LIQUIDATION_THRESHOLD),
        'Invalid partial liquidation threshold',
      );
      assertHardhatInvariant(
        (await core.dolomiteRegistry.dolomiteRake()).value.eq(DOLOMITE_RAKE),
        'Invalid dolomite rake',
      );
      assertHardhatInvariant(
        (await core.liquidatorProxyV6.partialLiquidationThreshold()).value.eq(PARTIAL_LIQUIDATION_THRESHOLD),
        'Invalid liquidator proxy V6 partial liquidation threshold',
      );
      assertHardhatInvariant(
        (await core.liquidatorProxyV6.dolomiteRake()).value.eq(DOLOMITE_RAKE),
        'Invalid liquidator proxy V6 dolomite rake',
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
