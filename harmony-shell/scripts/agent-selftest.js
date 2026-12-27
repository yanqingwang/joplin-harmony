// Temporary on-device self-test for the JoplinAgent TurboModule (command layer
// + A2A handler) and the RSA/WebCrypto shims. Loaded from joplin-entry.js only
// while testing; removed before shipping.

const { TurboModuleRegistry } = require('react-native');

const TAG = 'SELFTEST';
let passed = 0;
let failed = 0;
const log = (...args) => console.log(TAG, ...args);
const check = (name, condition, detail) => {
	if (condition) {
		passed++;
		log('PASS', name);
	} else {
		failed++;
		log('FAIL', name, detail === undefined ? '' : JSON.stringify(detail));
	}
};

const PNG_1X1 = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

const cmd = async (agent, request) => {
	const response = JSON.parse(await agent.runCommand(JSON.stringify(request)));
	return response;
};

const rpcCall = async (agent, payload) => {
	const raw = await agent.runRpc(JSON.stringify(payload));
	const frames = JSON.parse(raw);
	return frames.map(frame => (typeof frame === 'string' ? JSON.parse(frame) : frame));
};

const userMessage = (contextId, taskId, text, messageId) => {
	const message = {
		messageId: messageId || `msg-${Date.now()}`,
		role: 'ROLE_USER',
		parts: [{ text, mediaType: 'text/plain' }],
	};
	if (contextId) message.contextId = contextId;
	if (taskId) message.taskId = taskId;
	return {
		jsonrpc: '2.0',
		id: `req-${Date.now()}-${Math.random()}`,
		method: 'MessageStream',
		params: {
			message,
			metadata: { traceId: `trace-${Date.now()}`, agentId: 'joplin-notes-agent' },
		},
	};
};

const partsText = parts => (parts || []).map(p => p.text || '').join('');

const artifactText = frame => {
	const task = frame?.result?.task;
	if (task?.artifacts) return task.artifacts.map(a => partsText(a.parts)).join('');
	const update = frame?.result?.artifactUpdate;
	if (update?.artifact) return partsText(update.artifact.parts);
	return '';
};

const allText = frames => frames.map(artifactText).join('\n');

const isCompleted = frames => frames.some(f => f.result?.task?.status?.state === 'TASK_STATE_COMPLETED' || f.result?.statusUpdate?.status?.state === 'TASK_STATE_COMPLETED');

const testCommands = async agent => {
	let r = await cmd(agent, { command: 'ping' });
	check('cmd ping ok', r.ok === true, r);

	r = await cmd(agent, { command: 'folders' });
	check('cmd folders lists Welcome!', r.ok === true && r.data.folders.some(f => f.title === 'Welcome!'), r.ok ? r.data.folders.map(f => f.title) : r);

	r = await cmd(agent, { command: 'tags' });
	check('cmd tags ok', r.ok === true, r);

	r = await cmd(agent, { command: 'search', query: 'Joplin', limit: 5 });
	check('cmd search finds notes', r.ok === true && r.data.notes.length > 0, r.ok ? r.data.total : r);

	const body = '今天和小艺沟通了 Joplin 鸿蒙 CLI 接入。\n\n第一段内容\n\n第二段内容';
	r = await cmd(agent, {
		command: 'create',
		title: 'Agent自测笔记',
		body,
		folder: 'Agent测试',
		tags: ['自测', '小艺'],
		attachments: [{ filename: 'selftest.png', mediaType: 'image/png', dataBase64: PNG_1X1, inline: true }],
	});
	check('cmd create ok', r.ok === true, r);
	if (!r.ok) return null;
	const note = r.data.note;
	check('create has id/title/folder', !!note.id && note.title === 'Agent自测笔记' && note.folderTitle === 'Agent测试', note);
	check('create has tags', note.tags.some(t => t.title === '自测') && note.tags.some(t => t.title === '小艺'), note.tags);
	check('create has image resource', note.resources.length === 1 && note.resources[0].mime === 'image/png', note.resources);
	check('create resource exists on disk', note.resources.length === 1 && note.resources[0].exists === true, note.resources);
	check('create body contains resource link', note.body.includes(`:/${note.resources[0].id}`), note.body);
	const noteId = note.id;

	r = await cmd(agent, { command: 'get', noteId });
	check('cmd get by id', r.ok === true && r.data.note.title === 'Agent自测笔记', r.ok ? r.data.note.title : r);
	const loaded = r.ok ? r.data.note : null;

	r = await cmd(agent, { command: 'search', query: '鸿蒙 CLI', limit: 5 });
	check('cmd search body terms', r.ok === true && r.data.notes.some(n => n.id === noteId), r.ok ? r.data.notes.map(n => n.title) : r);

	r = await cmd(agent, { command: 'search', query: '小艺', limit: 10 });
	check('cmd search by tag', r.ok === true && r.data.notes.some(n => n.id === noteId), r.ok ? r.data.notes.map(n => n.title) : r);

	r = await cmd(agent, {
		command: 'update',
		noteId,
		expectedUpdatedTime: loaded.updatedTime,
		operations: [
			{ type: 'append', text: '追加的未来计划' },
			{ type: 'replace', oldText: '第一段内容', newText: '第一段已替换' },
			{ type: 'replaceParagraph', match: '第二段', text: '第二段已重写' },
			{ type: 'setTitle', title: 'Agent自测笔记（已更新）' },
			{ type: 'addTags', tags: ['更新'] },
			{ type: 'removeTags', tags: ['小艺'] },
			{ type: 'moveTo', folder: 'Agent测试二' },
		],
	});
	check('cmd update ok', r.ok === true, r);
	if (r.ok) {
		const updated = r.data.note;
		check('update fields', updated.title === 'Agent自测笔记（已更新）' && updated.folderTitle === 'Agent测试二'
			&& updated.body.includes('第一段已替换') && updated.body.includes('第二段已重写')
			&& updated.body.includes('追加的未来计划') && updated.tags.some(t => t.title === '更新')
			&& !updated.tags.some(t => t.title === '小艺'), updated);
		check('update bumps time', updated.updatedTime > loaded.updatedTime, [loaded.updatedTime, updated.updatedTime]);

		const stale = await cmd(agent, {
			command: 'update',
			noteId,
			expectedUpdatedTime: loaded.updatedTime,
			operations: [{ type: 'append', text: '不应写入' }],
		});
		check('update detects conflict', stale.ok === false && stale.error.code === 'CONFLICT'
			&& stale.error.currentUpdatedTime === updated.updatedTime, stale);

		const replaced = await cmd(agent, {
			command: 'update',
			noteId,
			expectedUpdatedTime: updated.updatedTime,
			operations: [{ type: 'replace', oldText: '不存在的文字', newText: 'x' }],
		});
		check('update replace missing text errors', replaced.ok === false && replaced.error.code === 'TEXT_NOT_FOUND', replaced);

		r = await cmd(agent, {
			command: 'attach',
			noteId,
			filename: 'notes.txt',
			mediaType: 'text/plain',
			dataBase64: Buffer.from('附件文本', 'utf8').toString('base64'),
		});
		check('cmd attach base64', r.ok === true && r.data.note.resources.some(res => res.title === 'notes' && res.mime === 'text/plain' && res.exists), r.ok ? r.data.note.resources : r);
		if (r.ok) note.updatedTime = r.data.updatedTime;

		r = await cmd(agent, { command: 'folders' });
		check('folders include created Agent测试/Agent测试二', r.ok === true
			&& r.data.folders.some(f => f.title === 'Agent测试') && r.data.folders.some(f => f.title === 'Agent测试二'), r.ok ? r.data.folders.map(f => f.title) : r);
	}
	return noteId;
};

