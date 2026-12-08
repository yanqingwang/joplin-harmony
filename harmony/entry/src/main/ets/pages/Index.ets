/**
 * Copyright (c) 2025 Huawei Technologies Co., Ltd.
 *
 * This source code is licensed under the MIT license found in the
 * LICENSE file in the root directory of this source tree.
 */

import {
  AnyJSBundleProvider,
  FileJSBundleProvider,
  JSBundleProvider,
  MetroJSBundleProvider,
  TraceJSBundleProviderDecorator,
  RNApp,
  RNOHErrorDialog,
  ResourceJSBundleProvider,
  RNOHCoreContext
} from '@rnoh/react-native-openharmony';
import window from '@ohos.window';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import emitter from '@ohos.events.emitter';
import { getRNOHPackages } from '../PackageProvider';
import { JOPLIN_THEME_EVENT_ID, publishJoplinPageTop } from '../joplin/JoplinThemeEvent';
import { loadJoplinNativeTheme } from '../joplin/JoplinThemePreferences';

const ROOT_ID = 'joplinRoot';
const THEME_COLOR_KEY = 'joplinStatusBarBackgroundColor';

@Entry
@Component
struct Index {
  @StorageLink('RNOHCoreContext') private rnohCoreContext: RNOHCoreContext | undefined = undefined;

  // AppGallery rejects controls drawn under the status bar. Whether the window
  // overlaps the bar is not reliably reported by isImmersiveLayout() — it can
  // return false for a window that still extends under the bar (free windows,
  // PC mode) — and the avoid areas report the status bar even when the window
  // already lays out below it. The page's own top edge is the one reliable
  // measurement: the status bar only needs padding when the page starts above
  // the bar's bottom edge.
  @State private topInsetVp: number = 0;
  // Immersive windows leave the status-bar strip to this page: it is painted
  // with the Joplin theme colour reported by JS (UX standard 2.2.6), and with
  // the system-mode equivalent until JS is up.
  @State private rootBackground: string = '#FFFFFF';
  // Same colour, handed to the JS root as an initial prop: the JS loading page
  // must not depend on a TurboModule lookup that can lose a race with instance
  // startup, or it renders white under this dark strip.
  private startupBackground: string = '#FFFFFF';
  private mainWindow: window.Window | undefined = undefined;
  private connecting: boolean = false;
  private retryCount: number = 0;
  private retryTimer: number = -1;
  private measureTimer: number = -1;
  private isFreeWindow: boolean = false;
  private lastPublishedPageTopPx: number = Number.NaN;
  private onWindowAreaChange = () => {
    this.updateTopInset();
    this.scheduleMeasure(100);
  };
  private onFreeWindowModeChange = (isInFreeWindowMode: boolean) => {
    this.isFreeWindow = isInFreeWindowMode;
    const mainWindow = this.mainWindow;
    if (mainWindow) {
      // Free windows ignore setWindowLayoutFullScreen; leaving free-window
      // mode needs the request again so the page returns to full-screen layout.
      mainWindow.setWindowLayoutFullScreen(!isInFreeWindowMode).catch(() => {
        // pages/Index.ets still measures the page edge below.
      });
    }
    this.updateTopInset();
    this.scheduleMeasure(100);
  };
  private onThemeEvent = (eventData: emitter.EventData): void => {
    const backgroundColor = eventData.data?.['backgroundColor'] as string | undefined;
    if (backgroundColor) {
      this.rootBackground = backgroundColor;
      console.info(`[JoplinWindow] theme backgroundColor=${backgroundColor}`);
    }
  };

  private bundleProviders(): JSBundleProvider[] {
    const localProviders: JSBundleProvider[] = [
      // Bytecode avoids parsing the 24 MB JS bundle on the startup path.
      new ResourceJSBundleProvider(this.rnohCoreContext!.uiAbilityContext.resourceManager, 'hermes_bundle.hbc'),
      new FileJSBundleProvider('/data/storage/el2/base/files/bundle.harmony.js'),
      new ResourceJSBundleProvider(this.rnohCoreContext!.uiAbilityContext.resourceManager, 'bundle.harmony.js'),
    ];
    // Metro takes a full minute to time out on a device that is not running a
    // dev server. AppGallery launches the release build in that state, so only
    // put Metro first when the runtime is actually a debug build.
    return this.rnohCoreContext?.isDebugModeEnabled
      ? [new MetroJSBundleProvider(), ...localProviders]
      : localProviders;
  }

