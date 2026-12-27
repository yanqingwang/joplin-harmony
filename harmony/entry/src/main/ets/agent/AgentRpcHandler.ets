/**
 * On-device A2A agent handler (端A2A / Xiaoyi).
 *
 * Implements the JSON-RPC 2.0 MessageStream and TasksCancel methods used by
 * AgentExtensionAbility, keeps conversation context (last loaded note, last
 * search results), asks for missing information with TASK_STATE_INPUT_REQUIRED
 * and routes natural-language requests through AgentIntentParser into the
 * Joplin command layer.
 */

import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  AttachmentSpec,
  CommandData,
  CommandRequest,
  CommandResponse,
  formatDateTime,
  newPrefixedId,
  NoteData,
  NoteSummary,
  strOr,
  UpdateOperation,
} from './AgentModels';
import { JoplinCommands } from './JoplinCommands';
import { ParsedIntent, parseIntent, parseCreateReply } from './AgentIntentParser';

const DOMAIN = 0x0000;
const TAG = 'JoplinAgent';
const AGENT_ID = 'joplin-notes-agent';
const AGENT_VERSION = '1.0.0';
const HEX_ID_RE = /^[0-9a-fA-F]{32}$/;

export interface A2aPart {
  text?: string;
  url?: string;
  filename?: string;
  mediaType?: string;
  data?: Object;
}

export interface A2aMessage {
  messageId?: string;
  role?: string;
  contextId?: string;
  taskId?: string;
  parts?: A2aPart[];
}

export interface A2aMetadata {
  traceId?: string;
  agentId?: string;
  appVersion?: string;
}

export interface A2aParams {
  message?: A2aMessage;
  metadata?: A2aMetadata;
  id?: string | number;
}

export interface RpcRequest {
  jsonrpc?: string;
  id?: string | number;
  method?: string;
  params?: A2aParams;
}

interface TextPart {
  text: string;
  mediaType: string;
}

interface Artifact {
  artifactId: string;
  parts: TextPart[];
}

interface TaskStatus {
  state: string;
  message?: A2aMessage;
  timestamp: string;
}

interface TaskResult {
  id: string;
  contextId: string;
  status: TaskStatus;
  artifacts?: Artifact[];
}

interface ResultMetadata {
  traceId?: string;
  agentId: string;
  agentVersion: string;
}

interface TaskResponseResult {
  task: TaskResult;
  metadata: ResultMetadata;
}

interface RpcTaskResponse {
  jsonrpc: string;
  id: string | number | null;
  result: TaskResponseResult;
}

interface StatusUpdate {
  taskId: string;
  contextId: string;
  status: TaskStatus;
}

interface StatusUpdateResult {
  statusUpdate: StatusUpdate;
  metadata: ResultMetadata;
}

interface RpcStatusUpdateResponse {
  jsonrpc: string;
  id: string | number | null;
  result: StatusUpdateResult;
}

interface ArtifactUpdate {
  taskId: string;
  contextId: string;
  artifact: Artifact;
  append: boolean;
  lastChunk: boolean;
}

interface ArtifactUpdateResult {
  artifactUpdate: ArtifactUpdate;
  metadata: ResultMetadata;
}

interface RpcArtifactUpdateResponse {
  jsonrpc: string;
  id: string | number | null;
  result: ArtifactUpdateResult;
}

interface ErrorDetail {
  code: string;
  message: string;
}

interface CancelErrorData {
  error: ErrorDetail;
}

interface CancelResult {
  id: string;
  contextId: string;
  status: TaskStatus;
}

interface RpcCancelResponse {
  jsonrpc: string;
  id: string | number | null;
  result: CancelResult;
}

interface RpcErrorBody {
  code: number;
  message: string;
}

interface RpcErrorResponse {
  jsonrpc: string;
  id: string | number | null;
  error: RpcErrorBody;
}

interface PendingAction {
  kind: string;
  title?: string;
  folder?: string;
  tags?: string[];
  operations?: UpdateOperation[];
  candidates?: NoteSummary[];
  pickAction?: string;
  actionLabel?: string;
}

interface TaskRecord {
  id: string;
  contextId: string;
  state: string;
  pending: PendingAction | null;
}

interface ContextRecord {
  contextId: string;
  lastNoteId: string;
  lastNoteTitle: string;
  lastNoteUpdatedTime: number;
  lastSearchResults: NoteSummary[];
  tasks: Map<string, TaskRecord>;
}

interface IntentOutcome {
  failed: boolean;
  text: string;
  pending: PendingAction | null;
}

interface LookupResult {
  outcome: IntentOutcome | null;
  note: NoteData | null;
  expectedUpdatedTime: number;
}

function nowIso(): string {
  return new Date().toISOString();
}

function rpcError(id: string | number | null, code: number, message: string): RpcErrorResponse {
  const body: RpcErrorBody = { code: code, message: message };
  return { jsonrpc: '2.0', id: id, error: body };
}

function completedOutcome(text: string): IntentOutcome {
  return { failed: false, text: text, pending: null };
}

function failedOutcome(text: string): IntentOutcome {
  return { failed: true, text: text, pending: null };
}

function inputRequiredOutcome(pending: PendingAction, text: string): IntentOutcome {
  return { failed: false, text: text, pending: pending };
}

export class AgentRpcHandler {
  private commands: JoplinCommands;
  private contexts: Map<string, ContextRecord> = new Map();
  private taskIndex: Map<string, TaskRecord> = new Map();
  private queue: Promise<void> = Promise.resolve();

  constructor(context: common.Context) {
    this.commands = new JoplinCommands(context);
  }

  public handleFrames(data: string): Promise<string[]> {
    const result = this.queue.then((): Promise<string[]> => this.process(data));
    this.queue = result.then((): void => {
      return;
    }, (): void => {
      return;
    });
    return result;
  }

  public async handle(data: string): Promise<string> {
    const frames = await this.handleFrames(data);
    if (frames.length === 0) {
      return '';
    }
    return frames[0];
  }

