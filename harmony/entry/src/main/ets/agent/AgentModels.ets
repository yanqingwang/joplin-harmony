/**
 * Shared types and helpers for the in-app Joplin agent command layer and the
 * on-device A2A agent (Xiaoyi). Kept free of UI and RN imports so the code can
 * run inside AgentExtensionAbility and inside the app's TurboModule bridge.
 */

import { relationalStore } from '@kit.ArkData';
import { util } from '@kit.ArkTS';

export class AgentError extends Error {
  public code: string;
  public details: string;
  public extra: CommandExtra | null = null;

  constructor(code: string, message: string, details?: string) {
    super(message);
    this.name = 'AgentError';
    this.code = code;
    this.details = details ?? '';
  }
}

export function agentError(code: string, message: string): AgentError {
  return new AgentError(code, message);
}

export interface CommandExtra {
  code?: string;
  message?: string;
  currentUpdatedTime?: number;
  candidates?: NoteSummary[];
}

export interface NoteSummary {
  id: string;
  title: string;
  parentId: string;
  folderTitle: string;
  updatedTime: number;
  createdTime: number;
  isTodo: boolean;
  todoCompleted: boolean;
  snippet: string;
}

export interface ResourceInfo {
  id: string;
  title: string;
  mime: string;
  filename: string;
  fileExtension: string;
  size: number;
  link: string;
  exists: boolean;
}

export interface TagInfo {
  id: string;
  title: string;
  noteCount: number;
}

export interface FolderInfo {
  id: string;
  title: string;
  parentId: string;
  noteCount: number;
}

export interface NoteData {
  id: string;
  title: string;
  body: string;
  parentId: string;
  folderTitle: string;
  createdTime: number;
  updatedTime: number;
  userCreatedTime: number;
  userUpdatedTime: number;
  isTodo: boolean;
  todoCompleted: boolean;
  todoDue: number;
  markupLanguage: number;
  sourceUrl: string;
  tags: TagInfo[];
  resources: ResourceInfo[];
}

export interface AttachmentSpec {
  url?: string;
  dataBase64?: string;
  localPath?: string;
  filename?: string;
  mediaType?: string;
  title?: string;
  inline?: boolean;
}

export interface UpdateOperation {
  type: string;
  text?: string;
  oldText?: string;
  newText?: string;
  all?: boolean;
  index?: number;
  match?: string;
  title?: string;
  tags?: string[];
  folder?: string;
  parentId?: string;
  body?: string;
  createFolder?: boolean;
}

export interface CommandRequest {
  command?: string;
  query?: string;
  noteId?: string;
  id?: string;
  title?: string;
  body?: string;
  parentId?: string;
  folder?: string;
  tags?: string[];
  addTags?: string[];
  removeTags?: string[];
  limit?: number;
  offset?: number;
  expectedUpdatedTime?: number;
  operations?: UpdateOperation[];
  url?: string;
  dataBase64?: string;
  localPath?: string;
  filename?: string;
  mediaType?: string;
  inline?: boolean;
  createFolder?: boolean;
  force?: boolean;
  attachments?: AttachmentSpec[];
}

export interface CommandData {
  message?: string;
  note?: NoteData;
  notes?: NoteSummary[];
  total?: number;
  limit?: number;
  offset?: number;
  folder?: FolderInfo;
  folders?: FolderInfo[];
  tags?: TagInfo[];
  resource?: ResourceInfo;
  resources?: ResourceInfo[];
  updatedTime?: number;
  currentUpdatedTime?: number;
  candidates?: NoteSummary[];
  warnings?: string[];
  query?: string;
}

export interface CommandErrorBody {
  code: string;
  message: string;
  details?: string;
  currentUpdatedTime?: number;
  candidates?: NoteSummary[];
}

export interface CommandResponse {
  ok: boolean;
  data?: CommandData;
  error?: CommandErrorBody;
}

export interface ProfileEntry {
  id?: string;
  name?: string;
}

export interface ProfileConfig {
  version?: number;
  currentProfileId?: string;
  profiles?: ProfileEntry[];
}

export interface NoteRow {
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
  markup_language: number;
  is_locked: number;
  deleted_time: number;
  folder_title: string;
}

export type DbRow = Record<string, relationalStore.ValueType>;

export function nowMs(): number {
  return Date.now();
}

export function newHexId(): string {
  return util.generateRandomUUID(true).replace(/-/g, '').toLowerCase();
}

export function newPrefixedId(prefix: string): string {
  return `${prefix}-${util.generateRandomUUID(true)}`;
}

export function toStr(value: relationalStore.ValueType | undefined): string {
  if (value === null || value === undefined) {
    return '';
  }
  if (typeof value === 'string') {
    return value;
  }
  if (typeof value === 'number' || typeof value === 'boolean' || typeof value === 'bigint') {
    return String(value);
  }
  return '';
}

export function toNum(value: relationalStore.ValueType | undefined): number {
  if (typeof value === 'number') {
    return value;
  }
  if (typeof value === 'bigint') {
    return Number(value);
  }
  if (typeof value === 'string') {
    const parsed = Number(value);
    return Number.isFinite(parsed) ? parsed : 0;
  }
  if (typeof value === 'boolean') {
    return value ? 1 : 0;
  }
  return 0;
}

