/**
 * Copyright (c) 2025 Huawei Technologies Co., Ltd.
 *
 * This source code is licensed under the MIT license found in the
 * LICENSE file in the root directory of this source tree.
 */

import {RNAbility, RNOHCoreContext} from '@rnoh/react-native-openharmony';
import {webview} from '@kit.ArkWeb';
import {AbilityConstant, ConfigurationConstant, Want} from '@kit.AbilityKit';
import { display } from '@kit.ArkUI';
import window from '@ohos.window';
import emitter from '@ohos.events.emitter';
import {
  JOPLIN_THEME_EVENT_ID,
  JOPLIN_WINDOW_METRICS_EVENT_ID,
  statusBarContentColor,
} from '../joplin/JoplinThemeEvent';
import { loadJoplinNativeTheme } from '../joplin/JoplinThemePreferences';

const THEME_COLOR_KEY = 'joplinStatusBarBackgroundColor';
const THEME_DARK_KEY = 'joplinStatusBarIsDark';

// System bar colours are documented as #AARRGGBB. Six-digit theme colours are
// accepted too, but some device builds treat a missing alpha as an invalid
// value and keep the default translucent #66000000 strip. Always send an
// explicit opaque alpha for bars that should not be transparent.
function toArgbColor(color: string): string {
  const hex = color.startsWith('#') ? color.substring(1) : '';
  if (hex.length === 3) {
    return `#FF${hex[0]}${hex[0]}${hex[1]}${hex[1]}${hex[2]}${hex[2]}`;
  }
  if (hex.length === 6) {
    return `#FF${hex}`;
  }
  return color;
}

export default class EntryAbility extends RNAbility {
  // AppGallery rejects packages whose status bar is painted as a separate strip,
  // whose icons are unreadable, or whose bar has two different halves (UX
  // standard 2.2.6). The bar is painted with the Joplin background colour so it
  // matches the page top, and the black/white content colour is derived from
  // that same colour.
  //
  // Transparent is only used when the window is actually laid out full screen,
  // spans the whole display, is not floating/split, and pages/Index.ets measured
  // the page starting at the display's top edge (so the page background covers
  // the bar). In every other case - a window laid out below the status bar, a
  // free/compat window narrower than the display, or a page whose top edge is
  // not measured yet - a transparent bar would expose the wallpaper on part of
  // the bar. That splits the bar into two colours and leaves the clock or
  // battery on the wallpaper, so those cases use an opaque page colour instead.
  // Opaque is only ever the same colour as the page below the bar, so it stays
  // visually continuous either way.
  //
  // Window objects belong to the UI thread. The theme arrives from an
  // AnyThread TurboModule on a worker, so it is applied here, on the UI thread,
  // instead of inside the module. That removes the race with RN's StatusBar and
  // the device-dependent failures of worker-thread window calls.
  private joplinMainWindow: window.Window | undefined = undefined;
  private pendingBackgroundColor: string | undefined = undefined;
  private pendingIsDark: boolean = false;
  // Authoritative theme for every re-apply. Reading AppStorage from an event
  // handler can see the previous theme (the theme event updates it first, but a
  // metrics/foreground call can be queued before that), which painted a white
  // content colour on a dark page for a frame.
  private currentBackgroundColor: string | undefined = undefined;
  private currentIsDark: boolean = false;
  private applyRetryTimer: number = -1;
  private applyRetryCount: number = 0;
  // Page top edge in px, published by pages/Index.ets. -1 means "not measured
  // yet"; the bar then stays opaque, which is always safe.
  private pageTopPx: number = -1;

  private themeEventHandler = (eventData: emitter.EventData): void => {
    const backgroundColor = eventData.data?.['backgroundColor'] as string | undefined;
    const isDark = eventData.data?.['isDark'] as boolean | undefined ?? false;
    if (!backgroundColor) return;
    this.currentBackgroundColor = backgroundColor;
    this.currentIsDark = isDark;
    // AppStorage is shared by the UI thread here; pages/Index.ets reads the
    // last theme colour when it is created or shown again.
    AppStorage.setOrCreate(THEME_COLOR_KEY, backgroundColor);
    AppStorage.setOrCreate(THEME_DARK_KEY, isDark);
    this.applyTheme(backgroundColor, isDark);
  };

  private windowMetricsEventHandler = (eventData: emitter.EventData): void => {
    const pageTopPx = eventData.data?.['pageTopPx'] as number | undefined;
    if (typeof pageTopPx !== 'number') return;
    this.pageTopPx = pageTopPx;
    // The transparent/opaque decision depends on whether the page now covers
    // the status bar, so re-apply the current theme with the new measurement.
    this.reapplyTheme();
  };