  private async process(data: string): Promise<string[]> {
    let request: RpcRequest;
    try {
      const parsed = JSON.parse(data) as RpcRequest;
      if (!parsed || typeof parsed !== 'object') {
        throw new Error('Request must be a JSON object');
      }
      request = parsed;
    } catch (e) {
      return [JSON.stringify(rpcError(null, -32700, 'Parse error'))];
    }

    const id: string | number | null = (request.id === undefined || request.id === null) ? null : request.id;
    const method = strOr(request.method, '');
    try {
      if (method === 'MessageStream') {
        return await this.handleMessageStream(request, id);
      }
      if (method === 'TasksCancel') {
        return await this.handleCancel(request, id);
      }
      return [JSON.stringify(rpcError(id, -32601, `Method not found: ${method}`))];
    } catch (e) {
      const err = e as Error;
      hilog.error(DOMAIN, TAG, 'rpc failed: %{public}s', err.message);
      return [JSON.stringify(rpcError(id, -32603, err.message.length > 0 ? err.message : 'Internal error'))];
    }
  }

  // ------------------------------------------------------------ messages

  private async handleMessageStream(request: RpcRequest, id: string | number | null): Promise<string[]> {
    const params = request.params;
    const message = params ? params.message : undefined;
    if (!message) {
      return [JSON.stringify(rpcError(id, -32602, 'Missing params.message'))];
    }
    const text = this.extractText(message);
    const attachments = this.extractAttachments(message);
    const metadata = this.buildMetadata(params);
    const contextId = strOr(message.contextId, '').trim();
    const taskId = strOr(message.taskId, '').trim();

    if (taskId.length > 0) {
      const task = this.taskIndex.get(taskId);
      if (!task) {
        return [JSON.stringify(rpcError(id, -32001, `Task not found: ${taskId}`))];
      }
      const context = this.contexts.get(task.contextId);
      if (!context) {
        return [JSON.stringify(rpcError(id, 99911222, `Invalid contextId: ${task.contextId}`))];
      }
      if (task.state !== 'input_required') {
        return [JSON.stringify(rpcError(id, -32004, 'Task is not accepting messages'))];
      }
      return await this.continueTask(task, context, text, attachments, id, metadata);
    }

    let context: ContextRecord;
    if (contextId.length > 0) {
      const existing = this.contexts.get(contextId);
      if (!existing) {
        return [JSON.stringify(rpcError(id, 99911222, `Invalid contextId: ${contextId}`))];
      }
      context = existing;
    } else {
      context = this.createContext();
    }

    const task: TaskRecord = {
      id: newPrefixedId('task'),
      contextId: context.contextId,
      state: 'working',
      pending: null,
    };
    this.registerTask(context, task);

    const outcome = await this.safeRunUserTurn(context, task, text, attachments);
    if (outcome.pending) {
      task.pending = outcome.pending;
      task.state = 'input_required';
      const submitted: TaskStatus = { state: 'TASK_STATE_SUBMITTED', timestamp: nowIso() };
      const submittedTask: TaskResult = { id: task.id, contextId: context.contextId, status: submitted };
      const taskFrame: RpcTaskResponse = {
        jsonrpc: '2.0',
        id: id,
        result: { task: submittedTask, metadata: metadata },
      };
      const inputStatus: TaskStatus = {
        state: 'TASK_STATE_INPUT_REQUIRED',
        message: this.agentMessage(outcome.text),
        timestamp: nowIso(),
      };
      const updateFrame: RpcStatusUpdateResponse = {
        jsonrpc: '2.0',
        id: id,
        result: {
          statusUpdate: { taskId: task.id, contextId: context.contextId, status: inputStatus },
          metadata: metadata,
        },
      };
      return [JSON.stringify(taskFrame), JSON.stringify(updateFrame)];
    }
    if (outcome.failed) {
      task.state = 'failed';
      task.pending = null;
      const status: TaskStatus = {
        state: 'TASK_STATE_FAILED',
        message: this.agentMessage(outcome.text),
        timestamp: nowIso(),
      };
      const taskResult: TaskResult = { id: task.id, contextId: context.contextId, status: status };
      const response: RpcTaskResponse = {
        jsonrpc: '2.0',
        id: id,
        result: { task: taskResult, metadata: metadata },
      };
      return [JSON.stringify(response)];
    }
    task.state = 'completed';
    task.pending = null;
    const status: TaskStatus = { state: 'TASK_STATE_COMPLETED', timestamp: nowIso() };
    const taskResult: TaskResult = {
      id: task.id,
      contextId: context.contextId,
      status: status,
      artifacts: [this.textArtifact(outcome.text)],
    };
    const response: RpcTaskResponse = {
      jsonrpc: '2.0',
      id: id,
      result: { task: taskResult, metadata: metadata },
    };
    return [JSON.stringify(response)];
  }

  private async continueTask(
    task: TaskRecord,
    context: ContextRecord,
    text: string,
    attachments: AttachmentSpec[],
    id: string | number | null,
    metadata: ResultMetadata
  ): Promise<string[]> {
    const outcome = await this.safeResolvePending(context, task, text, attachments);
    if (outcome.pending) {
      task.pending = outcome.pending;
      task.state = 'input_required';
      const status: TaskStatus = {
        state: 'TASK_STATE_INPUT_REQUIRED',
        message: this.agentMessage(outcome.text),
        timestamp: nowIso(),
      };
      const response: RpcStatusUpdateResponse = {
        jsonrpc: '2.0',
        id: id,
        result: {
          statusUpdate: { taskId: task.id, contextId: context.contextId, status: status },
          metadata: metadata,
        },
      };
      return [JSON.stringify(response)];
    }
    if (outcome.failed) {
      task.state = 'failed';
      task.pending = null;
      const status: TaskStatus = {
        state: 'TASK_STATE_FAILED',
        message: this.agentMessage(outcome.text),
        timestamp: nowIso(),
      };
      const response: RpcStatusUpdateResponse = {
        jsonrpc: '2.0',
        id: id,
        result: {
          statusUpdate: { taskId: task.id, contextId: context.contextId, status: status },
          metadata: metadata,
        },
      };
      return [JSON.stringify(response)];
    }
    task.state = 'completed';
    task.pending = null;
    const artifactUpdate: ArtifactUpdate = {
      taskId: task.id,
      contextId: context.contextId,
      artifact: this.textArtifact(outcome.text),
      append: false,
      lastChunk: true,
    };
    const artifactFrame: RpcArtifactUpdateResponse = {
      jsonrpc: '2.0',
      id: id,
      result: { artifactUpdate: artifactUpdate, metadata: metadata },
    };
    const status: TaskStatus = { state: 'TASK_STATE_COMPLETED', timestamp: nowIso() };
    const statusFrame: RpcStatusUpdateResponse = {
      jsonrpc: '2.0',
      id: id,
      result: {
        statusUpdate: { taskId: task.id, contextId: context.contextId, status: status },
        metadata: metadata,
      },
    };
    return [JSON.stringify(artifactFrame), JSON.stringify(statusFrame)];
  }

