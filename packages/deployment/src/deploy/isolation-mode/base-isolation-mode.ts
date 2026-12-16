import { Network } from 'packages/base/src/utils/no-deps-constants';
import { DeployedVaultInformation } from './isolation-mode-helpers';

const network = Network.Base;

export const marketToIsolationModeVaultInfoBase: Record<number, DeployedVaultInformation> = {};
