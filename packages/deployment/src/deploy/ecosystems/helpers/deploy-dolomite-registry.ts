import CoreDeployments from '@dolomite-margin/dist/migrations/deployed.json';
import {
  DolomiteRegistryImplementation__factory,
  IDolomiteAccountRegistry,
  IDolomiteRegistry__factory,
  RegistryProxy,
  RegistryProxy__factory,
} from '../../../../../base/src/types';
import {
  DOLOMITE_DAO_GNOSIS_SAFE_MAP,
  DOLOMITE_FEE_AGENT_GNOSIS_SAFE_MAP,
  GNOSIS_SAFE_MAP,
  SLIPPAGE_TOLERANCE_FOR_PAUSE_SENTINEL,
  PARTIAL_LIQUIDATION_THRESHOLD,
  DOLOMITE_RAKE_PERCENTAGE
} from '../../../../../base/src/utils/constants';
import { getRegistryProxyConstructorParams } from '../../../../../base/src/utils/constructors/dolomite';
import { DolomiteNetwork } from '../../../../../base/src/utils/no-deps-constants';
import { SignerWithAddressWithSafety } from '../../../../../base/src/utils/SignerWithAddressWithSafety';
import { DolomiteMargin } from '../../../../../base/test/utils/dolomite';
import { deployContractAndSave, getMaxDeploymentVersionNameByDeploymentKey } from '../../../utils/deploy-utils';

export async function deployDolomiteRegistry<T extends DolomiteNetwork>(
  dolomiteMargin: DolomiteMargin<T>,
  eventEmitterProxyAddress: string,
  dolomiteAccountRegistryProxy: IDolomiteAccountRegistry | RegistryProxy,
  network: DolomiteNetwork,
  hhUser1: SignerWithAddressWithSafety,
) {
  const dolomiteRegistryImplementationAddress = await deployContractAndSave(
    'DolomiteRegistryImplementation',
    [],
    getMaxDeploymentVersionNameByDeploymentKey('DolomiteRegistryImplementation', 16),
  );
  const registryImplementation = DolomiteRegistryImplementation__factory.connect(
    dolomiteRegistryImplementationAddress,
    hhUser1,
  );
  const registryImplementationCalldata = await registryImplementation.populateTransaction.initialize({
    borrowPositionProxy: CoreDeployments.BorrowPositionProxyV2[network].address,
    genericTraderProxy: CoreDeployments.GenericTraderProxyV1[network].address,
    expiry: CoreDeployments.Expiry[network].address,
    slippageToleranceForPauseSentinel: SLIPPAGE_TOLERANCE_FOR_PAUSE_SENTINEL,
    liquidatorAssetRegistry: CoreDeployments.LiquidatorAssetRegistry[network].address,
    eventEmitter: eventEmitterProxyAddress,
    dolomiteAccountRegistry: dolomiteAccountRegistryProxy.address,
    treasury: GNOSIS_SAFE_MAP[network],
    dao: DOLOMITE_DAO_GNOSIS_SAFE_MAP[network],
    feeAgent: DOLOMITE_FEE_AGENT_GNOSIS_SAFE_MAP[network],
    dolomiteRake: { value: DOLOMITE_RAKE_PERCENTAGE },
    partialLiquidationThreshold: { value: PARTIAL_LIQUIDATION_THRESHOLD },
  });
  const dolomiteRegistryAddress = await deployContractAndSave(
    'RegistryProxy',
    getRegistryProxyConstructorParams(
      dolomiteRegistryImplementationAddress,
      registryImplementationCalldata.data!,
      dolomiteMargin,
    ),
    'DolomiteRegistryProxy',
  );
  const dolomiteRegistry = IDolomiteRegistry__factory.connect(dolomiteRegistryAddress, hhUser1);
  const dolomiteRegistryProxy = RegistryProxy__factory.connect(dolomiteRegistryAddress, hhUser1);
  return {
    dolomiteRegistryImplementationAddress,
    dolomiteRegistry,
    dolomiteRegistryProxy,
  };
}
