/**
 * Future Tailscale identity material must cross this boundary instead of being
 * written to Preferences, JSON files, logs, or source code.
 *
 * P0 intentionally ships no storage implementation because it has no key
 * material to persist.  The unavailable implementation fails closed until a
 * reviewed HUKS-backed adapter is added.
 */
export interface SecureStore {
  isAvailable(): boolean;
  set(key: string, value: Uint8Array): Promise<void>;
  get(key: string): Promise<Uint8Array>;
  remove(key: string): Promise<void>;
}

export class UnavailableSecureStore implements SecureStore {
  isAvailable(): boolean {
    return false;
  }

  set(key: string, value: Uint8Array): Promise<void> {
    return Promise.reject(this.unavailable('write'));
  }

  get(key: string): Promise<Uint8Array> {
    return Promise.reject(this.unavailable('read'));
  }

  remove(key: string): Promise<void> {
    return Promise.reject(this.unavailable('delete'));
  }

  private unavailable(operation: string): Error {
    return new Error('Secure state ' + operation +
      ' is unavailable; refusing to continue without a HUKS-backed store');
  }
}
