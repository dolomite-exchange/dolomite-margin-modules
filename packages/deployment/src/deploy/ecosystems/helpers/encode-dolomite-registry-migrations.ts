import CoreDeployments from '@dolomite-margin/dist/migrations/deployed.json';
import {
  GenericTraderProxyV2,
  IDolomiteRegistry,
  IIsolationModeTokenVaultV1__factory,
  ILiquidatorProxyV6,
  RegistryProxy,
} from 'packages/base/src/types';
import { isArraysEqual } from 'packages/base/src/utils';
import { DOLOMITE_RAKE_PERCENTAGE, PARTIAL_LIQUIDATION_THRESHOLD } from '../../../../../base/src/utils/constants';
import { DolomiteNetwork } from '../../../../../base/src/utils/no-deps-constants';
import { CoreProtocolType } from '../../../../../base/test/utils/setup';
import { ModuleDeployments } from '../../../utils';
import { EncodedTransaction } from '../../../utils/dry-run-utils';
import { prettyPrintEncodedDataWithTypeSafety } from '../../../utils/encoding/base-encoder-utils';
import { encodeSetGlobalOperatorIfNecessary } from '../../../utils/encoding/dolomite-margin-core-encoder-utils';

export async function encodeDolomiteRegistryMigrations<T extends DolomiteNetwork>(
  dolomiteRegistry: IDolomiteRegistry,
  dolomiteRegistryProxy: RegistryProxy,
  borrowPositionProxyAddress: string,
  depositWithdrawalRouterProxyAddress: string,
  dolomiteAccountRegistryProxy: RegistryProxy,
  dolomiteMigratorAddress: string,
  genericTraderProxyV2: GenericTraderProxyV2,
  liquidatorProxyV6: ILiquidatorProxyV6,
  oracleAggregatorAddress: string,
  registryImplementationAddress: string,
  transactions: EncodedTransaction[],
  core: CoreProtocolType<T>,
) {
  if ((await dolomiteRegistryProxy.implementation()) !== registryImplementationAddress) {
    transactions.push(
      await prettyPrintEncodedDataWithTypeSafety(
        core,
        { dolomiteRegistryProxy },
        'dolomiteRegistryProxy',
        'upgradeTo',
        [registryImplementationAddress],
      ),
    );
  }

  let needsRegistryDolomiteAccountRegistryEncoding = true;
  try {
    const foundDolomiteAccountRegistryAddress = await dolomiteRegistry.dolomiteAccountRegistry();
    needsRegistryDolomiteAccountRegistryEncoding =
      foundDolomiteAccountRegistryAddress !== dolomiteAccountRegistryProxy.address;
  } catch (e) {}
  if (needsRegistryDolomiteAccountRegistryEncoding) {
    transactions.push(
      await prettyPrintEncodedDataWithTypeSafety(
        core,
        { dolomiteRegistry },
        'dolomiteRegistry',
        'ownerSetDolomiteAccountRegistry',
        [dolomiteAccountRegistryProxy.address],
      ),
    );
  }

  let needsRegistryBorrowPositionProxyEncoding = true;
  try {
    const foundBorrowPositionProxyAddress = await dolomiteRegistry.borrowPositionProxy();
    needsRegistryBorrowPositionProxyEncoding = foundBorrowPositionProxyAddress !== borrowPositionProxyAddress;
  } catch (e) {}
  if (needsRegistryBorrowPositionProxyEncoding) {
    transactions.push(
      await prettyPrintEncodedDataWithTypeSafety(
        core,
        { dolomiteRegistry },
        'dolomiteRegistry',
        'ownerSetBorrowPositionProxy',
        [borrowPositionProxyAddress],
      ),
    );
  }

  let needsRegistryDepositWithdrawalRouterEncoding = true;
  try {
    const foundDepositWithdrawalRouter = await dolomiteRegistry.depositWithdrawalRouter();
    needsRegistryDepositWithdrawalRouterEncoding = foundDepositWithdrawalRouter !== depositWithdrawalRouterProxyAddress;
  } catch (e) {}
  if (needsRegistryDepositWithdrawalRouterEncoding) {
    transactions.push(
      await prettyPrintEncodedDataWithTypeSafety(
        core,
        { dolomiteRegistry },
        'dolomiteRegistry',
        'ownerSetDepositWithdrawalRouter',
        [depositWithdrawalRouterProxyAddress],
      ),
    );
  }

  let needsRegistryGenericTraderProxyV2Encoding = true;
  try {
    const foundGenericTraderProxyV2Address = await dolomiteRegistry.genericTraderProxy();
    needsRegistryGenericTraderProxyV2Encoding = foundGenericTraderProxyV2Address !== genericTraderProxyV2.address;
  } catch (e) {}
  if (needsRegistryGenericTraderProxyV2Encoding) {
    transactions.push(
      await prettyPrintEncodedDataWithTypeSafety(
        core,
        { dolomiteRegistry },
        'dolomiteRegistry',
        'ownerSetGenericTraderProxy',
        [genericTraderProxyV2.address],
      ),
    );
  }

  let needsTreasuryEncoding = true;
  try {
    const foundTreasury = await dolomiteRegistry.treasury();
    needsTreasuryEncoding = foundTreasury !== core.gnosisSafeAddress;
  } catch (e) {}
  if (needsTreasuryEncoding) {
    transactions.push(
      await prettyPrintEncodedDataWithTypeSafety(core, { dolomiteRegistry }, 'dolomiteRegistry', 'ownerSetTreasury', [
        core.gnosisSafeAddress,
      ]),
    );
  }

  let needsDaoEncoding = true;
  try {
    const foundDao = await dolomiteRegistry.dao();
    needsDaoEncoding = foundDao !== core.daoAddress;
  } catch (e) {}
  if (needsDaoEncoding) {
    transactions.push(
      await prettyPrintEncodedDataWithTypeSafety(core, { dolomiteRegistry }, 'dolomiteRegistry', 'ownerSetDao', [
        core.daoAddress,
      ]),
    );
  }

  let needsFeeAgentEncoding = true;
  try {
    const foundDao = await dolomiteRegistry.feeAgent();
    needsFeeAgentEncoding = foundDao !== core.feeAgentAddress;
  } catch (e) {}
  if (needsFeeAgentEncoding) {
    transactions.push(
      await prettyPrintEncodedDataWithTypeSafety(core, { dolomiteRegistry }, 'dolomiteRegistry', 'ownerSetFeeAgent', [
        core.feeAgentAddress,
      ]),
    );
  }

  let needsDolomiteRakeEncoding = true;
  try {
    const foundDolomiteRake = await dolomiteRegistry.dolomiteRake();
    needsDolomiteRakeEncoding = !foundDolomiteRake.value.eq(DOLOMITE_RAKE_PERCENTAGE);
  } catch (e) {}
  if (needsDolomiteRakeEncoding) {
    transactions.push(
      await prettyPrintEncodedDataWithTypeSafety(
        core,
        { dolomiteRegistry },
        'dolomiteRegistry',
        'ownerSetDolomiteRake',
        [{ value: DOLOMITE_RAKE_PERCENTAGE }],
      ),
    );
  }

  let needsPartialLiquidationThresholdEncoding = true;
  try {
    const foundPartialLiquidationThreshold = await dolomiteRegistry.partialLiquidationThreshold();
    needsPartialLiquidationThresholdEncoding =
      !foundPartialLiquidationThreshold.value.eq(PARTIAL_LIQUIDATION_THRESHOLD);
  } catch (e) {}
  if (needsPartialLiquidationThresholdEncoding) {
    transactions.push(
      await prettyPrintEncodedDataWithTypeSafety(
        core,
        { dolomiteRegistry },
        'dolomiteRegistry',
        'ownerSetPartialLiquidationThreshold',
        [{ value: PARTIAL_LIQUIDATION_THRESHOLD }],
      ),
    );
  }

  transactions.push(
    ...(await encodeSetGlobalOperatorIfNecessary(
      core,
      CoreDeployments.GenericTraderProxyV1[core.network].address,
      false,
    )),
    ...(await encodeSetGlobalOperatorIfNecessary(core, genericTraderProxyV2, true)),
    ...(await encodeSetGlobalOperatorIfNecessary(core, liquidatorProxyV6, true)),
  );

  const liquidatorsToDisable: (string | undefined)[] = [
    CoreDeployments.LiquidatorProxyV1[core.network].address,
    CoreDeployments.LiquidatorProxyV4WithGenericTrader[core.network].address,
    (ModuleDeployments.LiquidatorProxyV4WithGenericTraderOld as any)[core.network]?.address,
    (ModuleDeployments.LiquidatorProxyV5 as any)[core.network]?.address,
    (ModuleDeployments.IsolationModeFreezableLiquidatorProxyV1 as any)[core.network]?.address,
    (ModuleDeployments.IsolationModeFreezableLiquidatorProxyV2 as any)[core.network]?.address,
  ];
  for (const liquidator of liquidatorsToDisable) {
    if (liquidator) {
      transactions.push(...(await encodeSetGlobalOperatorIfNecessary(core, liquidator, false)));
    }
  }

  let needsRegistryMigratorEncoding = true;
  try {
    const foundDolomiteMigratorAddress = await dolomiteRegistry.dolomiteMigrator();
    needsRegistryMigratorEncoding = foundDolomiteMigratorAddress !== dolomiteMigratorAddress;
  } catch (e) {}
  if (needsRegistryMigratorEncoding) {
    transactions.push(
      await prettyPrintEncodedDataWithTypeSafety(
        core,
        { dolomiteRegistry },
        'dolomiteRegistry',
        'ownerSetDolomiteMigrator',
        [dolomiteMigratorAddress],
      ),
    );
  }

  let needsRegistryOracleAggregatorEncoding = true;
  try {
    const foundOracleAggregatorAddress = await dolomiteRegistry.oracleAggregator();
    needsRegistryOracleAggregatorEncoding = foundOracleAggregatorAddress !== oracleAggregatorAddress;
  } catch (e) {}

  if (needsRegistryOracleAggregatorEncoding) {
    transactions.push(
      await prettyPrintEncodedDataWithTypeSafety(
        core,
        { dolomiteRegistry },
        'dolomiteRegistry',
        'ownerSetOracleAggregator',
        [oracleAggregatorAddress],
      ),
    );
  }

  let selectors: string[];
  try {
    selectors = await dolomiteRegistry.isolationModeMulticallFunctions();
  } catch (e) {
    selectors = [];
  }
  const functionNames = [
    'depositIntoVaultForDolomiteMargin',
    'withdrawFromVaultForDolomiteMargin',
    'openBorrowPosition',
    'openMarginPosition',
    'transferIntoPositionWithUnderlyingToken',
    'transferIntoPositionWithOtherToken',
    'transferFromPositionWithUnderlyingToken',
    'transferFromPositionWithOtherToken',
    'swapExactInputForOutput',
    'closeBorrowPositionWithUnderlyingVaultToken',
    'closeBorrowPositionWithOtherTokens',
  ];
  const expectedSelectors = functionNames
    .map((name) => IIsolationModeTokenVaultV1__factory.createInterface().getSighash(name))
    .sort((a, b) => parseInt(a, 16) - parseInt(b, 16));
  if (!isArraysEqual(selectors, expectedSelectors)) {
    transactions.push(
      await prettyPrintEncodedDataWithTypeSafety(
        core,
        { dolomiteRegistry },
        'dolomiteRegistry',
        'ownerSetIsolationModeMulticallFunctions',
        [expectedSelectors],
      ),
    );
  }
}
