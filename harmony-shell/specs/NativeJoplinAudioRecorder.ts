import type { TurboModule } from 'react-native/Libraries/TurboModule/RCTExport';
import { TurboModuleRegistry } from 'react-native';

// Implemented by harmony/entry/src/main/ets/joplin/JoplinAudioRecorderModule.ets.
// prepare() returns the sandbox path of the recording file, stop() returns it
// once recording has finished.
export interface Spec extends TurboModule {
	hasPermission(): Promise<boolean>;
	requestPermission(): Promise<boolean>;
	prepare(): Promise<string>;
	start(): Promise<void>;
	stop(): Promise<string>;
}

export default TurboModuleRegistry.getEnforcing<Spec>('JoplinAudioRecorder');
