/**
 * In-app command layer: full-text note search, note creation, structured
 * editing (append / replace / title / tags / move), attachments and listing.
 *
 * The agent extension calls this directly so notes can be created or loaded
 * from Xiaoyi while the React Native app is not running. The same protocol is
 * implemented by the terminal CLI (harmony-shell/agent-cli).
 */

import { common } from '@kit.AbilityKit';
import { relationalStore } from '@kit.ArkData';
import { fileIo as fs } from '@kit.CoreFileKit';
import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  AgentError,
  AttachmentSpec,
  collapseWhitespace,
  CommandData,
  CommandErrorBody,
  CommandExtra,
  CommandRequest,
  CommandResponse,
  DbRow,
  escapeLike,
  extensionToMime,
  formatDateTime,
  isImageMime,
  mimeToExtension,
  newHexId,
  normalizeNewlines,
  NoteData,
  NoteSummary,
  nowMs,
  rowNum,
  rowStr,
  sanitizeFilename,
  splitTagNames,
  strOr,
  TagInfo,
  FolderInfo,
  ResourceInfo,
  titleFromFilename,
  UpdateOperation,
} from './AgentModels';
import { JoplinStore } from './JoplinStore';

type BindValue = relationalStore.ValueType;

const DOMAIN = 0x0000;
const TAG = 'JoplinAgent';
const HEX_ID = /^[0-9a-fA-F]{32}$/;

interface SearchFilter {
  whereSql: string;
  args: BindValue[];
  terms: string[];
}

interface PreparedAttachment {
  id: string;
  title: string;
  filename: string;
  mime: string;
  extension: string;
  bytes: Uint8Array;
  inline: boolean;
}

interface PreparedAttachmentResult {
  attachments: PreparedAttachment[];
  warnings: string[];
}

interface DownloadedBytes {
  bytes: ArrayBuffer;
  contentType: string;
}

interface TagRef {
  id: string;
  title: string;
  created: boolean;
}

interface UpdateState {
  title: string;
  body: string;
  parentId: string;
  addTagNames: string[];
  removeTagNames: string[];
  changed: boolean;
  summary: string[];
}

interface NoteSnapshot {
  id: string;
  parent_id: string;
  title: string;
  body: string;
  created_time: number;
  updated_time: number;
  is_conflict: number;
  latitude: number;
  longitude: number;
  altitude: number;
  author: string;
  source_url: string;
  is_todo: number;
  todo_due: number;
  todo_completed: number;
  source: string;
  source_application: string;
  application_data: string;
  order: number;
  user_created_time: number;
  user_updated_time: number;
  encryption_cipher_text: string;
  encryption_applied: number;
  markup_language: number;
  is_shared: number;
  share_id: string;
  conflict_original_id: string;
  master_key_id: string;
  user_data: string;
  deleted_time: number;
  is_locked: number;
  extracted_resource_ids: string;
}

function numberOr(value: number | undefined, fallback: number): number {
  if (typeof value === 'number' && Number.isFinite(value)) {
    return value;
  }
  return fallback;
}

function clamp(value: number, min: number, max: number): number {
  if (value < min) {
    return min;
  }
  if (value > max) {
    return max;
  }
  return value;
}

function isAgentError(e: Error): boolean {
  const candidate = e as AgentError;
  return !!candidate && candidate.name === 'AgentError' && typeof candidate.code === 'string';
}

export function commandErrorResponse(e: Error): CommandResponse {
  const body: CommandErrorBody = {
    code: 'INTERNAL',
    message: e && typeof e.message === 'string' && e.message.length > 0 ? e.message : '内部错误',
  };
  if (isAgentError(e)) {
    const agentError = e as AgentError;
    body.code = agentError.code;
    body.message = agentError.message;
    if (agentError.details && agentError.details.length > 0) {
      body.details = agentError.details;
    }
    if (agentError.extra) {
      const extra = agentError.extra;
      if (typeof extra.currentUpdatedTime === 'number') {
        body.currentUpdatedTime = extra.currentUpdatedTime;
      }
      if (extra.candidates && extra.candidates.length > 0) {
        body.candidates = extra.candidates;
      }
    }
  }
  return { ok: false, error: body };
}

function normalizeForSearch(text: string): string {
  let value = text.replace(/\u0000/g, '');
  value = value.replace(/&nbsp;/g, ' ')
    .replace(/&amp;/g, '&')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&#39;/g, '\'');
  value = value.replace(/\s+/g, ' ');
  value = value.toLowerCase();
  try {
    value = value.normalize('NFD').replace(/[\u0300-\u036f]/g, '');
  } catch (e) {
    // normalize is unavailable on some engines; lowercasing is enough for search
  }
  return value;
}

export class JoplinCommands {
  private store: JoplinStore;

  constructor(context: common.Context) {
    this.store = new JoplinStore(context);
  }

  public executeRequest(request: CommandRequest): Promise<CommandResponse> {
    return this.store.runExclusive(async (): Promise<CommandResponse> => {
      try {
        const data = await this.dispatch(request);
        const response: CommandResponse = { ok: true, data: data };
        return response;
      } catch (e) {
        return commandErrorResponse(e as Error);
      }
    });
  }

  public executeJson(requestJson: string): Promise<string> {
    return this.store.runExclusive(async (): Promise<string> => {
      let request: CommandRequest;
      try {
        request = JSON.parse(requestJson) as CommandRequest;
      } catch (e) {
        const err = new AgentError('INVALID_REQUEST', '请求不是合法的 JSON');
        return JSON.stringify(commandErrorResponse(err as Error));
      }
      if (!request || typeof request !== 'object') {
        const err = new AgentError('INVALID_REQUEST', '请求必须是 JSON 对象');
        return JSON.stringify(commandErrorResponse(err as Error));
      }
      try {
        const data = await this.dispatch(request);
        const response: CommandResponse = { ok: true, data: data };
        return JSON.stringify(response);
      } catch (e) {
        return JSON.stringify(commandErrorResponse(e as Error));
      }
    });
  }

  private async dispatch(request: CommandRequest): Promise<CommandData> {
    const command = strOr(request.command, '').trim().toLowerCase();
    if (command === 'help') {
      return this.help();
    }
    if (command === 'ping') {
      return this.ping();
    }
    if (command.length === 0) {
      throw new AgentError('INVALID_REQUEST', '缺少 command 字段');
    }
    await this.store.ensureReady();
    switch (command) {
      case 'search':
        return this.search(request);
      case 'get':
      case 'load':
        return this.getNote(request);
      case 'create':
        return this.createNote(request);
      case 'update':
      case 'edit':
        return this.updateNote(request);
      case 'attach':
        return this.attach(request);
      case 'folders':
        return this.listFolders();
      case 'tags':
        return this.listTags();
      default:
        throw new AgentError('INVALID_REQUEST', `未知命令：${command}`);
    }
  }

  private help(): CommandData {
    const text = [
      'Joplin 应用内命令层（JSON 输入/输出）：',
      'search  {"query":"关键词","limit":10,"offset":0}  全量检索笔记',
      'get     {"noteId":"...", "title":"...", "query":"..."}  加载笔记（含正文、标签、附件）',
      'create  {"title":"...","body":"...","folder":"笔记本","tags":["标签"],"attachments":[{"url":"...","filename":"a.png","mediaType":"image/png"}]}',
      'update  {"noteId":"...","expectedUpdatedTime":123,"operations":[{"type":"append","text":"..."},{"type":"replace","oldText":"...","newText":"..."},{"type":"replaceParagraph","index":1,"newText":"..."},{"type":"setTitle","title":"..."},{"type":"addTags","tags":["..."]},{"type":"removeTags","tags":["..."]},{"type":"moveTo","folder":"..."}]}',
      'attach  {"noteId":"...","url":"https://...","filename":"a.png","mediaType":"image/png"}',
      'folders 列出笔记本；tags 列出标签；ping 检查数据库；help 显示本帮助',
    ].join('\n');
    return { message: text };
  }

