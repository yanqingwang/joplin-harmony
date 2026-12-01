/**
 * Carries the Joplin theme colour from the JS side (worker thread) to the
 * window surface (UI thread).
 *
 * In immersive windows (the free-window model used by some foldables, where
 * setWindowLayoutFullScreen(false) is a no-op) the strip behind the status bar
 * is the page's own background, not statusBarColor. pages/Index.ets pads the RN
 * surface down by the bar height, so that strip is painted by the root Column.
 * The colour is only known to JS, and AppStorage does not cross ArkTS threads,
 * so the two sides agree on it through the process-wide event bus.
 */

import emitter from '@ohos.events.emitter';

export const JOPLIN_THEME_EVENT_ID = 19024;

export function publishJoplinTheme(backgroundColor: string): void {
  try {
    emitter.emit({ eventId: JOPLIN_THEME_EVENT_ID }, { data: { backgroundColor } });
  } catch (error) {
    // Window background colour covers the immersive strip on builds without
    // the event bus; the two channels are redundant on purpose.
  }
}
