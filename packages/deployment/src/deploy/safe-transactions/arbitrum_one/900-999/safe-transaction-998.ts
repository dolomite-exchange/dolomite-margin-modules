import { assertHardhatInvariant } from 'hardhat/internal/core/errors';
import { getAndCheckSpecificNetwork } from 'packages/base/src/utils/dolomite-utils';
import { Network } from 'packages/base/src/utils/no-deps-constants';
import { getRealLatestBlockNumber } from 'packages/base/test/utils';
import { setupCoreProtocol } from 'packages/base/test/utils/setup';
import { IsolationModeVaultType } from 'packages/deployment/src/deploy/isolation-mode/isolation-mode-helpers';
import {
  doDryRunAndCheckDeployment,
  DryRunOutput,
  EncodedTransaction,
} from 'packages/deployment/src/utils/dry-run-utils';
import getScriptName from 'packages/deployment/src/utils/get-script-name';

/**
 * This script deploys and upgrades all deployed GMX V2 and GLV vaults on Arbitrum.
 */
async function main(): Promise<DryRunOutput<Network.ArbitrumOne>> {
  const network = await getAndCheckSpecificNetwork(Network.ArbitrumOne);
  const core = await setupCoreProtocol({ network, blockNumber: await getRealLatestBlockNumber(true, network) });

  const transactions: EncodedTransaction[] = [];
  for (const deployedVault of core.deployedVaults) {
    if (
      deployedVault.vaultType === IsolationModeVaultType.GmxV2
      || deployedVault.vaultType === IsolationModeVaultType.GLV
    ) {
      transactions.push(await deployedVault.deployNewVaultAndEncodeUpgradeTransaction(core, {}));
    }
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
        if (
          deployedVault.vaultType === IsolationModeVaultType.GmxV2
          || deployedVault.vaultType === IsolationModeVaultType.GLV
        ) {
          assertHardhatInvariant(
            (await deployedVault.factory.userVaultImplementation()) === deployedVault.implementationAddress,
            `Invalid vault implementation: market ${deployedVault.marketId} (${deployedVault.contractName})`,
          );
        }
      }
    },
  };
}

doDryRunAndCheckDeployment(main);