export function rowStr(row: DbRow, key: string): string {
  return toStr(row[key]);
}

export function rowNum(row: DbRow, key: string): number {
  return toNum(row[key]);
}

export function strOr(value: string | undefined, fallback: string): string {
  return typeof value === 'string' ? value : fallback;
}

export function normalizeNewlines(text: string): string {
  return text.replace(/\r\n/g, '\n').replace(/\r/g, '\n');
}

export function splitTagNames(input: string): string[] {
  const parts = input.split(/[,，、;；\n]+/);
  const names: string[] = [];
  for (const raw of parts) {
    let name = raw.trim();
    while (name.startsWith('#')) {
      name = name.slice(1).trim();
    }
    if (name.length > 0 && !names.includes(name)) {
      names.push(name);
    }
  }
  return names;
}

export function splitFolderNames(input: string): string[] {
  const parts = input.split(/[,，、;；\n]+/);
  const names: string[] = [];
  for (const raw of parts) {
    const name = raw.trim();
    if (name.length > 0 && !names.includes(name)) {
      names.push(name);
    }
  }
  return names;
}

export function escapeLike(term: string): string {
  return term.replace(/\\/g, '\\\\').replace(/%/g, '\\%').replace(/_/g, '\\_');
}

export function collapseWhitespace(text: string): string {
  return text.replace(/\s+/g, ' ').trim();
}

export function formatDateTime(ms: number): string {
  if (!ms || ms <= 0) {
    return '未知';
  }
  const date = new Date(ms);
  const pad = (n: number): string => n < 10 ? `0${n}` : `${n}`;
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())} ${pad(date.getHours())}:${pad(date.getMinutes())}`;
}

export function mimeToExtension(mime: string): string {
  const value = mime.toLowerCase().split(';')[0].trim();
  switch (value) {
    case 'image/jpeg':
    case 'image/jpg':
      return 'jpg';
    case 'image/png':
      return 'png';
    case 'image/gif':
      return 'gif';
    case 'image/webp':
      return 'webp';
    case 'image/bmp':
      return 'bmp';
    case 'image/svg+xml':
      return 'svg';
    case 'image/heic':
      return 'heic';
    case 'image/heif':
      return 'heif';
    case 'application/pdf':
      return 'pdf';
    case 'text/csv':
      return 'csv';
    case 'text/plain':
      return 'txt';
    case 'text/markdown':
      return 'md';
    case 'text/html':
      return 'html';
    case 'application/json':
      return 'json';
    case 'application/zip':
      return 'zip';
    case 'audio/mpeg':
      return 'mp3';
    case 'audio/mp4':
    case 'audio/m4a':
    case 'audio/x-m4a':
      return 'm4a';
    case 'audio/wav':
    case 'audio/x-wav':
      return 'wav';
    case 'audio/aac':
      return 'aac';
    case 'audio/ogg':
      return 'ogg';
    case 'video/mp4':
      return 'mp4';
    case 'video/quicktime':
      return 'mov';
    case 'video/webm':
      return 'webm';
    case 'video/3gpp':
      return '3gp';
    default:
      return '';
  }
}

export function extensionToMime(extension: string): string {
  const value = extension.toLowerCase().replace(/^\./, '');
  switch (value) {
    case 'jpg':
    case 'jpeg':
      return 'image/jpeg';
    case 'png':
      return 'image/png';
    case 'gif':
      return 'image/gif';
    case 'webp':
      return 'image/webp';
    case 'bmp':
      return 'image/bmp';
    case 'svg':
      return 'image/svg+xml';
    case 'heic':
      return 'image/heic';
    case 'heif':
      return 'image/heif';
    case 'pdf':
      return 'application/pdf';
    case 'csv':
      return 'text/csv';
    case 'txt':
      return 'text/plain';
    case 'md':
      return 'text/markdown';
    case 'html':
      return 'text/html';
    case 'json':
      return 'application/json';
    case 'zip':
      return 'application/zip';
    case 'mp3':
      return 'audio/mpeg';
    case 'm4a':
      return 'audio/mp4';
    case 'wav':
      return 'audio/wav';
    case 'aac':
      return 'audio/aac';
    case 'ogg':
      return 'audio/ogg';
    case 'mp4':
      return 'video/mp4';
    case 'mov':
      return 'video/quicktime';
    case 'webm':
      return 'video/webm';
    case '3gp':
      return 'video/3gpp';
    default:
      return 'application/octet-stream';
  }
}

export function sanitizeFilename(filename: string): string {
  let name = filename.replace(/\\/g, '/');
  const slash = name.lastIndexOf('/');
  if (slash >= 0) {
    name = name.slice(slash + 1);
  }
  name = name.replace(/[\x00-\x1f<>:"|?*]/g, '_').trim();
  if (name.length > 120) {
    name = name.slice(name.length - 120);
  }
  return name;
}

export function titleFromFilename(filename: string): string {
  const clean = sanitizeFilename(filename);
  const dot = clean.lastIndexOf('.');
  if (dot > 0) {
    return clean.slice(0, dot);
  }
  return clean.length > 0 ? clean : '附件';
}

export function isImageMime(mime: string): boolean {
  return mime.toLowerCase().startsWith('image/');
}
