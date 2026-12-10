/**
 * Receives the Joplin theme from JS and forwards it to the UI thread.
 *
 * This module is an AnyThreadTurboModule, so its methods run on the worker
 * thread. Window objects are UI-thread objects: calling window APIs here works
 * on some HarmonyOS builds but is silently ignored or rejected on others
 * (notably HarmonyOS 7 / free windows), which leaves the status bar with stale
 * colours. EntryAbility owns the window and applies the theme on the UI thread;
 * this module only publishes the colour over the process-wide event bus.
 */

import { AnyThreadTurboModule, AnyThreadTurboModuleContext } from '@rnoh/react-native-openharmony/ts';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { publishJoplinTheme } from './JoplinThemeEvent';
import { loadJoplinNativeTheme, saveJoplinNativeTheme } from './JoplinThemePreferences';

export class JoplinSystemBarsModule extends AnyThreadTurboModule {
  public static readonly NAME = 'JoplinSystemBars';

  public constructor(ctx: AnyThreadTurboModuleContext) {
    super(ctx);
  }

  public setThemeBackground(backgroundColor: string, isDark: boolean, followsSystem: boolean = false): void {
    this.ctx.logger.info(`[JoplinBars] theme backgroundColor=${backgroundColor} isDark=${isDark} followsSystem=${followsSystem}`);
    // EntryAbility applies the window colours on the UI thread, and
    // pages/Index.ets paints the status-bar strip, so both surfaces change
    // together and no worker-thread window call can race the UI.
    publishJoplinTheme(backgroundColor, isDark, followsSystem);
    // Persist the resolved theme so the next cold start paints the strip with
    // this colour before JS is up (no system-mode mismatch at startup).
    saveJoplinNativeTheme(this.ctx.uiAbilityContext as common.UIAbilityContext, backgroundColor, isDark, followsSystem);
  }

  // The startup colour the UI thread already painted (EntryAbility.onWindowSetup).
  // The JS loading/error page uses it as its background until the real settings
  // load: redux starts with no theme and would otherwise render a white page
  // under the dark strip — the "separately cut" status bar of UX 2.2.6.
  public getStartupTheme(): string {
    const context = this.ctx.uiAbilityContext as common.UIAbilityContext;
    const isDark = context.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    const theme = loadJoplinNativeTheme(context, isDark);
    this.ctx.logger.info(`[JoplinBars] getStartupTheme systemDark=${isDark} backgroundColor=${theme.backgroundColor} isDark=${theme.isDark}`);
    return JSON.stringify(theme);
  }
}