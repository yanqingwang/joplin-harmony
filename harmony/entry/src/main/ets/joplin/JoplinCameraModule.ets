/**
 * Camera TurboModule backed by the HarmonyOS system camera picker.
 *
 * Joplin's expo-camera flow expects a native camera view. RNOH has no
 * expo-camera port, so this module launches the system camera instead: the
 * picker owns the preview and the camera permission, and the app only receives
 * the resulting file. This avoids asking for ohos.permission.CAMERA and the
 * empty "no permission" settings page AppGallery flagged.
 *
 * It is a UITurboModule because cameraPicker must be started from the UI
 * thread's UIAbility.
 */

import { UITurboModule, UITurboModuleContext } from '@rnoh/react-native-openharmony/ts';
import { camera, cameraPicker } from '@kit.CameraKit';
import { common } from '@kit.AbilityKit';
import { fileIo as fs, fileUri } from '@kit.CoreFileKit';

export class JoplinCameraModule extends UITurboModule {
  public static readonly NAME = 'JoplinCamera';

  public constructor(ctx: UITurboModuleContext) {
    super(ctx);
  }

  public async takePhoto(facingFront: boolean): Promise<string> {
    const context = this.ctx.uiAbilityContext as common.UIAbilityContext;
    const path = `${context.cacheDir}/joplin-camera-${Date.now()}.jpg`;
    // cameraPicker writes only to an existing writable file when saveUri is
    // set; create it first so the result lands directly in the app sandbox.
    const file = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE);
    fs.closeSync(file);

    try {
      const result = await cameraPicker.pick(context, [cameraPicker.PickerMediaType.PHOTO], {
        cameraPosition: facingFront
          ? camera.CameraPosition.CAMERA_POSITION_FRONT
          : camera.CameraPosition.CAMERA_POSITION_BACK,
        saveUri: fileUri.getUriFromPath(path),
      });
      if (result.resultCode !== 0 || !result.resultUri) {
        throw new Error('Camera picker was cancelled');
      }
      return path;
    } catch (error) {
      try {
        fs.unlinkSync(path);
      } catch (unlinkError) {
        // The picker may already have removed the file.
      }
      throw new Error('Camera picker failed');
    }
  }
}
