import type { TurboModule } from 'react-native/Libraries/TurboModule/RCTExport';
import { TurboModuleRegistry } from 'react-native';

// Implemented by harmony/entry/src/main/ets/joplin/JoplinAgentModule.ets.
// runCommand() executes one command-layer JSON request and returns the JSON
// response envelope. runRpc() runs one A2A JSON-RPC frame through the same
// handler used by AgentExtensionAbility and returns a JSON array of frames.
export interface Spec extends TurboModule {
	runCommand(requestJson: string): Promise<string>;
	runRpc(requestJson: string): Promise<string>;
}

export default TurboModuleRegistry.getEnforcing<Spec>('JoplinAgent');
