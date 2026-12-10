import type { TurboModule } from 'react-native/Libraries/TurboModule/RCTExport';
import { TurboModuleRegistry } from 'react-native';

// Implemented by harmony/entry/src/main/ets/joplin/JoplinSystemBarsModule.ets.
// Applies the Joplin theme colour to the HarmonyOS status/navigation bars so
// they blend with the page instead of staying white in dark mode.
export interface Spec extends TurboModule {
	setThemeBackground(backgroundColor: string, isDark: boolean, followsSystem: boolean): void;
	getStartupTheme(): string;
}

export default TurboModuleRegistry.getEnforcing<Spec>('JoplinSystemBars');
