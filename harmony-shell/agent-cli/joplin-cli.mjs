#!/usr/bin/env node
// Terminal CLI for the Joplin agent command layer.
//
// It speaks the same JSON request/response envelope as the in-app
// JoplinAgent TurboModule (harmony/entry/src/main/ets/agent/JoplinCommands.ets)
// and writes directly to a Joplin SQLite database, so it can be used offline
// against a desktop profile copy or a HarmonyOS database pulled from a device.
//
// Requires Node.js 22.5+ (node:sqlite).

import { DatabaseSync } from 'node:sqlite';
import { randomUUID } from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import process from 'node:process';

const HELP = `joplin-cli - Joplin agent command line (JSON in / JSON out)

Usage:
  joplin-cli --db <joplin.sqlite> [--resource-dir <dir>] [--pretty] <command> [args]

Global options:
  --db <path>             Joplin SQLite database (or set JOPLIN_DB)
  --resource-dir <dir>    Attachment directory (default: <db dir>/resources)
  --pretty                Pretty-print JSON output

Commands:
  search [query] [--limit N] [--offset N]
  get <noteId|title|query> [--by title|query]
  create [--title T] [--body TEXT] [--body-file FILE] [--folder F]
         [--no-create-folder] [--tags a,b] [--attach PATH|URL ...] [--attach-no-inline]
  update <noteId|title|query> [--by title|query] [--expected-time N]
         [--append TEXT] [--prepend TEXT] [--replace OLD NEW]
         [--paragraph N --text TEXT] [--paragraph-match S --text TEXT]
         [--set-title T] [--set-body TEXT] [--add-tags a,b] [--remove-tags a,b]
         [--move-to F] [--ops JSON]
  attach <noteId|title|query> <PATH|URL> [--by title|query] [--expected-time N]
         [--filename NAME] [--media-type M] [--inline]
  folders
  tags
  ping
  help
  exec <request-json>

Output is always a JSON envelope: {"ok":true,"data":{...}} or
{"ok":false,"error":{"code":"...","message":"..."}}. Exit code is 1 on error.
`;

class CliError extends Error {
	constructor(code, message, extra = {}) {
		super(message);
		this.code = code;
		this.extra = extra;
	}
}

const nowMs = () => Date.now();
const newHexId = () => randomUUID().replace(/-/g, '').toLowerCase();
const strOr = (value, fallback) => (typeof value === 'string' ? value : fallback);
const normalizeNewlines = text => String(text ?? '').replace(/\r\n/g, '\n').replace(/\r/g, '\n');
const collapseWhitespace = text => text.replace(/\s+/g, ' ').trim();
const clamp = (value, min, max) => Math.max(min, Math.min(max, value));
const numberOr = (value, fallback) => {
	const n = Number(value);
	return Number.isFinite(n) ? n : fallback;
};

