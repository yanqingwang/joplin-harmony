/**
 * Audio recorder TurboModule backed by @kit.MediaKit AVRecorder.
 *
 * Recording is written to an AAC/M4A file in the app cache. The microphone
 * permission is requested at runtime from the UI thread so the system dialog
 * can be shown, and the permission is declared in module.json5 so it also
 * appears in the system settings.
 */

import { UITurboModule, UITurboModuleContext } from '@rnoh/react-native-openharmony/ts';
import { common } from '@kit.AbilityKit';
import { abilityAccessCtrl } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { media } from '@kit.MediaKit';

const MICROPHONE_PERMISSION = 'ohos.permission.MICROPHONE';

export class JoplinAudioRecorderModule extends UITurboModule {
  public static readonly NAME = 'JoplinAudioRecorder';

  private recorder: media.AVRecorder | null = null;
  private file: fs.File | null = null;
  private path: string = '';

  public constructor(ctx: UITurboModuleContext) {
    super(ctx);
  }

  private context(): common.UIAbilityContext {
    return this.ctx.uiAbilityContext as common.UIAbilityContext;
  }

  public async hasPermission(): Promise<boolean> {
    try {
      const atManager = abilityAccessCtrl.createAtManager();
      const tokenId = this.context().applicationInfo.accessTokenId;
      const status = atManager.checkAccessTokenSync(tokenId, MICROPHONE_PERMISSION);
      return status === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    } catch (error) {
      return false;
    }
  }

  public async requestPermission(): Promise<boolean> {
    try {
      const atManager = abilityAccessCtrl.createAtManager();
      const result = await atManager.requestPermissionsFromUser(this.context(), [MICROPHONE_PERMISSION]);
      return result.authResults.length > 0 && result.authResults[0] === 0;
    } catch (error) {
      return false;
    }
  }

  private async releaseCurrent(): Promise<void> {
    const recorder = this.recorder;
    const file = this.file;
    this.recorder = null;
    this.file = null;
    this.path = '';
    if (recorder) {
      try {
        await recorder.release();
      } catch (error) {
        // Already released or in an invalid state.
      }
    }
    if (file) {
      try {
        fs.closeSync(file);
      } catch (error) {
        // Already closed.
      }
    }
  }

  public async prepare(): Promise<string> {
    if (!(await this.hasPermission())) {
      throw new Error('Microphone permission not granted');
    }
    await this.releaseCurrent();
    const context = this.context();
    const path = `${context.cacheDir}/recording-${Date.now()}.m4a`;
    const file = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
    const recorder = await media.createAVRecorder();
    const profile: media.AVRecorderProfile = {
      audioBitrate: 64000,
      audioChannels: 2,
      audioCodec: media.CodecMimeType.AUDIO_AAC,
      audioSampleRate: 44100,
      fileFormat: media.ContainerFormatType.CFT_MPEG_4A,
    };
    const config: media.AVRecorderConfig = {
      audioSourceType: media.AudioSourceType.AUDIO_SOURCE_TYPE_MIC,
      profile: profile,
      url: `fd://${file.fd}`,
    };
    try {
      await recorder.prepare(config);
    } catch (error) {
      try {
        await recorder.release();
      } catch (releaseError) {
        // Ignore cleanup failure.
      }
      fs.closeSync(file);
      throw new Error('Failed to prepare audio recording');
    }
    this.recorder = recorder;
    this.file = file;
    this.path = path;
    return path;
  }

  public async start(): Promise<void> {
    if (!this.recorder) {
      throw new Error('Recorder is not prepared');
    }
    await this.recorder.start();
  }

  public async stop(): Promise<string> {
    const recorder = this.recorder;
    const file = this.file;
    const path = this.path;
    this.recorder = null;
    this.file = null;
    this.path = '';
    if (!recorder) {
      throw new Error('Recorder is not prepared');
    }
    try {
      await recorder.stop();
    } finally {
      try {
        await recorder.release();
      } catch (releaseError) {
        // Ignore cleanup failure.
      }
      if (file) {
        try {
          fs.closeSync(file);
        } catch (closeError) {
          // Ignore cleanup failure.
        }
      }
    }
    return path;
  }
}
