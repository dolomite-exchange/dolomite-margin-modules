import { assertHardhatInvariant } from 'hardhat/internal/core/errors';
import { getAndCheckSpecificNetwork } from 'packages/base/src/utils/dolomite-utils';
import { Network } from 'packages/base/src/utils/no-deps-constants';
import { getRealLatestBlockNumber } from 'packages/base/test/utils';
import { setupCoreProtocol } from 'packages/base/test/utils/setup';
import {
  doDryRunAndCheckDeployment,
  DryRunOutput,
  EncodedTransaction,
} from 'packages/deployment/src/utils/dry-run-utils';
import getScriptName from 'packages/deployment/src/utils/get-script-name';

/**
 * This script encodes the following transactions:
 * - Removes the generic trader router and borrow position router as a token converter for iso mode markets
 */
async function main(): Promise<DryRunOutput<Network.ArbitrumOne>> {
  const network = await getAndCheckSpecificNetwork(Network.ArbitrumOne);
  const core = await setupCoreProtocol({ network, blockNumber: await getRealLatestBlockNumber(true, network) });

  const transactions: EncodedTransaction[] = [];

  for (const deployedVault of core.deployedVaults) {
    transactions.push(
      await deployedVault.encodeSetTrustedTokenConverter(core, core.borrowPositionRouter.address, false),
      await deployedVault.encodeSetTrustedTokenConverter(core, core.genericTraderRouter.address, false),
    );
  }

  return {
    core,
    scriptName: getScriptName(__filename),
    upload: {
      transactions,
      addExecuteImmediatelyTransactions: true,
      chainId: network,
    },
    invariants: async () => {
      for (const deployedVault of core.deployedVaults) {
        assertHardhatInvariant(
          !(await deployedVault.factory.isTokenConverterTrusted(core.borrowPositionRouter.address)),
          `Borrow position router still trusted: market ${deployedVault.marketId} (${deployedVault.contractName})`,
        );
        assertHardhatInvariant(
          !(await deployedVault.factory.isTokenConverterTrusted(core.genericTraderRouter.address)),
          `Generic trader router still trusted: market ${deployedVault.marketId} (${deployedVault.contractName})`,
        );
      }
    },
  };
}

doDryRunAndCheckDeployment(main);
