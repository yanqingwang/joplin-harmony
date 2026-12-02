/**
 * Applies the Joplin theme to the HarmonyOS system bars and window background.
 *
 * The window runs in the immersive layout: the status bar is transparent and
 * the page paints that strip with the Joplin background colour, so the bar and
 * page form one continuous surface (AppGallery UX standard 2.2.6). The
 * navigation bar is still painted by the system, and neither bar follows the
 * React theme on its own: without this the bars stay white in dark mode and
 * read as a separate strip. The theme is only known to JS, so Joplin reports it
 * here whenever it changes; the same colour is used for the navigation bar, both
 * content colours and the window background so the bars always blend with the
 * page.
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
        statusBarColor: '#00000000',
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