const testRpc = async agent => {
	let frames = await rpcCall(agent, userMessage(null, null, '帮助'));
	check('rpc help completed', isCompleted(frames) && artifactText(frames[0]).includes('Joplin'), frames);
	const ctxId = frames[0]?.result?.task?.contextId || frames[0]?.result?.contextId;

	frames = await rpcCall(agent, userMessage(ctxId, null, '搜索 鸿蒙'));
	const searchText = allText(frames);
	check('rpc search completed with results', isCompleted(frames) && searchText.includes('Agent自测'), searchText);

	frames = await rpcCall(agent, userMessage(ctxId, null, '把刚才聊的内容记到 Joplin'));
	const pending = frames.find(f => f.result?.statusUpdate?.status?.state === 'TASK_STATE_INPUT_REQUIRED');
	check('rpc create without content asks input', !!pending, frames);
	if (pending) {
		const followUp = await rpcCall(agent, userMessage(ctxId, pending.result.statusUpdate.taskId, '标题：小艺对话测试\n今天确认了下周上线计划'));
		check('rpc follow-up creates note with parsed title', isCompleted(followUp) && allText(followUp).includes('《小艺对话测试》'), followUp);
	}

	frames = await rpcCall(agent, userMessage(ctxId, null, '打开第 1 条'));
	check('rpc load ordinal from last search', isCompleted(frames) && allText(frames).includes('笔记 ID'), allText(frames));

	frames = await rpcCall(agent, userMessage(ctxId, null, '追加：小艺补充的内容'));
	check('rpc edit append to loaded note', isCompleted(frames) && allText(frames).includes('已更新笔记'), allText(frames));

	frames = await rpcCall(agent, userMessage(ctxId, null, '把第一段已替换替换为第一段全新内容'));
	check('rpc edit replace', isCompleted(frames) && allText(frames).includes('替换文字'), allText(frames));

	frames = await rpcCall(agent, userMessage(ctxId, null, '把标题改为小艺编辑后的标题'));
	check('rpc edit title', isCompleted(frames) && allText(frames).includes('小艺编辑后的标题'), allText(frames));

	const jsonInner = userMessage(ctxId, null, JSON.stringify({ command: 'search', query: '小艺编辑后的标题', limit: 3 }));
	const jsonReq = {
		jsonrpc: '2.0',
		id: 'json-1',
		method: 'MessageStream',
		params: { message: jsonInner.params.message, metadata: { traceId: 'trace-json', agentId: 'joplin-notes-agent' } },
	};
	frames = await rpcCall(agent, jsonReq);
	check('rpc explicit JSON command', isCompleted(frames) && allText(frames).includes('小艺编辑后的标题'), allText(frames));

	const unknown = await rpcCall(agent, { jsonrpc: '2.0', id: 'u1', method: 'TasksCancel', params: { id: 'task-does-not-exist' } });
	check('rpc cancel unknown returns -32001', unknown[0]?.error?.code === -32001, unknown);

	const badJson = JSON.parse(await agent.runRpc('{not json'));
	check('rpc parse error -32700', JSON.parse(badJson[0]).error?.code === -32700, badJson[0]);
};

