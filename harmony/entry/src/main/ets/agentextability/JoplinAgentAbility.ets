/**
 * AgentExtensionAbility entry point for Xiaoyi (端A2A).
 *
 * The name "JoplinAgentAbility" must match the 应用服务名称 configured on
 * 小艺开放平台 and appInfo.abilityName in agent_config.json.
 */

import { AgentExtensionAbility, common, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AgentRpcHandler } from '../agent/AgentRpcHandler';

const DOMAIN = 0x0000;
const TAG = 'JoplinAgentAbility';

export default class JoplinAgentAbility extends AgentExtensionAbility {
  private handler: AgentRpcHandler | null = null;

  public onCreate(want: Want): void {
    hilog.info(DOMAIN, TAG, 'onCreate');
  }

  public onConnect(want: Want, proxy: common.AgentHostProxy): void {
    this.ensureHandler();
    hilog.info(DOMAIN, TAG, 'onConnect');
  }

  public onData(proxy: common.AgentHostProxy, data: string): void {
    const handler = this.ensureHandler();
    hilog.info(DOMAIN, TAG, 'onData len=%{public}d', data.length);
    handler.handleFrames(data).then((frames: string[]) => {
      try {
        for (const frame of frames) {
          proxy.sendData(frame);
        }
        hilog.info(DOMAIN, TAG, 'sendData success frames=%{public}d', frames.length);
      } catch (e) {
        const err = e as Error;
        hilog.error(DOMAIN, TAG, 'sendData failed: %{public}s', err.message);
      }
    }).catch((err: Error) => {
      hilog.error(DOMAIN, TAG, 'handleFrames failed: %{public}s', err.message);
    });
  }

  public onDisconnect(want: Want, proxy: common.AgentHostProxy): void {
    hilog.info(DOMAIN, TAG, 'onDisconnect');
  }

  public onDestroy(): void {
    this.handler = null;
    hilog.info(DOMAIN, TAG, 'onDestroy');
  }

  private ensureHandler(): AgentRpcHandler {
    if (!this.handler) {
      this.handler = new AgentRpcHandler(this.context);
    }
    return this.handler;
  }
}
