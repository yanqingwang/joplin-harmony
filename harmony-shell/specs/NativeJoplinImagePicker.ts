import type { TurboModule } from 'react-native/Libraries/TurboModule/RCTExport';
import { TurboModuleRegistry } from 'react-native';

// Implemented by harmony/entry/src/main/ets/joplin/JoplinImagePickerModule.ets.
// pickImages() returns a JSON array of { uri, fileName, type } copied into the app cache.
export interface Spec extends TurboModule {
	pickImages(maxCount: number): Promise<string>;
}

export default TurboModuleRegistry.getEnforcing<Spec>('JoplinImagePicker');