  private async handleCancel(request: RpcRequest, id: string | number | null): Promise<string[]> {
    const params = request.params;
    const rawId = params ? params.id : undefined;
    let taskId = '';
    if (typeof rawId === 'string') {
      taskId = rawId.trim();
    } else if (typeof rawId === 'number') {
      taskId = String(rawId);
    }
    if (taskId.length === 0) {
      return [JSON.stringify(rpcError(id, -32602, 'Missing params.id'))];
    }
    const task = this.taskIndex.get(taskId);
    if (!task) {
      return [JSON.stringify(rpcError(id, -32001, `Task not found: ${taskId}`))];
    }
    if (task.state === 'completed' || task.state === 'failed' || task.state === 'cancelled') {
      const errorData: CancelErrorData = { error: { code: '99911200', message: 'Task already finished' } };
      const errorPart: A2aPart = { data: errorData };
      const message: A2aMessage = {
        role: 'ROLE_AGENT',
        messageId: newPrefixedId('msg'),
        parts: [errorPart],
      };
      const result: CancelResult = {
        id: task.id,
        contextId: task.contextId,
        status: {
          state: 'TASK_STATE_FAILED',
          message: message,
          timestamp: nowIso(),
        },
      };
      const response: RpcCancelResponse = { jsonrpc: '2.0', id: id, result: result };
      return [JSON.stringify(response)];
    }
    task.state = 'cancelled';
    task.pending = null;
    const result: CancelResult = {
      id: task.id,
      contextId: task.contextId,
      status: { state: 'TASK_STATE_CANCELED', timestamp: nowIso() },
    };
    const response: RpcCancelResponse = { jsonrpc: '2.0', id: id, result: result };
    return [JSON.stringify(response)];
  }

  // ------------------------------------------------------------ context

  private createContext(): ContextRecord {
    if (this.contexts.size >= 100) {
      const firstKey = this.contexts.keys().next().value as string;
      const dropped = this.contexts.get(firstKey);
      if (dropped) {
        dropped.tasks.forEach((task: TaskRecord): void => {
          this.taskIndex.delete(task.id);
        });
      }
      this.contexts.delete(firstKey);
    }
    const context: ContextRecord = {
      contextId: newPrefixedId('ctx'),
      lastNoteId: '',
      lastNoteTitle: '',
      lastNoteUpdatedTime: 0,
      lastSearchResults: [],
      tasks: new Map(),
    };
    this.contexts.set(context.contextId, context);
    return context;
  }

  private registerTask(context: ContextRecord, task: TaskRecord): void {
    context.tasks.set(task.id, task);
    this.taskIndex.set(task.id, task);
  }

  private rememberNote(context: ContextRecord, note: NoteData): void {
    context.lastNoteId = note.id;
    context.lastNoteTitle = note.title;
    context.lastNoteUpdatedTime = note.updatedTime;
  }

  private buildMetadata(params: A2aParams | undefined): ResultMetadata {
    let traceId = '';
    let agentId = '';
    if (params && params.metadata) {
      traceId = strOr(params.metadata.traceId, '');
      agentId = strOr(params.metadata.agentId, '');
    }
    const metadata: ResultMetadata = {
      agentId: agentId.length > 0 ? agentId : AGENT_ID,
      agentVersion: AGENT_VERSION,
    };
    if (traceId.length > 0) {
      metadata.traceId = traceId;
    }
    return metadata;
  }

  private extractText(message: A2aMessage): string {
    const parts = message.parts;
    if (!parts || parts.length === 0) {
      return '';
    }
    const texts: string[] = [];
    for (const part of parts) {
      if (part && typeof part.text === 'string' && part.text.length > 0) {
        texts.push(part.text);
      }
    }
    return texts.join('\n').trim();
  }

  private extractAttachments(message: A2aMessage): AttachmentSpec[] {
    const specs: AttachmentSpec[] = [];
    const parts = message.parts;
    if (!parts || parts.length === 0) {
      return specs;
    }
    for (const part of parts) {
      if (!part || typeof part.url !== 'string' || part.url.trim().length === 0) {
        continue;
      }
      const spec: AttachmentSpec = {
        url: part.url.trim(),
        filename: typeof part.filename === 'string' ? part.filename : '',
        mediaType: typeof part.mediaType === 'string' ? part.mediaType : '',
      };
      specs.push(spec);
      if (specs.length >= 10) {
        break;
      }
    }
    return specs;
  }

  private agentMessage(text: string): A2aMessage {
    const part: TextPart = { text: text, mediaType: 'text/plain' };
    return {
      messageId: newPrefixedId('msg'),
      role: 'ROLE_AGENT',
      parts: [part],
    };
  }

  private textArtifact(text: string): Artifact {
    const part: TextPart = { text: text, mediaType: 'text/plain' };
    return { artifactId: newPrefixedId('art'), parts: [part] };
  }

  // ------------------------------------------------------------ turn flow

  private async safeRunUserTurn(
    context: ContextRecord,
    task: TaskRecord,
    text: string,
    attachments: AttachmentSpec[]
  ): Promise<IntentOutcome> {
    try {
      return await this.runUserTurn(context, task, text, attachments);
    } catch (e) {
      const err = e as Error;
      hilog.error(DOMAIN, TAG, 'user turn failed: %{public}s', err.message);
      return failedOutcome(`处理请求时出错：${err.message}`);
    }
  }

  private async safeResolvePending(
    context: ContextRecord,
    task: TaskRecord,
    text: string,
    attachments: AttachmentSpec[]
  ): Promise<IntentOutcome> {
    try {
      return await this.resolvePending(context, task, text, attachments);
    } catch (e) {
      const err = e as Error;
      hilog.error(DOMAIN, TAG, 'pending turn failed: %{public}s', err.message);
      return failedOutcome(`处理请求时出错：${err.message}`);
    }
  }

