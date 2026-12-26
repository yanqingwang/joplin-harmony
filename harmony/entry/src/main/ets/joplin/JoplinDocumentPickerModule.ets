/**
 * Document picker TurboModule backed by the HarmonyOS system file picker.
 *
 * Joplin expects picker results to be readable file paths. The system picker
 * only grants temporary access to content URIs, so the selected files are
 * copied into the app cache and the sandbox paths are returned to JS.
 */

import { UITurboModule, UITurboModuleContext } from '@rnoh/react-native-openharmony/ts';
import { common } from '@kit.AbilityKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { copyUriToPath, decodeFileName, ensureDirectory, mimeForName } from './PickerUtils';

interface PickedFile {
  uri: string;
  name: string;
  type: string;
}

export class JoplinDocumentPickerModule extends UITurboModule {
  public static readonly NAME = 'JoplinDocumentPicker';

  public constructor(ctx: UITurboModuleContext) {
    super(ctx);
  }

  private context(): common.UIAbilityContext {
    return this.ctx.uiAbilityContext as common.UIAbilityContext;
  }

  private copyToCache(uri: string, index: number): PickedFile {
    const context = this.context();
    const dir = `${context.cacheDir}/joplin-picked`;
    ensureDirectory(dir);
    const name = decodeFileName(uri);
    const dest = `${dir}/${Date.now()}-${index}-${name}`;
    copyUriToPath(uri, dest);
    return { uri: dest, name: name, type: mimeForName(name) };
  }

  public async pick(multiple: boolean, maxCount: number): Promise<string> {
    const options = new picker.DocumentSelectOptions();
    options.selectMode = picker.DocumentSelectMode.FILE;
    options.maxSelectNumber = multiple ? Math.max(1, maxCount) : 1;
    const documentPicker = new picker.DocumentViewPicker(this.context());
    let uris: string[] = [];
    try {
      uris = await documentPicker.select(options);
    } catch (error) {
      // The picker rejects when the user cancels the dialog.
      return '[]';
    }
    const results: PickedFile[] = [];
    for (let i = 0; i < uris.length; i++) {
      results.push(this.copyToCache(uris[i], i));
    }
    return JSON.stringify(results);
  }
}
