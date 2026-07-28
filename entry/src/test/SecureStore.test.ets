import { describe, expect, it } from '@ohos/hypium';
import {
  EncryptedSecureStore,
  SecureRandomSource,
  SecureStateAead,
  SecureStateFileNameCodec,
  SecureStateSealResult,
  SecureStateStorageBackend,
  SecureStoreError,
  SecureStoreErrorCode
} from '../main/ets/security/SecureStore';

class StoredRecord {
  readonly key: string;
  value: Uint8Array;

  constructor(key: string, value: Uint8Array) {
    this.key = key;
    this.value = copy(value);
  }
}

class FakeStorage implements SecureStateStorageBackend {
  private readonly records: StoredRecord[] = [];
  failNextWrite: boolean = false;
  writeCount: number = 0;

  listKeys(): Promise<string[]> {
    const keys: string[] = [];
    for (let index: number = 0; index < this.records.length; index++) {
      keys.push(this.records[index].key);
    }
    return Promise.resolve(keys);
  }

  read(key: string): Promise<Uint8Array | undefined> {
    const index: number = this.indexOf(key);
    if (index < 0) {
      return Promise.resolve(undefined);
    }
    return Promise.resolve(copy(this.records[index].value));
  }

  writeAtomically(key: string, value: Uint8Array): Promise<void> {
    if (this.failNextWrite) {
      this.failNextWrite = false;
      return Promise.reject(new SecureStoreError(
        SecureStoreErrorCode.StorageTransient,
        'Injected storage failure',
        true));
    }
    this.writeCount++;
    this.setRaw(key, value);
    return Promise.resolve();
  }

  remove(key: string): Promise<void> {
    const index: number = this.indexOf(key);
    if (index >= 0) {
      this.records.splice(index, 1);
    }
    return Promise.resolve();
  }

  raw(key: string): Uint8Array {
    const index: number = this.indexOf(key);
    if (index < 0) {
      return new Uint8Array(0);
    }
    return copy(this.records[index].value);
  }

  setRaw(key: string, value: Uint8Array): void {
    const index: number = this.indexOf(key);
    if (index >= 0) {
      this.records[index].value = copy(value);
      return;
    }
    this.records.push(new StoredRecord(key, value));
  }

  private indexOf(key: string): number {
    for (let index: number = 0; index < this.records.length; index++) {
      if (this.records[index].key === key) {
        return index;
      }
    }
    return -1;
  }
}

class CountingRandom implements SecureRandomSource {
  private generation: number = 0;

  randomBytes(length: number): Promise<Uint8Array> {
    this.generation++;
    const value: Uint8Array = new Uint8Array(length);
    for (let index: number = 0; index < length; index++) {
      value[index] = (this.generation * 37 + index * 19) & 0xff;
    }
    return Promise.resolve(value);
  }
}

class FakeAead implements SecureStateAead {
  private keyAvailable: boolean = false;
  keyCreations: number = 0;

  prepareForWrite(hasExistingState: boolean): Promise<void> {
    if (this.keyAvailable) {
      return Promise.resolve();
    }
    if (hasExistingState) {
      return Promise.reject(this.keyUnavailable());
    }
    this.keyAvailable = true;
    this.keyCreations++;
    return Promise.resolve();
  }

  seal(plaintext: Uint8Array, nonce: Uint8Array,
    associatedData: Uint8Array): Promise<SecureStateSealResult> {
    if (!this.keyAvailable) {
      return Promise.reject(this.keyUnavailable());
    }
    const ciphertext: Uint8Array =
      this.transform(plaintext, nonce, associatedData);
    return Promise.resolve(new SecureStateSealResult(
      ciphertext,
      this.makeTag(ciphertext, nonce, associatedData)));
  }

  open(ciphertext: Uint8Array, tag: Uint8Array, nonce: Uint8Array,
    associatedData: Uint8Array): Promise<Uint8Array> {
    if (!this.keyAvailable) {
      return Promise.reject(this.keyUnavailable());
    }
    const expected: Uint8Array =
      this.makeTag(ciphertext, nonce, associatedData);
    if (!bytesEqual(tag, expected)) {
      return Promise.reject(new SecureStoreError(
        SecureStoreErrorCode.Corrupt,
        'Injected authentication failure',
        false,
        true));
    }
    return Promise.resolve(this.transform(ciphertext, nonce, associatedData));
  }

