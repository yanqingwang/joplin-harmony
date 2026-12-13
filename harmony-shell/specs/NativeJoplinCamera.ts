import type { TurboModule } from 'react-native/Libraries/TurboModule/RCTExport';
import { TurboModuleRegistry } from 'react-native';

// Implemented by harmony/entry/src/main/ets/joplin/JoplinCameraModule.ets.
// Opens the HarmonyOS system camera picker so the app can take photos without
// requesting the camera permission itself. Returns a sandbox file path.
export interface Spec extends TurboModule {
	takePhoto(facingFront: boolean): Promise<string>;
}

export default TurboModuleRegistry.getEnforcing<Spec>('JoplinCamera');