  private async runUserTurn(
    context: ContextRecord,
    task: TaskRecord,
    text: string,
    attachments: AttachmentSpec[]
  ): Promise<IntentOutcome> {
    const trimmed = text.trim();
    if (trimmed.length === 0 && attachments.length === 0) {
      return completedOutcome('请告诉我你想在 Joplin 里做什么，例如搜索笔记、记录内容或打开某篇笔记。');
    }
    if (trimmed.startsWith('{') && trimmed.endsWith('}')) {
      const explicit = await this.runExplicitJson(context, trimmed, attachments);
      if (explicit) {
        return explicit;
      }
    }
    if (trimmed.startsWith('/')) {
      return await this.runSlashCommand(context, trimmed, attachments);
    }
    const intent = parseIntent(trimmed);
    return await this.executeIntent(context, task, intent, attachments, trimmed);
  }

  private async runExplicitJson(
    context: ContextRecord,
    text: string,
    attachments: AttachmentSpec[]
  ): Promise<IntentOutcome | null> {
    let request: CommandRequest;
    try {
      request = JSON.parse(text) as CommandRequest;
    } catch (e) {
      return null;
    }
    if (!request || typeof request !== 'object' || typeof request.command !== 'string') {
      return null;
    }
    return await this.executeCommandRequest(context, request, attachments, text);
  }

  private async runSlashCommand(
    context: ContextRecord,
    text: string,
    attachments: AttachmentSpec[]
  ): Promise<IntentOutcome> {
    let head = text;
    let rest = '';
    const spaceIndex = text.search(/\s/);
    if (spaceIndex >= 0) {
      head = text.slice(0, spaceIndex);
      rest = text.slice(spaceIndex + 1).trim();
    }
    const command = head.toLowerCase();
    if (command === '/help' || command === '/?') {
      return completedOutcome(this.helpText());
    }
    if (command === '/search' || command === '/s') {
      return await this.doSearch(context, rest);
    }
    if (command === '/get' || command === '/load') {
      if (rest.length === 0) {
        return await this.doLoad(context, { kind: 'get' });
      }
      return await this.doLoad(context, { kind: 'get', noteRef: rest });
    }
    if (command === '/create') {
      let title = '';
      let body = rest;
      const bar = rest.indexOf('|');
      if (bar >= 0) {
        title = rest.slice(0, bar).trim();
        body = rest.slice(bar + 1).trim();
      }
      const intent: ParsedIntent = { kind: 'create', title: title, body: body };
      return await this.doCreate(context, intent, attachments);
    }
    if (command === '/folders') {
      return await this.executeCommandRequest(context, { command: 'folders' }, attachments, text);
    }
    if (command === '/tags') {
      return await this.executeCommandRequest(context, { command: 'tags' }, attachments, text);
    }
    return completedOutcome('未知的快捷命令。可用的命令：/search 关键词、/get 笔记标题、/create 内容、/folders、/tags、/help；也可以直接发送 JSON 命令。');
  }

  private async executeIntent(
    context: ContextRecord,
    task: TaskRecord,
    intent: ParsedIntent,
    attachments: AttachmentSpec[],
    rawText: string
  ): Promise<IntentOutcome> {
    switch (intent.kind) {
      case 'help':
        return completedOutcome(this.helpText());
      case 'folders':
        return await this.executeCommandRequest(context, { command: 'folders' }, attachments, rawText);
      case 'tags':
        return await this.executeCommandRequest(context, { command: 'tags' }, attachments, rawText);
      case 'search':
        return await this.doSearch(context, strOr(intent.query, ''));
      case 'get':
        return await this.doLoad(context, intent);
      case 'create':
        return await this.doCreate(context, intent, attachments);
      case 'update':
        return await this.doUpdate(context, intent);
      default:
        return completedOutcome(this.helpText());
    }
  }

  private helpText(): string {
    const lines: string[] = [
      '我是 Joplin 笔记助手，可以直接在本机 Joplin 里帮你：',
      '1. 全量检索：说“搜索项目计划”或“找一下关于会议的笔记”。',
      '2. 快速记录：说“记一条笔记：今天下午三点开会”，或“把刚才聊的内容记到 Joplin”，可同时带图片/文件。',
      '3. 加载笔记：说“打开笔记《标题》”“加载第 2 条搜索结果”。',
      '4. 编辑并回传：加载后说“追加：……”“把第二段改成……”“标题改为……”“加上标签：工作、会议”“移动到工作笔记本”。',
      '也可以使用 /search、/get、/create、/folders、/tags 快捷命令或发送 {"command":"search","query":"关键词"} 形式的 JSON。',
    ];
    return lines.join('\n');
  }

  // ------------------------------------------------------------ search / load

  private async doSearch(context: ContextRecord, query: string): Promise<IntentOutcome> {
    const response = await this.commands.executeRequest({ command: 'search', query: query, limit: 10 });
    return this.handleSearchResponse(context, query, response);
  }

  private handleSearchResponse(context: ContextRecord, query: string, response: CommandResponse): IntentOutcome {
    if (!response.ok || !response.data) {
      return completedOutcome(`搜索失败：${this.errorText(response)}`);
    }
    const data = response.data;
    const notes: NoteSummary[] = data.notes ? data.notes : [];
    context.lastSearchResults = notes;
    const total = typeof data.total === 'number' ? data.total : notes.length;
    if (notes.length === 0) {
      if (query.length === 0) {
        return completedOutcome('Joplin 里还没有笔记。');
      }
      return completedOutcome(`没有在 Joplin 里找到与“${query}”相关的笔记。可以换个关键词再试试。`);
    }
    const lines: string[] = [];
    if (query.length === 0) {
      lines.push(`Joplin 最近更新的笔记（共 ${total} 篇）：`);
    } else {
      lines.push(`在 Joplin 里找到 ${total} 篇与“${query}”相关的笔记（显示前 ${notes.length} 篇）：`);
    }
    for (let i = 0; i < notes.length; i++) {
      const note = notes[i];
      const folder = note.folderTitle.length > 0 ? `笔记本：${note.folderTitle}｜` : '';
      lines.push(`${i + 1}. 《${note.title.length > 0 ? note.title : '(无标题)'}》 ${folder}更新：${formatDateTime(note.updatedTime)}`);
      if (note.snippet.length > 0) {
        lines.push(`   ${note.snippet}`);
      }
    }
    lines.push('回复“打开第 N 条”可加载全文；直接发送关键词可继续检索。');
    return completedOutcome(lines.join('\n'));
  }