  loseKey(): void {
    this.keyAvailable = false;
  }

  private transform(value: Uint8Array, nonce: Uint8Array,
    associatedData: Uint8Array): Uint8Array {
    const transformed: Uint8Array = new Uint8Array(value.length);
    for (let index: number = 0; index < value.length; index++) {
      transformed[index] = value[index] ^ 0xa5 ^
        nonce[index % nonce.length] ^
        associatedData[(index * 7) % associatedData.length];
    }
    return transformed;
  }

  private makeTag(ciphertext: Uint8Array, nonce: Uint8Array,
    associatedData: Uint8Array): Uint8Array {
    const tag: Uint8Array = new Uint8Array(16);
    for (let index: number = 0; index < tag.length; index++) {
      tag[index] = (0x51 + index * 23) & 0xff;
    }
    this.absorb(tag, ciphertext, 1);
    this.absorb(tag, nonce, ciphertext.length + 3);
    this.absorb(tag, associatedData, ciphertext.length + nonce.length + 7);
    return tag;
  }

  private absorb(tag: Uint8Array, input: Uint8Array, seed: number): void {
    for (let index: number = 0; index < input.length; index++) {
      const slot: number = (index + seed) % tag.length;
      const pairedSlot: number = (slot * 7 + 3) % tag.length;
      tag[slot] = (tag[slot] + input[index] + index + seed) & 0xff;
      tag[pairedSlot] ^= ((input[index] << (index % 3)) |
        (input[index] >>> (8 - (index % 3)))) & 0xff;
    }
  }

  private keyUnavailable(): SecureStoreError {
    return new SecureStoreError(
      SecureStoreErrorCode.HuksKeyUnavailable,
      'Injected key loss',
      false,
      true);
  }
}

function copy(value: Uint8Array): Uint8Array {
  const result: Uint8Array = new Uint8Array(value.length);
  result.set(value);
  return result;
}

function bytesEqual(left: Uint8Array, right: Uint8Array): boolean {
  if (left.length !== right.length) {
    return false;
  }
  for (let index: number = 0; index < left.length; index++) {
    if (left[index] !== right[index]) {
      return false;
    }
  }
  return true;
}

function containsBytes(haystack: Uint8Array, needle: Uint8Array): boolean {
  if (needle.length === 0 || needle.length > haystack.length) {
    return false;
  }
  for (let offset: number = 0;
    offset <= haystack.length - needle.length;
    offset++) {
    let matches: boolean = true;
    for (let index: number = 0; index < needle.length; index++) {
      if (haystack[offset + index] !== needle[index]) {
        matches = false;
        break;
      }
    }
    if (matches) {
      return true;
    }
  }
  return false;
}

function text(value: string): Uint8Array {
  const result: Uint8Array = new Uint8Array(value.length);
  for (let index: number = 0; index < value.length; index++) {
    result[index] = value.charCodeAt(index);
  }
  return result;
}

async function expectReadError(promise: Promise<Uint8Array>,
  code: SecureStoreErrorCode): Promise<void> {
  let observed: SecureStoreErrorCode | undefined = undefined;
  try {
    await promise;
  } catch (error) {
    observed = (error as SecureStoreError).code;
  }
  expect(observed).assertEqual(code);
}

async function expectVoidError(promise: Promise<void>,
  code: SecureStoreErrorCode): Promise<void> {
  let observed: SecureStoreErrorCode | undefined = undefined;
  try {
    await promise;
  } catch (error) {
    observed = (error as SecureStoreError).code;
  }
  expect(observed).assertEqual(code);
}

class StoreFixture {
  readonly storage: FakeStorage = new FakeStorage();
  readonly aead: FakeAead = new FakeAead();
  readonly store: EncryptedSecureStore =
    new EncryptedSecureStore(this.storage, this.aead, new CountingRandom());
}

