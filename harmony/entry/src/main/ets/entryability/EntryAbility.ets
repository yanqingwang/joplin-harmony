/**
 * Copyright (c) 2025 Huawei Technologies Co., Ltd.
 *
 * This source code is licensed under the MIT license found in the
 * LICENSE file in the root directory of this source tree.
 */

import {RNAbility, RNOHCoreContext} from '@rnoh/react-native-openharmony';
import {webview} from '@kit.ArkWeb';
import {AbilityConstant, ConfigurationConstant, Want} from '@kit.AbilityKit';
import AbilityConfiguration from '@ohos.app.ability.Configuration';
import window from '@ohos.window';
import emitter from '@ohos.events.emitter';
import { JOPLIN_THEME_EVENT_ID, publishJoplinUiTheme, statusBarContentColor } from '../joplin/JoplinThemeEvent';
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
  // Always use an opaque page colour. A transparent bar only looks integrated
  // while the page itself paints every pixel under it; a drawer, dialog, or
  // device-specific avoid-area report leaves one half of the bar with a
  // different colour. Opaque is the same colour as the page below the bar, so
  // the strip stays one continuous surface on Mate X7 and other foldables.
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
  // Whether the current theme follows the system light/dark mode. A fixed
  // theme must keep its colour when the system mode changes; an auto-detected
  // theme must switch with it even before the JS theme event arrives.
  private currentFollowsSystem: boolean = false;
  private lastSystemIsDark: boolean | undefined = undefined;
  private applyRetryTimer: number = -1;
  private applyRetryCount: number = 0;

  private themeEventHandler = (eventData: emitter.EventData): void => {
    const backgroundColor = eventData.data?.['backgroundColor'] as string | undefined;
    const isDark = eventData.data?.['isDark'] as boolean | undefined ?? false;
    const followsSystem = eventData.data?.['followsSystem'] as boolean | undefined ?? false;
    if (!backgroundColor) return;
    this.currentBackgroundColor = backgroundColor;
    this.currentIsDark = isDark;
    this.currentFollowsSystem = followsSystem;
    // AppStorage is shared by the UI thread here; pages/Index.ets reads the
    // last theme colour when it is created or shown again.
    AppStorage.setOrCreate(THEME_COLOR_KEY, backgroundColor);
    AppStorage.setOrCreate(THEME_DARK_KEY, isDark);
    this.applyTheme(backgroundColor, isDark);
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
    // Keep the bar opaque and identical to the page surface. A transparent bar
    // was the source of the Mate X7 left/right half-colour failure: whatever
    // overlay or page happened to paint under one half showed through it.
    const barColor = toArgbColor(backgroundColor);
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

  private reapplyTheme = (): void => {
    const backgroundColor = this.currentBackgroundColor ?? AppStorage.get<string>(THEME_COLOR_KEY);
    if (backgroundColor) {
      const isDark = this.currentBackgroundColor ? this.currentIsDark : AppStorage.get<boolean>(THEME_DARK_KEY) ?? false;
      this.applyTheme(backgroundColor, isDark);
    }
  };

  // Auto-detected themes follow the live system mode. Resolve it here rather
  // than waiting for the JS Appearance event, which can arrive after the first
  // resumed frame and would briefly show a bar from the previous mode above the
  // new page colour. Fixed themes are left untouched.
  private refreshSystemModeTheme(systemIsDark: boolean): boolean {
    const systemModeChanged = this.lastSystemIsDark !== systemIsDark;
    this.lastSystemIsDark = systemIsDark;
    if (!this.currentFollowsSystem || !systemModeChanged) return false;
    const theme = loadJoplinNativeTheme(this.context, systemIsDark);
    this.currentBackgroundColor = theme.backgroundColor;
    this.currentIsDark = theme.isDark;
    this.currentFollowsSystem = theme.followsSystem;
    AppStorage.setOrCreate(THEME_COLOR_KEY, theme.backgroundColor);
    AppStorage.setOrCreate(THEME_DARK_KEY, theme.isDark);
    // Index.ets is already on screen, so its @State strip needs an event; it
    // also reads AppStorage when the page is shown again.
    publishJoplinUiTheme(theme.backgroundColor, theme.isDark, theme.followsSystem);
    this.applyTheme(theme.backgroundColor, theme.isDark);
    return true;
  }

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
    this.lastSystemIsDark = isDark;
    const pendingBackgroundColor = this.pendingBackgroundColor;
    // Use the persisted Joplin theme rather than the system colour mode: the JS
    // theme can differ from the system mode (auto-detect off, custom preferred
    // theme), and starting with the system colour left a mismatched strip above
    // the page for the whole startup window (UX 2.2.6 "separately cut" bar).
    const nativeTheme = loadJoplinNativeTheme(this.context, isDark);
    const backgroundColor = pendingBackgroundColor ?? nativeTheme.backgroundColor;
    const isDarkTheme = pendingBackgroundColor ? this.pendingIsDark : nativeTheme.isDark;
    const followsSystem = pendingBackgroundColor ? this.currentFollowsSystem : nativeTheme.followsSystem;
    this.currentBackgroundColor = backgroundColor;
    this.currentIsDark = isDarkTheme;
    this.currentFollowsSystem = followsSystem;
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
    const systemIsDark = this.context.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    if (!this.refreshSystemModeTheme(systemIsDark)) {
      this.reapplyTheme();
    }
  }

  override onConfigurationUpdate(config: AbilityConfiguration.Configuration): void {
    super.onConfigurationUpdate(config);
    if (config.colorMode === undefined) return;
    this.refreshSystemModeTheme(config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
  }

  override onDestroy(): void {
    try {
      emitter.off(JOPLIN_THEME_EVENT_ID, this.themeEventHandler);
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