  private async doLoad(context: ContextRecord, intent: ParsedIntent): Promise<IntentOutcome> {
    const index = typeof intent.candidateIndex === 'number' ? intent.candidateIndex : 0;
    if (index > 0) {
      if (index > context.lastSearchResults.length) {
        return completedOutcome(`当前没有第 ${index} 条搜索结果，请先搜索一次再选择。`);
      }
      const chosen = context.lastSearchResults[index - 1];
      return await this.loadById(context, chosen.id);
    }
    const ref = strOr(intent.noteRef, '').trim();
    if (ref.length === 0) {
      if (context.lastNoteId.length === 0) {
        return completedOutcome('当前对话还没有加载笔记。请告诉我要打开的笔记标题，或先说“搜索……”再选择第几条。');
      }
      return await this.loadById(context, context.lastNoteId);
    }
    if (HEX_ID_RE.test(ref)) {
      return await this.loadById(context, ref);
    }
    const byTitle = await this.commands.executeRequest({ command: 'get', title: ref });
    if (byTitle.ok && byTitle.data && byTitle.data.note) {
      return this.loadedOutcome(context, byTitle.data.note);
    }
    if (byTitle.error && byTitle.error.code === 'AMBIGUOUS') {
      return this.pickOutcome(byTitle.error.candidates ? byTitle.error.candidates : [], [], 'load', '加载', ref);
    }
    const byQuery = await this.commands.executeRequest({ command: 'get', query: ref });
    if (byQuery.ok && byQuery.data && byQuery.data.note) {
      return this.loadedOutcome(context, byQuery.data.note);
    }
    if (byQuery.error && byQuery.error.code === 'AMBIGUOUS') {
      return this.pickOutcome(byQuery.error.candidates ? byQuery.error.candidates : [], [], 'load', '加载', ref);
    }
    return completedOutcome(`没有找到标题或内容匹配“${ref}”的笔记。可以先说“搜索${ref}”查看候选列表。`);
  }

  private async loadById(context: ContextRecord, noteId: string): Promise<IntentOutcome> {
    const response = await this.commands.executeRequest({ command: 'get', noteId: noteId });
    if (response.ok && response.data && response.data.note) {
      return this.loadedOutcome(context, response.data.note);
    }
    if (response.error && response.error.code === 'NOT_FOUND') {
      return completedOutcome('没有找到这篇笔记，它可能已被删除。');
    }
    return completedOutcome(`加载笔记失败：${this.errorText(response)}`);
  }

  private loadedOutcome(context: ContextRecord, note: NoteData): IntentOutcome {
    this.rememberNote(context, note);
    return completedOutcome(this.formatNoteForAgent(note));
  }

  private formatNoteForAgent(note: NoteData): string {
    const lines: string[] = [];
    lines.push(`《${note.title.length > 0 ? note.title : '(无标题)'}》`);
    const meta: string[] = [];
    if (note.folderTitle.length > 0) {
      meta.push(`笔记本：${note.folderTitle}`);
    }
    if (note.tags.length > 0) {
      const names: string[] = [];
      for (const tag of note.tags) {
        names.push(tag.title);
      }
      meta.push(`标签：${names.join('、')}`);
    }
    meta.push(`更新时间：${formatDateTime(note.updatedTime)}`);
    lines.push(meta.join('｜'));
    lines.push(`笔记 ID：${note.id}`);
    lines.push('');
    lines.push(note.body.length > 0 ? note.body : '（正文为空）');
    if (note.resources.length > 0) {
      lines.push('');
      lines.push(`附件（${note.resources.length}）：`);
      for (const resource of note.resources) {
        const status = resource.exists ? '' : '（本机缺少文件）';
        lines.push(`- ${resource.filename}（${resource.mime}，链接 ${resource.link}）${status}`);
      }
    }
    lines.push('');
    lines.push('已加载到当前对话，可以继续说“追加：……”“把第二段改成……”“标题改为……”“加上标签……”或“移动到……笔记本”来编辑并回传。');
    return lines.join('\n');
  }

  // ------------------------------------------------------------ create

  private async doCreate(context: ContextRecord, intent: ParsedIntent, attachments: AttachmentSpec[]): Promise<IntentOutcome> {
    const body = strOr(intent.body, '');
    if (body.trim().length === 0 && attachments.length === 0) {
      const pending: PendingAction = {
        kind: 'create_missing_content',
        title: strOr(intent.title, ''),
        folder: strOr(intent.folder, ''),
        tags: intent.tags ? intent.tags : [],
      };
      const prompt = strOr(intent.clarification, '请把要记录的内容发给我（也可以同时附上图片或文件），我会保存到 Joplin。');
      return inputRequiredOutcome(pending, prompt);
    }
    const request: CommandRequest = {
      command: 'create',
      title: strOr(intent.title, ''),
      body: body,
      folder: strOr(intent.folder, ''),
      tags: intent.tags ? intent.tags : [],
    };
    if (attachments.length > 0) {
      request.attachments = attachments;
    }
    const response = await this.commands.executeRequest(request);
    if (!response.ok || !response.data) {
      return completedOutcome(`创建笔记失败：${this.errorText(response)}`);
    }
    const data = response.data;
    if (data.note) {
      this.rememberNote(context, data.note);
    }
    return completedOutcome(this.formatCreateData(data));
  }

  private formatCreateData(data: CommandData): string {
    const lines: string[] = [];
    let message = strOr(data.message, '已创建笔记');
    lines.push(message);
    if (data.note) {
      const note = data.note;
      const meta: string[] = [];
      meta.push(`笔记本：${note.folderTitle.length > 0 ? note.folderTitle : '(默认)'}`);
      meta.push(`更新时间：${formatDateTime(note.updatedTime)}`);
      meta.push(`笔记 ID：${note.id}`);
      lines.push(meta.join('｜'));
      if (note.resources.length > 0) {
        const names: string[] = [];
        for (const resource of note.resources) {
          names.push(resource.filename);
        }
        lines.push(`附件：${names.join('、')}`);
      }
    }
    if (data.warnings && data.warnings.length > 0) {
      lines.push(`部分附件未能添加：${data.warnings.join('；')}`);
    }
    lines.push('笔记已保存在本机 Joplin，可以在对话里继续说“打开这篇笔记”来查看或编辑。');
    return lines.join('\n');
  }

