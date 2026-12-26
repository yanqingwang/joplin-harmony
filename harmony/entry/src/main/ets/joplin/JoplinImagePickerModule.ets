/**
 * Image picker TurboModule backed by the HarmonyOS system photo picker.
 *
 * The photo picker grants access to selected media URIs without requesting a
 * gallery permission. Selected images are copied into the app cache so Joplin
 * can read them as regular sandbox files; formats other than JPEG/PNG are
 * re-encoded to JPEG because the notebook icon flow only accepts those.
 */

import { UITurboModule, UITurboModuleContext } from '@rnoh/react-native-openharmony/ts';
import { common } from '@kit.AbilityKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { copyUriToPath, decodeFileName, ensureDirectory } from './PickerUtils';

interface PickedImage {
  uri: string;
  fileName: string;
  type: string;
}

export class JoplinImagePickerModule extends UITurboModule {
  public static readonly NAME = 'JoplinImagePicker';

  public constructor(ctx: UITurboModuleContext) {
    super(ctx);
  }

  private context(): common.UIAbilityContext {
    return this.ctx.uiAbilityContext as common.UIAbilityContext;
  }

  private extensionOf(name: string): string {
    const dot = name.lastIndexOf('.');
    return dot >= 0 ? name.substring(dot + 1).toLowerCase() : '';
  }

  private baseNameOf(name: string): string {
    const dot = name.lastIndexOf('.');
    return dot > 0 ? name.substring(0, dot) : name;
  }

  private async convertToJpeg(uri: string, dest: string): Promise<void> {
    const sourceFile = fs.openSync(uri, fs.OpenMode.READ_ONLY);
    try {
      const source = image.createImageSource(sourceFile.fd);
      try {
        const pixelMap = await source.createPixelMap();
        try {
          const packer = image.createImagePacker();
          try {
            const out = fs.openSync(dest, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
            try {
              await packer.packToFile(pixelMap, out.fd, { format: 'image/jpeg', quality: 90 });
            } finally {
              fs.closeSync(out);
            }
          } finally {
            await packer.release();
          }
        } finally {
          await pixelMap.release();
        }
      } finally {
        await source.release();
      }
    } finally {
      fs.closeSync(sourceFile);
    }
  }

  private async copyToCache(uri: string, index: number): Promise<PickedImage> {
    const context = this.context();
    const dir = `${context.cacheDir}/joplin-picked`;
    ensureDirectory(dir);
    const name = decodeFileName(uri);
    const ext = this.extensionOf(name);
    const stamp = Date.now();
    if (ext === 'png') {
      const dest = `${dir}/${stamp}-${index}-${name}`;
      copyUriToPath(uri, dest);
      return { uri: dest, fileName: name, type: 'image/png' };
    }
    if (ext === 'jpg' || ext === 'jpeg') {
      const dest = `${dir}/${stamp}-${index}-${name}`;
      copyUriToPath(uri, dest);
      return { uri: dest, fileName: name, type: 'image/jpeg' };
    }
    const jpegName = `${this.baseNameOf(name)}.jpg`;
    const dest = `${dir}/${stamp}-${index}-${jpegName}`;
    await this.convertToJpeg(uri, dest);
    return { uri: dest, fileName: jpegName, type: 'image/jpeg' };
  }

  public async pickImages(maxCount: number): Promise<string> {
    const options = new photoAccessHelper.PhotoSelectOptions();
    options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
    options.maxSelectNumber = maxCount > 0 ? maxCount : 1;
    const photoPicker = new photoAccessHelper.PhotoViewPicker();
    let result: photoAccessHelper.PhotoSelectResult;
    try {
      result = await photoPicker.select(options);
    } catch (error) {
      // The picker rejects when the user cancels the dialog.
      return '[]';
    }
    if (!result || !result.photoUris || result.photoUris.length === 0) {
      return '[]';
    }
    const results: PickedImage[] = [];
    for (let i = 0; i < result.photoUris.length; i++) {
      results.push(await this.copyToCache(result.photoUris[i], i));
    }
    return JSON.stringify(results);
  }
}