  private applyTheme(backgroundColor: string, isDark: boolean): void {
    const mainWindow = this.joplinMainWindow;
    if (!mainWindow) {
      this.pendingBackgroundColor = backgroundColor;
      this.pendingIsDark = isDark;
      return;
    }

    this.pendingBackgroundColor = undefined;
    this.pendingIsDark = isDark;
    const contentColor = statusBarContentColor(backgroundColor, isDark);
    const statusBarColor = this.statusBarBackgroundColor(mainWindow, backgroundColor);
    const barColor = statusBarColor === '#00000000' ? statusBarColor : toArgbColor(statusBarColor);
    try {
      mainWindow.setWindowSystemBarProperties({
        statusBarColor: barColor,
        statusBarContentColor: toArgbColor(contentColor),
        navigationBarColor: toArgbColor(backgroundColor),
        navigationBarContentColor: toArgbColor(contentColor),
      }).then(() => {
        this.applyRetryCount = 0;
        console.info(`[JoplinBars] applied backgroundColor=${backgroundColor} statusBarColor=${barColor} contentColor=${contentColor}`);
      }).catch((error: Error) => {
        console.error(`[JoplinBars] setWindowSystemBarProperties rejected: ${JSON.stringify(error)}`);
        this.scheduleApplyRetry();
      });
    } catch (error) {
      // The window can reject a system bar write synchronously (for example
      // while a window mode change is in flight); retry instead of leaving the
      // previous theme's colours on screen.
      console.error(`[JoplinBars] setWindowSystemBarProperties threw: ${JSON.stringify(error)}`);
      this.scheduleApplyRetry();
    }
    try {
      mainWindow.setWindowBackgroundColor(backgroundColor);
    } catch (error) {
      // The window background is only visible in immersive windows.
    }
  }

  private scheduleApplyRetry(): void {
    if (this.applyRetryTimer !== -1 || this.applyRetryCount >= 5) return;
    this.applyRetryCount++;
    this.applyRetryTimer = setTimeout(() => {
      this.applyRetryTimer = -1;
      this.reapplyTheme();
    }, 200);
  }

  // A transparent bar only works while the app window is laid out full screen,
  // spans the whole display, and the page itself starts at the display's top
  // edge so its background covers the bar. In every other case (window layout
  // below the status bar, free window, split screen, compat window, geometry
  // not measured yet) a transparent bar would expose the wallpaper on part of
  // the bar: two colours across the bar and unreadable clock/battery icons
  // (UX 2.2.6). Those cases get an opaque page colour instead, which is the
  // same surface as the page below the bar and readable end to end.
  private statusBarBackgroundColor(mainWindow: window.Window, backgroundColor: string): string {
    let status = window.WindowStatusType.UNDEFINED;
    let windowRect: window.Rect | undefined = undefined;
    let displayWidth = 0;
    let layoutFullScreen = false;
    try {
      status = mainWindow.getWindowStatus();
    } catch (error) {
      // Fall back to the properties below.
    }
    try {
      const properties = mainWindow.getWindowProperties();
      windowRect = properties.windowRect;
      layoutFullScreen = properties.isLayoutFullScreen;
      displayWidth = display.getDefaultDisplaySync().width;
    } catch (error) {
      // Without geometry, keep the bar opaque: a misdetected floating window
      // must not leave the bar transparent over the wallpaper.
      console.info(`[JoplinBars] window geometry unknown, opaque status bar`);
      return backgroundColor;
    }
    const spansDisplay = windowRect.left <= 0 && windowRect.width >= displayWidth - 2;
    const floating = status === window.WindowStatusType.FLOATING || status === window.WindowStatusType.SPLIT_SCREEN;
    // pageTopPx < 1 means the page starts at (or above) the display's top edge,
    // so the strip it paints behind the bar reaches both left and right edges.
    const pageCoversBar = this.pageTopPx >= 0 && this.pageTopPx < 1;
    console.info(`[JoplinBars] windowStatus=${status} windowRect=${windowRect.left},${windowRect.top},${windowRect.width}x${windowRect.height} displayWidth=${displayWidth} spansDisplay=${spansDisplay} floating=${floating} layoutFullScreen=${layoutFullScreen} pageTopPx=${this.pageTopPx} pageCoversBar=${pageCoversBar}`);
    return layoutFullScreen && spansDisplay && !floating && pageCoversBar ? '#00000000' : backgroundColor;
  }

  private reapplyTheme = (): void => {
    const backgroundColor = this.currentBackgroundColor ?? AppStorage.get<string>(THEME_COLOR_KEY);
    if (backgroundColor) {
      const isDark = this.currentBackgroundColor ? this.currentIsDark : AppStorage.get<boolean>(THEME_DARK_KEY) ?? false;
      this.applyTheme(backgroundColor, isDark);
    }
  };