  // ------------------------------------------------------------ update

  private async doUpdate(context: ContextRecord, intent: ParsedIntent): Promise<IntentOutcome> {
    const operations: UpdateOperation[] = intent.operations ? intent.operations : [];
    if (operations.length === 0) {
      return completedOutcome('没有识别到要执行的编辑操作。支持追加、替换文字或段落、改标题、加/删标签和移动笔记本。');
    }
    const ref = strOr(intent.noteRef, '').trim();
    if (ref.length === 0 && context.lastNoteId.length === 0) {
      const pending: PendingAction = { kind: 'edit_needs_target', operations: operations };
      return inputRequiredOutcome(
        pending,
        '请告诉我要编辑哪一篇笔记：可以先打开一篇笔记，或在指令里带上《标题》，例如“把《项目计划》的标题改为……”。'
      );
    }
    const lookup = await this.lookupTarget(context, ref, operations, '编辑');
    if (lookup.outcome) {
      return lookup.outcome;
    }
    if (!lookup.note) {
      return completedOutcome('没有找到要编辑的笔记。');
    }
    return await this.executeUpdateOnNote(context, lookup.note, operations, lookup.expectedUpdatedTime);
  }

  private async lookupTarget(
    context: ContextRecord,
    ref: string,
    operations: UpdateOperation[],
    actionLabel: string
  ): Promise<LookupResult> {
    if (ref.length === 0) {
      const response = await this.commands.executeRequest({ command: 'get', noteId: context.lastNoteId });
      if (response.ok && response.data && response.data.note) {
        const note = response.data.note;
        const result: LookupResult = { outcome: null, note: note, expectedUpdatedTime: context.lastNoteUpdatedTime };
        return result;
      }
      context.lastNoteId = '';
      context.lastNoteTitle = '';
      context.lastNoteUpdatedTime = 0;
      const result: LookupResult = {
        outcome: completedOutcome('之前加载的笔记已不存在，请重新告诉我要编辑哪一篇笔记。'),
        note: null,
        expectedUpdatedTime: 0,
      };
      return result;
    }

    if (HEX_ID_RE.test(ref)) {
      const response = await this.commands.executeRequest({ command: 'get', noteId: ref });
      if (response.ok && response.data && response.data.note) {
        const note = response.data.note;
        const expected = note.id === context.lastNoteId ? context.lastNoteUpdatedTime : 0;
        const result: LookupResult = { outcome: null, note: note, expectedUpdatedTime: expected };
        return result;
      }
      const result: LookupResult = {
        outcome: completedOutcome(`没有找到 ID 为 ${ref} 的笔记。`),
        note: null,
        expectedUpdatedTime: 0,
      };
      return result;
    }

    const byTitle = await this.commands.executeRequest({ command: 'get', title: ref });
    if (byTitle.ok && byTitle.data && byTitle.data.note) {
      const note = byTitle.data.note;
      const expected = note.id === context.lastNoteId ? context.lastNoteUpdatedTime : 0;
      const result: LookupResult = { outcome: null, note: note, expectedUpdatedTime: expected };
      return result;
    }
    if (byTitle.error && byTitle.error.code === 'AMBIGUOUS') {
      const candidates = byTitle.error.candidates ? byTitle.error.candidates : [];
      const result: LookupResult = {
        outcome: this.pickOutcome(candidates, operations, 'edit', actionLabel, ref),
        note: null,
        expectedUpdatedTime: 0,
      };
      return result;
    }

    const byQuery = await this.commands.executeRequest({ command: 'get', query: ref });
    if (byQuery.ok && byQuery.data && byQuery.data.note) {
      const note = byQuery.data.note;
      const expected = note.id === context.lastNoteId ? context.lastNoteUpdatedTime : 0;
      const result: LookupResult = { outcome: null, note: note, expectedUpdatedTime: expected };
      return result;
    }
    if (byQuery.error && byQuery.error.code === 'AMBIGUOUS') {
      const candidates = byQuery.error.candidates ? byQuery.error.candidates : [];
      const result: LookupResult = {
        outcome: this.pickOutcome(candidates, operations, 'edit', actionLabel, ref),
        note: null,
        expectedUpdatedTime: 0,
      };
      return result;
    }
    const result: LookupResult = {
      outcome: completedOutcome(`没有找到与“${ref}”匹配的笔记，请提供更完整的标题或先搜索一次。`),
      note: null,
      expectedUpdatedTime: 0,
    };
    return result;
  }

  private async executeUpdateOnNote(
    context: ContextRecord,
    note: NoteData,
    operations: UpdateOperation[],
    expectedUpdatedTime: number
  ): Promise<IntentOutcome> {
    const request: CommandRequest = { command: 'update', noteId: note.id, operations: operations };
    if (expectedUpdatedTime > 0) {
      request.expectedUpdatedTime = expectedUpdatedTime;
    }
    const response = await this.commands.executeRequest(request);
    if (response.ok && response.data && response.data.note) {
      const updated = response.data.note;
      this.rememberNote(context, updated);
      let message = strOr(response.data.message, `已更新笔记《${updated.title}》`);
      message += `\n当前版本时间：${formatDateTime(updated.updatedTime)}（笔记 ID：${updated.id}）`;
      return completedOutcome(message);
    }
    const error = response.error;
    if (error) {
      if (error.code === 'CONFLICT') {
        const current = typeof error.currentUpdatedTime === 'number' ? error.currentUpdatedTime : 0;
        return completedOutcome(
          `⚠️ 笔记《${note.title}》在加载后已被修改（当前版本时间：${formatDateTime(current)}）。` +
          '为了避免覆盖你的修改，本次没有写入。请说“重新加载这篇笔记”查看最新内容后再编辑。'
        );
      }
      if (error.code === 'AMBIGUOUS' && error.candidates) {
        return this.pickOutcome(error.candidates, operations, 'edit', '编辑', note.title);
      }
    }
    return completedOutcome(`更新笔记失败：${this.errorText(response)}`);
  }

