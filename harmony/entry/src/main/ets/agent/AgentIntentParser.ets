/**
 * Rule-based parsing of Xiaoyi user utterances into command-layer intents.
 *
 * Xiaoyi passes the user's natural-language request as a text part, so the
 * on-device agent maps Chinese/English phrasing to search, load, create and
 * structured edit operations. Messages starting with "{" (command JSON) or
 * "/" (slash commands) are handled by AgentRpcHandler before this parser.
 */

import { splitTagNames, UpdateOperation } from './AgentModels';

export interface ParsedIntent {
  kind: string;
  query?: string;
  noteRef?: string;
  candidateIndex?: number;
  title?: string;
  body?: string;
  folder?: string;
  tags?: string[];
  operations?: UpdateOperation[];
  clarification?: string;
}

interface CreateParts {
  title: string;
  folder: string;
  tags: string[];
  content: string;
  residue: string;
}

function stripPoliteness(input: string): string {
  let value = input.trim();
  const regex = /^(?:请|请你|帮我|帮忙|麻烦你|麻烦|小艺|我想|我要|我想要|给我|能不能|可以|你能|你可以|那你|那请|好的|好)\s*/;
  for (let i = 0; i < 4; i++) {
    const next = value.replace(regex, '');
    if (next === value) {
      break;
    }
    value = next;
  }
  return value;
}

function extractFirstQuoted(text: string): string {
  const match = /《([^》]+)》|「([^」]+)」|“([^”]+)”|"([^"]+)"/.exec(text);
  if (!match) {
    return '';
  }
  return (match[1] || match[2] || match[3] || match[4] || '').trim();
}