  aboutToAppear(): void {
    this.startupBackground = this.initialBackgroundColor();
    this.rootBackground = AppStorage.get<string>(THEME_COLOR_KEY) ?? this.startupBackground;
    try {
      emitter.on({ eventId: JOPLIN_THEME_EVENT_ID }, this.onThemeEvent);
    } catch (error) {
      // Keep the system-mode colour if the event bus is unavailable.
    }
    this.attachWindowListeners();
    // The page has no geometry before the first layout pass.
    this.scheduleMeasure(100);
  }

  aboutToDisappear(): void {
    this.clearRetryTimer();
    this.clearMeasureTimer();
    try {
      emitter.off(JOPLIN_THEME_EVENT_ID, this.onThemeEvent);
    } catch (error) {
      // Nothing to release when registration failed.
    }
    this.mainWindow?.off('avoidAreaChange', this.onWindowAreaChange);
    this.mainWindow?.off('windowRectChange', this.onWindowAreaChange);
    this.mainWindow?.off('windowSizeChange', this.onWindowAreaChange);
    this.mainWindow?.off('freeWindowModeChange', this.onFreeWindowModeChange);
  }

  private initialBackgroundColor(): string {
    try {
      const context = getContext(this) as common.UIAbilityContext;
      const isDark = context.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
      return loadJoplinNativeTheme(context, isDark).backgroundColor;
    } catch (error) {
      // Fall through to the light start-window colour.
    }
    return '#FFFFFF';
  }

  onPageShow(): void {
    const storedColor = AppStorage.get<string>(THEME_COLOR_KEY);
    if (storedColor) {
      this.rootBackground = storedColor;
    }
    if (this.mainWindow) {
      this.updateTopInset();
    } else {
      this.attachWindowListeners();
    }
    this.scheduleMeasure(100);
  }

  private attachWindowListeners(): void {
    if (this.connecting || this.mainWindow) return;
    this.connecting = true;
    window.getLastWindow(getContext(this)).then((mainWindow) => {
      this.connecting = false;
      this.mainWindow = mainWindow;
      try {
        this.isFreeWindow = mainWindow.isInFreeWindowMode();
      } catch (error) {
        // Method unavailable on older builds: fall back to the page-edge measurement.
        this.isFreeWindow = false;
      }
      // Compute before subscribing: a rejected listener registration must not
      // leave an immersive window without its padding.
      this.updateTopInset();
      try {
        mainWindow.on('avoidAreaChange', this.onWindowAreaChange);
        mainWindow.on('windowRectChange', this.onWindowAreaChange);
        mainWindow.on('windowSizeChange', this.onWindowAreaChange);
        mainWindow.on('freeWindowModeChange', this.onFreeWindowModeChange);
      } catch (error) {
        // Event registration missing on this platform build; onPageShow still
        // re-checks whenever the page becomes visible.
      }
    }).catch(() => {
      this.connecting = false;
      // The window is not registered yet when the page first appears — retry
      // instead of leaving the surface unpadded for the whole session.
      this.scheduleWindowRetry();
    });
  }

  private scheduleWindowRetry(): void {
    if (this.retryTimer !== -1 || this.retryCount >= 10) return;
    this.retryCount++;
    this.retryTimer = setTimeout(() => {
      this.retryTimer = -1;
      this.attachWindowListeners();
    }, 500);
  }

  private clearRetryTimer(): void {
    if (this.retryTimer !== -1) {
      clearTimeout(this.retryTimer);
      this.retryTimer = -1;
    }
  }

  private scheduleMeasure(delayMs: number): void {
    this.clearMeasureTimer();
    this.measureTimer = setTimeout(() => {
      this.measureTimer = -1;
      this.updateTopInset();
    }, delayMs);
  }

