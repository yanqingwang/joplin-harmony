/**
 * Direct SQLite access to the Joplin mobile database for the agent layer.
 *
 * Xiaoyi can invoke the agent extension while the React Native app is not
 * running, so the agent reads and writes the same relationalStore database
 * natively instead of going through the JS data layer. All SQL lives in this
 * module and JoplinCommands so the rest of the app keeps a single write path.
 */

import { relationalStore } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AgentError, DbRow, ProfileConfig } from './AgentModels';

type BindValue = relationalStore.ValueType;

const DOMAIN = 0x0000;
const TAG = 'JoplinAgent';

export class JoplinStore {
  private context: common.Context;
  private storeCache: Map<string, relationalStore.RdbStore> = new Map();
  private storeName: string = '';
  private resourceDir: string = '';
  private queue: Promise<void> = Promise.resolve();

  constructor(context: common.Context) {
    this.context = context;
    this.resourceDir = context.filesDir;
  }

  public runExclusive<T>(work: () => Promise<T>): Promise<T> {
    const result = this.queue.then((): Promise<T> => work());
    this.queue = result.then((): void => {
      return;
    }, (): void => {
      return;
    });
    return result;
  }

  public getResourceDir(): string {
    return this.resourceDir;
  }

  public getStoreName(): string {
    return this.storeName;
  }

  public getDatabaseDir(): string {
    return this.context.databaseDir;
  }

  public getFilesDir(): string {
    return this.context.filesDir;
  }

  public ensureDir(path: string): void {
    try {
      if (!fs.accessSync(path)) {
        fs.mkdirSync(path, true);
      }
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'ensureDir failed: %{public}s', path);
    }
  }

  public async ensureReady(): Promise<void> {
    this.resolveProfile();
    await this.currentStore();
  }

  public async query(sql: string, args: BindValue[] = []): Promise<DbRow[]> {
    const store = await this.currentStore();
    const resultSet = await store.querySql(sql, args);
    try {
      const columns = resultSet.columnNames;
      const rows: DbRow[] = [];
      while (resultSet.goToNextRow()) {
        const row: DbRow = {};
        for (let i = 0; i < columns.length; i++) {
          row[columns[i]] = resultSet.getValue(i);
        }
        rows.push(row);
      }
      return rows;
    } finally {
      resultSet.close();
    }
  }

  public async exec(sql: string, args: BindValue[] = []): Promise<void> {
    const store = await this.currentStore();
    await store.executeSql(sql, args);
  }

  public async changes(): Promise<number> {
    const rows = await this.query('SELECT changes() AS c');
    if (rows.length === 0) {
      return 0;
    }
    return Number(rows[0]['c']);
  }

  public async transaction(work: () => Promise<void>): Promise<void> {
    const store = await this.currentStore();
    store.beginTransaction();
    try {
      await work();
      store.commit();
    } catch (e) {
      try {
        store.rollBack();
      } catch (rollbackError) {
        hilog.warn(DOMAIN, TAG, 'rollback failed');
      }
      throw e as Error;
    }
  }

  private async currentStore(): Promise<relationalStore.RdbStore> {
    if (this.storeName.length === 0) {
      this.resolveProfile();
    }
    const cached = this.storeCache.get(this.storeName);
    if (cached) {
      return cached;
    }
    const config: relationalStore.StoreConfig = {
      name: this.storeName,
      securityLevel: relationalStore.SecurityLevel.S1,
    };
    const opened = await relationalStore.getRdbStore(this.context, config);
    this.storeCache.set(this.storeName, opened);
    hilog.info(DOMAIN, TAG, 'opened store %{public}s, databaseDir=%{public}s, resourceDir=%{public}s',
      this.storeName, this.context.databaseDir, this.resourceDir);
    return opened;
  }

  private resolveProfile(): void {
    let profileId = 'default';
    const profilesPath = `${this.context.filesDir}/profiles.json`;
    try {
      if (fs.accessSync(profilesPath)) {
        const config = JSON.parse(fs.readTextSync(profilesPath)) as ProfileConfig;
        if (typeof config.currentProfileId === 'string' && config.currentProfileId.length > 0) {
          profileId = config.currentProfileId;
        }
      }
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'failed to read profiles.json, using default profile');
    }

    const isSubProfile = profileId !== 'default';
    const baseName = isSubProfile ? `joplin-${profileId}` : 'joplin';
    const candidates: string[] = [`${baseName}.sqlite`, `${baseName}-20240127-1.sqlite`];
    let chosen = '';
    for (const candidate of candidates) {
      if (this.storeFileExists(candidate)) {
        chosen = candidate;
        break;
      }
    }
    if (chosen.length === 0) {
      throw new AgentError(
        'DB_NOT_READY',
        'Joplin 数据库尚未初始化，请先打开 Joplin 应用并完成首次启动。',
        `databaseDir=${this.context.databaseDir}, candidates=${candidates.join(',')}`
      );
    }
    this.storeName = chosen;
    this.resourceDir = isSubProfile
      ? `${this.context.filesDir}/resources-${profileId}`
      : this.context.filesDir;
  }

  private storeFileExists(storeName: string): boolean {
    const databaseDir = this.context.databaseDir;
    const paths: string[] = [
      `${databaseDir}/rdb/${storeName}`,
      `${databaseDir}/${storeName}`,
    ];
    for (const path of paths) {
      try {
        if (fs.accessSync(path)) {
          return true;
        }
      } catch (e) {
        // try next candidate
      }
    }
    return false;
  }
}
