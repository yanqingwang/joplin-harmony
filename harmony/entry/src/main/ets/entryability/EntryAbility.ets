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

export default class EntryAbility extends RNAbility {
  // AppGallery rejects packages whose controls overlap the status bar. Ask the
  // window manager to reserve the system bars so the RN surface starts below
  // the status bar: setWindowLayoutFullScreen(false) for a normal main window,
  // and a visible title bar for the free-window model, where that call is
  // documented to be a no-op. pages/Index.ets still pads the RN surface by the
  // window avoid areas, so a mode we cannot leave (or an OS that ignores both
  // requests) cannot put content under the bar either.
  // The bar itself must stay visually integrated (UX standard 2.2.6): an opaque
  // colour matching the white start window, never transparent — transparency
  // renders as a separate dark strip and reads as a "cut" between the bar and
  // the page. RN's <StatusBar backgroundColor> takes over with the theme colour
  // once JS is up, keeping bar and page one continuous surface.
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
        statusBarColor: backgroundColor,
        statusBarContentColor: contentColor,
        navigationBarColor: backgroundColor,
        navigationBarContentColor: contentColor,
      });
    } catch (error) {
      // Keep the system defaults for the bar colours.
    }
    try {
      // Covers the status-bar strip of an immersive window and the launch frame;
      // the page takes over with the exact theme colour once JS reports it.
      windowInstance.setWindowBackgroundColor(backgroundColor);
    } catch (error) {
      // Not available on this platform build.
    }
    try {
      await windowInstance.setWindowLayoutFullScreen(false);
    } catch (error) {
      // Immersive windows are padded natively by pages/Index.ets.
    }
    try {
      // Free-window state ignores the call above; title bar visible means
      // non-immersive there. A no-op outside free-window state.
      windowInstance.setWindowDecorVisible(true);
    } catch (error) {
      // Not supported outside free-window capable devices.
    }
  }

  override onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    super.onCreate(want, launchParam);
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