const splitNames = input => {
	const names = [];
	for (const raw of String(input ?? '').split(/[,，、;；\n]+/)) {
		const name = raw.trim().replace(/^#+/, '').trim();
		if (name && !names.includes(name)) names.push(name);
	}
	return names;
};

const escapeLike = term => term.replace(/\\/g, '\\\\').replace(/%/g, '\\%').replace(/_/g, '\\_');

const formatDateTime = ms => {
	if (!ms || ms <= 0) return '未知';
	const date = new Date(ms);
	const pad = n => (n < 10 ? `0${n}` : `${n}`);
	return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())} ${pad(date.getHours())}:${pad(date.getMinutes())}`;
};

const MIME_BY_EXT = {
	jpg: 'image/jpeg', jpeg: 'image/jpeg', png: 'image/png', gif: 'image/gif', webp: 'image/webp', bmp: 'image/bmp',
	svg: 'image/svg+xml', pdf: 'application/pdf', txt: 'text/plain', md: 'text/markdown', csv: 'text/csv',
	json: 'application/json', zip: 'application/zip', mp3: 'audio/mpeg', m4a: 'audio/mp4', wav: 'audio/wav',
	mp4: 'video/mp4', mov: 'video/quicktime',
};
const EXT_BY_MIME = {
	'image/jpeg': 'jpg', 'image/jpg': 'jpg', 'image/png': 'png', 'image/gif': 'gif', 'image/webp': 'webp',
	'image/bmp': 'bmp', 'image/svg+xml': 'svg', 'application/pdf': 'pdf', 'text/plain': 'txt', 'text/markdown': 'md',
	'text/csv': 'csv', 'application/json': 'json', 'audio/mpeg': 'mp3', 'audio/mp4': 'm4a', 'video/mp4': 'mp4',
};
const mimeToExtension = mime => EXT_BY_MIME[String(mime).toLowerCase().split(';')[0].trim()] || 'bin';
const extensionToMime = ext => MIME_BY_EXT[String(ext).toLowerCase()] || 'application/octet-stream';
const isImageMime = mime => String(mime).toLowerCase().startsWith('image/');
const sanitizeFilename = name => String(name || 'attachment').replace(/[\\/:*?"<>|\u0000-\u001f]/g, '_').replace(/^\.+/, '').trim() || 'attachment';
const titleFromFilename = filename => {
	const base = path.basename(sanitizeFilename(filename));
	const dot = base.lastIndexOf('.');
	return dot > 0 ? base.slice(0, dot) : base;
};

const stripMarkdownLight = text => {
	return text
		.replace(/!\[([^\]]*)\]\([^)]*\)/g, '$1')
		.replace(/\[([^\]]*)\]\([^)]*\)/g, '$1')
		.replace(/`{1,3}([^`]*)`{1,3}/g, '$1')
		.replace(/^\s{0,3}(#{1,6}|>|[-*+]|\d+\.)\s+/gm, '')
		.replace(/[*_~]{1,3}/g, '')
		.replace(/\s+/g, ' ')
		.trim();
};

class JoplinCli {
	constructor(dbPath, resourceDir) {
		this.dbPath = dbPath;
		this.resourceDir = resourceDir;
		this.db = new DatabaseSync(dbPath);
		this.db.exec('PRAGMA busy_timeout = 5000');
		this.columnCache = new Map();
	}

	close() {
		this.db.close();
	}

	hasTable(name) {
		return !!this.db.prepare("SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?").get(name);
	}

	columns(table) {
		if (!this.columnCache.has(table)) {
			const cols = this.db.prepare(`PRAGMA table_info(${table})`).all().map(c => c.name);
			this.columnCache.set(table, cols);
		}
		return this.columnCache.get(table);
	}

	transaction(work) {
		this.db.exec('BEGIN IMMEDIATE');
		try {
			const result = work();
			this.db.exec('COMMIT');
			return result;
		} catch (error) {
			try { this.db.exec('ROLLBACK'); } catch { /* ignore */ }
			throw error;
		}
	}

	addItemChange(itemType, itemId, changeType, beforeJson, now) {
		this.db.prepare('DELETE FROM item_changes WHERE item_type = ? AND item_id = ?').run(itemType, itemId);
		const cols = this.columns('item_changes');
		if (cols.includes('source') && cols.includes('before_change_item')) {
			this.db.prepare('INSERT INTO item_changes (item_type, item_id, type, created_time, source, before_change_item) VALUES (?, ?, ?, ?, 1, ?)')
				.run(itemType, itemId, changeType, now, beforeJson || '');
		} else {
			this.db.prepare('INSERT INTO item_changes (item_type, item_id, type, created_time) VALUES (?, ?, ?, ?)')
				.run(itemType, itemId, changeType, now);
		}
	}

	recordDeletedItem(itemType, itemId, now) {
		if (!this.hasTable('deleted_items')) return;
		const cols = this.columns('deleted_items');
		const hasSyncTarget = cols.includes('sync_target');
		for (let target = 1; target <= 10; target++) {
			const existing = hasSyncTarget
				? this.db.prepare('SELECT id FROM deleted_items WHERE item_type = ? AND item_id = ? AND sync_target = ?').get(itemType, itemId, target)
				: this.db.prepare('SELECT id FROM deleted_items WHERE item_type = ? AND item_id = ?').get(itemType, itemId);
			if (existing) continue;
			if (hasSyncTarget) {
				this.db.prepare('INSERT INTO deleted_items (item_type, item_id, deleted_time, sync_target) VALUES (?, ?, ?, ?)').run(itemType, itemId, now, target);
			} else {
				this.db.prepare('INSERT INTO deleted_items (item_type, item_id, deleted_time) VALUES (?, ?, ?)').run(itemType, itemId, now);
			}
		}
	}

	writeNormalized(note) {
		if (!this.hasTable('notes_normalized')) return;
		this.db.prepare('DELETE FROM notes_normalized WHERE id = ?').run(note.id);
		this.db.prepare(`INSERT INTO notes_normalized
			(id, title, body, user_created_time, user_updated_time, is_todo, todo_completed, parent_id, latitude, longitude, altitude, source_url, todo_due)
			VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`).run(
			note.id, note.title, note.body, note.user_created_time, note.user_updated_time,
			note.is_todo || 0, note.todo_completed || 0, note.parent_id, note.latitude || 0,
			note.longitude || 0, note.altitude || 0, note.source_url || '', note.todo_due || 0,
		);
	}

	effectiveUpdatedTime(row) {
		return Number(row.user_updated_time) || Number(row.updated_time) || 0;
	}

	noteSelect() {
		return `SELECT n.*, COALESCE(f.title, '') AS folder_title
			FROM notes n LEFT JOIN folders f ON f.id = n.parent_id`;
	}

	loadNoteRow(noteId) {
		return this.db.prepare(`${this.noteSelect()} WHERE n.id = ? AND n.deleted_time = 0`).get(noteId);
	}

	searchTerms(query) {
		return String(query || '').replace(/["“”]/g, ' ').trim().split(/\s+/).filter(Boolean);
	}

	searchRows(query, limit, offset) {
		const terms = this.searchTerms(query);
		const clauses = ['n.deleted_time = 0', 'COALESCE(n.is_conflict, 0) = 0', 'COALESCE(n.encryption_applied, 0) = 0', 'COALESCE(n.is_locked, 0) = 0'];
		const args = [];
		for (const term of terms) {
			const like = `%${escapeLike(term)}%`;
			clauses.push(`(n.title LIKE ? ESCAPE '\\' OR n.body LIKE ? ESCAPE '\\' OR EXISTS (
				SELECT 1 FROM note_tags nt JOIN tags t ON t.id = nt.tag_id
				WHERE nt.note_id = n.id AND t.title LIKE ? ESCAPE '\\'))`);
			args.push(like, like, like);
		}
		const where = clauses.join(' AND ');
		const total = Number(this.db.prepare(`SELECT COUNT(*) AS c FROM notes n WHERE ${where}`).get(...args).c);
		const rows = this.db.prepare(`${this.noteSelect()} WHERE ${where}
			ORDER BY n.user_updated_time DESC, n.updated_time DESC, n.id DESC LIMIT ? OFFSET ?`).all(...args, limit, offset);
		return { terms, total, rows };
	}

	makeSnippet(body, terms) {
		const flat = collapseWhitespace(stripMarkdownLight(String(body || '')));
		if (!flat) return '';
		const lower = flat.toLowerCase();
		let first = -1;
		for (const term of terms) {
			const idx = lower.indexOf(term.toLowerCase());
			if (idx >= 0 && (first < 0 || idx < first)) first = idx;
		}
		if (first < 0) return flat.length > 120 ? `${flat.slice(0, 120)}…` : flat;
		const start = Math.max(0, first - 40);
		const end = Math.min(flat.length, first + 80);
		return `${start > 0 ? '…' : ''}${flat.slice(start, end)}${end < flat.length ? '…' : ''}`;
	}

	summarizeRow(row, terms) {
		return {
			id: row.id,
			title: row.title,
			parentId: row.parent_id,
			folderTitle: row.folder_title || '',
			updatedTime: this.effectiveUpdatedTime(row),
			createdTime: Number(row.created_time) || 0,
			isTodo: Number(row.is_todo) === 1,
			todoCompleted: Number(row.todo_completed) > 0,
			snippet: this.makeSnippet(row.body, terms),
		};
	}

	ambiguous(label, rows) {
		const candidates = rows.slice(0, 5).map(row => this.summarizeRow(row, []));
		return new CliError('AMBIGUOUS', `找到多篇与“${label}”匹配的笔记，请指定要操作的一篇。`, { candidates });
	}

	findNotesByTitle(title) {
		return this.db.prepare(`${this.noteSelect()} WHERE n.title = ? COLLATE NOCASE AND n.deleted_time = 0 ORDER BY n.user_updated_time DESC`).all(title);
	}

	resolveNoteRow(request) {
		const noteId = strOr(request.noteId, '').trim() || strOr(request.id, '').trim();
		if (noteId) {
			const row = this.loadNoteRow(noteId);
			if (!row) throw new CliError('NOT_FOUND', `未找到 ID 为 ${noteId} 的笔记`);
			return row;
		}
		const title = strOr(request.title, '').trim();
		if (title) {
			const rows = this.findNotesByTitle(title);
			if (rows.length === 1) return rows[0];
			if (rows.length === 0) throw new CliError('NOT_FOUND', `未找到标题为《${title}》的笔记`);
			throw this.ambiguous(title, rows);
		}
		const query = strOr(request.query, '').trim();
		if (query) {
			const { rows } = this.searchRows(query, 6, 0);
			if (rows.length === 1) return rows[0];
			if (rows.length === 0) throw new CliError('NOT_FOUND', `没有找到与“${query}”匹配的笔记`);
			throw this.ambiguous(query, rows);
		}
		throw new CliError('INVALID_REQUEST', '需要提供 noteId、title 或 query 来定位笔记');
	}

	loadTags(noteId) {
		return this.db.prepare(`SELECT t.id, t.title, COUNT(nt2.note_id) AS note_count
			FROM note_tags nt JOIN tags t ON t.id = nt.tag_id
			LEFT JOIN note_tags nt2 ON nt2.tag_id = t.id
			WHERE nt.note_id = ? GROUP BY t.id, t.title ORDER BY t.title COLLATE NOCASE`).all(noteId)
			.map(row => ({ id: row.id, title: row.title, noteCount: Number(row.note_count) || 0 }));
	}

	loadResources(noteId, body) {
		const ids = new Set();
		for (const row of this.db.prepare(`SELECT r.id FROM note_resources nr JOIN resources r ON r.id = nr.resource_id
			WHERE nr.note_id = ? AND COALESCE(nr.is_associated, 1) = 1`).all(noteId)) ids.add(row.id);
		const re = /:\/([0-9a-f]{32})/gi;
		let match;
		while ((match = re.exec(body || ''))) ids.add(match[1].toLowerCase());
		const resources = [];
		for (const id of ids) {
			const row = this.db.prepare('SELECT * FROM resources WHERE id = ?').get(id);
			if (row) resources.push(this.toResourceInfo(row));
		}
		return resources;
	}

	toResourceInfo(row) {
		const ext = row.file_extension || mimeToExtension(row.mime || '');
		const filename = `${row.id}.${ext}`;
		let exists = false;
		try { exists = fs.existsSync(path.join(this.resourceDir, filename)); } catch { exists = false; }
		return {
			id: row.id,
			title: row.title || '',
			mime: row.mime || extensionToMime(ext),
			filename,
			fileExtension: ext,
			size: Number(row.size) || 0,
			link: `:/${row.id}`,
			exists,
		};
	}

	buildNoteData(row) {
		return {
			id: row.id,
			title: row.title,
			body: row.body,
			parentId: row.parent_id,
			folderTitle: row.folder_title || '',
			createdTime: Number(row.created_time) || 0,
			updatedTime: this.effectiveUpdatedTime(row),
			userCreatedTime: Number(row.user_created_time) || 0,
			userUpdatedTime: Number(row.user_updated_time) || 0,
			isTodo: Number(row.is_todo) === 1,
			todoCompleted: Number(row.todo_completed) > 0,
			todoDue: Number(row.todo_due) || 0,
			markupLanguage: Number(row.markup_language) || 1,
			sourceUrl: row.source_url || '',
			tags: this.loadTags(row.id),
			resources: this.loadResources(row.id, row.body),
		};
	}

	// ------------------------------------------------------------- commands

	search(request) {
		const query = strOr(request.query, '').trim();
		const limit = clamp(Math.floor(numberOr(request.limit, 10)), 1, 50);
		const offset = Math.max(0, Math.floor(numberOr(request.offset, 0)));
		const { terms, total, rows } = this.searchRows(query, limit, offset);
		const data = {
			notes: rows.map(row => this.summarizeRow(row, terms)),
			total, limit, offset, query,
		};
		if (!query) data.message = '未提供检索关键词，已列出最近更新的笔记。';
		return data;
	}

	get(request) {
		const row = this.resolveNoteRow(request);
		const note = this.buildNoteData(row);
		return { note, updatedTime: note.updatedTime, message: `已加载笔记《${note.title || '(无标题)'}》，当前版本时间 ${formatDateTime(note.updatedTime)}。` };
	}

	folders() {
		const rows = this.db.prepare(`SELECT f.id, f.title, COALESCE(f.parent_id, '') AS parent_id,
			(SELECT COUNT(*) FROM notes n WHERE n.parent_id = f.id AND n.deleted_time = 0) AS note_count
			FROM folders f WHERE COALESCE(f.deleted_time, 0) = 0 ORDER BY f.title COLLATE NOCASE`).all();
		return { folders: rows.map(r => ({ id: r.id, title: r.title, parentId: r.parent_id, noteCount: Number(r.note_count) || 0 })) };
	}

	tags() {
		const rows = this.db.prepare(`SELECT t.id, t.title,
			(SELECT COUNT(*) FROM note_tags nt JOIN notes n ON n.id = nt.note_id
				WHERE nt.tag_id = t.id AND n.deleted_time = 0) AS note_count
			FROM tags t ORDER BY t.title COLLATE NOCASE`).all();
		return { tags: rows.map(r => ({ id: r.id, title: r.title, noteCount: Number(r.note_count) || 0 })) };
	}

	findFolderById(id) {
		return this.db.prepare('SELECT * FROM folders WHERE id = ?').get(id);
	}

	findFolderByTitle(title) {
		return this.db.prepare("SELECT * FROM folders WHERE title = ? COLLATE NOCASE AND COALESCE(deleted_time, 0) = 0 ORDER BY updated_time DESC").get(title);
	}

	defaultFolder(now) {
		const setting = this.hasTable('settings') ? this.db.prepare("SELECT value FROM settings WHERE key = 'activeFolderId'").get() : null;
		if (setting?.value) {
			const folder = this.findFolderById(setting.value);
			if (folder) return folder;
		}
		const first = this.db.prepare('SELECT * FROM folders WHERE COALESCE(deleted_time, 0) = 0 ORDER BY updated_time ASC LIMIT 1').get();
		if (first) return first;
		return this.createFolder('Inbox', now);
	}

	createFolder(title, now) {
		const id = newHexId();
		this.db.prepare(`INSERT INTO folders (id, title, created_time, updated_time, user_created_time, user_updated_time,
			encryption_cipher_text, encryption_applied, parent_id, is_shared, share_id, master_key_id, icon, user_data, deleted_time)
			VALUES (?, ?, ?, ?, ?, ?, '', 0, '', 0, '', '', '', '', 0)`).run(id, title, now, now, now, now);
		this.addItemChange(2, id, 1, '', now);
		return this.findFolderById(id);
	}

	resolveFolder(refInput, createIfMissing, now) {
		const ref = String(refInput || '').trim();
		if (!ref) return this.defaultFolder(now);
		const byId = this.findFolderById(ref);
		if (byId) return byId;
		const byTitle = this.findFolderByTitle(ref);
		if (byTitle) return byTitle;
		if (!createIfMissing) throw new CliError('NOT_FOUND', `未找到笔记本《${ref}》`);
		return this.createFolder(ref, now);
	}

	resolveOrCreateTag(title, now) {
		let row = this.db.prepare('SELECT * FROM tags WHERE title = ? COLLATE NOCASE').get(title);
		if (row) return row;
		const id = newHexId();
		this.db.prepare(`INSERT INTO tags (id, title, created_time, updated_time, user_created_time, user_updated_time,
			encryption_cipher_text, encryption_applied, is_shared, parent_id, user_data)
			VALUES (?, ?, ?, ?, ?, ?, '', 0, 0, '', '')`).run(id, title, now, now, now, now);
		this.addItemChange(6, id, 1, '', now);
		row = this.db.prepare('SELECT * FROM tags WHERE id = ?').get(id);
		return row;
	}

	addTagToNote(noteId, tagId, now) {
		const existing = this.db.prepare('SELECT id FROM note_tags WHERE note_id = ? AND tag_id = ?').get(noteId, tagId);
		if (existing) return;
		const id = newHexId();
		this.db.prepare(`INSERT INTO note_tags (id, note_id, tag_id, created_time, updated_time, user_created_time, user_updated_time,
			encryption_cipher_text, encryption_applied, is_shared) VALUES (?, ?, ?, ?, ?, ?, ?, '', 0, 0)`)
			.run(id, noteId, tagId, now, now, now, now);
		this.addItemChange(5, id, 1, '', now);
	}

	removeTagFromNote(noteId, tagId, now) {
		const rows = this.db.prepare('SELECT id FROM note_tags WHERE note_id = ? AND tag_id = ?').all(noteId, tagId);
		for (const row of rows) {
			this.db.prepare('DELETE FROM note_tags WHERE id = ?').run(row.id);
			this.addItemChange(5, row.id, 3, '', now);
			this.recordDeletedItem(5, row.id, now);
		}
	}

	async prepareAttachment(spec) {
		let bytes;
		let filename = strOr(spec.filename, '').trim();
		let mediaType = strOr(spec.mediaType, '').trim().toLowerCase();
		let title = strOr(spec.title, '').trim();
		if (spec.url) {
			let response;
			try {
				response = await fetch(spec.url, { redirect: 'follow' });
			} catch (error) {
				throw new CliError('DOWNLOAD_FAILED', `下载附件失败：${error.message}`);
			}
			if (!response.ok) throw new CliError('DOWNLOAD_FAILED', `下载附件失败：HTTP ${response.status}`);
			bytes = Buffer.from(await response.arrayBuffer());
			if (!mediaType) mediaType = (response.headers.get('content-type') || '').split(';')[0].trim().toLowerCase();
			if (!filename) {
				try {
					const urlPath = decodeURIComponent(new URL(spec.url).pathname);
					filename = path.basename(urlPath);
				} catch { filename = ''; }
			}
		} else if (spec.localPath) {
			const resolved = path.resolve(spec.localPath);
			if (!fs.existsSync(resolved) || !fs.statSync(resolved).isFile()) {
				throw new CliError('NOT_FOUND', `找不到本地文件：${resolved}`);
			}
			bytes = fs.readFileSync(resolved);
			if (!filename) filename = path.basename(resolved);
		} else if (spec.dataBase64) {
			const raw = String(spec.dataBase64);
			const comma = raw.startsWith('data:') ? raw.indexOf(',') : -1;
			const payload = comma >= 0 ? raw.slice(comma + 1) : raw;
			if (comma >= 0 && !mediaType) {
				const header = raw.slice(5, comma);
				mediaType = header.split(';')[0].trim().toLowerCase();
			}
			bytes = Buffer.from(payload, 'base64');
		} else {
			throw new CliError('INVALID_REQUEST', '附件需要提供 url、localPath 或 dataBase64');
		}
		if (!filename) filename = 'attachment';
		filename = sanitizeFilename(filename);
		let ext = path.extname(filename).replace(/^\./, '').toLowerCase();
		if (!ext) {
			ext = mimeToExtension(mediaType || 'application/octet-stream');
			if (ext !== 'bin' && !/\.[a-z0-9]+$/i.test(filename)) filename = `${filename}.${ext}`;
		}
		if (!mediaType) mediaType = extensionToMime(ext);
		if (!title) title = titleFromFilename(filename);
		return { id: newHexId(), bytes, filename, mediaType, ext, title, inline: spec.inline !== false };
	}

	insertResource(prepared, now) {
		this.db.prepare(`INSERT INTO resources (id, title, mime, filename, created_time, updated_time, user_created_time, user_updated_time,
			file_extension, encryption_cipher_text, encryption_applied, encryption_blob_encrypted, size, is_shared, share_id,
			master_key_id, user_data, blob_updated_time) VALUES (?, ?, ?, '', ?, ?, ?, ?, ?, '', 0, 0, ?, 0, '', '', '', ?)`)
			.run(prepared.id, prepared.title, prepared.mediaType, now, now, now, now, prepared.ext, prepared.bytes.length, now);
		if (this.hasTable('resource_local_states')) {
			this.db.prepare('INSERT OR REPLACE INTO resource_local_states (resource_id, fetch_status, fetch_error) VALUES (?, 2, \'\')').run(prepared.id);
		}
		this.addItemChange(4, prepared.id, 1, '', now);
		const blobPath = path.join(this.resourceDir, `${prepared.id}.${prepared.ext}`);
		fs.mkdirSync(this.resourceDir, { recursive: true });
		fs.writeFileSync(blobPath, prepared.bytes);
	}

	linkNoteResource(noteId, resourceId, now) {
		const existing = this.db.prepare('SELECT id FROM note_resources WHERE note_id = ? AND resource_id = ?').get(noteId, resourceId);
		if (existing) {
			this.db.prepare('UPDATE note_resources SET is_associated = 1, last_seen_time = ? WHERE id = ?').run(now, existing.id);
			return;
		}
		const cols = this.columns('note_resources');
		if (cols.includes('is_associated') && cols.includes('last_seen_time')) {
			this.db.prepare('INSERT INTO note_resources (note_id, resource_id, is_associated, last_seen_time) VALUES (?, ?, 1, ?)').run(noteId, resourceId, now);
		} else {
			this.db.prepare('INSERT INTO note_resources (note_id, resource_id) VALUES (?, ?)').run(noteId, resourceId);
		}
	}

	async create(request) {
		const now = nowMs();
		const attachments = Array.isArray(request.attachments) ? request.attachments : [];
		const warnings = [];
		const prepared = [];
		for (const spec of attachments) {
			try {
				prepared.push(await this.prepareAttachment(spec));
			} catch (error) {
				warnings.push(`附件处理失败：${error.message}`);
			}
		}
		const parentInput = strOr(request.parentId, '').trim();
		const folderRef = parentInput || strOr(request.folder, '').trim();
		const folder = this.resolveFolder(folderRef, request.createFolder !== false, now);
		let body = normalizeNewlines(strOr(request.body, '')).trim();
		let title = strOr(request.title, '').trim();
		if (!title && body) {
			const firstLine = body.split('\n').map(line => line.trim()).find(line => line.length > 0) || '';
			title = firstLine.replace(/^#{1,6}\s*/, '').slice(0, 80);
		}
		if (!title) {
			const date = new Date(now);
			const pad = n => (n < 10 ? `0${n}` : `${n}`);
			const stamp = `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())} ${pad(date.getHours())}:${pad(date.getMinutes())}`;
			title = prepared.length > 0 ? `图片记录 ${stamp}` : `小艺记录 ${stamp}`;
		}
		const tags = splitNames(Array.isArray(request.tags) ? request.tags.join(',') : request.tags);
		const noteId = newHexId();
		for (const item of prepared) {
			const name = item.title || item.filename;
			const link = item.inline && isImageMime(item.mediaType) ? `![${name}](:/${item.id})` : `[${name}](:/${item.id})`;
			body = body.length > 0 ? `${body}\n\n${link}` : link;
		}
		const noteRow = {
			id: noteId, parent_id: folder.id, title, body,
			created_time: now, updated_time: now, user_created_time: now, user_updated_time: now,
			is_todo: 0, todo_completed: 0, todo_due: 0, is_conflict: 0, latitude: 0, longitude: 0, altitude: 0,
			author: '', source_url: '', source: 'joplin', source_application: 'net.cozic.joplin-mobile',
			application_data: '', order: now, markup_language: 1, is_shared: 0, share_id: '',
			conflict_original_id: '', master_key_id: '', user_data: '', deleted_time: 0, is_locked: 0,
		};
		this.transaction(() => {
			this.db.prepare(`INSERT INTO notes (id, parent_id, title, body, created_time, updated_time, is_conflict, latitude, longitude,
				altitude, author, source_url, is_todo, todo_due, todo_completed, source, source_application, application_data,
				"order", user_created_time, user_updated_time, encryption_cipher_text, encryption_applied, markup_language,
				is_shared, share_id, conflict_original_id, master_key_id, user_data, deleted_time, is_locked)
				VALUES (?, ?, ?, ?, ?, ?, 0, 0, 0, 0, '', '', 0, 0, 0, 'joplin', 'net.cozic.joplin-mobile', '', ?, ?, ?, '', 0, 1, 0, '', '', '', '', 0, 0)`)
				.run(noteId, folder.id, title, body, now, now, now, now, now);
			for (const tagName of tags) {
				const tag = this.resolveOrCreateTag(tagName, now);
				this.addTagToNote(noteId, tag.id, now);
			}
			for (const item of prepared) {
				this.insertResource(item, now);
				this.linkNoteResource(noteId, item.id, now);
			}
			this.writeNormalized(noteRow);
			this.addItemChange(1, noteId, 1, '', now);
		});
		const note = this.buildNoteData(this.loadNoteRow(noteId));
		const data = { note, updatedTime: note.updatedTime, message: `已创建笔记《${title}》，笔记本：${folder.title}。` };
		if (warnings.length > 0) data.warnings = warnings;
		return data;
	}

	applyOperation(state, op, now) {
		const type = String(op.type || '').toLowerCase();
		switch (type) {
		case 'append': {
			const text = normalizeNewlines(strOr(op.text, '')).trim();
			if (!text) throw new CliError('INVALID_REQUEST', 'append 操作需要提供非空 text');
			state.body = state.body.trim().length > 0 ? `${state.body.replace(/\s+$/, '')}\n\n${text}` : text;
			state.changed = true;
			state.summary.push('追加内容');
			break;
		}
		case 'prepend': {
			const text = normalizeNewlines(strOr(op.text, '')).trim();
			if (!text) throw new CliError('INVALID_REQUEST', 'prepend 操作需要提供非空 text');
			state.body = state.body.trim().length > 0 ? `${text}\n\n${state.body}` : text;
			state.changed = true;
			state.summary.push('在开头添加内容');
			break;
		}
		case 'replace': {
			const oldText = strOr(op.oldText, '');
			const newText = strOr(op.newText, '');
			if (!oldText) throw new CliError('INVALID_REQUEST', 'replace 操作需要提供 oldText');
			if (!state.body.includes(oldText)) throw new CliError('TEXT_NOT_FOUND', `笔记正文中未找到要替换的文字：“${oldText}”`);
			state.body = op.all ? state.body.split(oldText).join(newText) : state.body.replace(oldText, newText);
			state.changed = true;
			state.summary.push('替换文字');
			break;
		}
		case 'replaceparagraph': {
			const newText = normalizeNewlines(strOr(op.text, strOr(op.newText, ''))).trim();
			const paragraphs = state.body.split(/\n{2,}/);
			let index = -1;
			if (typeof op.index === 'number' && op.index >= 1) {
				index = op.index - 1;
				if (index >= paragraphs.length) throw new CliError('NOT_FOUND', `笔记没有第 ${op.index} 段`);
			} else if (op.match) {
				index = paragraphs.findIndex(p => p.includes(op.match));
				if (index < 0) throw new CliError('TEXT_NOT_FOUND', `未找到包含“${op.match}”的段落`);
			} else {
				throw new CliError('INVALID_REQUEST', 'replaceParagraph 需要提供 index 或 match');
			}
			paragraphs[index] = newText;
			state.body = paragraphs.join('\n\n');
			state.changed = true;
			state.summary.push(`替换第 ${index + 1} 段`);
			break;
		}
		case 'settitle': {
			const title = strOr(op.title, strOr(op.text, '')).trim();
			if (!title) throw new CliError('INVALID_REQUEST', 'setTitle 操作需要提供非空 title');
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
			for (const name of splitNames(Array.isArray(op.tags) ? op.tags.join(',') : op.tags)) {
				if (!state.addTagNames.includes(name)) state.addTagNames.push(name);
				state.removeTagNames = state.removeTagNames.filter(n => n !== name);
			}
			state.changed = true;
			break;
		}
		case 'removetags': {
			for (const name of splitNames(Array.isArray(op.tags) ? op.tags.join(',') : op.tags)) {
				if (!state.removeTagNames.includes(name)) state.removeTagNames.push(name);
				state.addTagNames = state.addTagNames.filter(n => n !== name);
			}
			state.changed = true;
			break;
		}
		case 'moveto': {
			const ref = strOr(op.folder, strOr(op.parentId, '')).trim();
			if (!ref) throw new CliError('INVALID_REQUEST', 'moveTo 操作需要提供 folder');
			const folder = this.resolveFolder(ref, op.createFolder !== false, now);
			if (folder.id !== state.parentId) {
				state.parentId = folder.id;
				state.changed = true;
				state.summary.push(`移动到笔记本《${folder.title}》`);
			}
			break;
		}
		default:
			throw new CliError('INVALID_REQUEST', `不支持的操作类型：${op.type}`);
		}
	}

	update(request) {
		const now = nowMs();
		const row = this.resolveNoteRow(request);
		const current = this.effectiveUpdatedTime(row);
		const expected = numberOr(request.expectedUpdatedTime, 0);
		if (expected > 0 && Math.floor(expected) !== current) {
			throw new CliError('CONFLICT', `笔记在加载后已被修改（当前版本 ${formatDateTime(current)}），请重新加载后再编辑。`, { currentUpdatedTime: current });
		}
		const ops = Array.isArray(request.operations) ? [...request.operations] : [];
		if (request.addTags) ops.push({ type: 'addTags', tags: request.addTags });
		if (request.removeTags) ops.push({ type: 'removeTags', tags: request.removeTags });
		if (strOr(request.parentId, '').trim()) ops.push({ type: 'moveTo', folder: request.parentId, createFolder: false });
		else if (strOr(request.folder, '').trim()) ops.push({ type: 'moveTo', folder: request.folder, createFolder: request.createFolder !== false });
		if (typeof request.title === 'string') ops.push({ type: 'setTitle', title: request.title });
		if (typeof request.body === 'string') ops.push({ type: 'setBody', text: request.body });
		if (ops.length === 0) throw new CliError('INVALID_REQUEST', '没有提供要执行的编辑操作');

		const state = {
			title: row.title, body: row.body, parentId: row.parent_id,
			addTagNames: [], removeTagNames: [], changed: false, summary: [],
		};
		for (const op of ops) this.applyOperation(state, op, now);
		if (!state.changed) {
			const note = this.buildNoteData(this.loadNoteRow(row.id));
			return { note, updatedTime: note.updatedTime, message: '笔记内容没有变化。' };
		}
		const newUpdated = Math.max(now, current + 1);
		this.transaction(() => {
			this.db.prepare(`UPDATE notes SET title = ?, body = ?, parent_id = ?, updated_time = ?, user_updated_time = ?
				WHERE id = ?`).run(state.title, state.body, state.parentId, newUpdated, newUpdated, row.id);
			const updatedRow = this.loadNoteRow(row.id);
			this.writeNormalized(updatedRow);
			this.addItemChange(1, row.id, 2, JSON.stringify(row), now);
			for (const name of state.addTagNames) {
				const tag = this.resolveOrCreateTag(name, now);
				this.addTagToNote(row.id, tag.id, now);
			}
			for (const name of state.removeTagNames) {
				const tag = this.db.prepare('SELECT * FROM tags WHERE title = ? COLLATE NOCASE').get(name);
				if (tag) this.removeTagFromNote(row.id, tag.id, now);
			}
		});
		const note = this.buildNoteData(this.loadNoteRow(row.id));
		const message = `已更新笔记《${note.title}》：${state.summary.join('、')}。`;
		return { note, updatedTime: note.updatedTime, message };
	}

	async attach(request) {
		const now = nowMs();
		const row = this.resolveNoteRow(request);
		const current = this.effectiveUpdatedTime(row);
		const expected = numberOr(request.expectedUpdatedTime, 0);
		if (expected > 0 && Math.floor(expected) !== current) {
			throw new CliError('CONFLICT', `笔记在加载后已被修改（当前版本 ${formatDateTime(current)}），请重新加载后再添加附件。`, { currentUpdatedTime: current });
		}
		const prepared = await this.prepareAttachment({
			url: request.url,
			localPath: request.localPath,
			dataBase64: request.dataBase64,
			filename: request.filename,
			mediaType: request.mediaType,
			inline: request.inline,
			title: request.noteId ? request.title : undefined,
		});
		const newUpdated = Math.max(now, current + 1);
		const name = prepared.title || prepared.filename;
		const link = request.inline && isImageMime(prepared.mediaType) ? `![${name}](:/${prepared.id})` : `[${name}](:/${prepared.id})`;
		const body = row.body.trim().length > 0 ? `${row.body.replace(/\s+$/, '')}\n\n${link}` : link;
		this.transaction(() => {
			this.insertResource(prepared, now);
			this.linkNoteResource(row.id, prepared.id, now);
			this.db.prepare('UPDATE notes SET body = ?, updated_time = ?, user_updated_time = ? WHERE id = ?').run(body, newUpdated, newUpdated, row.id);
			this.writeNormalized(this.loadNoteRow(row.id));
			this.addItemChange(1, row.id, 2, JSON.stringify(row), now);
		});
		const note = this.buildNoteData(this.loadNoteRow(row.id));
		const resource = this.toResourceInfo(this.db.prepare('SELECT * FROM resources WHERE id = ?').get(prepared.id));
		return { note, resource, resources: [resource], updatedTime: note.updatedTime, message: `已为《${note.title}》添加附件 ${resource.filename}。` };
	}
}

// ------------------------------------------------------------------ arg parsing

const BOOLEAN_FLAGS = new Set(['pretty', 'help', 'no-create-folder', 'attach-no-inline', 'attach-inline', 'inline']);

const parseArgs = argv => {
	const flags = [];
	const positionals = [];
	for (let i = 0; i < argv.length; i++) {
		const arg = argv[i];
		if (arg === '--') {
			positionals.push(...argv.slice(i + 1));
			break;
		}
		if (arg.startsWith('--')) {
			const eq = arg.indexOf('=');
			if (eq > 0) {
				flags.push([arg.slice(2, eq), arg.slice(eq + 1)]);
			} else {
				const name = arg.slice(2);
				if (name === 'replace') {
					// --replace OLD NEW takes two values; the parser below keeps them together.
					const oldText = argv[i + 1] ?? '';
					const newText = argv[i + 2] ?? '';
					flags.push([name, [oldText, newText]]);
					i += 2;
				} else if (BOOLEAN_FLAGS.has(name)) {
					flags.push([name, true]);
				} else {
					const next = argv[i + 1];
					if (next !== undefined && !next.startsWith('--')) {
						flags.push([name, next]);
						i++;
					} else {
						flags.push([name, true]);
					}
				}
			}
		} else {
			positionals.push(arg);
		}
	}
	return { flags, positionals };
};

const flagValues = (flags, name) => flags.filter(([key]) => key === name).map(([, value]) => value);
const flagValue = (flags, name, fallback = undefined) => {
	const values = flagValues(flags, name);
	return values.length > 0 ? values[values.length - 1] : fallback;
};
const hasFlag = (flags, name) => flags.some(([key]) => key === name);

const main = async () => {
	const { flags, positionals } = parseArgs(process.argv.slice(2));
	const dbPath = flagValue(flags, 'db', process.env.JOPLIN_DB);
	const pretty = hasFlag(flags, 'pretty');
	const output = envelope => {
		process.stdout.write(`${JSON.stringify(envelope, null, pretty ? 2 : 0)}\n`);
	};
	if (!dbPath) {
		output({ ok: false, error: { code: 'INVALID_REQUEST', message: '请通过 --db 或 JOPLIN_DB 指定 Joplin 数据库路径' } });
		return 1;
	}
	const command = positionals[0] || 'help';
	if (command === 'help' || hasFlag(flags, 'help')) {
		process.stdout.write(HELP);
		return 0;
	}
	if (command === 'ping') {
		output({ ok: true, data: { message: 'pong', database: dbPath } });
		return 0;
	}
	if (!fs.existsSync(dbPath)) {
		output({ ok: false, error: { code: 'DB_NOT_READY', message: `数据库文件不存在：${dbPath}` } });
		return 1;
	}
	const resourceDir = flagValue(flags, 'resource-dir', path.join(path.dirname(dbPath), 'resources'));
	const cli = new JoplinCli(dbPath, resourceDir);
	try {
		const rest = positionals.slice(1);
		const by = flagValue(flags, 'by');
		const refRequest = ref => {
			if (by === 'title') return { title: ref };
			if (by === 'query') return { query: ref };
			if (/^[0-9a-f]{32}$/i.test(ref)) return { noteId: ref.toLowerCase() };
			return cli.findNotesByTitle(ref).length > 0 ? { title: ref } : { query: ref };
		};
		const tagsFlag = name => flagValues(flags, name).flatMap(v => splitNames(v));
		let data;
		if (command === 'search') {
			const query = rest.join(' ');
			data = cli.search({ query, limit: flagValue(flags, 'limit'), offset: flagValue(flags, 'offset') });
		} else if (command === 'get' || command === 'load') {
			if (!rest[0]) throw new CliError('INVALID_REQUEST', 'get 需要提供笔记 ID、标题或关键词');
			data = cli.get(refRequest(rest.join(' ')));
		} else if (command === 'folders') {
			data = cli.folders();
		} else if (command === 'tags') {
			data = cli.tags();
		} else if (command === 'create') {
			let body = flagValue(flags, 'body', '');
			const bodyFile = flagValue(flags, 'body-file');
			if (bodyFile) body = fs.readFileSync(bodyFile, 'utf8');
			const attachments = [];
			for (const attach of flagValues(flags, 'attach')) {
				const spec = /^https?:\/\//i.test(attach) ? { url: attach } : { localPath: attach };
				if (hasFlag(flags, 'attach-no-inline')) spec.inline = false;
				attachments.push(spec);
			}
			data = await cli.create({
				title: flagValue(flags, 'title', ''),
				body,
				folder: flagValue(flags, 'folder', ''),
				createFolder: !hasFlag(flags, 'no-create-folder'),
				tags: tagsFlag('tags'),
				attachments,
			});
		} else if (command === 'update' || command === 'edit') {
			if (!rest[0]) throw new CliError('INVALID_REQUEST', 'update 需要提供笔记 ID、标题或关键词');
			const operations = [];
			for (const value of flagValues(flags, 'append')) operations.push({ type: 'append', text: value });
			for (const value of flagValues(flags, 'prepend')) operations.push({ type: 'prepend', text: value });
			for (const [, pair] of flags.filter(([key]) => key === 'replace')) {
				operations.push({ type: 'replace', oldText: pair[0], newText: pair[1] });
			}
			const paragraphIndex = flagValue(flags, 'paragraph');
			const paragraphMatch = flagValue(flags, 'paragraph-match');
			if (paragraphIndex !== undefined) operations.push({ type: 'replaceParagraph', index: Number(paragraphIndex), text: flagValue(flags, 'text', '') });
			if (paragraphMatch !== undefined) operations.push({ type: 'replaceParagraph', match: paragraphMatch, text: flagValue(flags, 'text', '') });
			const setTitle = flagValue(flags, 'set-title');
			if (setTitle !== undefined) operations.push({ type: 'setTitle', title: setTitle });
			const setBody = flagValue(flags, 'set-body');
			if (setBody !== undefined) operations.push({ type: 'setBody', text: setBody });
			const addTags = tagsFlag('add-tags');
			if (addTags.length > 0) operations.push({ type: 'addTags', tags: addTags });
			const removeTags = tagsFlag('remove-tags');
			if (removeTags.length > 0) operations.push({ type: 'removeTags', tags: removeTags });
			const moveTo = flagValue(flags, 'move-to');
			if (moveTo !== undefined) operations.push({ type: 'moveTo', folder: moveTo, createFolder: !hasFlag(flags, 'no-create-folder') });
			const opsJson = flagValue(flags, 'ops');
			if (opsJson) operations.push(...JSON.parse(opsJson));
			data = cli.update({
				...refRequest(rest[0]),
				expectedUpdatedTime: flagValue(flags, 'expected-time'),
				operations,
			});
		} else if (command === 'attach') {
			if (!rest[0] || !rest[1]) throw new CliError('INVALID_REQUEST', 'attach 需要提供笔记引用和本地文件路径或 URL');
			const target = rest[1];
			const spec = /^https?:\/\//i.test(target) ? { url: target } : { localPath: target };
			spec.filename = flagValue(flags, 'filename');
			spec.mediaType = flagValue(flags, 'media-type');
			spec.inline = hasFlag(flags, 'inline');
			data = await cli.attach({
				...refRequest(rest[0]),
				...spec,
				expectedUpdatedTime: flagValue(flags, 'expected-time'),
			});
		} else if (command === 'exec') {
			if (!rest[0]) throw new CliError('INVALID_REQUEST', 'exec 需要提供 JSON 请求');
			const request = JSON.parse(rest.join(' '));
			data = await executeRequest(cli, request);
		} else {
			throw new CliError('INVALID_REQUEST', `未知命令：${command}（使用 help 查看用法）`);
		}
		output({ ok: true, data });
		return 0;
	} catch (error) {
		if (error instanceof CliError) {
			output({ ok: false, error: { code: error.code, message: error.message, ...error.extra } });
		} else if (error instanceof SyntaxError) {
			output({ ok: false, error: { code: 'INVALID_REQUEST', message: `请求不是合法的 JSON：${error.message}` } });
		} else {
			output({ ok: false, error: { code: 'INTERNAL', message: error && error.message ? error.message : String(error) } });
		}
		return 1;
	} finally {
		cli.close();
	}
};

const executeRequest = async (cli, request) => {
	const command = String(request.command || '').toLowerCase();
	switch (command) {
	case 'search': return cli.search(request);
	case 'get':
	case 'load': return cli.get(request);
	case 'create': return await cli.create(request);
	case 'update':
	case 'edit': return cli.update(request);
	case 'attach': return await cli.attach(request);
	case 'folders': return cli.folders();
	case 'tags': return cli.tags();
	case 'ping': return { message: 'pong' };
	case 'help': return { message: HELP };
	default: throw new CliError('INVALID_REQUEST', `未知命令：${request.command}`);
	}
};

main().then(code => {
	process.exitCode = code;
});