  private clearMeasureTimer(): void {
    if (this.measureTimer !== -1) {
      clearTimeout(this.measureTimer);
      this.measureTimer = -1;
    }
  }

  private updateTopInset(): void {
    const mainWindow = this.mainWindow;
    if (!mainWindow) return;
    // The page's own top edge decides the inset on every window mode. Free
    // windows normally start below the system bar (barBottomPx <= pageTopPx),
    // but HarmonyOS 7 can ignore the full-screen request in a free window and
    // leave the page at y=0; assuming a free window is always unimmersived
    // would put app controls under the status bar on Mate X6.
    try {
      const systemArea = mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const cutoutArea = mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_CUTOUT);
      const barBottomPx = Math.max(
        systemArea.topRect.top + systemArea.topRect.height,
        cutoutArea.topRect.top + cutoutArea.topRect.height,
      );
      let pageTopPx: number;
      try {
        pageTopPx = this.getUIContext().getComponentUtils().getRectangleById(ROOT_ID).windowOffset.y;
      } catch (error) {
        // No geometry yet (first frames): keep the current inset and let the
        // scheduled re-measure decide once layout exists.
        return;
      }
      const insetPx = Math.max(0, barBottomPx - pageTopPx);
      this.topInsetVp = this.getUIContext().px2vp(insetPx);
      // EntryAbility decides between a transparent bar (page paints it) and an
      // opaque one (page starts below the bar). Publish the measured top edge
      // only when it changes, otherwise every window event would repaint bars.
      const roundedPageTopPx = Math.round(pageTopPx * 2) / 2;
      if (roundedPageTopPx !== this.lastPublishedPageTopPx) {
        this.lastPublishedPageTopPx = roundedPageTopPx;
        publishJoplinPageTop(roundedPageTopPx);
      }
      console.info(`[JoplinWindow] freeWindow=${this.isFreeWindow} barBottomPx=${barBottomPx} pageTopPx=${pageTopPx} topInsetVp=${this.topInsetVp}`);
    } catch (error) {
      // Keep the last known inset: a transient window failure must not remove
      // the padding that is keeping content below the bar.
    }
  }

  // Consuming back here (page level) is the only way to keep the ability in the
  // foreground: UIAbility.onBackPressed cannot consume the event, it only decides
  // destroy-vs-background. The RN side decides what back means (close menu,
  // NAV_BACK, exit); when nothing is left Joplin calls BackHandler.exitApp(),
  // which lands in EntryAbility.defaultBackPressHandler.
  onBackPress(): boolean | void {
    this.rnohCoreContext?.dispatchBackPress();
    return true;
  }

  build() {
    Column() {
      if (this.rnohCoreContext) {
        if (this.rnohCoreContext?.isDebugModeEnabled) {
          RNOHErrorDialog({ ctx: this.rnohCoreContext });
        }
        RNApp({
          initialProps: { joplinStartupBackground: this.startupBackground },
          rnInstanceConfig: {
            name: 'JoplinHarmony',
            createRNPackages: getRNOHPackages,
            // @react-native-vector-icons renders glyphs with these font families.
            fontResourceByFontFamily: {
              'Ionicons': $rawfile('fonts/Ionicons.ttf'),
              'MaterialDesignIcons': $rawfile('fonts/MaterialDesignIcons.ttf'),
              'MaterialIcons': $rawfile('fonts/MaterialIcons.ttf'),
              'FontAwesome5Free-Solid': $rawfile('fonts/FontAwesome5_Solid.ttf'),
              'FontAwesome5Free-Regular': $rawfile('fonts/FontAwesome5_Regular.ttf'),
              'FontAwesome5Brands-Regular': $rawfile('fonts/FontAwesome5_Brands.ttf'),
            },
            enableDebugger: this.rnohCoreContext?.isDebugModeEnabled,
          },
          appKey: 'JoplinHarmony',
          jsBundleProvider: new TraceJSBundleProviderDecorator(
            new AnyJSBundleProvider(this.bundleProviders()),
            this.rnohCoreContext.logger),
        });
      }
    }
    .height('100%')
    .width('100%')
    .id(ROOT_ID)
    .background(this.rootBackground)
    .padding({ top: this.topInsetVp })
  }
}