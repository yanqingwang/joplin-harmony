/**
 * Applies the Joplin theme to the HarmonyOS system bars and window background.
 *
 * The status bar sits outside the RN surface and the navigation bar is painted
 * by the system (the app requests a non-immersive window), so neither follows
 * the React theme on its own: without this the bars stay white in dark mode and
 * read as a separate strip (AppGallery UX standard 2.2.6 / 2.2.1). The theme is
 * only known to JS, so Joplin reports it here whenever it changes; the same
 * colour is used for both bars, their content colour and the window background
 * so the bars always blend with the page.
 */

import { AnyThreadTurboModule, AnyThreadTurboModuleContext } from '@rnoh/react-native-openharmony/ts';
import window from '@ohos.window';
import { publishJoplinTheme } from './JoplinThemeEvent';

export class JoplinSystemBarsModule extends AnyThreadTurboModule {
  public static readonly NAME = 'JoplinSystemBars';

  public constructor(ctx: AnyThreadTurboModuleContext) {
    super(ctx);
  }

  public setThemeBackground(backgroundColor: string, isDark: boolean): void {
    const contentColor = isDark ? '#FFFFFF' : '#000000';
    this.ctx.logger.info(`[JoplinBars] theme backgroundColor=${backgroundColor} isDark=${isDark}`);
    // The status-bar strip in an immersive window is painted by pages/Index.ets;
    // this is the only channel that carries the exact theme colour to it.
    publishJoplinTheme(backgroundColor);
    window.getLastWindow(this.ctx.uiAbilityContext).then((mainWindow) => {
      mainWindow.setWindowSystemBarProperties({
        statusBarColor: backgroundColor,
        statusBarContentColor: contentColor,
        navigationBarColor: backgroundColor,
        navigationBarContentColor: contentColor,
      }).then(() => {
        this.ctx.logger.info(`[JoplinBars] applied backgroundColor=${backgroundColor} isDark=${isDark}`);
      }).catch((error: Error) => {
        this.ctx.logger.error(`[JoplinBars] setWindowSystemBarProperties failed: ${JSON.stringify(error)}`);
      });
      try {
        mainWindow.setWindowBackgroundColor(backgroundColor);
      } catch (error) {
        // The window background is only visible in immersive windows.
      }
    }).catch((error: Error) => {
      this.ctx.logger.error(`[JoplinBars] getLastWindow failed: ${JSON.stringify(error)}`);
    });
  }
}