  protected override async onWindowSetup(windowInstance: window.Window): Promise<void> {
    this.joplinMainWindow = windowInstance;
    await super.onWindowSetup(windowInstance);
    // Layout mode changes can reset the system bar colours, so apply the theme
    // only after the immersive/decor requests have settled.
    try {
      await windowInstance.setWindowLayoutFullScreen(true);
    } catch (error) {
      // Immersive windows are padded natively by pages/Index.ets.
    }
    try {
      // The newer immersive-layout switch does not change window size and is
      // the documented way to keep the page under the system bars on API 12+.
      windowInstance.setImmersiveModeEnabledState(true);
    } catch (error) {
      // Not available on older builds; setWindowLayoutFullScreen already ran.
    }
    try {
      // A visible decor strip would split the page from the status bar, which
      // is exactly what AppGallery UX 2.2.6 rejects.
      windowInstance.setWindowDecorVisible(false);
    } catch (error) {
      // Not supported outside free-window capable devices.
    }
    const isDark = this.context.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    const pendingBackgroundColor = this.pendingBackgroundColor;
    // Use the persisted Joplin theme rather than the system colour mode: the JS
    // theme can differ from the system mode (auto-detect off, custom preferred
    // theme), and starting with the system colour left a mismatched strip above
    // the page for the whole startup window (UX 2.2.6 "separately cut" bar).
    const nativeTheme = loadJoplinNativeTheme(this.context, isDark);
    const backgroundColor = pendingBackgroundColor ?? nativeTheme.backgroundColor;
    const isDarkTheme = pendingBackgroundColor ? this.pendingIsDark : nativeTheme.isDark;
    this.currentBackgroundColor = backgroundColor;
    this.currentIsDark = isDarkTheme;
    this.applyTheme(backgroundColor, isDarkTheme);
    try {
      windowInstance.on('freeWindowModeChange', this.onFreeWindowModeChange);
    } catch (error) {
      // Older builds do not expose free-window mode changes.
    }
  }

  private onFreeWindowModeChange = (): void => {
    this.reapplyTheme();
    // The page requests full-screen when leaving free-window mode; re-assert
    // the system bar colours after that layout request has been processed.
    setTimeout(() => this.reapplyTheme(), 100);
  };

  override onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    super.onCreate(want, launchParam);
    try {
      emitter.on({ eventId: JOPLIN_THEME_EVENT_ID }, this.themeEventHandler);
      emitter.on({ eventId: JOPLIN_WINDOW_METRICS_EVENT_ID }, this.windowMetricsEventHandler);
    } catch (error) {
      // The event bus is optional; Index.ets still follows live events.
    }
    // RNOH's HttpClient writes through WebCookieManager on the JS thread, which
    // initializes ArkWeb off the UI thread and leaves the engine unable to
    // create a browser. Initialize it on the UI thread, but after the first
    // screen: ArkWeb startup costs ~190ms and is not needed to draw the note
    // list, and the first network request is the delayed initial sync.
    setTimeout(() => {
      const webEngineStart = Date.now();
      try {
        webview.WebviewController.initializeWebEngine();
        console.info(`[JoplinBars] initializeWebEngine took ${Date.now() - webEngineStart}ms`);
      } catch (error) {
        console.error(`[JoplinBars] initializeWebEngine failed: ${JSON.stringify(error)}`);
      }
    }, 1500);
  }

  override onForeground(): void {
    super.onForeground();
    // Re-assert the immersive layout as well as the colours: leaving the app in
    // a free window or after a fold can reset the layout, and system bar
    // colours only apply while the main window is full screen or maximized.
    try {
      this.joplinMainWindow?.setWindowLayoutFullScreen(true);
      this.joplinMainWindow?.setImmersiveModeEnabledState(true);
    } catch (error) {
      // Older builds or a destroyed window: colours are still re-applied below.
    }
    // Re-assert the last theme after a resume. Some window states (free window,
    // system dark-mode switches while backgrounded) reset system bar colours
    // without telling the page.
    this.reapplyTheme();
  }

  override onDestroy(): void {
    try {
      emitter.off(JOPLIN_THEME_EVENT_ID, this.themeEventHandler);
      emitter.off(JOPLIN_WINDOW_METRICS_EVENT_ID, this.windowMetricsEventHandler);
    } catch (error) {
      // Registration may never have succeeded.
    }
    try {
      this.joplinMainWindow?.off('freeWindowModeChange', this.onFreeWindowModeChange);
    } catch (error) {
      // The window may already be gone.
    }
    if (this.applyRetryTimer !== -1) {
      clearTimeout(this.applyRetryTimer);
      this.applyRetryTimer = -1;
    }
    super.onDestroy();
  }

  // RNOH's RNAbility does not override UIAbility.onBackPressed, so the system
  // back gesture/key would just move the app to the background. Forward it to
  // the RN instances so BackButtonService handles it (close menu / NAV_BACK /
  // exitApp at the root), matching Android behaviour. Returning true keeps the
  // ability alive in background (per UIAbility.onBackPressed contract).
  override onBackPressed(): boolean {
    const coreContext = AppStorage.get<RNOHCoreContext>('RNOHCoreContext');
    if (coreContext) {
      coreContext.dispatchBackPress();
    }
    return true;
  }

  // Joplin's root back handler calls BackHandler.exitApp() when nothing is left
  // to navigate. RNOH's default implementation terminateSelf() destroys the
  // app; HarmonyOS convention is to keep it resident in the background.
  protected override defaultBackPressHandler() {
    this.context.moveAbilityToBackground();
  }

  override getPagePath() {
    return 'pages/Index';
  }

  override getRNOHWorkerScriptUrl() {
    return "entry/ets/workers/RNOHWorker.ets"
  }
}
