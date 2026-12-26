/**
 * Shared helpers for the HarmonyOS document and image picker modules.
 */

import { fileIo as fs } from '@kit.CoreFileKit';

export function decodeFileName(uri: string): string {
  let clean = uri;
  const query = clean.indexOf('?');
  if (query >= 0) {
    clean = clean.substring(0, query);
  }
  const slash = clean.lastIndexOf('/');
  let name = slash >= 0 ? clean.substring(slash + 1) : clean;
  try {
    name = decodeURIComponent(name);
  } catch (error) {
    // Keep the raw segment if it is not valid percent-encoding.
  }
  name = name.split('/').join('_');
  if (!name) {
    name = `picked-${Date.now()}`;
  }
  return name;
}

export function ensureDirectory(path: string): void {
  if (!fs.accessSync(path)) {
    fs.mkdirSync(path);
  }
}

export function copyUriToPath(uri: string, dest: string): void {
  const source = fs.openSync(uri, fs.OpenMode.READ_ONLY);
  try {
    fs.copyFileSync(source.fd, dest);
  } finally {
    fs.closeSync(source);
  }
}

export function mimeForName(name: string): string {
  const dot = name.lastIndexOf('.');
  const ext = dot >= 0 ? name.substring(dot + 1).toLowerCase() : '';
  switch (ext) {
    case 'jex':
      return 'application/x-joplin-jex';
    case 'md':
    case 'markdown':
      return 'text/markdown';
    case 'txt':
      return 'text/plain';
    case 'html':
    case 'htm':
      return 'text/html';
    case 'pdf':
      return 'application/pdf';
    case 'jpg':
    case 'jpeg':
      return 'image/jpeg';
    case 'png':
      return 'image/png';
    case 'gif':
      return 'image/gif';
    case 'webp':
      return 'image/webp';
    case 'svg':
      return 'image/svg+xml';
    case 'mp3':
      return 'audio/mpeg';
    case 'm4a':
      return 'audio/mp4';
    case 'wav':
      return 'audio/wav';
    case 'ogg':
      return 'audio/ogg';
    case 'mp4':
      return 'video/mp4';
    case 'zip':
      return 'application/zip';
    default:
      return '';
  }
}
