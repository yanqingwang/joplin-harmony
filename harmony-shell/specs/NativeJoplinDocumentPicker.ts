import type { TurboModule } from 'react-native/Libraries/TurboModule/RCTExport';
import { TurboModuleRegistry } from 'react-native';

// Implemented by harmony/entry/src/main/ets/joplin/JoplinDocumentPickerModule.ets.
// pick() returns a JSON array of { uri, name, type } copied into the app cache.
export interface Spec extends TurboModule {
	pick(multiple: boolean, maxCount: number): Promise<string>;
}

export default TurboModuleRegistry.getEnforcing<Spec>('JoplinDocumentPicker');
