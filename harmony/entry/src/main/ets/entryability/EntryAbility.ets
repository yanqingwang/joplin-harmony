/**
 * Copyright (c) 2025 Huawei Technologies Co., Ltd.
 *
 * This source code is licensed under the MIT license found in the
 * LICENSE file in the root directory of this source tree.
 */

import {RNAbility, RNOHCoreContext} from '@rnoh/react-native-openharmony';
import {webview} from '@kit.ArkWeb';
import {AbilityConstant, ConfigurationConstant, Want} from '@kit.AbilityKit';
import window from '@ohos.window';
import emitter from '@ohos.events.emitter';
import { JOPLIN_THEME_EVENT_ID } from '../joplin/JoplinThemeEvent';

const THEME_COLOR_KEY = 'joplinStatusBarBackgroundColor';

export default class EntryAbility extends RNAbility {
  // AppGallery rejects packages whose status bar is painted as a separate strip
  // and whose controls overlap the bar (UX standard 2.2.6 / 2.1.2.2). Run the
  // window in the immersive layout and let the page paint the strip with the
  // Joplin background colour (pages/Index.ets), so the bar and page are one
  // continuous surface even when the window manager ignores the request (free
  // windows). The page pads the RN surface by the window avoid areas, so content
  // never sits under the bar. The status bar itself stays transparent so the
  // page background shows through it; its content colour follows the system
  // light/dark mode until JS reports the app theme.
  protected override async onWindowSetup(windowInstance: window.Window): Promise<void> {
    await super.onWindowSetup(windowInstance);
    // Each request is best-effort and independent: some devices reject some of
    // them (e.g. 801 capability not supported), and a rejection must neither
    // skip the remaining requests nor reject onWindowSetup — RNOH would then
    // skip loadContent and leave a blank window.
    const isDark = this.context.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    const backgroundColor = isDark ? '#1D2024' : '#FFFFFF';
    const contentColor = isDark ? '#FFFFFF' : '#000000';
    try {
      await windowInstance.setWindowSystemBarProperties({
        statusBarColor: '#00000000',
        statusBarContentColor: contentColor,
        navigationBarColor: backgroundColor,
        navigationBarContentColor: contentColor,
      });
    } catch (error) {
      // Keep the system defaults for the bar colours.
    }
    try {
      // Shows through the transparent status bar and covers the launch frame;
      // the page takes over with the exact theme colour once JS reports it.
      windowInstance.setWindowBackgroundColor(backgroundColor);
    } catch (error) {
      // Not available on this platform build.
    }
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
  }

  override onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    super.onCreate(want, launchParam);
    try {
      emitter.on({ eventId: JOPLIN_THEME_EVENT_ID }, (eventData: emitter.EventData) => {
        const backgroundColor = eventData.data?.['backgroundColor'] as string | undefined;
        if (backgroundColor) {
          // AppStorage is shared by the UI thread here; pages/Index.ets reads
          // the last theme colour when it is created or shown again.
          AppStorage.setOrCreate(THEME_COLOR_KEY, backgroundColor);
        }
      });
    } catch (error) {
      // The event bus is optional; Index.ets still follows live events.
    }
    // RNOH's HttpClient writes through WebCookieManager on the JS thread, which
    // initializes ArkWeb off the UI thread and leaves the engine unable to
    // create a browser. Initializing it here first keeps that path healthy.
    webview.WebviewController.initializeWebEngine();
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
