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
  statusBarContentColor,
} from '../joplin/JoplinThemeEvent';
import { loadJoplinNativeTheme } from '../joplin/JoplinThemePreferences';

const THEME_COLOR_KEY = 'joplinStatusBarBackgroundColor';
const THEME_DARK_KEY = 'joplinStatusBarIsDark';

export default class EntryAbility extends RNAbility {
  // AppGallery rejects packages whose status bar is painted as a separate strip,
  // whose icons are unreadable, or whose bar has two different halves (UX
  // standard 2.2.6). The window is fully immersive and pages/Index.ets paints
  // the bar strip with the Joplin background colour. The root page uses
  // background() (not backgroundColor()), so the strip is still painted when a
  // device or window mode ignores the full-screen layout request.
  //
  // A transparent bar is only correct while the app window itself covers the
  // bar. Free-window and split-screen windows are narrower than the display, so
  // a transparent bar exposes the wallpaper beside the window: the bar splits
  // into two colours, the clock or the battery ends up on the wallpaper, and
  // the reader can no longer see it. Those windows therefore get an opaque bar
  // in the page colour, which keeps the whole bar one colour and keeps the
  // black/white content colour valid from edge to edge.
  //
  // Window objects belong to the UI thread. The theme arrives from an
  // AnyThread TurboModule on a worker, so it is applied here, on the UI thread,
  // instead of inside the module. That removes the race with RN's StatusBar and
  // the device-dependent failures of worker-thread window calls.
  private joplinMainWindow: window.Window | undefined = undefined;
  private pendingBackgroundColor: string | undefined = undefined;
  private pendingIsDark: boolean = false;
  private geometryTimer: number = -1;

  private themeEventHandler = (eventData: emitter.EventData): void => {
    const backgroundColor = eventData.data?.['backgroundColor'] as string | undefined;
    const isDark = eventData.data?.['isDark'] as boolean | undefined ?? false;
    if (!backgroundColor) return;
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
    const statusBarColor = this.statusBarBackgroundColor(mainWindow, backgroundColor);
    mainWindow.setWindowSystemBarProperties({
      statusBarColor,
      statusBarContentColor: contentColor,
      navigationBarColor: backgroundColor,
      navigationBarContentColor: contentColor,
    }).then(() => {
      console.info(`[JoplinBars] applied backgroundColor=${backgroundColor} statusBarColor=${statusBarColor} contentColor=${contentColor}`);
    }).catch((error: Error) => {
      console.error(`[JoplinBars] setWindowSystemBarProperties failed: ${JSON.stringify(error)}`);
    });
    try {
      mainWindow.setWindowBackgroundColor(backgroundColor);
    } catch (error) {
      // The window background is only visible in immersive windows.
    }
  }

  // The status bar is shared with whatever the window does not cover. A
  // floating or split window leaves part of the bar over the wallpaper, so
  // transparency would give the bar a wallpaper half with unreadable icons
  // (UX 2.2.6, left/right colour difference). Only a window that spans the
  // display and starts at its left edge can own a transparent bar.
  private statusBarBackgroundColor(mainWindow: window.Window, backgroundColor: string): string {
    let status = window.WindowStatusType.UNDEFINED;
    let windowRect: window.Rect | undefined = undefined;
    let displayWidth = 0;
    try {
      status = mainWindow.getWindowStatus();
    } catch (error) {
      // Fall back to the geometry below.
    }
    try {
      windowRect = mainWindow.getWindowProperties().windowRect;
      displayWidth = display.getDefaultDisplaySync().width;
    } catch (error) {
      // Without geometry, keep the bar opaque: a misdetected floating window
      // must not leave the bar transparent over the wallpaper.
      console.info(`[JoplinBars] window geometry unknown, opaque status bar`);
      return backgroundColor;
    }
    const spansDisplay = windowRect.left <= 0 && windowRect.width >= displayWidth - 2;
    const floating = status === window.WindowStatusType.FLOATING || status === window.WindowStatusType.SPLIT_SCREEN;
    console.info(`[JoplinBars] windowStatus=${status} windowRect=${windowRect.left},${windowRect.top},${windowRect.width}x${windowRect.height} displayWidth=${displayWidth} spansDisplay=${spansDisplay} floating=${floating}`);
    return spansDisplay && !floating ? '#00000000' : backgroundColor;
  }

  private reapplyTheme = (): void => {
    const backgroundColor = AppStorage.get<string>(THEME_COLOR_KEY);
    if (backgroundColor) {
      this.applyTheme(backgroundColor, AppStorage.get<boolean>(THEME_DARK_KEY) ?? false);
    }
  };

  // Window mode and size changes can move the window off the status bar or back
  // under it; the bar colour decision depends on that geometry, so re-evaluate
  // it after the change has settled.
  private onWindowGeometryChange = (): void => {
    if (this.geometryTimer !== -1) {
      clearTimeout(this.geometryTimer);
    }
    this.geometryTimer = setTimeout(() => {
      this.geometryTimer = -1;
      this.reapplyTheme();
    }, 100);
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
    this.applyTheme(backgroundColor, pendingBackgroundColor ? this.pendingIsDark : nativeTheme.isDark);
    try {
      windowInstance.on('freeWindowModeChange', this.onFreeWindowModeChange);
      windowInstance.on('windowRectChange', this.onWindowGeometryChange);
      windowInstance.on('windowSizeChange', this.onWindowGeometryChange);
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
    // Re-assert the last theme after a resume. Some window states (free window,
    // system dark-mode switches while backgrounded) reset system bar colours
    // without telling the page.
    const backgroundColor = AppStorage.get<string>(THEME_COLOR_KEY);
    if (backgroundColor) {
      this.applyTheme(backgroundColor, AppStorage.get<boolean>(THEME_DARK_KEY) ?? false);
    }
  }

  override onDestroy(): void {
    try {
      emitter.off(JOPLIN_THEME_EVENT_ID, this.themeEventHandler);
    } catch (error) {
      // Registration may never have succeeded.
    }
    try {
      this.joplinMainWindow?.off('freeWindowModeChange', this.onFreeWindowModeChange);
      this.joplinMainWindow?.off('windowRectChange', this.onWindowGeometryChange);
      this.joplinMainWindow?.off('windowSizeChange', this.onWindowGeometryChange);
    } catch (error) {
      // The window may already be gone.
    }
    if (this.geometryTimer !== -1) {
      clearTimeout(this.geometryTimer);
      this.geometryTimer = -1;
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