const testCrypto = async () => {
	const cryptoMod = TurboModuleRegistry.get('JoplinCrypto');
	const digest = cryptoMod.digest('SHA256', Buffer.from('abc').toString('base64'));
	check('crypto digest sha256', Buffer.from(digest, 'base64').toString('hex') === 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad', digest);

	const QuickCrypto = require('react-native-quick-crypto').default;
	const subtle = QuickCrypto.subtle;
	check('quick-crypto exposes subtle', !!subtle && typeof subtle.generateKey === 'function');
	try {
		const keyPair = await subtle.generateKey({ name: 'RSA-OAEP', modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: 'SHA-256' }, true, ['encrypt', 'decrypt']);
		const publicJwk = JSON.parse(JSON.stringify(await subtle.exportKey('jwk', keyPair.publicKey)));
		const privateJwk = JSON.parse(JSON.stringify(await subtle.exportKey('jwk', keyPair.privateKey)));
		check('subtle generateKey exports jwk with CRT fields', publicJwk.kty === 'RSA' && !!publicJwk.n && !!privateJwk.d && !!privateJwk.p && !!privateJwk.qi, Object.keys(privateJwk));
		const imported = await subtle.importKey('jwk', privateJwk, { name: 'RSA-OAEP', hash: 'SHA-256' }, true, ['decrypt']);
		const cipher = await subtle.encrypt({ name: 'RSA-OAEP' }, keyPair.publicKey, Buffer.from('ABCDEF'));
		const plain = await subtle.decrypt({ name: 'RSA-OAEP' }, imported, new Uint8Array(cipher));
		check('subtle oaep roundtrip', Buffer.from(plain).toString('utf8') === 'ABCDEF', Buffer.from(plain).toString('utf8'));
	} catch (error) {
		check('subtle oaep roundtrip', false, `${error.name}: ${error.message}`);
	}

	const rsaNative = require('react-native-rsa-native').RSA;
	try {
		const keys = await rsaNative.generateKeys(2048);
		check('rsa-native PEM keys', String(keys.public).includes('BEGIN PUBLIC KEY') && String(keys.private).includes('BEGIN PRIVATE KEY'), keys);
		const cipher = await rsaNative.encrypt('legacy hello', keys.public);
		const plain = await rsaNative.decrypt(cipher, keys.private);
		check('rsa-native pkcs1 roundtrip', plain === 'legacy hello', plain);
	} catch (error) {
		check('rsa-native pkcs1 roundtrip', false, `${error.name}: ${error.message}`);
	}

	try {
		const ppk = require('@joplin/lib/services/e2ee/ppk/ppk');
		const EncryptionService = require('@joplin/lib/services/e2ee/EncryptionService').default;
		const service = EncryptionService.instance();
		for (const algorithm of ['rsa-v2', 'rsa-v1']) {
			const generated = await ppk.generateKeyPairWithAlgorithm(algorithm, service, 'master-pw');
			check(`ppk ${algorithm} generated`, !!generated.publicKey && !!generated.privateKey.ciphertext, Object.keys(generated));
			const validPassword = await ppk.ppkPasswordIsValid(service, generated, 'master-pw');
			const validPair = await ppk.isPublicPrivateKeyPairValid(service, generated, 'master-pw');
			const wrongPassword = await ppk.ppkPasswordIsValid(service, generated, 'wrong-pw');
			check(`ppk ${algorithm} password and pair valid`, validPassword === true && validPair === true && wrongPassword === false, { validPassword, validPair, wrongPassword });
		}
	} catch (error) {
		check('ppk rsa-v2/rsa-v1 valid', false, `${error.name}: ${error.stack || error.message}`);
	}
};

const run = async () => {
	const agent = TurboModuleRegistry.get('JoplinAgent');
	check('JoplinAgent TurboModule registered', !!agent);
	if (!agent) {
		log('SUMMARY', `passed=${passed} failed=${failed}`);
		return;
	}
	await testCrypto();
	const noteId = await testCommands(agent);
	log('SELFTEST_NOTE_ID', noteId || 'none');
	await testRpc(agent);
	log('SUMMARY', `passed=${passed} failed=${failed}`);
};

setTimeout(() => {
	run().then(() => {
		log('DONE');
	}).catch(error => {
		log('CRASH', error && (error.stack || error.message) || String(error));
		log('SUMMARY', `passed=${passed} failed=${failed + 1}`);
	});
}, 12000);
