/**
 * Persists the resolved Joplin theme so the UI thread can paint the status-bar
 * strip with the right colour on a cold start, before the JS bundle is up.
 *
 * The native initial colour used to follow the system colour mode, but the JS
 * theme follows the user's saved theme (which can differ when auto-detect is
 * off, or when a preferred light/dark theme is customised). That mismatch left
 * a dark strip above a light page (or vice versa) for the whole startup window,
 * which AppGallery UX 2.2.6 rejects as a "separately cut" status bar.
 */

import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';

const STORE_NAME = 'joplin_theme';
const COLOR_KEY = 'backgroundColor';
const DARK_KEY = 'isDark';

export interface JoplinNativeTheme {
  backgroundColor: string;
  isDark: boolean;
}

function getStore(context: common.UIAbilityContext): preferences.Preferences {
  return preferences.getPreferencesSync(context, { name: STORE_NAME });
}

export function saveJoplinNativeTheme(context: common.UIAbilityContext, backgroundColor: string, isDark: boolean): void {
  try {
    const store = getStore(context);
    store.putSync(COLOR_KEY, backgroundColor);
    store.putSync(DARK_KEY, isDark);
    store.flush();
  } catch (error) {
    // Persistence is best-effort; a failed write only costs the startup colour.
  }
}

// Resolves the colour the status-bar strip should have right now. The last
// theme the JS side published is authoritative: it is exactly what the JS side
// will render again on this launch (the theme setting is persisted), so painting
// it natively keeps the strip and the page identical from the first frame.
// Falls back to the system-mode equivalent on a first launch, when nothing has
// been persisted yet and the JS theme will auto-detect to the system mode.
// The JS loading/error page resolves its own background through the same rule
// (JoplinSystemBars.getStartupTheme), so the two surfaces agree even before the
// settings have loaded.
export function loadJoplinNativeTheme(context: common.UIAbilityContext, systemIsDark: boolean): JoplinNativeTheme {
  const fallback: JoplinNativeTheme = {
    backgroundColor: systemIsDark ? '#1D2024' : '#FFFFFF',
    isDark: systemIsDark,
  };
  try {
    const store = getStore(context);
    const color = store.getSync(COLOR_KEY, '') as string;
    if (color) {
      return { backgroundColor: color, isDark: store.getSync(DARK_KEY, systemIsDark) as boolean };
    }
    return fallback;
  } catch (error) {
    return fallback;
  }
}