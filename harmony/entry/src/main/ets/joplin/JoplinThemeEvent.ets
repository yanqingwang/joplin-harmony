/**
 * Carries the Joplin theme colour from the JS side (worker thread) to the
 * window surface (UI thread).
 *
 * The status bar and navigation bar are owned by the UI thread: window objects
 * must not be mutated from an AnyThread TurboModule worker. JS only publishes
 * the theme here; EntryAbility applies it to the main window, and
 * pages/Index.ets paints the status-bar strip with the same colour.
 */

import emitter from '@ohos.events.emitter';

export const JOPLIN_THEME_EVENT_ID = 19024;
// UI -> page refresh for a theme change derived on the UI thread (for example
// when the system colour mode changed while an auto-detect theme was active).
// EntryAbility listens only to JOPLIN_THEME_EVENT_ID, so this cannot loop.
export const JOPLIN_UI_THEME_EVENT_ID = 19025;

function channelLuminance(value: number): number {
  const c = value / 255;
  return c <= 0.03928 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
}

// The status-bar content colour must follow the colour that is actually drawn
// under the bar, not the theme's light/dark label: custom themes can have a
// light appearance with a dark background. The fallback is only used for
// colour formats that cannot be parsed here (for example rgba()).
export function statusBarContentColor(backgroundColor: string, fallbackDark: boolean): string {
  const hex = backgroundColor.startsWith('#') ? backgroundColor.substring(1) : '';
  const expanded = hex.length === 3
    ? hex.substring(0, 1) + hex.substring(0, 1) + hex.substring(1, 2) + hex.substring(1, 2) + hex.substring(2, 3) + hex.substring(2, 3)
    : hex;
  if (expanded.length === 6 || expanded.length === 8) {
    const red = parseInt(expanded.substring(0, 2), 16);
    const green = parseInt(expanded.substring(2, 4), 16);
    const blue = parseInt(expanded.substring(4, 6), 16);
    if (!Number.isNaN(red) && !Number.isNaN(green) && !Number.isNaN(blue)) {
      const luminance = 0.2126 * channelLuminance(red) + 0.7152 * channelLuminance(green) + 0.0722 * channelLuminance(blue);
      // Choose the higher-contrast option; the worst case over all backgrounds
      // is sqrt(21) ≈ 4.58:1, safely above the AppGallery 3:1 threshold.
      const contrastWhite = 1.05 / (luminance + 0.05);
      const contrastBlack = (luminance + 0.05) / 0.05;
      return contrastWhite >= contrastBlack ? '#FFFFFF' : '#000000';
    }
  }
  return fallbackDark ? '#FFFFFF' : '#000000';
}


export function publishJoplinTheme(backgroundColor: string, isDark: boolean, followsSystem: boolean = false): void {
  try {
    emitter.emit({ eventId: JOPLIN_THEME_EVENT_ID }, { data: { backgroundColor, isDark, followsSystem } });
  } catch (error) {
    // The window background colour covers the immersive strip on builds without
    // the event bus; the two channels are redundant on purpose.
  }
}

export function publishJoplinUiTheme(backgroundColor: string, isDark: boolean, followsSystem: boolean): void {
  try {
    emitter.emit({ eventId: JOPLIN_UI_THEME_EVENT_ID }, { data: { backgroundColor, isDark, followsSystem } });
  } catch (error) {
    // pages/Index.ets also reads AppStorage when it is shown again.
  }
}