  private async ping(): Promise<CommandData> {
    const data: CommandData = { message: 'pong' };
    try {
      await this.store.ensureReady();
      data.message = `pong (store=${this.store.getStoreName()})`;
    } catch (e) {
      data.warnings = [(e as Error).message];
    }
    return data;
  }

  // ---------------------------------------------------------------- search

  private buildSearchFilter(rawQuery: string): SearchFilter {
    const terms: string[] = [];
    const parts = rawQuery.replace(/["“”]/g, ' ').split(/\s+/);
    for (const part of parts) {
      const term = part.trim();
      if (term.length > 0) {
        terms.push(term);
      }
    }
    const where: string[] = [
      'n.deleted_time = 0',
      'n.is_conflict = 0',
      'n.encryption_applied = 0',
      'n.is_locked = 0',
    ];
    const args: BindValue[] = [];
    if (terms.length > 0) {
      const clauses: string[] = [];
      for (const term of terms) {
        const pattern = `%${escapeLike(term)}%`;
        clauses.push('(n.title LIKE ? ESCAPE \'\\\' OR n.body LIKE ? ESCAPE \'\\\' OR EXISTS (' +
          'SELECT 1 FROM note_tags nt JOIN tags t ON t.id = nt.tag_id WHERE nt.note_id = n.id AND t.title LIKE ? ESCAPE \'\\\'))');
        args.push(pattern);
        args.push(pattern);
        args.push(pattern);
      }
      where.push(`(${clauses.join(' AND ')})`);
    }
    const filter: SearchFilter = { whereSql: where.join(' AND '), args: args, terms: terms };
    return filter;
  }

  private async searchRows(rawQuery: string, limit: number, offset: number): Promise<DbRow[]> {
    const filter = this.buildSearchFilter(rawQuery);
    const args: BindValue[] = [];
    for (const arg of filter.args) {
      args.push(arg);
    }
    args.push(limit);
    args.push(offset);
    const sql = 'SELECT n.id, n.parent_id, n.title, n.body, n.created_time, n.updated_time, ' +
      'n.user_created_time, n.user_updated_time, n.is_todo, n.todo_completed, n.is_conflict, ' +
      'n.encryption_applied, n.is_locked, n.deleted_time, n.source_url, n.markup_language, ' +
      'COALESCE(f.title, \'\') AS folder_title ' +
      'FROM notes n LEFT JOIN folders f ON f.id = n.parent_id ' +
      `WHERE ${filter.whereSql} ` +
      'ORDER BY n.user_updated_time DESC, n.updated_time DESC, n.id DESC LIMIT ? OFFSET ?';
    return this.store.query(sql, args);
  }

  private async search(request: CommandRequest): Promise<CommandData> {
    const rawQuery = strOr(request.query, '').trim();
    const limit = clamp(Math.floor(numberOr(request.limit, 10)), 1, 50);
    const offset = Math.max(0, Math.floor(numberOr(request.offset, 0)));
    const filter = this.buildSearchFilter(rawQuery);
    const countRows = await this.store.query(`SELECT COUNT(*) AS c FROM notes n WHERE ${filter.whereSql}`, filter.args);
    const total = countRows.length > 0 ? rowNum(countRows[0], 'c') : 0;
    const rows = await this.searchRows(rawQuery, limit, offset);
    const notes: NoteSummary[] = [];
    for (const row of rows) {
      notes.push(this.summarizeRow(row, filter.terms));
    }
    const data: CommandData = {
      notes: notes,
      total: total,
      limit: limit,
      offset: offset,
      query: rawQuery,
    };
    if (rawQuery.length === 0) {
      data.message = '未提供检索关键词，已列出最近更新的笔记。';
    }
    return data;
  }

  private summarizeRow(row: DbRow, terms: string[]): NoteSummary {
    const summary: NoteSummary = {
      id: rowStr(row, 'id'),
      title: rowStr(row, 'title'),
      parentId: rowStr(row, 'parent_id'),
      folderTitle: rowStr(row, 'folder_title'),
      updatedTime: this.effectiveUpdatedTime(row),
      createdTime: rowNum(row, 'created_time'),
      isTodo: rowNum(row, 'is_todo') === 1,
      todoCompleted: rowNum(row, 'todo_completed') > 0,
      snippet: this.makeSnippet(rowStr(row, 'body'), terms),
    };
    return summary;
  }

  private makeSnippet(body: string, terms: string[]): string {
    const plain = stripMarkdownLight(body);
    const flat = collapseWhitespace(plain);
    if (flat.length === 0) {
      return '';
    }
    const lower = flat.toLowerCase();
    let first = -1;
    for (const term of terms) {
      const idx = lower.indexOf(term.toLowerCase());
      if (idx >= 0 && (first < 0 || idx < first)) {
        first = idx;
      }
    }
    if (first < 0) {
      return flat.length > 120 ? `${flat.slice(0, 120)}…` : flat;
    }
    const start = Math.max(0, first - 40);
    const end = Math.min(flat.length, first + 80);
    const prefix = start > 0 ? '…' : '';
    const suffix = end < flat.length ? '…' : '';
    return `${prefix}${flat.slice(start, end)}${suffix}`;
  }

  // ---------------------------------------------------------------- get

  private async getNote(request: CommandRequest): Promise<CommandData> {
    const row = await this.resolveNoteRow(request);
    const note = await this.buildNoteData(row);
    const message = `已加载笔记《${note.title || '(无标题)'}》，当前版本时间 ${formatDateTime(note.updatedTime)}。`;
    const data: CommandData = {
      note: note,
      updatedTime: note.updatedTime,
      message: message,
    };
    return data;
  }

  private async resolveNoteRow(request: CommandRequest): Promise<DbRow> {
    const noteId = strOr(request.noteId, '').trim() || strOr(request.id, '').trim();
    if (noteId.length > 0) {
      const row = await this.loadNoteRow(noteId);
      if (!row) {
        throw new AgentError('NOT_FOUND', `未找到 ID 为 ${noteId} 的笔记`);
      }
      return row;
    }

    const title = strOr(request.title, '').trim();
    if (title.length > 0) {
      const rows = await this.findNotesByTitle(title);
      if (rows.length === 1) {
        return rows[0];
      }
      if (rows.length === 0) {
        throw new AgentError('NOT_FOUND', `未找到标题为《${title}》的笔记`);
      }
      throw this.ambiguousError(title, rows);
    }

    const query = strOr(request.query, '').trim();
    if (query.length > 0) {
      const rows = await this.searchRows(query, 6, 0);
      if (rows.length === 1) {
        return rows[0];
      }
      if (rows.length === 0) {
        throw new AgentError('NOT_FOUND', `没有找到与“${query}”匹配的笔记`);
      }
      throw this.ambiguousError(query, rows);
    }

    throw new AgentError('INVALID_REQUEST', '需要提供 noteId、title 或 query 来定位笔记');
  }

  private ambiguousError(label: string, rows: DbRow[]): AgentError {
    const candidates: NoteSummary[] = [];
    const max = rows.length > 5 ? 5 : rows.length;
    for (let i = 0; i < max; i++) {
      candidates.push(this.summarizeRow(rows[i], []));
    }
    const err = new AgentError('AMBIGUOUS', `找到多篇与“${label}”匹配的笔记，请指定要操作的一篇。`);
    const extra: CommandExtra = { candidates: candidates };
    err.extra = extra;
    return err;
  }

  private async loadNoteRow(noteId: string): Promise<DbRow | null> {
    const rows = await this.store.query(
      'SELECT n.id, n.parent_id, n.title, n.body, n.created_time, n.updated_time, n.is_conflict, ' +
      'n.latitude, n.longitude, n.altitude, n.author, n.source_url, n.is_todo, n.todo_due, ' +
      'n.todo_completed, n.source, n.source_application, n.application_data, n."order", ' +
      'n.user_created_time, n.user_updated_time, n.encryption_cipher_text, n.encryption_applied, ' +
      'n.markup_language, n.is_shared, n.share_id, n.conflict_original_id, n.master_key_id, ' +
      'n.user_data, n.deleted_time, n.is_locked, n.extracted_resource_ids, ' +
      'COALESCE(f.title, \'\') AS folder_title ' +
      'FROM notes n LEFT JOIN folders f ON f.id = n.parent_id ' +
      'WHERE n.id = ? AND n.deleted_time = 0 LIMIT 1',
      [noteId]
    );
    if (rows.length === 0) {
      return null;
    }
    return rows[0];
  }

  private async findNotesByTitle(title: string): Promise<DbRow[]> {
    return this.store.query(
      'SELECT n.id, n.parent_id, n.title, n.body, n.created_time, n.updated_time, n.is_conflict, ' +
      'n.latitude, n.longitude, n.altitude, n.author, n.source_url, n.is_todo, n.todo_due, ' +
      'n.todo_completed, n.source, n.source_application, n.application_data, n."order", ' +
      'n.user_created_time, n.user_updated_time, n.encryption_cipher_text, n.encryption_applied, ' +
      'n.markup_language, n.is_shared, n.share_id, n.conflict_original_id, n.master_key_id, ' +
      'n.user_data, n.deleted_time, n.is_locked, n.extracted_resource_ids, ' +
      'COALESCE(f.title, \'\') AS folder_title ' +
      'FROM notes n LEFT JOIN folders f ON f.id = n.parent_id ' +
      'WHERE n.deleted_time = 0 AND n.is_conflict = 0 AND n.title = ? COLLATE NOCASE ' +
      'ORDER BY n.user_updated_time DESC, n.updated_time DESC LIMIT 20',
      [title]
    );
  }

  private effectiveUpdatedTime(row: DbRow): number {
    const userUpdated = rowNum(row, 'user_updated_time');
    if (userUpdated > 0) {
      return userUpdated;
    }
    return rowNum(row, 'updated_time');
  }

  private async buildNoteData(row: DbRow): Promise<NoteData> {
    const id = rowStr(row, 'id');
    const tags = await this.loadNoteTags(id);
    const resources = await this.loadNoteResources(id, rowStr(row, 'body'));
    const note: NoteData = {
      id: id,
      title: rowStr(row, 'title'),
      body: rowStr(row, 'body'),
      parentId: rowStr(row, 'parent_id'),
      folderTitle: rowStr(row, 'folder_title'),
      createdTime: rowNum(row, 'created_time'),
      updatedTime: this.effectiveUpdatedTime(row),
      userCreatedTime: rowNum(row, 'user_created_time'),
      userUpdatedTime: rowNum(row, 'user_updated_time'),
      isTodo: rowNum(row, 'is_todo') === 1,
      todoCompleted: rowNum(row, 'todo_completed') > 0,
      todoDue: rowNum(row, 'todo_due'),
      markupLanguage: rowNum(row, 'markup_language'),
      sourceUrl: rowStr(row, 'source_url'),
      tags: tags,
      resources: resources,
    };
    return note;
  }

  private async loadNoteTags(noteId: string): Promise<TagInfo[]> {
    const rows = await this.store.query(
      'SELECT t.id, t.title FROM tags t JOIN note_tags nt ON nt.tag_id = t.id ' +
      'WHERE nt.note_id = ? ORDER BY t.title COLLATE NOCASE',
      [noteId]
    );
    const tags: TagInfo[] = [];
    for (const row of rows) {
      tags.push({ id: rowStr(row, 'id'), title: rowStr(row, 'title'), noteCount: 0 });
    }
    return tags;
  }

  private async loadNoteResources(noteId: string, body: string): Promise<ResourceInfo[]> {
    const resources: ResourceInfo[] = [];
    const seen = new Set<string>();
    const rows = await this.store.query(
      'SELECT r.id, r.title, r.mime, r.file_extension, r.size, r.updated_time ' +
      'FROM resources r JOIN note_resources nr ON nr.resource_id = r.id ' +
      'WHERE nr.note_id = ? AND nr.is_associated = 1 ORDER BY r.updated_time DESC',
      [noteId]
    );
    for (const row of rows) {
      const info = this.toResourceInfo(row);
      seen.add(info.id);
      resources.push(info);
    }
    const linkIds = extractResourceIds(body);
    for (const resourceId of linkIds) {
      if (seen.has(resourceId)) {
        continue;
      }
      const extraRows = await this.store.query(
        'SELECT id, title, mime, file_extension, size, updated_time FROM resources WHERE id = ? LIMIT 1',
        [resourceId]
      );
      if (extraRows.length > 0) {
        const info = this.toResourceInfo(extraRows[0]);
        seen.add(info.id);
        resources.push(info);
      }
    }
    return resources;
  }

  private toResourceInfo(row: DbRow): ResourceInfo {
    const id = rowStr(row, 'id');
    const extension = rowStr(row, 'file_extension');
    const mime = rowStr(row, 'mime');
    const title = rowStr(row, 'title');
    const displayTitle = title.length > 0 ? title : id;
    const ext = extension.length > 0 ? extension : mimeToExtension(mime);
    const filename = ext.length > 0 ? `${displayTitle}.${ext}` : displayTitle;
    const info: ResourceInfo = {
      id: id,
      title: title,
      mime: mime,
      filename: filename,
      fileExtension: ext,
      size: rowNum(row, 'size'),
      link: `:/${id}`,
      exists: this.resourceBlobExists(id, ext),
    };
    return info;
  }

  private resourceBlobExists(id: string, extension: string): boolean {
    const ext = extension.length > 0 ? extension : '';
    const path = ext.length > 0
      ? `${this.store.getResourceDir()}/${id}.${ext}`
      : `${this.store.getResourceDir()}/${id}`;
    try {
      return fs.accessSync(path);
    } catch (e) {
      return false;
    }
  }

  // ---------------------------------------------------------------- create

  private async createNote(request: CommandRequest): Promise<CommandData> {
    const titleInput = strOr(request.title, '').trim();
    const bodyInput = normalizeNewlines(strOr(request.body, ''));
    const folderRef = strOr(request.folder, '').trim();
    const parentIdInput = strOr(request.parentId, '').trim();
    const tagNames = this.collectTagNames(request.tags);
    const warnings: string[] = [];
    let prepared: PreparedAttachment[] = [];

    const specs = request.attachments;
    if (specs && specs.length > 0) {
      const result = await this.prepareAttachments(specs);
      prepared = result.attachments;
      for (const warning of result.warnings) {
        warnings.push(warning);
      }
    }

    const noteId = newHexId();
    const now = nowMs();
    const createIfMissing = request.createFolder !== false;

    await this.store.transaction(async (): Promise<void> => {
      let folderId = '';
      if (parentIdInput.length > 0) {
        const parentFolder = await this.findFolderById(parentIdInput);
        if (!parentFolder) {
          throw new AgentError('NOT_FOUND', `未找到 ID 为 ${parentIdInput} 的笔记本`);
        }
        folderId = parentFolder.id;
      } else {
        const folder = await this.resolveFolder(folderRef, folderRef.length > 0 ? createIfMissing : true, now);
        folderId = folder.id;
      }

      let title = titleInput;
      if (title.length === 0) {
        title = this.deriveTitle(bodyInput, prepared.length > 0, now);
      }
      let body = bodyInput;
      for (const attachment of prepared) {
        body = this.appendAttachmentLink(body, attachment);
      }

      await this.insertNoteRow(noteId, folderId, title, body, now);
      for (const tagName of tagNames) {
        const tag = await this.resolveOrCreateTag(tagName, now);
        await this.addTagToNote(noteId, tag.id, now);
      }
      if (prepared.length > 0) {
        this.store.ensureDir(this.store.getResourceDir());
      }
      for (const attachment of prepared) {
        await this.writeResourceBlob(attachment);
        await this.insertResourceRow(attachment, now);
        await this.insertNoteResource(attachment.id, noteId, now);
        await this.addItemChange(4, attachment.id, 1, '', now);
      }
      await this.replaceNormalizedNote(noteId, title, body, folderId, now, now, 0, 0, 0, 0, 0, 0, '', 0);
    });

    const row = await this.loadNoteRow(noteId);
    if (!row) {
      throw new AgentError('INTERNAL', '创建笔记后未能读取到笔记');
    }
    const note = await this.buildNoteData(row);
    let message = `已创建笔记《${note.title}》`;
    if (note.folderTitle.length > 0) {
      message += `，笔记本：${note.folderTitle}`;
    }
    if (note.tags.length > 0) {
      message += `，标签：${note.tags.map((tag: TagInfo): string => tag.title).join('、')}`;
    }
    if (prepared.length > 0) {
      message += `，附件 ${prepared.length} 个`;
    }
    const data: CommandData = {
      note: note,
      updatedTime: note.updatedTime,
      message: message,
    };
    if (warnings.length > 0) {
      data.warnings = warnings;
    }
    if (note.resources.length > 0) {
      data.resources = note.resources;
    }
    return data;
  }

  private deriveTitle(body: string, hasAttachments: boolean, now: number): string {
    const lines = body.split('\n');
    for (const line of lines) {
      let candidate = line.replace(/^#+\s*/, '');
      candidate = candidate.replace(/^[-*+]\s+/, '').trim();
      if (candidate.length > 0) {
        return candidate.length > 40 ? `${candidate.slice(0, 40)}…` : candidate;
      }
    }
    if (hasAttachments) {
      return `图片记录 ${formatDateTime(now)}`;
    }
    return `小艺记录 ${formatDateTime(now)}`;
  }

  private async insertNoteRow(noteId: string, folderId: string, title: string, body: string, now: number): Promise<void> {
    await this.store.exec(
      'INSERT INTO notes (id, parent_id, title, body, created_time, updated_time, is_conflict, latitude, ' +
      'longitude, altitude, author, source_url, is_todo, todo_due, todo_completed, source, ' +
      'source_application, application_data, "order", user_created_time, user_updated_time, ' +
      'encryption_cipher_text, encryption_applied, markup_language, is_shared, share_id, ' +
      'conflict_original_id, master_key_id, user_data, deleted_time, is_locked, extracted_resource_ids) ' +
      'VALUES (?, ?, ?, ?, ?, ?, 0, 0, 0, 0, \'\', \'\', 0, 0, 0, \'joplin\', \'net.cozic.joplin-mobile\', \'\', ?, ?, ?, \'\', 0, 1, 0, \'\', \'\', \'\', \'\', 0, 0, \'\')',
      [noteId, folderId, title, body, now, now, now, now, now]
    );
    await this.replaceNormalizedNote(noteId, title, body, folderId, now, now, 0, 0, 0, 0, 0, 0, '', 0);
    await this.addItemChange(1, noteId, 1, '', now);
  }

  private async replaceNormalizedNote(
    noteId: string,
    title: string,
    body: string,
    parentId: string,
    userCreatedTime: number,
    userUpdatedTime: number,
    isTodo: number,
    todoCompleted: number,
    todoDue: number,
    latitude: number,
    longitude: number,
    altitude: number,
    sourceUrl: string,
    markupLanguage: number
  ): Promise<void> {
    await this.store.exec('DELETE FROM notes_normalized WHERE id = ?', [noteId]);
    await this.store.exec(
      'INSERT INTO notes_normalized (id, title, body, user_created_time, user_updated_time, is_todo, ' +
      'todo_completed, parent_id, latitude, longitude, altitude, source_url, todo_due) ' +
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      [
        noteId,
        normalizeForSearch(title),
        normalizeForSearch(body),
        userCreatedTime,
        userUpdatedTime,
        isTodo,
        todoCompleted,
        parentId,
        latitude,
        longitude,
        altitude,
        sourceUrl,
        todoDue,
      ]
    );
  }

  private async replaceNormalizedFromRow(row: DbRow, title: string, body: string, parentId: string, userUpdatedTime: number): Promise<void> {
    await this.replaceNormalizedNote(
      rowStr(row, 'id'),
      title,
      body,
      parentId,
      rowNum(row, 'user_created_time'),
      userUpdatedTime,
      rowNum(row, 'is_todo'),
      rowNum(row, 'todo_completed'),
      rowNum(row, 'todo_due'),
      rowNum(row, 'latitude'),
      rowNum(row, 'longitude'),
      rowNum(row, 'altitude'),
      rowStr(row, 'source_url'),
      rowNum(row, 'markup_language')
    );
  }

  private async addItemChange(itemType: number, itemId: string, changeType: number, beforeJson: string, now: number): Promise<void> {
    await this.store.exec('DELETE FROM item_changes WHERE item_id = ?', [itemId]);
    await this.store.exec(
      'INSERT INTO item_changes (item_type, item_id, type, created_time, source, before_change_item) VALUES (?, ?, ?, ?, 1, ?)',
      [itemType, itemId, changeType, now, beforeJson]
    );
  }

  private noteSnapshotJson(row: DbRow): string {
    const snapshot: NoteSnapshot = {
      id: rowStr(row, 'id'),
      parent_id: rowStr(row, 'parent_id'),
      title: rowStr(row, 'title'),
      body: rowStr(row, 'body'),
      created_time: rowNum(row, 'created_time'),
      updated_time: rowNum(row, 'updated_time'),
      is_conflict: rowNum(row, 'is_conflict'),
      latitude: rowNum(row, 'latitude'),
      longitude: rowNum(row, 'longitude'),
      altitude: rowNum(row, 'altitude'),
      author: rowStr(row, 'author'),
      source_url: rowStr(row, 'source_url'),
      is_todo: rowNum(row, 'is_todo'),
      todo_due: rowNum(row, 'todo_due'),
      todo_completed: rowNum(row, 'todo_completed'),
      source: rowStr(row, 'source'),
      source_application: rowStr(row, 'source_application'),
      application_data: rowStr(row, 'application_data'),
      order: rowNum(row, 'order'),
      user_created_time: rowNum(row, 'user_created_time'),
      user_updated_time: rowNum(row, 'user_updated_time'),
      encryption_cipher_text: rowStr(row, 'encryption_cipher_text'),
      encryption_applied: rowNum(row, 'encryption_applied'),
      markup_language: rowNum(row, 'markup_language'),
      is_shared: rowNum(row, 'is_shared'),
      share_id: rowStr(row, 'share_id'),
      conflict_original_id: rowStr(row, 'conflict_original_id'),
      master_key_id: rowStr(row, 'master_key_id'),
      user_data: rowStr(row, 'user_data'),
      deleted_time: rowNum(row, 'deleted_time'),
      is_locked: rowNum(row, 'is_locked'),
      extracted_resource_ids: rowStr(row, 'extracted_resource_ids'),
    };
    return JSON.stringify(snapshot);
  }

  // ---------------------------------------------------------------- tags

  private collectTagNames(tags: string[] | undefined): string[] {
    if (!tags || tags.length === 0) {
      return [];
    }
    const names: string[] = [];
    const seen = new Set<string>();
    for (const raw of tags) {
      if (typeof raw !== 'string') {
        continue;
      }
      const parsed = splitTagNames(raw);
      for (const name of parsed) {
        const key = name.toLowerCase();
        if (!seen.has(key)) {
          seen.add(key);
          names.push(name);
        }
      }
    }
    return names;
  }

  private async findTagByTitle(title: string): Promise<TagRef | null> {
    const rows = await this.store.query('SELECT id, title FROM tags WHERE title = ? COLLATE NOCASE LIMIT 1', [title]);
    if (rows.length === 0) {
      return null;
    }
    const ref: TagRef = { id: rowStr(rows[0], 'id'), title: rowStr(rows[0], 'title'), created: false };
    return ref;
  }

  private async resolveOrCreateTag(title: string, now: number): Promise<TagRef> {
    const existing = await this.findTagByTitle(title);
    if (existing) {
      return existing;
    }
    const id = newHexId();
    await this.store.exec(
      'INSERT INTO tags (id, title, created_time, updated_time, user_created_time, user_updated_time, ' +
      'encryption_cipher_text, encryption_applied, is_shared, parent_id, user_data) ' +
      'VALUES (?, ?, ?, ?, ?, ?, \'\', 0, 0, \'\', \'\')',
      [id, title, now, now, now, now]
    );
    await this.addItemChange(5, id, 1, '', now);
    const ref: TagRef = { id: id, title: title, created: true };
    return ref;
  }

  private async addTagToNote(noteId: string, tagId: string, now: number): Promise<boolean> {
    const existing = await this.store.query(
      'SELECT id FROM note_tags WHERE note_id = ? AND tag_id = ? LIMIT 1',
      [noteId, tagId]
    );
    if (existing.length > 0) {
      return false;
    }
    const id = newHexId();
    await this.store.exec(
      'INSERT INTO note_tags (id, note_id, tag_id, created_time, updated_time, user_created_time, ' +
      'user_updated_time, encryption_cipher_text, encryption_applied, is_shared) VALUES (?, ?, ?, ?, ?, ?, ?, \'\', 0, 0)',
      [id, noteId, tagId, now, now, now, now]
    );
    return true;
  }

  private async removeTagFromNote(noteId: string, tagId: string, now: number): Promise<boolean> {
    const rows = await this.store.query(
      'SELECT id FROM note_tags WHERE note_id = ? AND tag_id = ?',
      [noteId, tagId]
    );
    if (rows.length === 0) {
      return false;
    }
    for (const row of rows) {
      const id = rowStr(row, 'id');
      await this.store.exec('DELETE FROM note_tags WHERE id = ?', [id]);
      await this.recordDeletedItem(6, id, now);
    }
    return true;
  }

  private async recordDeletedItem(itemType: number, itemId: string, now: number): Promise<void> {
    for (let target = 1; target <= 10; target++) {
      await this.store.exec(
        'INSERT INTO deleted_items (item_type, item_id, deleted_time, sync_target) VALUES (?, ?, ?, ?)',
        [itemType, itemId, now, target]
      );
    }
  }

  // ---------------------------------------------------------------- folders

  private async findFolderById(folderId: string): Promise<FolderInfo | null> {
    const rows = await this.store.query(
      'SELECT id, title, parent_id FROM folders WHERE id = ? AND deleted_time = 0 LIMIT 1',
      [folderId]
    );
    if (rows.length === 0) {
      return null;
    }
    const info: FolderInfo = {
      id: rowStr(rows[0], 'id'),
      title: rowStr(rows[0], 'title'),
      parentId: rowStr(rows[0], 'parent_id'),
      noteCount: 0,
    };
    return info;
  }

  private async findFolderByTitle(title: string): Promise<FolderInfo | null> {
    const rows = await this.store.query(
      'SELECT id, title, parent_id FROM folders WHERE deleted_time = 0 AND title = ? COLLATE NOCASE ' +
      'ORDER BY user_updated_time DESC, updated_time DESC LIMIT 1',
      [title]
    );
    if (rows.length === 0) {
      return null;
    }
    const info: FolderInfo = {
      id: rowStr(rows[0], 'id'),
      title: rowStr(rows[0], 'title'),
      parentId: rowStr(rows[0], 'parent_id'),
      noteCount: 0,
    };
    return info;
  }

  private async insertFolder(title: string, now: number): Promise<FolderInfo> {
    const id = newHexId();
    await this.store.exec(
      'INSERT INTO folders (id, title, created_time, updated_time, user_created_time, user_updated_time, ' +
      'encryption_cipher_text, encryption_applied, parent_id, is_shared, share_id, master_key_id, icon, user_data, deleted_time) ' +
      'VALUES (?, ?, ?, ?, ?, ?, \'\', 0, \'\', 0, \'\', \'\', \'\', \'\', 0)',
      [id, title, now, now, now, now]
    );
    await this.addItemChange(2, id, 1, '', now);
    const info: FolderInfo = { id: id, title: title, parentId: '', noteCount: 0 };
    return info;
  }

  private async resolveFolder(folderRef: string, createIfMissing: boolean, now: number): Promise<FolderInfo> {
    const ref = folderRef.trim();
    if (ref.length === 0) {
      const settingRows = await this.store.query('SELECT value FROM settings WHERE key = \'activeFolderId\' LIMIT 1');
      if (settingRows.length > 0) {
        const activeId = rowStr(settingRows[0], 'value');
        if (activeId.length > 0) {
          const active = await this.findFolderById(activeId);
          if (active) {
            return active;
          }
        }
      }
      const firstRows = await this.store.query(
        'SELECT id, title, parent_id FROM folders WHERE deleted_time = 0 ORDER BY title COLLATE NOCASE LIMIT 1'
      );
      if (firstRows.length > 0) {
        const info: FolderInfo = {
          id: rowStr(firstRows[0], 'id'),
          title: rowStr(firstRows[0], 'title'),
          parentId: rowStr(firstRows[0], 'parent_id'),
          noteCount: 0,
        };
        return info;
      }
      return this.insertFolder('Inbox', now);
    }

    if (HEX_ID.test(ref)) {
      const byId = await this.findFolderById(ref);
      if (byId) {
        return byId;
      }
    }
    const byTitle = await this.findFolderByTitle(ref);
    if (byTitle) {
      return byTitle;
    }
    if (!createIfMissing) {
      throw new AgentError('NOT_FOUND', `未找到笔记本《${ref}》`);
    }
    return this.insertFolder(ref, now);
  }

  private async listFolders(): Promise<CommandData> {
    const rows = await this.store.query(
      'SELECT f.id, f.title, f.parent_id, ' +
      '(SELECT COUNT(*) FROM notes n WHERE n.parent_id = f.id AND n.deleted_time = 0) AS note_count ' +
      'FROM folders f WHERE f.deleted_time = 0 ORDER BY f.title COLLATE NOCASE'
    );
    const folders: FolderInfo[] = [];
    for (const row of rows) {
      folders.push({
        id: rowStr(row, 'id'),
        title: rowStr(row, 'title'),
        parentId: rowStr(row, 'parent_id'),
        noteCount: rowNum(row, 'note_count'),
      });
    }
    const data: CommandData = { folders: folders, total: folders.length };
    return data;
  }

  private async listTags(): Promise<CommandData> {
    const rows = await this.store.query(
      'SELECT t.id, t.title, ' +
      '(SELECT COUNT(DISTINCT nt.note_id) FROM note_tags nt JOIN notes n ON n.id = nt.note_id ' +
      'WHERE nt.tag_id = t.id AND n.deleted_time = 0) AS note_count ' +
      'FROM tags t ORDER BY t.title COLLATE NOCASE'
    );
    const tags: TagInfo[] = [];
    for (const row of rows) {
      tags.push({
        id: rowStr(row, 'id'),
        title: rowStr(row, 'title'),
        noteCount: rowNum(row, 'note_count'),
      });
    }
    const data: CommandData = { tags: tags, total: tags.length };
    return data;
  }

  // ---------------------------------------------------------------- update

  private conflictError(row: DbRow, currentUpdated: number): AgentError {
    const err = new AgentError(
      'CONFLICT',
      `笔记《${rowStr(row, 'title')}》在加载后已被修改，请重新加载后再编辑。`
    );
    const extra: CommandExtra = { currentUpdatedTime: currentUpdated };
    err.extra = extra;
    return err;
  }

  private async updateNote(request: CommandRequest): Promise<CommandData> {
    const row = await this.resolveNoteRow(request);
    const noteId = rowStr(row, 'id');
    const currentUpdated = this.effectiveUpdatedTime(row);
    const expected = numberOr(request.expectedUpdatedTime, 0);
    if (expected > 0 && expected !== currentUpdated) {
      throw this.conflictError(row, currentUpdated);
    }

    const state: UpdateState = {
      title: rowStr(row, 'title'),
      body: rowStr(row, 'body'),
      parentId: rowStr(row, 'parent_id'),
      addTagNames: [],
      removeTagNames: [],
      changed: false,
      summary: [],
    };

    const ops = this.collectUpdateOperations(request);
    if (ops.length === 0) {
      throw new AgentError('INVALID_REQUEST', '没有提供要执行的编辑操作');
    }
    const now = Math.max(nowMs(), currentUpdated + 1);
    for (const op of ops) {
      await this.applyOperation(state, op, now);
    }

    const titleChanged = state.title !== rowStr(row, 'title');
    const bodyChanged = state.body !== rowStr(row, 'body');
    const parentChanged = state.parentId !== rowStr(row, 'parent_id');
    const hasTagOps = state.addTagNames.length > 0 || state.removeTagNames.length > 0;

    if (!titleChanged && !bodyChanged && !parentChanged && !hasTagOps) {
      const note = await this.buildNoteData(row);
      const data: CommandData = {
        note: note,
        updatedTime: currentUpdated,
        message: `笔记《${note.title}》没有变化。`,
      };
      return data;
    }

    const newUpdated = Math.max(now, currentUpdated + 1);
    const appliedTags: string[] = [];
    const removedTags: string[] = [];

    await this.store.transaction(async (): Promise<void> => {
      if (titleChanged || bodyChanged || parentChanged) {
        await this.store.exec(
          'UPDATE notes SET title = ?, body = ?, parent_id = ?, updated_time = ?, user_updated_time = ? WHERE id = ?',
          [state.title, state.body, state.parentId, newUpdated, newUpdated, noteId]
        );
        await this.replaceNormalizedFromRow(row, state.title, state.body, state.parentId, newUpdated);
        await this.addItemChange(1, noteId, 2, this.noteSnapshotJson(row), newUpdated);
      }
      for (const name of state.addTagNames) {
        const tag = await this.resolveOrCreateTag(name, newUpdated);
        const added = await this.addTagToNote(noteId, tag.id, newUpdated);
        if (added) {
          appliedTags.push(tag.title);
        }
      }
      for (const name of state.removeTagNames) {
        const tag = await this.findTagByTitle(name);
        if (tag) {
          const removed = await this.removeTagFromNote(noteId, tag.id, newUpdated);
          if (removed) {
            removedTags.push(tag.title);
          }
        }
      }
    });

    const reloaded = await this.loadNoteRow(noteId);
    if (!reloaded) {
      throw new AgentError('INTERNAL', '更新笔记后未能读取到笔记');
    }
    const note = await this.buildNoteData(reloaded);
    const parts: string[] = [];
    if (titleChanged) {
      parts.push(`标题改为《${state.title}》`);
    }
    if (bodyChanged) {
      for (const item of state.summary) {
        parts.push(item);
      }
    }
    if (parentChanged) {
      parts.push('已移动到新的笔记本');
    }
    if (appliedTags.length > 0) {
      parts.push(`添加标签：${appliedTags.join('、')}`);
    }
    if (removedTags.length > 0) {
      parts.push(`移除标签：${removedTags.join('、')}`);
    }
    if (parts.length === 0) {
      parts.push('内容已更新');
    }
    const data: CommandData = {
      note: note,
      updatedTime: note.updatedTime,
      message: `已更新笔记《${note.title}》：${parts.join('；')}`,
    };
    return data;
  }

  private collectUpdateOperations(request: CommandRequest): UpdateOperation[] {
    const ops: UpdateOperation[] = [];
    if (request.operations && request.operations.length > 0) {
      for (const op of request.operations) {
        if (op && typeof op === 'object') {
          ops.push(op);
        }
      }
    }
    if (request.addTags && request.addTags.length > 0) {
      ops.push({ type: 'addTags', tags: request.addTags });
    }
    if (request.removeTags && request.removeTags.length > 0) {
      ops.push({ type: 'removeTags', tags: request.removeTags });
    }
    const parentId = strOr(request.parentId, '').trim();
    const folder = strOr(request.folder, '').trim();
    if (parentId.length > 0) {
      ops.push({ type: 'moveTo', folder: parentId, createFolder: false });
    } else if (folder.length > 0) {
      ops.push({ type: 'moveTo', folder: folder });
    }
    if (ops.length === 0) {
      const hasId = strOr(request.noteId, '').trim().length > 0 || strOr(request.id, '').trim().length > 0;
      if (typeof request.body === 'string') {
        ops.push({ type: 'setBody', text: request.body });
      }
      if (hasId && typeof request.title === 'string') {
        ops.push({ type: 'setTitle', title: request.title });
      }
    }
    return ops;
  }

  private async applyOperation(state: UpdateState, op: UpdateOperation, now: number): Promise<void> {
    const type = strOr(op.type, '').trim().toLowerCase();
    switch (type) {
      case 'append': {
        const text = strOr(op.text, '');
        if (text.length === 0) {
          throw new AgentError('INVALID_REQUEST', 'append 操作需要提供 text');
        }
        const normalized = normalizeNewlines(text);
        state.body = this.appendText(state.body, normalized);
        state.changed = true;
        state.summary.push('追加内容');
        break;
      }
      case 'prepend': {
        const text = strOr(op.text, '');
        if (text.length === 0) {
          throw new AgentError('INVALID_REQUEST', 'prepend 操作需要提供 text');
        }
        const normalized = normalizeNewlines(text);
        state.body = state.body.trim().length > 0 ? `${normalized}\n\n${state.body}` : normalized;
        state.changed = true;
        state.summary.push('在开头添加内容');
        break;
      }
      case 'replace': {
        const oldText = strOr(op.oldText, '');
        const newText = strOr(op.newText, '');
        if (oldText.length === 0) {
          throw new AgentError('INVALID_REQUEST', 'replace 操作需要提供 oldText');
        }
        const all = op.all === true;
        if (state.body.indexOf(oldText) < 0) {
          throw new AgentError('TEXT_NOT_FOUND', `未在笔记正文中找到要替换的文字：${shorten(oldText, 40)}`);
        }
        if (all) {
          state.body = state.body.split(oldText).join(newText);
        } else {
          const idx = state.body.indexOf(oldText);
          state.body = state.body.slice(0, idx) + newText + state.body.slice(idx + oldText.length);
        }
        state.changed = true;
        state.summary.push('替换文字');
        break;
      }
      case 'replaceparagraph': {
        const newText = normalizeNewlines(strOr(op.newText, strOr(op.text, '')));
        const index = Math.floor(numberOr(op.index, 0));
        const match = strOr(op.match, strOr(op.oldText, ''));
        const parts = state.body.split(/\n{2,}/);
        let target = -1;
        if (index >= 1) {
          if (index > parts.length) {
            throw new AgentError('TEXT_NOT_FOUND', `第 ${index} 段不存在，当前正文共 ${parts.length} 段`);
          }
          target = index - 1;
        } else if (match.length > 0) {
          for (let i = 0; i < parts.length; i++) {
            if (parts[i].indexOf(match) >= 0) {
              target = i;
              break;
            }
          }
          if (target < 0) {
            throw new AgentError('TEXT_NOT_FOUND', `未找到包含“${shorten(match, 40)}”的段落`);
          }
        } else {
          throw new AgentError('INVALID_REQUEST', 'replaceParagraph 需要提供 index 或 match');
        }
        parts[target] = newText;
        state.body = parts.join('\n\n');
        state.changed = true;
        state.summary.push(`修改第 ${target + 1} 段`);
        break;
      }
      case 'settitle': {
        const title = strOr(op.title, strOr(op.text, '')).trim();
        if (title.length === 0) {
          throw new AgentError('INVALID_REQUEST', 'setTitle 操作需要提供非空 title');
        }
        if (title !== state.title) {
          state.title = title;
          state.changed = true;
          state.summary.push(`标题改为《${title}》`);
        }
        break;
      }
      case 'setbody': {
        const body = normalizeNewlines(strOr(op.text, strOr(op.body, '')));
        if (body !== state.body) {
          state.body = body;
          state.changed = true;
          state.summary.push('更新正文');
        }
        break;
      }
      case 'addtags': {
        const names = this.collectTagNames(op.tags);
        if (names.length === 0) {
          throw new AgentError('INVALID_REQUEST', 'addTags 操作需要提供 tags');
        }
        for (const name of names) {
          addUnique(state.addTagNames, name);
        }
        state.changed = true;
        break;
      }
      case 'removetags': {
        const names = this.collectTagNames(op.tags);
        if (names.length === 0) {
          throw new AgentError('INVALID_REQUEST', 'removeTags 操作需要提供 tags');
        }
        for (const name of names) {
          addUnique(state.removeTagNames, name);
          removePath(state.addTagNames, name);
        }
        state.changed = true;
        break;
      }
      case 'moveto': {
        const folderRef = strOr(op.folder, strOr(op.parentId, '')).trim();
        if (folderRef.length === 0) {
          throw new AgentError('INVALID_REQUEST', 'moveTo 操作需要提供 folder');
        }
        const createIfMissing = op.createFolder !== false;
        const folder = await this.resolveFolder(folderRef, createIfMissing, now);
        if (folder.id !== state.parentId) {
          state.parentId = folder.id;
          state.changed = true;
          state.summary.push(`移动到笔记本《${folder.title}》`);
        }
        break;
      }
      default:
        throw new AgentError('INVALID_REQUEST', `不支持的编辑操作：${type}`);
    }
  }

  private appendText(body: string, text: string): string {
    if (body.trim().length === 0) {
      return text;
    }
    if (body.endsWith('\n\n')) {
      return body + text;
    }
    if (body.endsWith('\n')) {
      return `${body}\n${text}`;
    }
    return `${body}\n\n${text}`;
  }

  // ---------------------------------------------------------------- attach

  private async attach(request: CommandRequest): Promise<CommandData> {
    const row = await this.resolveNoteRow(request);
    const noteId = rowStr(row, 'id');
    const currentUpdated = this.effectiveUpdatedTime(row);
    const expected = numberOr(request.expectedUpdatedTime, 0);
    if (expected > 0 && expected !== currentUpdated) {
      throw this.conflictError(row, currentUpdated);
    }

    const spec = this.attachmentSpecFromRequest(request);
    const result = await this.prepareAttachments([spec]);
    if (result.attachments.length === 0) {
      const reason = result.warnings.length > 0 ? result.warnings[0] : '附件下载失败';
      throw new AgentError('DOWNLOAD_FAILED', reason);
    }
    const attachment = result.attachments[0];
    const now = Math.max(nowMs(), currentUpdated + 1);

    await this.store.transaction(async (): Promise<void> => {
      this.store.ensureDir(this.store.getResourceDir());
      await this.writeResourceBlob(attachment);
      await this.insertResourceRow(attachment, now);
      await this.insertNoteResource(attachment.id, noteId, now);
      await this.addItemChange(4, attachment.id, 1, '', now);
      const newBody = this.appendAttachmentLink(rowStr(row, 'body'), attachment);
      await this.store.exec(
        'UPDATE notes SET body = ?, updated_time = ?, user_updated_time = ? WHERE id = ?',
        [newBody, now, now, noteId]
      );
      await this.replaceNormalizedFromRow(row, rowStr(row, 'title'), newBody, rowStr(row, 'parent_id'), now);
      await this.addItemChange(1, noteId, 2, this.noteSnapshotJson(row), now);
    });

    const reloaded = await this.loadNoteRow(noteId);
    if (!reloaded) {
      throw new AgentError('INTERNAL', '添加附件后未能读取到笔记');
    }
    const note = await this.buildNoteData(reloaded);
    const resource = note.resources.find((item: ResourceInfo): boolean => item.id === attachment.id);
    const data: CommandData = {
      note: note,
      resource: resource,
      resources: note.resources,
      updatedTime: note.updatedTime,
      message: `已添加附件 ${attachment.filename} 到笔记《${note.title}》`,
    };
    return data;
  }

  private attachmentSpecFromRequest(request: CommandRequest): AttachmentSpec {
    // Without a note ID, `title` locates the note, so it is not the attachment title.
    const hasNoteId = strOr(request.noteId, '').trim().length > 0 || strOr(request.id, '').trim().length > 0;
    const spec: AttachmentSpec = {
      url: request.url,
      dataBase64: request.dataBase64,
      localPath: request.localPath,
      filename: request.filename,
      mediaType: request.mediaType,
      title: hasNoteId ? request.title : undefined,
      inline: request.inline,
    };
    return spec;
  }

  private async prepareAttachments(specs: AttachmentSpec[]): Promise<PreparedAttachmentResult> {
    const result: PreparedAttachmentResult = { attachments: [], warnings: [] };
    for (const spec of specs) {
      if (!spec || typeof spec !== 'object') {
        continue;
      }
      try {
        const attachment = await this.prepareAttachment(spec);
        result.attachments.push(attachment);
      } catch (e) {
        const err = e as Error;
        const label = strOr(spec.filename, '') || strOr(spec.url, '') || '附件';
        result.warnings.push(`${label}: ${err.message}`);
      }
    }
    return result;
  }

  private async prepareAttachment(spec: AttachmentSpec): Promise<PreparedAttachment> {
    const url = strOr(spec.url, '').trim();
    const base64 = strOr(spec.dataBase64, '').trim();
    const localPath = strOr(spec.localPath, '').trim();
    let bytes: Uint8Array = new Uint8Array(0);
    let detectedMime = '';
    let inferredName = '';

    if (url.length > 0) {
      const downloaded = await this.downloadBytes(url);
      bytes = new Uint8Array(downloaded.bytes);
      detectedMime = downloaded.contentType;
      inferredName = filenameFromUrl(url);
    } else if (base64.length > 0) {
      let payload = base64;
      if (base64.startsWith('data:')) {
        const marker = base64.indexOf(';base64,');
        if (marker > 5) {
          detectedMime = base64.slice(5, marker).trim().toLowerCase();
          payload = base64.slice(marker + 8);
        }
      }
      try {
        bytes = new util.Base64Helper().decodeSync(payload);
      } catch (e) {
        throw new AgentError('INVALID_ATTACHMENT', '附件内容不是有效的 base64 数据');
      }
    } else if (localPath.length > 0) {
      bytes = readLocalBytes(localPath);
      inferredName = filenameFromUrl(localPath);
      detectedMime = extensionToMime(extensionFromFilename(inferredName));
      if (detectedMime === 'application/octet-stream') {
        detectedMime = '';
      }
    } else {
      throw new AgentError('INVALID_REQUEST', '附件需要提供 url、dataBase64 或 localPath');
    }

    if (bytes.length === 0) {
      throw new AgentError('INVALID_ATTACHMENT', '附件内容为空');
    }

    let filename = sanitizeFilename(strOr(spec.filename, '').trim());
    if (filename.length === 0) {
      filename = inferredName;
    }
    if (filename.length === 0) {
      filename = strOr(spec.title, '').trim();
    }
    if (filename.length === 0) {
      filename = 'attachment';
    }

    const providedMime = strOr(spec.mediaType, '').trim().split(';')[0].trim().toLowerCase();
    let extension = extensionFromFilename(filename);
    if (extension.length === 0) {
      extension = mimeToExtension(providedMime.length > 0 ? providedMime : detectedMime);
      if (extension.length > 0) {
        filename = `${filename}.${extension}`;
      }
    }
    let mime = '';
    const usableProvided = providedMime.length > 0 && providedMime !== 'application/octet-stream';
    if (usableProvided) {
      mime = providedMime;
    } else if (extension.length > 0) {
      mime = extensionToMime(extension);
    } else if (detectedMime.length > 0) {
      mime = detectedMime;
    } else {
      mime = 'application/octet-stream';
    }
    if (extension.length === 0) {
      extension = mimeToExtension(mime);
    }
    if (extension.length === 0) {
      extension = 'bin';
    }

    let title = strOr(spec.title, '').trim();
    if (title.length === 0) {
      title = titleFromFilename(filename);
    }
    const attachment: PreparedAttachment = {
      id: newHexId(),
      title: title,
      filename: sanitizeFilename(filename),
      mime: mime,
      extension: extension,
      bytes: bytes,
      inline: spec.inline !== false,
    };
    return attachment;
  }

  private async downloadBytes(url: string): Promise<DownloadedBytes> {
    const request = http.createHttp();
    try {
      const response = await request.request(url, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 15000,
        readTimeout: 60000,
        usingCache: false,
      });
      const code = response.responseCode;
      if (code < 200 || code >= 300) {
        throw new AgentError('DOWNLOAD_FAILED', `下载附件失败（HTTP ${code}）`);
      }
      const result = response.result;
      if (!(result instanceof ArrayBuffer)) {
        throw new AgentError('DOWNLOAD_FAILED', '附件响应不是二进制数据');
      }
      let contentType = '';
      try {
        const headerText = JSON.stringify(response.header);
        const headers = JSON.parse(headerText) as Record<string, string>;
        for (const key of Object.keys(headers)) {
          if (key.toLowerCase() === 'content-type' && typeof headers[key] === 'string') {
            contentType = headers[key].split(';')[0].trim().toLowerCase();
            break;
          }
        }
      } catch (e) {
        // content-type is optional
      }
      const downloaded: DownloadedBytes = { bytes: result, contentType: contentType };
      return downloaded;
    } finally {
      request.destroy();
    }
  }

  private async writeResourceBlob(attachment: PreparedAttachment): Promise<void> {
    const path = `${this.store.getResourceDir()}/${attachment.id}.${attachment.extension}`;
    const file = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
    try {
      const buffer = attachment.bytes.buffer.slice(
        attachment.bytes.byteOffset,
        attachment.bytes.byteOffset + attachment.bytes.byteLength
      ) as ArrayBuffer;
      fs.writeSync(file.fd, buffer);
    } finally {
      fs.closeSync(file);
    }
  }

  private async insertResourceRow(attachment: PreparedAttachment, now: number): Promise<void> {
    const blobName = `${attachment.id}.${attachment.extension}`;
    await this.store.exec(
      'INSERT INTO resources (id, title, mime, filename, created_time, updated_time, user_created_time, ' +
      'user_updated_time, file_extension, encryption_cipher_text, encryption_applied, encryption_blob_encrypted, ' +
      'size, is_shared, share_id, master_key_id, user_data, blob_updated_time, ocr_text, ocr_details, ' +
      'ocr_status, ocr_error, ocr_driver_id, is_locked) ' +
      'VALUES (?, ?, ?, \'\', ?, ?, ?, ?, ?, \'\', 0, 0, ?, 0, \'\', \'\', \'\', ?, \'\', \'\', 0, \'\', 1, 0)',
      [
        attachment.id,
        attachment.title,
        attachment.mime,
        now,
        now,
        now,
        now,
        attachment.extension,
        attachment.bytes.length,
        now,
      ]
    );
    await this.store.exec('DELETE FROM resource_local_states WHERE resource_id = ?', [attachment.id]);
    await this.store.exec(
      'INSERT INTO resource_local_states (resource_id, fetch_status, fetch_error) VALUES (?, 2, \'\')',
      [attachment.id]
    );
    hilog.info(DOMAIN, TAG, 'resource saved blob=%{public}s', blobName);
  }

  private async insertNoteResource(resourceId: string, noteId: string, now: number): Promise<void> {
    const existing = await this.store.query(
      'SELECT id FROM note_resources WHERE note_id = ? AND resource_id = ? LIMIT 1',
      [noteId, resourceId]
    );
    if (existing.length > 0) {
      await this.store.exec(
        'UPDATE note_resources SET is_associated = 1, last_seen_time = ? WHERE id = ?',
        [now, rowStr(existing[0], 'id')]
      );
      return;
    }
    await this.store.exec(
      'INSERT INTO note_resources (note_id, resource_id, is_associated, last_seen_time) VALUES (?, ?, 1, ?)',
      [noteId, resourceId, now]
    );
  }

  private appendAttachmentLink(body: string, attachment: PreparedAttachment): string {
    const alt = attachment.title.replace(/\[/g, '(').replace(/\]/g, ')').replace(/\r?\n/g, ' ');
    const link = isImageMime(attachment.mime) && attachment.inline
      ? `![${alt}](:/${attachment.id})`
      : `[${alt}](:/${attachment.id})`;
    if (body.trim().length === 0) {
      return link;
    }
    if (body.endsWith('\n\n')) {
      return body + link;
    }
    if (body.endsWith('\n')) {
      return `${body}\n${link}`;
    }
    return `${body}\n\n${link}`;
  }
}

function shorten(text: string, max: number): string {
  return text.length > max ? `${text.slice(0, max)}…` : text;
}

function addUnique(list: string[], value: string): void {
  const key = value.toLowerCase();
  for (const item of list) {
    if (item.toLowerCase() === key) {
      return;
    }
  }
  list.push(value);
}

function removePath(list: string[], value: string): void {
  const key = value.toLowerCase();
  for (let i = list.length - 1; i >= 0; i--) {
    if (list[i].toLowerCase() === key) {
      list.splice(i, 1);
    }
  }
}

function stripMarkdownLight(input: string): string {
  let text = input;
  text = text.replace(/```[\s\S]*?```/g, ' ');
  text = text.replace(/!\[[^\]]*\]\([^)]*\)/g, ' ');
  text = text.replace(/\[([^\]]*)\]\([^)]*\)/g, '$1');
  text = text.replace(/^#{1,6}\s+/gm, '');
  text = text.replace(/[*_`>]+/g, '');
  return text;
}

function extractResourceIds(body: string): string[] {
  const ids: string[] = [];
  const regex = /:\/([0-9a-fA-F]{32})/g;
  let match = regex.exec(body);
  while (match !== null) {
    const id = match[1].toLowerCase();
    if (!ids.includes(id)) {
      ids.push(id);
    }
    match = regex.exec(body);
  }
  return ids;
}

function filenameFromUrl(url: string): string {
  let value = url;
  const queryIndex = value.indexOf('?');
  if (queryIndex >= 0) {
    value = value.slice(0, queryIndex);
  }
  const hashIndex = value.indexOf('#');
  if (hashIndex >= 0) {
    value = value.slice(0, hashIndex);
  }
  const slash = value.lastIndexOf('/');
  let name = slash >= 0 ? value.slice(slash + 1) : value;
  try {
    name = decodeURIComponent(name);
  } catch (e) {
    // keep the raw name
  }
  return sanitizeFilename(name);
}

function extensionFromFilename(filename: string): string {
  const clean = sanitizeFilename(filename);
  const dot = clean.lastIndexOf('.');
  if (dot <= 0 || dot === clean.length - 1) {
    return '';
  }
  const ext = clean.slice(dot + 1).toLowerCase();
  if (ext.length === 0 || ext.length > 10 || !/^[a-z0-9]+$/.test(ext)) {
    return '';
  }
  return ext;
}

function readLocalBytes(path: string): Uint8Array {
  const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
  try {
    const stat = fs.statSync(path);
    if (stat.size <= 0) {
      return new Uint8Array(0);
    }
    const buffer = new ArrayBuffer(stat.size);
    const read = fs.readSync(file.fd, buffer, { offset: 0, length: stat.size });
    const out = new Uint8Array(read);
    out.set(new Uint8Array(buffer, 0, read));
    return out;
  } finally {
    fs.closeSync(file);
  }
}
