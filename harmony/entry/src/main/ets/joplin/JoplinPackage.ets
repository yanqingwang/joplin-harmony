/**
 * Registers the hand-written TurboModules that stand in for native modules
 * Joplin depends on but that have no HarmonyOS build.
 *
 * Mirrors the layout used by the published @react-native-oh-tpl packages: a
 * concrete factory class per package, returned from
 * createAnyThreadTurboModuleFactory.
 */

import {
  RNPackage,
  AnyThreadTurboModule,
  AnyThreadTurboModuleContext,
  AnyThreadTurboModuleFactory,
  UITurboModule,
  UITurboModuleContext,
} from '@rnoh/react-native-openharmony/ts';
import { JoplinSQLiteModule } from './JoplinSQLiteModule';
import { JoplinFileSystemModule } from './JoplinFileSystemModule';
import { JoplinCryptoModule } from './JoplinCryptoModule';
import { JoplinI18nModule } from './JoplinI18nModule';
import { JoplinSystemBarsModule } from './JoplinSystemBarsModule';
import { JoplinCameraModule } from './JoplinCameraModule';
import { JoplinDocumentPickerModule } from './JoplinDocumentPickerModule';
import { JoplinImagePickerModule } from './JoplinImagePickerModule';
import { JoplinAudioRecorderModule } from './JoplinAudioRecorderModule';
import { JoplinAgentModule } from './JoplinAgentModule';

class JoplinTurboModulesFactory extends AnyThreadTurboModuleFactory {
  public createTurboModule(name: string): AnyThreadTurboModule | null {
    if (name === JoplinSQLiteModule.NAME) {
      return new JoplinSQLiteModule(this.ctx);
    }
    if (name === JoplinFileSystemModule.NAME) {
      return new JoplinFileSystemModule(this.ctx);
    }
    if (name === JoplinCryptoModule.NAME) {
      return new JoplinCryptoModule(this.ctx);
    }
    if (name === JoplinI18nModule.NAME) {
      return new JoplinI18nModule(this.ctx);
    }
    if (name === JoplinSystemBarsModule.NAME) {
      return new JoplinSystemBarsModule(this.ctx);
    }
    if (name === JoplinAgentModule.NAME) {
      return new JoplinAgentModule(this.ctx);
    }
    return null;
  }

  public hasTurboModule(name: string): boolean {
    return name === JoplinSQLiteModule.NAME || name === JoplinFileSystemModule.NAME || name === JoplinCryptoModule.NAME || name === JoplinI18nModule.NAME || name === JoplinSystemBarsModule.NAME || name === JoplinAgentModule.NAME;
  }
}

export class JoplinPackage extends RNPackage {
  public createAnyThreadTurboModuleFactory(ctx: AnyThreadTurboModuleContext): AnyThreadTurboModuleFactory {
    return new JoplinTurboModulesFactory(ctx);
  }

  // The system camera picker and the other pickers/permission prompts must be
  // started on the UI thread, so they cannot use the AnyThread factory above.
  public getUITurboModuleFactoryByNameMap(): Map<string, (ctx: UITurboModuleContext) => UITurboModule | null> {
    return new Map<string, (ctx: UITurboModuleContext) => UITurboModule | null>([
      [JoplinCameraModule.NAME, (ctx: UITurboModuleContext) => new JoplinCameraModule(ctx)],
      [JoplinDocumentPickerModule.NAME, (ctx: UITurboModuleContext) => new JoplinDocumentPickerModule(ctx)],
      [JoplinImagePickerModule.NAME, (ctx: UITurboModuleContext) => new JoplinImagePickerModule(ctx)],
      [JoplinAudioRecorderModule.NAME, (ctx: UITurboModuleContext) => new JoplinAudioRecorderModule(ctx)],
    ]);
  }
}