function stripQuotes(text: string): string {
  let value = text.trim();
  value = value.replace(/^[《「“"']+/, '');
  value = value.replace(/[》」”"']+$/, '');
  return value.trim();
}

function isGenericRef(value: string): boolean {
  const v = value.replace(/\s+/g, '');
  if (v.length === 0) {
    return true;
  }
  const exact: string[] = [
    '刚才', '刚刚', '刚才的', '上面', '上面的', '这篇', '这条', '这条笔记', '那篇', '那条',
    '当前', '当前笔记', '它', '该笔记', '这个', '这个笔记', '刚才打开', '刚才打开的',
    '刚才加载', '刚打开', '刚加载', '打开的', '上面打开的', '上面那条', '上一篇', '上一条',
  ];
  if (exact.includes(v)) {
    return true;
  }
  if (v.indexOf('刚才') >= 0 || v.indexOf('刚刚') >= 0 || v.indexOf('上面') >= 0 || v.indexOf('当前') >= 0) {
    return true;
  }
  return false;
}

function extractTargetRef(prefixInput: string): string {
  const prefix = prefixInput.trim();
  if (prefix.length === 0) {
    return '';
  }
  const quoted = extractFirstQuoted(prefix);
  if (quoted.length > 0) {
    return quoted;
  }
  const hexMatch = /[0-9a-fA-F]{32}/.exec(prefix);
  if (hexMatch) {
    return hexMatch[0].toLowerCase();
  }
  let value = prefix;
  value = value.replace(/^(?:请你|请|帮我|帮忙|麻烦你|麻烦|小艺|我想|我要|给我|把|将|在|给|为|对|针对|关于)+\s*/g, '');
  value = value.replace(/^(?:编辑|修改|更新|加载|打开|查看|追加到|添加到|补充到|记录到)+\s*/g, '');
  value = value.replace(/(?:这|那|该)?(?:篇|条|个)?笔记(?:的)?/g, '');
  value = value.replace(/(?:中|里|里面|内|上|的)$/g, '');
  value = value.replace(/[，,。；;：:\s]+$/g, '');
  value = value.trim();
  if (isGenericRef(value)) {
    return '';
  }
  return value;
}

function chineseNumber(input: string): number {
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

function extractOrdinal(text: string): number {
  const match = /第\s*([0-9一二两三四五六七八九十]+)\s*(?:条|篇|个|则)/.exec(text);
  if (!match) {
    return 0;
  }
  return chineseNumber(match[1]);
}

function hasNoteReference(text: string): boolean {
  return /[《「]|[0-9a-fA-F]{32}|笔记|第\s*[0-9一二两三四五六七八九十]+\s*(?:条|篇|个|则)/.test(text);
}

function isGenericContent(input: string): boolean {
  const v = input.replace(/[，。.!！?？\s]/g, '');
  if (v.length === 0) {
    return true;
  }
  const exact: string[] = [
    '刚才聊的内容', '刚才聊的', '刚才的内容', '刚才的对话', '刚刚聊的内容', '刚刚的内容',
    '刚才我们聊的', '我们刚才聊的', '我们聊的内容', '我们的对话', '咱俩刚才聊的', '咱们刚才聊的',
    '上一段对话', '这段对话', '这段聊天', '这次对话', '这次聊天', '对话内容', '聊天内容',
    '上面的内容', '上面说的', '前面说的', '前面说的内容', '以上内容', '以上对话',
    '这些内容', '这个内容', '这件事', '这条记录', '这条', '那内容', '这段内容',
    '这段话', '这段文字', '上面这段', '下面的内容', '刚才说的事情',
  ];
  if (exact.includes(v)) {
    return true;
  }
  if (v.length <= 14 && /(刚才|刚刚|上面|前面|以上|咱们|我们|咱俩).{0,6}(聊|说|对话|内容|讲)/.test(v)) {
    return true;
  }
  return false;
}

function cleanFolderName(input: string): string {
  let value = input.trim();
  value = value.replace(/^[《「"“]+/, '');
  value = value.replace(/[》」"”]+$/, '');
  for (let i = 0; i < 5; i++) {
    const next = value.replace(/(?:里面|里|中|的|笔记本|笔记)$/g, '').trim();
    if (next === value) {
      break;
    }
    value = next;
  }
  const lower = value.toLowerCase();
  const stop: string[] = [
    '', 'joplin', 'joplin笔记', '笔记', '备忘录', '我的笔记', '笔记本', '里面', '里', '中', '内',
    'joplin里', '笔记里', '备忘录里', '这里', '那里',
  ];
  if (stop.includes(lower)) {
    return '';
  }
  return value;
}

function cleanSearchQuery(input: string): string {
  let value = input.trim();
  value = value.replace(/^[\s:：,，、]+/, '');
  for (let i = 0; i < 3; i++) {
    const next = value.replace(/^(?:一下|一找|看看|我的|我|所有|全部|关于|有关|和|与|跟)\s*/, '');
    if (next === value) {
      break;
    }
    value = next;
  }
  value = value.replace(/^(?:最近的?|上周的?|本周的?|这周的?|上个月的?|这个月的?|今天的?|昨天的?|前天的?)\s*/, '');
  for (let i = 0; i < 3; i++) {
    const next = value.replace(/\s*(?:的)?(?:相关的?|有关的?)?(?:笔记|记录|内容|备忘录|相关信息|资料)\s*$/g, '');
    if (next === value) {
      break;
    }
    value = next;
  }
  value = value.replace(/\s*(?:相关的?|有关的?)\s*$/g, '');
  value = value.replace(/^(?:关于|有关)\s*/, '');
  value = value.replace(/[?？!！。.,，]+$/g, '').trim();
  value = value.replace(/\s+/g, ' ');
  return value;
}

function parseHelpIntent(text: string): ParsedIntent | null {
  if (/^(?:帮助|help|功能|你能做什么|你会做什么|你会什么|怎么用|使用说明|你好|您好|hi|hello)[?？!！。\s]*$/i.test(text)) {
    return { kind: 'help' };
  }
  if (/joplin/i.test(text) && /(能做什么|有什么功能|怎么用|使用说明)/.test(text)) {
    return { kind: 'help' };
  }
  return null;
}

function parseListIntent(text: string): ParsedIntent | null {
  const hasListVerb = /(列出|看看|查看|显示|有哪些|所有|给我看|都有什么|都有哪些)/.test(text);
  if (!hasListVerb) {
    return null;
  }
  if (/笔记本|文件夹/.test(text) && !/(打开|加载|追加|添加|修改|移动|搜索|查找|记录|保存|标签)/.test(text)) {
    return { kind: 'folders' };
  }
  if (/标签/.test(text) && !/(给|为|把|添加|加上|加|删除|移除|去掉|搜索|查找)/.test(text)) {
    return { kind: 'tags' };
  }
  return null;
}

function parseTitleEdit(text: string): ParsedIntent | null {
  const patterns: RegExp[] = [
    /^(.*?)(?:的)?标题\s*(?:改为|改成|换成|设为|设置为|更改为|修改为|改名为|重命名为|变为|[:：])\s*([\s\S]+)$/,
    /^(.*?)(?:重命名为|改名为|更名(?:为|成))\s*([\s\S]+)$/,
  ];
  for (const pattern of patterns) {
    const match = pattern.exec(text);
    if (!match) {
      continue;
    }
    const prefix = match[1].trim();
    const newTitle = stripQuotes(match[2]);
    if (newTitle.length === 0) {
      continue;
    }
    if (prefix.length > 0 && /[:：]/.test(prefix) && !hasNoteReference(prefix)) {
      // "记一条笔记：标题：..." is a create request, not a title edit
      continue;
    }
    if (/(?:记一条|记个|记录到|记录成|记到|记成|保存成|保存为|新建笔记|创建笔记|写一条|写个笔记|添加一条笔记)/.test(prefix)) {
      continue;
    }
    const ref = extractTargetRef(prefix);
    const operation: UpdateOperation = { type: 'setTitle', title: newTitle };
    const intent: ParsedIntent = { kind: 'update', operations: [operation] };
    if (ref.length > 0) {
      intent.noteRef = ref;
    }
    return intent;
  }
  return null;
}

function parseTagEdit(text: string): ParsedIntent | null {
  const addPatterns: RegExp[] = [
    /^(.*?)(?:加上|添加|增加|打上|加个|加上个|加|设置|补上|新建)(?:一个|几个|新的)?标签\s*[:：]?\s*([\s\S]+)$/,
    /^(.*?)标签\s*(?:加上|添加|增加|设为|[:：])\s*([\s\S]+)$/,
  ];
  for (const pattern of addPatterns) {
    const match = pattern.exec(text);
    if (!match) {
      continue;
    }
    const names = splitTagNames(stripTrailingPunctuation(match[2]));
    if (names.length === 0) {
      continue;
    }
    const ref = extractTargetRef(match[1]);
    const operation: UpdateOperation = { type: 'addTags', tags: names };
    const intent: ParsedIntent = { kind: 'update', operations: [operation] };
    if (ref.length > 0) {
      intent.noteRef = ref;
    }
    return intent;
  }
  const removePatterns: RegExp[] = [
    /^(.*?)(?:去掉|移除|删除|取消|删掉)(?:一个|几个)?标签\s*[:：]?\s*([\s\S]+)$/,
    /^(.*?)标签\s*(?:去掉|移除|删除|取消|删掉)\s*[:：]?\s*([\s\S]+)$/,
  ];
  for (const pattern of removePatterns) {
    const match = pattern.exec(text);
    if (!match) {
      continue;
    }
    const names = splitTagNames(stripTrailingPunctuation(match[2]));
    if (names.length === 0) {
      continue;
    }
    const ref = extractTargetRef(match[1]);
    const operation: UpdateOperation = { type: 'removeTags', tags: names };
    const intent: ParsedIntent = { kind: 'update', operations: [operation] };
    if (ref.length > 0) {
      intent.noteRef = ref;
    }
    return intent;
  }
  return null;
}

function stripTrailingPunctuation(input: string): string {
  return input.replace(/[。.!！?？\s]+$/g, '').trim();
}

function parseMoveEdit(text: string): ParsedIntent | null {
  const match = /^(.*?)(?:移动到|移到|挪到|放到|放入|归到|移至|转移到)\s*(?:笔记本)?\s*([《「"“]?[^》」"”\n]+?[》」"”]?)\s*(?:笔记本)?\s*(?:里面|里|中)?[。.!！\s]*$/.exec(text);
  if (!match) {
    return null;
  }
  const prefix = match[1].trim();
  if (/(?:记一下|记下来|记下|记录|记到|记成|保存|写一条|写个|新建笔记|创建笔记)/.test(prefix) && !hasNoteReference(prefix)) {
    return null;
  }
  const folderRaw = stripQuotes(match[2]);
  const folder = cleanFolderName(folderRaw);
  if (folder.length === 0) {
    return null;
  }
  const ref = extractTargetRef(prefix);
  const operation: UpdateOperation = { type: 'moveTo', folder: folder };
  const intent: ParsedIntent = { kind: 'update', operations: [operation] };
  if (ref.length > 0) {
    intent.noteRef = ref;
  }
  return intent;
}

function parseParagraphEdit(text: string): ParsedIntent | null {
  const indexPattern = /^(.*?)(?:把|将)?\s*第\s*([0-9一二两三四五六七八九十]+)\s*段\s*(?:改为|改成|替换为|替换成|换成|修改为|更新为|变为|[:：])\s*([\s\S]+)$/;
  const indexMatch = indexPattern.exec(text);
  if (indexMatch) {
    const index = chineseNumber(indexMatch[2]);
    if (index >= 1) {
      const ref = extractTargetRef(indexMatch[1]);
      const operation: UpdateOperation = { type: 'replaceParagraph', index: index, newText: indexMatch[3] };
      const intent: ParsedIntent = { kind: 'update', operations: [operation] };
      if (ref.length > 0) {
        intent.noteRef = ref;
      }
      return intent;
    }
  }
  const matchPattern = /^(.*?)(?:把|将)?\s*(?:包含|含有|带有|含)\s*[《「“"']?(.+?)[》」”"']?\s*的那?一段\s*(?:改为|改成|替换为|替换成|换成|修改为|更新为)\s*([\s\S]+)$/;
  const matchResult = matchPattern.exec(text);
  if (matchResult) {
    const ref = extractTargetRef(matchResult[1]);
    const operation: UpdateOperation = {
      type: 'replaceParagraph',
      match: matchResult[2].trim(),
      newText: matchResult[3],
    };
    const intent: ParsedIntent = { kind: 'update', operations: [operation] };
    if (ref.length > 0) {
      intent.noteRef = ref;
    }
    return intent;
  }
  return null;
}

function parseReplaceEdit(text: string): ParsedIntent | null {
  // "把笔记《X》里的“旧文字”替换为“新文字”"
  const withBa = /^(.*?)(?:把|将)\s*([\s\S]+?)\s*(?:替换为|替换成|改成|改为|换成)\s*([\s\S]+)$/.exec(text);
  if (withBa) {
    const prefix = withBa[1].trim();
    let oldRaw = withBa[2];
    let ref = extractTargetRef(prefix);
    const splitMatch = /^(.*?(?:笔记|[《「]|[0-9a-fA-F]{32}).*?)(?:中|里|里面|内)的?\s*([\s\S]+)$/.exec(oldRaw);
    if (splitMatch) {
      const innerRef = extractTargetRef(splitMatch[1]);
      if (innerRef.length > 0) {
        ref = innerRef;
        oldRaw = splitMatch[2];
      }
    }
    const oldText = stripQuotes(oldRaw.trim());
    const newText = stripQuotes(withBa[3].trim());
    if (oldText.length > 0) {
      const operation: UpdateOperation = { type: 'replace', oldText: oldText, newText: newText };
      const intent: ParsedIntent = { kind: 'update', operations: [operation] };
      if (ref.length > 0) {
        intent.noteRef = ref;
      }
      return intent;
    }
  }
  // "笔记《X》里的“旧文字”改成“新文字”"
  const quoted = /^(.*?)[“"「]([^”"」]+)[”"」]\s*(?:替换为|替换成|改成|改为|换成)\s*([\s\S]+)$/.exec(text);
  if (quoted) {
    const ref = extractTargetRef(quoted[1]);
    const operation: UpdateOperation = { type: 'replace', oldText: quoted[2], newText: stripQuotes(quoted[3].trim()) };
    const intent: ParsedIntent = { kind: 'update', operations: [operation] };
    if (ref.length > 0) {
      intent.noteRef = ref;
    }
    return intent;
  }
  return null;
}

function parseAppendEdit(text: string): ParsedIntent | null {
  // "把<content>追加到<note>"
  const baMatch = /^(.*?)(?:把|将)\s*([\s\S]+?)\s*(?:追加|添加|补充)\s*(?:到|进|入)\s*([\s\S]+)$/.exec(text);
  if (baMatch && !/(?:记一下|记下来|记到|记录到|保存到|记成|保存成)/.test(text)) {
    const content = baMatch[2].trim();
    const ref = extractTargetRef(baMatch[3]);
    if (content.length > 0) {
      const operation: UpdateOperation = { type: 'append', text: content };
      const intent: ParsedIntent = { kind: 'update', operations: [operation] };
      if (ref.length > 0) {
        intent.noteRef = ref;
      }
      return intent;
    }
  }

  const trigger = /(在末尾追加|在末尾添加|在末尾加上|最后追加|最后添加|最后加上|追加|补充|append)/i.exec(text);
  if (!trigger) {
    return null;
  }
  const prefix = text.slice(0, trigger.index);
  const prefixClean = stripPoliteness(prefix).trim();
  const allowed = prefixClean.length === 0 || hasNoteReference(prefix) ||
    /(?:刚才|刚刚|上面|这篇|这条|当前)/.test(prefix);
  if (!allowed) {
    return null;
  }
  let rest = text.slice(trigger.index + trigger[0].length);
  rest = rest.replace(/^(?:一下|一点|一句|一段|一些|内容|以下内容|如下|文字|这段话|几句话)?\s*[:：]?\s*/, '');
  rest = rest.trim();
  if (rest.length === 0) {
    return null;
  }
  const ref = extractTargetRef(prefix);
  const operation: UpdateOperation = { type: 'append', text: rest };
  const intent: ParsedIntent = { kind: 'update', operations: [operation] };
  if (ref.length > 0) {
    intent.noteRef = ref;
  }
  return intent;
}

function parseEditIntent(text: string): ParsedIntent | null {
  const title = parseTitleEdit(text);
  if (title) {
    return title;
  }
  const tag = parseTagEdit(text);
  if (tag) {
    return tag;
  }
  const move = parseMoveEdit(text);
  if (move) {
    return move;
  }
  const paragraph = parseParagraphEdit(text);
  if (paragraph) {
    return paragraph;
  }
  const replace = parseReplaceEdit(text);
  if (replace) {
    return replace;
  }
  const append = parseAppendEdit(text);
  if (append) {
    return append;
  }
  return null;
}

function parseLoadIntent(text: string): ParsedIntent | null {
  const hasLoadVerb = /(打开|加载|读取|调出|显示|查看|看一下|看看|瞧瞧|展示)/.test(text);
  if (!hasLoadVerb) {
    return null;
  }
  if (/(搜索|搜一下|搜一搜|检索|查找|查一下|查一查|查询|找一下|找一找|有没有|有哪些)/.test(text) &&
    !/[《「]/.test(text) && extractOrdinal(text) === 0) {
    return null;
  }
  const ordinal = extractOrdinal(text);
  if (ordinal > 0 && /(搜索|搜|查找|找|结果)/.test(text)) {
    return { kind: 'get', candidateIndex: ordinal };
  }
  if (ordinal > 0 && !hasNoteReference(text.replace(/第\s*[0-9一二两三四五六七八九十]+\s*(?:条|篇|个|则)/, '')) &&
    !/[《「]/.test(text)) {
    // "看一下第2条" refers to the last search results when a load verb is used
    if (/(打开|加载|查看|看一下|看看|显示)/.test(text)) {
      return { kind: 'get', candidateIndex: ordinal };
    }
  }
  const quoted = extractFirstQuoted(text);
  if (quoted.length > 0) {
    const intent: ParsedIntent = { kind: 'get', noteRef: quoted };
    if (ordinal > 0) {
      intent.candidateIndex = ordinal;
    }
    return intent;
  }
  const hexMatch = /[0-9a-fA-F]{32}/.exec(text);
  if (hexMatch) {
    return { kind: 'get', noteRef: hexMatch[0].toLowerCase() };
  }
  let value = stripPoliteness(text);
  value = value.replace(/(打开一下|加载一下|查看一下|打开|加载|读取|调出|显示|查看|看一下|看看|瞧瞧|展示)/g, ' ');
  value = value.replace(/joplin/ig, ' ');
  value = value.replace(/^(?:一下|我的|我|所有|全部|关于|有关)\s*/, '');
  value = value.replace(/(?:这|那|该)?(?:篇|条|个)?笔记(?:的)?/g, ' ');
  value = value.replace(/^(?:关于|有关)\s*/, '');
  value = value.replace(/(?:的)?(?:笔记|记录|内容|备忘录)\s*$/g, ' ');
  value = value.replace(/^(?:里面|里|中)\s*/, '');
  value = value.replace(/[?？!！。.,，]+$/g, '').trim();
  value = value.replace(/\s+/g, ' ');
  if (value.length === 0 || isGenericRef(value) || /^(?:重新|重新加载|刷新|再次)$/.test(value)) {
    return { kind: 'get' };
  }
  const intent: ParsedIntent = { kind: 'get', noteRef: value };
  if (ordinal > 0) {
    intent.candidateIndex = ordinal;
  }
  return intent;
}

function parseCreateParts(original: string): CreateParts {
  let working = original.trim();
  let title = '';
  let folder = '';
  let tags: string[] = [];

  const titleMatch = /(?:笔记)?(?:标题|名称)\s*(?:为|是|[:：])\s*([^\n，,。；;]+)/.exec(working);
  if (titleMatch) {
    title = stripQuotes(titleMatch[1]);
    working = working.replace(titleMatch[0], ' ');
  }

  const tagMatch = /(?:标签|打标签|加上标签|添加标签|设置标签)\s*[:：]\s*([^\n]+)/.exec(working);
  if (tagMatch) {
    tags = splitTagNames(stripTrailingPunctuation(tagMatch[1]));
    working = working.replace(tagMatch[0], ' ');
  }

  // Folder/destination phrase is left in place for content extraction; the
  // raw token is only used to strip the destination from the extracted text.
  let folderRawToken = '';
  const folderRegex = /(?:记到|记录到|保存到|存到|放到|放入|存入|归到|存为|保存为|记录为|保存成|存成|记成|记为)\s*(?:笔记本)?\s*([《「"“]?[^\s，,。；;：:》」"”]+[》」"”]?)\s*(?:笔记本)?/;
  const folderMatch = folderRegex.exec(working);
  if (folderMatch) {
    folderRawToken = folderMatch[1];
    const candidate = cleanFolderName(folderRawToken);
    if (candidate.length > 0) {
      folder = candidate;
    }
  }
  if (folder.length === 0) {
    const explicitFolder = /(?:笔记本|文件夹)\s*[:：]\s*([^\n，,。；;]+)/.exec(working);
    if (explicitFolder) {
      folder = cleanFolderName(explicitFolder[1]);
      working = working.replace(explicitFolder[0], ' ');
    }
  }

  let content = '';

  const baMatch = /^(?:请|请你|帮我|帮忙|麻烦你?|小艺|我想|我要|给我)?\s*(?:把|将)\s*([\s\S]+?)\s*(?:记录|记下来|记一下|记下|记|保存|存|写|添加)\s*(?:到|成|为|进|入)\s*([\s\S]*)$/.exec(working);
  if (baMatch) {
    const candidate = baMatch[1].trim();
    if (!isGenericContent(candidate)) {
      content = candidate;
    }
    if (folder.length === 0) {
      let destToken = baMatch[2].split(/[，,。；;\n]/)[0];
      destToken = stripDestinationPrefix(destToken);
      destToken = destToken.replace(/[：:\s]+$/g, '');
      const destFolder = cleanFolderName(destToken);
      if (destFolder.length > 0) {
        folder = destFolder;
      }
    }
  }

  const triggerRegex = /^(?:请|请你|帮我|帮忙|麻烦你?|小艺|我想|我要|给我|能不能|可以|你能|你可以)?\s*(?:把|将)?\s*(?:在\s*(?:joplin|笔记|备忘录)?\s*(?:里|中)?\s*)?(?:记录到|记录成|记录为|记录下来|记录一下|记录|记到|记成|记为|记下来|记下|记一下|记一条笔记|记一条|记个笔记|记个|保存到|保存成|保存为|保存下来|保存|存到|存成|创建笔记|创建一条笔记|新建笔记|新建一条笔记|写一条笔记|写个笔记|写一下|添加一条笔记|添加笔记|加个笔记)/i;

  if (content.length === 0) {
    const prefixMatch = triggerRegex.exec(working);
    if (prefixMatch) {
      let rest = working.slice(prefixMatch[0].length);
      content = extractAfterTrigger(rest, folderRawToken);
    }
  }

  if (content.length === 0) {
    const anywhereRegex = /(?:记录到|记录成|记录为|记录下来|记录一下|记录|记到|记成|记为|记下来|记下|记一下|记一条笔记|记一条|记个笔记|记个|保存到|保存成|保存为|保存下来|保存|存到|存成|创建笔记|创建一条笔记|新建笔记|新建一条笔记|写一条笔记|写个笔记|写一下|添加一条笔记|添加笔记|加个笔记)/i;
    const match = anywhereRegex.exec(working);
    if (match) {
      const before = working.slice(0, match.index).replace(/[，,。；;：:\s]+$/g, '').trim();
      const after = working.slice(match.index + match[0].length);
      if (before.length > 0 && !isGenericContent(before)) {
        content = before;
      } else {
        content = extractAfterTrigger(after, folderRawToken);
      }
    }
  }

  if (isGenericContent(content)) {
    content = '';
  }
  content = stripQuotes(content.trim());
  return { title: title, folder: folder, tags: tags, content: content, residue: working.trim() };
}

function extractAfterTrigger(restInput: string, folderRawToken: string): string {
  let rest = restInput;
  const token = folderRawToken.trim();
  if (token.length > 0) {
    const tokenCore = token.replace(/^[《「"“]+/, '').replace(/[》」"”]+$/, '');
    const leading = rest.replace(/^\s+/, '');
    const candidates: string[] = [token, tokenCore, `${tokenCore}笔记本`, `${tokenCore}笔记本里`, `${tokenCore}里`];
    for (const candidate of candidates) {
      if (candidate.length > 0 && leading.startsWith(candidate)) {
        rest = leading.slice(candidate.length);
        break;
      }
    }
  }
  return stripDestinationPrefix(rest).trim();
}

function stripDestinationPrefix(input: string): string {
  let value = input;
  const prefixes: RegExp[] = [
    /^\s*(?:到|至|进|入)\s*(?:joplin|笔记|备忘录|我的笔记)?\s*(?:里|中|里面)?\s*/i,
    /^\s*(?:到|至|进|入)\s*(?:笔记本)?\s*(?:里|中|里面)?\s*/i,
    /^\s*(?:成|为)\s*(?:笔记|备忘录|joplin笔记)?\s*/i,
    /^\s*(?:到|至)?\s*(?:joplin|笔记|备忘录|我的笔记)\s*(?:里|中|里面)?\s*[:：，,]?\s*/i,
    /^\s*(?:笔记本|笔记)\s*(?:里|中|里面)?\s*[:：，,]?\s*/,
    /^\s*(?:里|中|里面)\s*[:：，,]?\s*/,
    /^\s*[:：，,]+\s*/,
  ];
  for (let round = 0; round < 6; round++) {
    let changed = false;
    for (const prefix of prefixes) {
      const next = value.replace(prefix, '');
      if (next !== value) {
        value = next;
        changed = true;
      }
    }
    if (!changed) {
      break;
    }
  }
  return value;
}

function parseCreateIntent(text: string): ParsedIntent | null {
  const parts = parseCreateParts(text);
  const intent: ParsedIntent = {
    kind: 'create',
    title: parts.title,
    body: parts.content,
    folder: parts.folder,
    tags: parts.tags,
  };
  if (parts.content.length === 0) {
    intent.clarification = '好的，请把要记录的内容发给我（也可以同时附上图片或文件），我会保存到 Joplin。';
  }
  return intent;
}

// A reply to the "what should I record?" clarification: directives like
// "标题：…" and "标签：…" are honoured and the remaining text becomes the body.
export function parseCreateReply(rawInput: string): ParsedIntent {
  const parts = parseCreateParts(rawInput);
  const body = parts.content.length > 0 ? parts.content : parts.residue;
  return {
    kind: 'create',
    title: parts.title,
    body: body,
    folder: parts.folder,
    tags: parts.tags,
  };
}

function parseSearchIntent(text: string): ParsedIntent {
  const quoted = extractFirstQuoted(text);
  if (quoted.length > 0) {
    return { kind: 'search', query: quoted };
  }
  let value = stripPoliteness(text.trim());
  const triggerRegex = /(搜索一下|搜索|搜一下|搜一搜|搜|检索|查找|查一下|查一查|查询|找一下|找一找|有没有|有哪些|找|查|关于|有关)/;
  const match = triggerRegex.exec(value);
  let query = value;
  if (match) {
    if (match.index === 0) {
      query = value.slice(match[0].length);
    } else {
      const before = value.slice(0, match.index).replace(/^在\s*(?:joplin|笔记)?\s*(?:里|中)?\s*/i, '');
      const after = value.slice(match.index + match[0].length);
      query = `${before} ${after}`;
    }
  }
  query = cleanSearchQuery(query);
  return { kind: 'search', query: query };
}

export function parseIntent(rawInput: string): ParsedIntent {
  const text = rawInput.trim();
  if (text.length === 0) {
    const empty: ParsedIntent = {
      kind: 'search',
      query: '',
      clarification: '请告诉我你想在 Joplin 里做什么，例如“搜索项目计划”“打开笔记《标题》”或“记一条笔记：内容”。',
    };
    return empty;
  }

  const help = parseHelpIntent(text);
  if (help) {
    return help;
  }
  const list = parseListIntent(text);
  if (list) {
    return list;
  }
  const edit = parseEditIntent(text);
  if (edit) {
    return edit;
  }

  const hasSearchVerb = /(搜索|搜一下|搜一搜|检索|查找|查一下|查一查|查询|找一下|找一找|有没有|有哪些)/.test(text);
  const hasLoadVerb = /(打开|加载|读取|调出|显示|查看|看一下|看看|瞧瞧|展示)/.test(text);
  const createStrong = /(记录到|记录成|记录为|记录下来|记到|记成|记为|记下来|记一下|记一条|记个笔记|记个|保存到|保存成|保存为|保存下来|存到|存成|创建笔记|创建一条笔记|新建笔记|新建一条笔记|写一条笔记|写个笔记|添加一条笔记|添加笔记|加个笔记)/.test(text) ||
    /^(?:请|请你|帮我|帮忙|麻烦你?|小艺|我想|我要|给我)?\s*(?:把|将)[\s\S]{1,300}?(?:记录|记下来|记下|保存|存|写)\s*(?:到|成|为|进|入)/.test(text) ||
    /(?:记录|记一下|记下来|记下|保存|创建笔记|新建笔记)\s*[:：]/.test(text);

  if (hasSearchVerb && !createStrong && !hasLoadVerb) {
    return parseSearchIntent(text);
  }
  if (hasSearchVerb && !createStrong && hasLoadVerb && /(有没有|有哪些|搜索|搜一下|查找|找一下)/.test(text) && !/[《「]/.test(text)) {
    return parseSearchIntent(text);
  }
  if (hasLoadVerb && !createStrong) {
    const load = parseLoadIntent(text);
    if (load) {
      return load;
    }
  }
  if (createStrong) {
    const create = parseCreateIntent(text);
    if (create) {
      return create;
    }
  }
  return parseSearchIntent(text);
}
