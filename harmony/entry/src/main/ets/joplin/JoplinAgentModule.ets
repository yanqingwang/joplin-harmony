/**
 * In-app command layer bridge exposed to JS as the JoplinAgent TurboModule.
 *
 * It shares the ArkTS implementation with AgentExtensionAbility, so the CLI
 * protocol can also be exercised from inside the app (debug self-tests and
 * future in-app agent surfaces).
 */

import { AnyThreadTurboModule, AnyThreadTurboModuleContext } from '@rnoh/react-native-openharmony/ts';
import { common } from '@kit.AbilityKit';
import { AgentRpcHandler } from '../agent/AgentRpcHandler';
import { JoplinCommands } from '../agent/JoplinCommands';

export class JoplinAgentModule extends AnyThreadTurboModule {
  public static readonly NAME = 'JoplinAgent';

  private commands: JoplinCommands | null = null;
  private rpc: AgentRpcHandler | null = null;

  public constructor(ctx: AnyThreadTurboModuleContext) {
    super(ctx);
  }

  private context(): common.Context {
    return this.ctx.uiAbilityContext as common.UIAbilityContext;
  }

  public async runCommand(requestJson: string): Promise<string> {
    if (!this.commands) {
      this.commands = new JoplinCommands(this.context());
    }
    return this.commands.executeJson(requestJson);
  }

  public async runRpc(requestJson: string): Promise<string> {
    if (!this.rpc) {
      this.rpc = new AgentRpcHandler(this.context());
    }
    const frames = await this.rpc.handleFrames(requestJson);
    return JSON.stringify(frames);
  }
}
