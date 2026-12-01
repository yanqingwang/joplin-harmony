import type { TurboModule } from 'react-native/Libraries/TurboModule/RCTExport';
import { TurboModuleRegistry } from 'react-native';

// Implemented by harmony/entry/src/main/ets/joplin/JoplinI18nModule.ets.
// getLocales() returns a JSON array of { countryCode, languageCode, languageTag, isRTL }.
export interface Spec extends TurboModule {
	getLocales(): string;
}

export default TurboModuleRegistry.getEnforcing<Spec>('JoplinI18n');