export default function secureStoreTest(): void {
  describe('SecureStore', () => {
    it('roundTripsEncryptedStateWithoutPersistingPlaintext', 0, async () => {
      const fixture: StoreFixture = new StoreFixture();
      const secret: Uint8Array = text('private-machine-identity-material');

      await fixture.store.writeState('_machinekey', secret);
      const raw: Uint8Array = fixture.storage.raw('_machinekey');
      const restored: Uint8Array =
        await fixture.store.readState('_machinekey');
      const keys: string[] = await fixture.store.listKeys();

      expect(bytesEqual(restored, secret)).assertTrue();
      expect(containsBytes(raw, secret)).assertFalse();
      expect(raw[0]).assertEqual(0x54);
      expect(raw[4]).assertEqual(1);
      expect(keys.length).assertEqual(1);
      expect(keys[0]).assertEqual('_machinekey');
    });

    it('usesANewNonceForEveryReplacement', 0, async () => {
      const fixture: StoreFixture = new StoreFixture();
      await fixture.store.writeState('profile-current', text('first-value'));
      const first: Uint8Array = fixture.storage.raw('profile-current');
      await fixture.store.writeState('profile-current', text('second-value'));
      const second: Uint8Array = fixture.storage.raw('profile-current');

      expect(bytesEqual(first, second)).assertFalse();
      expect(bytesEqual(
        first.slice(12, 24),
        second.slice(12, 24))).assertFalse();
    });

    it('detectsCiphertextCorruption', 0, async () => {
      const fixture: StoreFixture = new StoreFixture();
      await fixture.store.writeState('_profiles', text('profile-state'));
      const corrupt: Uint8Array = fixture.storage.raw('_profiles');
      corrupt[25] ^= 0x40;
      fixture.storage.setRaw('_profiles', corrupt);

      await expectReadError(
        fixture.store.readState('_profiles'),
        SecureStoreErrorCode.Corrupt);
    });

    it('bindsTheEnvelopeToItsLogicalKey', 0, async () => {
      const fixture: StoreFixture = new StoreFixture();
      await fixture.store.writeState('profile-a', text('state-a'));
      fixture.storage.setRaw(
        'profile-b',
        fixture.storage.raw('profile-a'));

      await expectReadError(
        fixture.store.readState('profile-b'),
        SecureStoreErrorCode.Corrupt);
    });

    it('preservesCorruptStateInsteadOfOverwritingIt', 0, async () => {
      const fixture: StoreFixture = new StoreFixture();
      await fixture.store.writeState('_machinekey', text('old-identity'));
      const corrupt: Uint8Array = fixture.storage.raw('_machinekey');
      corrupt[corrupt.length - 1] ^= 0x01;
      fixture.storage.setRaw('_machinekey', corrupt);

      await expectVoidError(
        fixture.store.writeState('_machinekey', text('replacement-identity')),
        SecureStoreErrorCode.Corrupt);
      expect(bytesEqual(
        fixture.storage.raw('_machinekey'),
        corrupt)).assertTrue();
    });

    it('preservesTheLastCommittedValueWhenStorageFails', 0, async () => {
      const fixture: StoreFixture = new StoreFixture();
      await fixture.store.writeState('_current-profile', text('profile-a'));
      const committed: Uint8Array =
        fixture.storage.raw('_current-profile');
      fixture.storage.failNextWrite = true;

      await expectVoidError(
        fixture.store.writeState('_current-profile', text('profile-b')),
        SecureStoreErrorCode.StorageTransient);
      expect(bytesEqual(
        fixture.storage.raw('_current-profile'),
        committed)).assertTrue();
      expect(bytesEqual(
        await fixture.store.readState('_current-profile'),
        text('profile-a'))).assertTrue();
    });

    it('performsCompareAndSwapWithoutLosingTheWinner', 0, async () => {
      const fixture: StoreFixture = new StoreFixture();
      await fixture.store.writeState('_current-profile', text('profile-a'));
      await fixture.store.atomicReplace(
        '_current-profile',
        text('profile-a'),
        text('profile-b'));

      await expectVoidError(
        fixture.store.atomicReplace(
          '_current-profile',
          text('profile-a'),
          text('profile-c')),
        SecureStoreErrorCode.AtomicReplaceConflict);
      expect(bytesEqual(
        await fixture.store.readState('_current-profile'),
        text('profile-b'))).assertTrue();
    });

    it('failsClosedWhenTheMasterKeyIsLost', 0, async () => {
      const fixture: StoreFixture = new StoreFixture();
      await fixture.store.writeState('_machinekey', text('identity'));
      expect(fixture.aead.keyCreations).assertEqual(1);
      fixture.aead.loseKey();

      await expectReadError(
        fixture.store.readState('_machinekey'),
        SecureStoreErrorCode.HuksKeyUnavailable);
      await expectVoidError(
        fixture.store.writeState('profile-new', text('new-state')),
        SecureStoreErrorCode.HuksKeyUnavailable);
      expect(fixture.aead.keyCreations).assertEqual(1);
      expect(fixture.storage.raw('profile-new').length).assertEqual(0);
    });

    it('requiresExplicitResetBeforeRecoveringFromKeyLoss', 0, async () => {
      const fixture: StoreFixture = new StoreFixture();
      await fixture.store.writeState('_machinekey', text('identity'));
      fixture.aead.loseKey();

      await fixture.store.resetState('_machinekey');
      await fixture.store.writeState('_machinekey', text('new-identity'));

      expect(fixture.aead.keyCreations).assertEqual(2);
      expect(bytesEqual(
        await fixture.store.readState('_machinekey'),
        text('new-identity'))).assertTrue();
    });

    it('rejectsUnsupportedEnvelopeVersionsWithoutReplacingThem', 0, async () => {
      const fixture: StoreFixture = new StoreFixture();
      await fixture.store.writeState('_serve/profile', text('serve-state'));
      const future: Uint8Array = fixture.storage.raw('_serve/profile');
      future[4] = 2;
      fixture.storage.setRaw('_serve/profile', future);

      await expectReadError(
        fixture.store.readState('_serve/profile'),
        SecureStoreErrorCode.UnsupportedVersion);
      await expectVoidError(
        fixture.store.writeState('_serve/profile', text('replacement')),
        SecureStoreErrorCode.UnsupportedVersion);
      expect(bytesEqual(
        fixture.storage.raw('_serve/profile'),
        future)).assertTrue();
    });

    it('serializesConcurrentWrites', 0, async () => {
      const fixture: StoreFixture = new StoreFixture();
      const first: Promise<void> =
        fixture.store.writeState('profile', text('first'));
      const second: Promise<void> =
        fixture.store.writeState('profile', text('second'));
      await Promise.all([first, second]);

      expect(bytesEqual(
        await fixture.store.readState('profile'),
        text('second'))).assertTrue();
      expect(fixture.storage.writeCount).assertEqual(2);
    });

    it('returnsDefensiveCopies', 0, async () => {
      const fixture: StoreFixture = new StoreFixture();
      const input: Uint8Array = text('protected');
      await fixture.store.writeState('copy-test', input);
      input[0] = 0;
      const firstRead: Uint8Array =
        await fixture.store.readState('copy-test');
      firstRead[1] = 0;
      const secondRead: Uint8Array =
        await fixture.store.readState('copy-test');

      expect(bytesEqual(secondRead, text('protected'))).assertTrue();
    });

    it('encodesKeysAsCanonicalPathSafeFilenames', 0, () => {
      const fileName: string =
        SecureStateFileNameCodec.encode('_serve/profile.设备');
      const decoded: string | undefined =
        SecureStateFileNameCodec.decode(fileName);

      expect(fileName.includes('/')).assertFalse();
      expect(decoded).assertEqual('_serve/profile.设备');
      expect(SecureStateFileNameCodec.decode('unrelated.file') === undefined)
        .assertTrue();
      expect(SecureStateFileNameCodec.decode(fileName + '.tmp') === undefined)
        .assertTrue();
    });

    it('rejectsUnknownFilenameVersions', 0, () => {
      let observed: SecureStoreErrorCode | undefined = undefined;
      try {
        SecureStateFileNameCodec.decode('state-v2-616263.blob');
      } catch (error) {
        observed = (error as SecureStoreError).code;
      }
      expect(observed).assertEqual(SecureStoreErrorCode.UnsupportedVersion);
    });

    it('distinguishesMissingStateFromUnreadableState', 0, async () => {
      const fixture: StoreFixture = new StoreFixture();
      await expectReadError(
        fixture.store.readState('missing'),
        SecureStoreErrorCode.Missing);
      fixture.storage.setRaw('unreadable', new Uint8Array([1, 2, 3]));
      await expectReadError(
        fixture.store.readState('unreadable'),
        SecureStoreErrorCode.Corrupt);
    });
  });
}