  // ------------------------------------------------------------ clarification

  private async resolvePending(
    context: ContextRecord,
    task: TaskRecord,
    text: string,
    attachments: AttachmentSpec[]
  ): Promise<IntentOutcome> {
    const pending = task.pending;
    task.pending = null;
    if (!pending) {
      return completedOutcome(this.helpText());
    }
    const trimmed = text.trim();

    if (pending.kind === 'create_missing_content') {
      if (/^(取消|算了|不用了|不记了|不要了|放弃|cancel)/i.test(trimmed)) {
        return completedOutcome('好的，已取消记录。');
      }
      if (trimmed.length === 0 && attachments.length === 0) {
        return inputRequiredOutcome(pending, '请把要记录的内容发给我（也可以同时附上图片或文件）。');
      }
      if (trimmed.length > 0 && /^(好的|好|确认|可以|嗯|嗯嗯|是的|对|行)$/.test(trimmed) && attachments.length === 0) {
        return inputRequiredOutcome(pending, '请把具体要记录的内容发给我，例如“今天下午三点和小王开会，讨论上线计划”。');
      }
      const reply = parseCreateReply(trimmed);
      const title = strOr(reply.title, '').length > 0 ? strOr(reply.title, '') : strOr(pending.title, '');
      const folder = strOr(reply.folder, '').length > 0 ? strOr(reply.folder, '') : strOr(pending.folder, '');
      const tags = reply.tags && reply.tags.length > 0 ? reply.tags : (pending.tags ? pending.tags : []);
      const body = strOr(reply.body, '').trim().length > 0 ? strOr(reply.body, '') : trimmed;
      const intent: ParsedIntent = { kind: 'create', title: title, body: body, folder: folder, tags: tags };
      return await this.doCreate(context, intent, attachments);
    }

    if (pending.kind === 'pick') {
      return await this.resolvePick(context, pending, text);
    }

    if (pending.kind === 'edit_needs_target') {
      const operations = pending.operations ? pending.operations : [];
      let ref = text.trim();
      if (/^(取消|算了|不用了|放弃|cancel)/i.test(ref)) {
        return completedOutcome('好的，已取消这次编辑。');
      }
      const quotedMatch = /《([^》]+)》|「([^」]+)」|“([^”]+)”|"([^"]+)"/.exec(ref);
      if (quotedMatch) {
        ref = quotedMatch[1] || quotedMatch[2] || quotedMatch[3] || quotedMatch[4] || '';
      } else {
        const hex = /[0-9a-fA-F]{32}/.exec(ref);
        if (hex) {
          ref = hex[0].toLowerCase();
        } else {
          ref = ref.replace(/^(?:请|请你|帮我|麻烦你?|小艺|小艺)?\s*(?:编辑|修改|打开|加载|选择|笔记)+/g, '');
          ref = ref.replace(/(?:这|那|该)?(?:篇|条|个)?笔记(?:的)?/g, '');
          ref = ref.replace(/[。.!！?？\s]+$/g, '').trim();
        }
      }
      if (ref.length === 0) {
        const prompt = '请告诉我要编辑哪一篇笔记：可以先打开一篇笔记，或在指令里带上《标题》，例如“把《项目计划》的标题改为……”。';
        return inputRequiredOutcome(pending, prompt);
      }
      const lookup = await this.lookupTarget(context, ref, operations, '编辑');
      if (lookup.outcome) {
        return lookup.outcome;
      }
      if (!lookup.note) {
        return completedOutcome('没有找到要编辑的笔记。');
      }
      return await this.executeUpdateOnNote(context, lookup.note, operations, lookup.expectedUpdatedTime);
    }

    return completedOutcome(this.helpText());
  }

  private async resolvePick(context: ContextRecord, pending: PendingAction, text: string): Promise<IntentOutcome> {
    const candidates = pending.candidates ? pending.candidates : [];
    const label = strOr(pending.actionLabel, '');
    const pickAction = strOr(pending.pickAction, 'load');
    if (/^(取消|算了|不用了|放弃|cancel)/i.test(text.trim())) {
      return completedOutcome('好的，已取消。');
    }
    let chosen: NoteSummary | null = null;
    const ordinal = parseSelectionOrdinal(text);
    if (ordinal >= 1 && ordinal <= candidates.length) {
      chosen = candidates[ordinal - 1];
    }
    if (!chosen) {
      const lowered = text.toLowerCase();
      for (const candidate of candidates) {
        if (candidate.title.length > 0 && lowered.indexOf(candidate.title.toLowerCase()) >= 0) {
          chosen = candidate;
          break;
        }
      }
    }
    if (!chosen) {
      const prompt = `没有识别到要选择哪一篇。找到多篇匹配的笔记：\n${this.formatCandidates(candidates)}\n请回复“第 N 条”选择要${label.length > 0 ? label : '操作'}的笔记，或提供更完整的标题。`;
      return inputRequiredOutcome(pending, prompt);
    }
    if (pickAction === 'load') {
      return await this.loadById(context, chosen.id);
    }
    const operations = pending.operations ? pending.operations : [];
    const expected = chosen.id === context.lastNoteId ? context.lastNoteUpdatedTime : 0;
    const getResponse = await this.commands.executeRequest({ command: 'get', noteId: chosen.id });
    if (!getResponse.ok || !getResponse.data || !getResponse.data.note) {
      return completedOutcome(`没有找到《${chosen.title}》，它可能已被删除。`);
    }
    return await this.executeUpdateOnNote(context, getResponse.data.note, operations, expected);
  }

  private pickOutcome(
    candidates: NoteSummary[],
    operations: UpdateOperation[],
    pickAction: string,
    actionLabel: string,
    label: string
  ): IntentOutcome {
    const pending: PendingAction = {
      kind: 'pick',
      pickAction: pickAction,
      actionLabel: actionLabel,
      candidates: candidates,
    };
    if (operations.length > 0) {
      pending.operations = operations;
    }
    const prompt = `找到多篇匹配“${label}”的笔记：\n${this.formatCandidates(candidates)}\n请回复“第 N 条”选择要${actionLabel}的笔记，或提供更完整的标题。`;
    return inputRequiredOutcome(pending, prompt);
  }

  private formatCandidates(candidates: NoteSummary[]): string {
    const lines: string[] = [];
    for (let i = 0; i < candidates.length; i++) {
      const note = candidates[i];
      const folder = note.folderTitle.length > 0 ? ` — 笔记本：${note.folderTitle}` : '';
      lines.push(`${i + 1}. 《${note.title.length > 0 ? note.title : '(无标题)'}》${folder}（更新：${formatDateTime(note.updatedTime)}）`);
    }
    return lines.join('\n');
  }

  // ------------------------------------------------------------ explicit command

  private async executeCommandRequest(
    context: ContextRecord,
    request: CommandRequest,
    attachments: AttachmentSpec[],
    rawText: string
  ): Promise<IntentOutcome> {
    const command = strOr(request.command, '').trim().toLowerCase();
    const prepared = this.applyAttachmentsToRequest(request, attachments);
    const response = await this.commands.executeRequest(prepared);
    if (!response.ok || !response.data) {
      if (response.error && response.error.code === 'AMBIGUOUS' && response.error.candidates) {
        const action = command === 'get' || command === 'load' ? 'load' : 'edit';
        const label = command === 'get' || command === 'load' ? '加载' : '编辑';
        const operations = prepared.operations ? prepared.operations : [];
        return this.pickOutcome(response.error.candidates, operations, action, label, strOr(prepared.title, strOr(prepared.query, '选取')));
      }
      return completedOutcome(`操作未完成：${this.errorText(response)}`);
    }
    const data = response.data;
    if (command === 'search') {
      return this.handleSearchResponse(context, strOr(prepared.query, '').trim(), response);
    }
    if (command === 'get' || command === 'load') {
      if (data.note) {
        return this.loadedOutcome(context, data.note);
      }
      return completedOutcome(this.errorText(response));
    }
    if (command === 'create') {
      if (data.note) {
        this.rememberNote(context, data.note);
      }
      return completedOutcome(this.formatCreateData(data));
    }
    if (command === 'update' || command === 'edit' || command === 'attach') {
      if (data.note) {
        this.rememberNote(context, data.note);
      }
      let message = strOr(data.message, '已更新笔记');
      if (data.updatedTime && data.updatedTime > 0) {
        message += `\n当前版本时间：${formatDateTime(data.updatedTime)}`;
      }
      return completedOutcome(message);
    }
    if (command === 'folders') {
      return completedOutcome(this.formatFolders(data));
    }
    if (command === 'tags') {
      return completedOutcome(this.formatTags(data));
    }
    if (command === 'help' || command === 'ping') {
      return completedOutcome(strOr(data.message, '完成'));
    }
    return completedOutcome(strOr(data.message, '完成'));
  }

  private applyAttachmentsToRequest(request: CommandRequest, attachments: AttachmentSpec[]): CommandRequest {
    if (attachments.length === 0) {
      return request;
    }
    const command = strOr(request.command, '').trim().toLowerCase();
    if (command === 'create') {
      const list: AttachmentSpec[] = [];
      if (request.attachments) {
        for (const item of request.attachments) {
          list.push(item);
        }
      }
      for (const item of attachments) {
        list.push(item);
      }
      request.attachments = list;
    } else if (command === 'attach') {
      const hasSource = strOr(request.url, '').length > 0 || strOr(request.dataBase64, '').length > 0 ||
        strOr(request.localPath, '').length > 0;
      if (!hasSource && attachments.length > 0) {
        const first = attachments[0];
        request.url = first.url;
        if (strOr(request.filename, '').length === 0 && strOr(first.filename, '').length > 0) {
          request.filename = first.filename;
        }
        if (strOr(request.mediaType, '').length === 0 && strOr(first.mediaType, '').length > 0) {
          request.mediaType = first.mediaType;
        }
      }
    }
    return request;
  }

  private formatFolders(data: CommandData): string {
    const folders = data.folders ? data.folders : [];
    if (folders.length === 0) {
      return 'Joplin 里还没有笔记本。';
    }
    const lines: string[] = [`Joplin 笔记本（${folders.length} 个）：`];
    for (const folder of folders) {
      lines.push(`- ${folder.title}（${folder.noteCount} 篇笔记）`);
    }
    return lines.join('\n');
  }

  private formatTags(data: CommandData): string {
    const tags = data.tags ? data.tags : [];
    if (tags.length === 0) {
      return 'Joplin 里还没有标签。';
    }
    const lines: string[] = [`Joplin 标签（${tags.length} 个）：`];
    for (const tag of tags) {
      lines.push(`- ${tag.title}（${tag.noteCount} 篇笔记）`);
    }
    return lines.join('\n');
  }

  private errorText(response: CommandResponse): string {
    if (!response.error) {
      return '未知错误';
    }
    const error = response.error;
    let text = error.message;
    if (typeof error.currentUpdatedTime === 'number' && error.currentUpdatedTime > 0) {
      text += `（当前版本时间：${formatDateTime(error.currentUpdatedTime)}）`;
    }
    if (error.candidates && error.candidates.length > 0) {
      text += `\n候选笔记：\n${this.formatCandidates(error.candidates)}`;
    }
    return text;
  }
}

function parseSelectionOrdinal(text: string): number {
  const value = text.trim();
  if (/^\d+$/.test(value)) {
    return parseInt(value, 10);
  }
  const match = /第\s*([0-9一二两三四五六七八九十]+)\s*(?:条|篇|个|则)?/.exec(value);
  if (match) {
    return chineseNumberLocal(match[1]);
  }
  const lead = /^([一二两三四五六七八九十]+)\s*(?:条|篇|个|则)/.exec(value);
  if (lead) {
    return chineseNumberLocal(lead[1]);
  }
  return 0;
}

function chineseNumberLocal(input: string): number {
  const value = input.trim();
  if (/^\d+$/.test(value)) {
    return parseInt(value, 10);
  }
  const map: Record<string, number> = {
    '一': 1, '二': 2, '两': 2, '三': 3, '四': 4, '五': 5,
    '六': 6, '七': 7, '八': 8, '九': 9, '十': 10,
  };
  if (value.length === 1) {
    return map[value] ?? 0;
  }
  if (value.length === 2 && value.charAt(0) === '十') {
    return 10 + (map[value.charAt(1)] ?? 0);
  }
  return 0;
}
