/**
 * Copyright (c) 2025 Huawei Technologies Co., Ltd.
 *
 * This source code is licensed under the MIT license found in the
 * LICENSE file in the root directory of this source tree.
 */

import {
  AnyJSBundleProvider,
  FileJSBundleProvider,
  MetroJSBundleProvider,
  TraceJSBundleProviderDecorator,
  RNApp,
  RNOHErrorDialog,
  ResourceJSBundleProvider,
  RNOHCoreContext
} from '@rnoh/react-native-openharmony';
import { deviceInfo } from '@kit.BasicServicesKit';
import window from '@ohos.window';
import { getRNOHPackages } from '../PackageProvider';

@Entry
@Component
struct Index {
  @StorageLink('RNOHCoreContext') private rnohCoreContext: RNOHCoreContext | undefined = undefined;

  // AppGallery rejects controls drawn under the status bar. A plain main window
  // already lays out below the bar, but immersive layout — a free window, or an
  // OS version that ignores EntryAbility's non-immersive request — lets RN
  // content reach the window top, where the DropdownAlert banner then sits
  // under the status bar. Padding the RN surface here is a layout guarantee
  // that does not depend on JS insets or their timing.
  @State private topInsetVp: number = 0;
  private mainWindow: window.Window | undefined = undefined;
  private onWindowAreaChange = () => {
    this.updateTopInset();
  };

  aboutToAppear(): void {
    this.attachWindowListeners();
  }

  aboutToDisappear(): void {
    this.mainWindow?.off('avoidAreaChange', this.onWindowAreaChange);
    this.mainWindow?.off('windowRectChange', this.onWindowAreaChange);
    this.mainWindow?.off('windowSizeChange', this.onWindowAreaChange);
  }

  onPageShow(): void {
    this.updateTopInset();
  }

  private async attachWindowListeners(): Promise<void> {
    try {
      const mainWindow = await window.getLastWindow(getContext(this));
      this.mainWindow = mainWindow;
      // Compute before subscribing: a rejected listener registration must not
      // leave an immersive window without its padding.
      this.updateTopInset();
      mainWindow.on('avoidAreaChange', this.onWindowAreaChange);
      mainWindow.on('windowRectChange', this.onWindowAreaChange);
      mainWindow.on('windowSizeChange', this.onWindowAreaChange);
    } catch (error) {
      // Window unavailable: keep the inset at 0, RNOH still reports insets.
    }
  }

  private updateTopInset(): void {
    const mainWindow = this.mainWindow;
    if (!mainWindow) return;
    try {
      // Only immersive layout can overlap system UI. Avoid areas keep
      // reporting the status bar in non-immersive layout, so padding
      // unconditionally would add a second status bar worth of empty space.
      const immersive = deviceInfo.sdkApiVersion >= 20 && mainWindow.isImmersiveLayout();
      if (immersive) {
        const systemArea = mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
        const cutoutArea = mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_CUTOUT);
        const insetPx = Math.max(
          systemArea.topRect.top + systemArea.topRect.height,
          cutoutArea.topRect.top + cutoutArea.topRect.height,
        );
        this.topInsetVp = this.getUIContext().px2vp(insetPx);
      } else {
        this.topInsetVp = 0;
      }
      console.info(`[JoplinWindow] immersive=${immersive} topInsetVp=${this.topInsetVp}`);
    } catch (error) {
      this.topInsetVp = 0;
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
            new AnyJSBundleProvider([
              new MetroJSBundleProvider(),
              /**
               * NOTE: to load the bundle from file, place it in
               * `/data/app/el2/100/base/com.rnoh.tester/files/bundle.harmony.js`
               * on your device. The path mismatch is due to app sandboxing on OpenHarmony
               */
              new FileJSBundleProvider('/data/storage/el2/base/files/bundle.harmony.js'),
              new ResourceJSBundleProvider(this.rnohCoreContext.uiAbilityContext.resourceManager, 'hermes_bundle.hbc'),
              new ResourceJSBundleProvider(this.rnohCoreContext.uiAbilityContext.resourceManager, 'bundle.harmony.js')
            ]),
            this.rnohCoreContext.logger),
        });
      }
    }
    .height('100%')
    .width('100%')
    .padding({ top: this.topInsetVp })
  }
}
