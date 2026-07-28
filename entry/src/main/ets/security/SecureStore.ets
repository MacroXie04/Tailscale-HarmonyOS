import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { huks } from '@kit.UniversalKeystoreKit';

const MAX_STATE_BYTES: number = 16 * 1024 * 1024;
const MAX_KEY_BYTES: number = 100;
const ENVELOPE_HEADER_BYTES: number = 12;
const NONCE_BYTES: number = 12;
const AUTH_TAG_BYTES: number = 16;
const ENVELOPE_VERSION: number = 1;
const ENVELOPE_ALGORITHM_AES_GCM: number = 1;
const MAX_ENVELOPE_BYTES: number =
  ENVELOPE_HEADER_BYTES + NONCE_BYTES + MAX_STATE_BYTES + AUTH_TAG_BYTES;
const IO_CHUNK_BYTES: number = 64 * 1024;
const HUKS_CHUNK_BYTES: number = 32 * 1024;
const MASTER_KEY_ALIAS: string = 'tailscale.harmony.secure-state.aes-gcm.v1';
const STORE_DIRECTORY: string = 'tailscale-secure-state';
const FILE_PREFIX: string = 'state-v1-';
const VERSIONED_FILE_PREFIX: string = 'state-v';
const FILE_SUFFIX: string = '.blob';
const TEMP_FILE_SUFFIX: string = '.tmp';
const FILE_NOT_FOUND: number = 13900002;
const FILE_ALREADY_EXISTS: number = 13900015;

const MAGIC_0: number = 0x54; // T
const MAGIC_1: number = 0x53; // S
const MAGIC_2: number = 0x48; // H
const MAGIC_3: number = 0x53; // S

export enum SecureStoreErrorCode {
  InvalidKey = 'InvalidKey',
  ValueTooLarge = 'ValueTooLarge',
  Missing = 'Missing',
  Corrupt = 'Corrupt',
  UnsupportedVersion = 'UnsupportedVersion',
  HuksTransient = 'HuksTransient',
  HuksUnavailable = 'HuksUnavailable',
  HuksKeyUnavailable = 'HuksKeyUnavailable',
  StorageTransient = 'StorageTransient',
  AtomicReplaceConflict = 'AtomicReplaceConflict'
}

/**
 * Errors deliberately contain no state key, file path, plaintext, or platform
 * error message. Callers can use the typed flags to decide whether to retry or
 * offer an explicit destructive reset.
 */
export class SecureStoreError extends Error {
  readonly code: SecureStoreErrorCode;
  readonly retryable: boolean;
  readonly resetRequired: boolean;

  constructor(code: SecureStoreErrorCode, message: string,
    retryable: boolean = false, resetRequired: boolean = false) {
    super(message);
    this.name = 'SecureStoreError';
    this.code = code;
    this.retryable = retryable;
    this.resetRequired = resetRequired;
  }
}

export interface SecureStore {
  isAvailable(): boolean;
  listKeys(): Promise<string[]>;
  readState(key: string): Promise<Uint8Array>;
  writeState(key: string, value: Uint8Array): Promise<void>;
  deleteState(key: string): Promise<void>;
  atomicReplace(key: string, expectedValue: Uint8Array,
    replacement: Uint8Array): Promise<void>;
  resetState(key: string): Promise<void>;

  // Compatibility aliases for the original P0 boundary.
  set(key: string, value: Uint8Array): Promise<void>;
  get(key: string): Promise<Uint8Array>;
  remove(key: string): Promise<void>;
}

export interface SecureStateStorageBackend {
  listKeys(): Promise<string[]>;
  read(key: string): Promise<Uint8Array | undefined>;
  writeAtomically(key: string, value: Uint8Array): Promise<void>;
  remove(key: string): Promise<void>;
}

export class SecureStateSealResult {
  readonly ciphertext: Uint8Array;
  readonly tag: Uint8Array;

  constructor(ciphertext: Uint8Array, tag: Uint8Array) {
    this.ciphertext = ciphertext;
    this.tag = tag;
  }
}

export interface SecureStateAead {
  /**
   * Implementations may create a master key only when no encrypted state
   * exists. A missing key alongside existing blobs must fail closed.
   */
  prepareForWrite(hasExistingState: boolean): Promise<void>;
  seal(plaintext: Uint8Array, nonce: Uint8Array,
    associatedData: Uint8Array): Promise<SecureStateSealResult>;
  open(ciphertext: Uint8Array, tag: Uint8Array, nonce: Uint8Array,
    associatedData: Uint8Array): Promise<Uint8Array>;
}

export interface SecureRandomSource {
  randomBytes(length: number): Promise<Uint8Array>;
}

class SecureStateEnvelope {
  readonly header: Uint8Array;
  readonly nonce: Uint8Array;
  readonly ciphertext: Uint8Array;
  readonly tag: Uint8Array;

  constructor(header: Uint8Array, nonce: Uint8Array,
    ciphertext: Uint8Array, tag: Uint8Array) {
    this.header = header;
    this.nonce = nonce;
    this.ciphertext = ciphertext;
    this.tag = tag;
  }
}

function copyBytes(value: Uint8Array): Uint8Array {
  const copy: Uint8Array = new Uint8Array(value.length);
  copy.set(value);
  return copy;
}

function sliceBytes(value: Uint8Array, start: number, end: number): Uint8Array {
  const length: number = end - start;
  const copy: Uint8Array = new Uint8Array(length);
  for (let index: number = 0; index < length; index++) {
    copy[index] = value[start + index];
  }
  return copy;
}

function concatenate(parts: Uint8Array[]): Uint8Array {
  let totalLength: number = 0;
  for (let index: number = 0; index < parts.length; index++) {
    totalLength += parts[index].length;
  }
  const result: Uint8Array = new Uint8Array(totalLength);
  let offset: number = 0;
  for (let index: number = 0; index < parts.length; index++) {
    result.set(parts[index], offset);
    offset += parts[index].length;
  }
  return result;
}

function constantTimeEqual(left: Uint8Array, right: Uint8Array): boolean {
  let difference: number = left.length ^ right.length;
  const maximumLength: number = Math.max(left.length, right.length);
  for (let index: number = 0; index < maximumLength; index++) {
    const leftByte: number = index < left.length ? left[index] : 0;
    const rightByte: number = index < right.length ? right[index] : 0;
    difference |= leftByte ^ rightByte;
  }
  return difference === 0;
}

function encodeUtf8(value: string): Uint8Array {
  return new util.TextEncoder().encodeInto(value);
}

function decodeUtf8Strict(value: Uint8Array): string {
  return util.TextDecoder
    .create('utf-8', {
      fatal: true,
      ignoreBOM: true
    })
    .decodeToString(value);
}

function validateKey(key: string): Uint8Array {
  if (key.length === 0 || key.includes('\u0000')) {
    throw new SecureStoreError(
      SecureStoreErrorCode.InvalidKey,
      'Secure state key is invalid');
  }
  const encoded: Uint8Array = encodeUtf8(key);
  if (encoded.length === 0 || encoded.length > MAX_KEY_BYTES) {
    throw new SecureStoreError(
      SecureStoreErrorCode.InvalidKey,
      'Secure state key is invalid');
  }
  try {
    if (decodeUtf8Strict(encoded) !== key) {
      throw new SecureStoreError(
        SecureStoreErrorCode.InvalidKey,
        'Secure state key is invalid');
    }
  } catch (error) {
    if (error instanceof SecureStoreError) {
      throw error;
    }
    throw new SecureStoreError(
      SecureStoreErrorCode.InvalidKey,
      'Secure state key is invalid');
  }
  return encoded;
}

function validateValue(value: Uint8Array): void {
  if (value.length > MAX_STATE_BYTES) {
    throw new SecureStoreError(
      SecureStoreErrorCode.ValueTooLarge,
      'Secure state value exceeds the supported size');
  }
}

function buildHeader(ciphertextLength: number): Uint8Array {
  const header: Uint8Array = new Uint8Array(ENVELOPE_HEADER_BYTES);
  header[0] = MAGIC_0;
  header[1] = MAGIC_1;
  header[2] = MAGIC_2;
  header[3] = MAGIC_3;
  header[4] = ENVELOPE_VERSION;
  header[5] = ENVELOPE_ALGORITHM_AES_GCM;
  header[6] = NONCE_BYTES;
  header[7] = AUTH_TAG_BYTES;
  header[8] = (ciphertextLength >>> 24) & 0xff;
  header[9] = (ciphertextLength >>> 16) & 0xff;
  header[10] = (ciphertextLength >>> 8) & 0xff;
  header[11] = ciphertextLength & 0xff;
  return header;
}

function readUint32BigEndian(value: Uint8Array, offset: number): number {
  return ((value[offset] << 24) >>> 0) +
    (value[offset + 1] << 16) +
    (value[offset + 2] << 8) +
    value[offset + 3];
}

function buildAssociatedData(header: Uint8Array, keyBytes: Uint8Array): Uint8Array {
  const result: Uint8Array = new Uint8Array(header.length + 2 + keyBytes.length);
  result.set(header, 0);
  result[header.length] = (keyBytes.length >>> 8) & 0xff;
  result[header.length + 1] = keyBytes.length & 0xff;
  result.set(keyBytes, header.length + 2);
  return result;
}

function encodeEnvelope(header: Uint8Array, nonce: Uint8Array,
  ciphertext: Uint8Array, tag: Uint8Array): Uint8Array {
  return concatenate([header, nonce, ciphertext, tag]);
}

function decodeEnvelope(raw: Uint8Array): SecureStateEnvelope {
  if (raw.length < ENVELOPE_HEADER_BYTES + NONCE_BYTES + AUTH_TAG_BYTES ||
    raw.length > MAX_ENVELOPE_BYTES) {
    throw new SecureStoreError(
      SecureStoreErrorCode.Corrupt,
      'Secure state envelope is corrupt',
      false,
      true);
  }
  if (raw[0] !== MAGIC_0 || raw[1] !== MAGIC_1 ||
    raw[2] !== MAGIC_2 || raw[3] !== MAGIC_3) {
    throw new SecureStoreError(
      SecureStoreErrorCode.Corrupt,
      'Secure state envelope is corrupt',
      false,
      true);
  }
  if (raw[4] !== ENVELOPE_VERSION ||
    raw[5] !== ENVELOPE_ALGORITHM_AES_GCM) {
    throw new SecureStoreError(
      SecureStoreErrorCode.UnsupportedVersion,
      'Secure state envelope version is unsupported',
      false,
      true);
  }
  if (raw[6] !== NONCE_BYTES || raw[7] !== AUTH_TAG_BYTES) {
    throw new SecureStoreError(
      SecureStoreErrorCode.Corrupt,
      'Secure state envelope is corrupt',
      false,
      true);
  }

  const ciphertextLength: number = readUint32BigEndian(raw, 8);
  if (ciphertextLength > MAX_STATE_BYTES) {
    throw new SecureStoreError(
      SecureStoreErrorCode.Corrupt,
      'Secure state envelope is corrupt',
      false,
      true);
  }
  const expectedLength: number =
    ENVELOPE_HEADER_BYTES + NONCE_BYTES + ciphertextLength + AUTH_TAG_BYTES;
  if (raw.length !== expectedLength) {
    throw new SecureStoreError(
      SecureStoreErrorCode.Corrupt,
      'Secure state envelope is corrupt',
      false,
      true);
  }

  const nonceOffset: number = ENVELOPE_HEADER_BYTES;
  const ciphertextOffset: number = nonceOffset + NONCE_BYTES;
  const tagOffset: number = ciphertextOffset + ciphertextLength;
  return new SecureStateEnvelope(
    sliceBytes(raw, 0, ENVELOPE_HEADER_BYTES),
    sliceBytes(raw, nonceOffset, ciphertextOffset),
    sliceBytes(raw, ciphertextOffset, tagOffset),
    sliceBytes(raw, tagOffset, expectedLength));
}

/**
 * Logical keys are encoded reversibly instead of being used as paths. The
 * codec is exported so filename compatibility can be regression tested.
 */
export class SecureStateFileNameCodec {
  static encode(key: string): string {
    const keyBytes: Uint8Array = validateKey(key);
    let hex: string = '';
    for (let index: number = 0; index < keyBytes.length; index++) {
      const value: number = keyBytes[index];
      const high: number = (value >>> 4) & 0x0f;
      const low: number = value & 0x0f;
      hex += SecureStateFileNameCodec.hexCharacter(high);
      hex += SecureStateFileNameCodec.hexCharacter(low);
    }
    return FILE_PREFIX + hex + FILE_SUFFIX;
  }

  static decode(fileName: string): string | undefined {
    if (fileName.endsWith(TEMP_FILE_SUFFIX)) {
      return undefined;
    }
    if (!fileName.startsWith(VERSIONED_FILE_PREFIX)) {
      return undefined;
    }
    if (!fileName.startsWith(FILE_PREFIX) || !fileName.endsWith(FILE_SUFFIX)) {
      throw new SecureStoreError(
        SecureStoreErrorCode.UnsupportedVersion,
        'Secure state filename version is unsupported',
        false,
        true);
    }
    const hex: string =
      fileName.substring(FILE_PREFIX.length, fileName.length - FILE_SUFFIX.length);
    if (hex.length === 0 || (hex.length & 1) !== 0 ||
      hex.length > MAX_KEY_BYTES * 2) {
      throw new SecureStoreError(
        SecureStoreErrorCode.Corrupt,
        'Secure state filename is corrupt',
        false,
        true);
    }

    const bytes: Uint8Array = new Uint8Array(hex.length / 2);
    for (let index: number = 0; index < bytes.length; index++) {
      const high: number =
        SecureStateFileNameCodec.hexValue(hex.charCodeAt(index * 2));
      const low: number =
        SecureStateFileNameCodec.hexValue(hex.charCodeAt(index * 2 + 1));
      if (high < 0 || low < 0) {
        throw new SecureStoreError(
          SecureStoreErrorCode.Corrupt,
          'Secure state filename is corrupt',
          false,
          true);
      }
      bytes[index] = (high << 4) | low;
    }

    let key: string = '';
    try {
      key = decodeUtf8Strict(bytes);
    } catch (error) {
      throw new SecureStoreError(
        SecureStoreErrorCode.Corrupt,
        'Secure state filename is corrupt',
        false,
        true);
    }
    const canonical: string = SecureStateFileNameCodec.encode(key);
    if (canonical !== fileName) {
      throw new SecureStoreError(
        SecureStoreErrorCode.Corrupt,
        'Secure state filename is corrupt',
        false,
        true);
    }
    return key;
  }

  private static hexCharacter(value: number): string {
    if (value < 10) {
      return String.fromCharCode(0x30 + value);
    }
    return String.fromCharCode(0x61 + value - 10);
  }

  private static hexValue(value: number): number {
    if (value >= 0x30 && value <= 0x39) {
      return value - 0x30;
    }
    if (value >= 0x61 && value <= 0x66) {
      return value - 0x61 + 10;
    }
    return -1;
  }
}

export class EncryptedSecureStore implements SecureStore {
  private readonly storage: SecureStateStorageBackend;
  private readonly aead: SecureStateAead;
  private readonly random: SecureRandomSource;
  private operationTail: Promise<void> = Promise.resolve();

  constructor(storage: SecureStateStorageBackend, aead: SecureStateAead,
    random: SecureRandomSource) {
    this.storage = storage;
    this.aead = aead;
    this.random = random;
  }

  isAvailable(): boolean {
    return true;
  }

  listKeys(): Promise<string[]> {
    return this.serialize(async (): Promise<string[]> => {
      const keys: string[] = await this.storage.listKeys();
      keys.sort();
      return keys;
    });
  }

  readState(key: string): Promise<Uint8Array> {
    return this.serialize(async (): Promise<Uint8Array> => {
      const keyBytes: Uint8Array = validateKey(key);
      return this.readInternal(key, keyBytes);
    });
  }

  writeState(key: string, value: Uint8Array): Promise<void> {
    return this.serialize(async (): Promise<void> => {
      const keyBytes: Uint8Array = validateKey(key);
      validateValue(value);
      const existing: Uint8Array | undefined = await this.storage.read(key);
      if (existing !== undefined) {
        // Authenticate before replacing; unreadable identity state is preserved.
        await this.decryptEnvelope(existing, keyBytes);
      } else {
        const keys: string[] = await this.storage.listKeys();
        await this.aead.prepareForWrite(keys.length > 0);
      }
      await this.writeInternal(key, keyBytes, value);
    });
  }

  deleteState(key: string): Promise<void> {
    return this.serialize(async (): Promise<void> => {
      const keyBytes: Uint8Array = validateKey(key);
      const existing: Uint8Array | undefined = await this.storage.read(key);
      if (existing === undefined) {
        return;
      }
      // Normal deletion also authenticates first. resetState is the explicit
      // recovery path for state that cannot be authenticated.
      await this.decryptEnvelope(existing, keyBytes);
      await this.storage.remove(key);
    });
  }

  atomicReplace(key: string, expectedValue: Uint8Array,
    replacement: Uint8Array): Promise<void> {
    return this.serialize(async (): Promise<void> => {
      const keyBytes: Uint8Array = validateKey(key);
      validateValue(expectedValue);
      validateValue(replacement);
      const existing: Uint8Array | undefined = await this.storage.read(key);
      if (existing === undefined) {
        throw new SecureStoreError(
          SecureStoreErrorCode.Missing,
          'Secure state is missing');
      }
      const current: Uint8Array =
        await this.decryptEnvelope(existing, keyBytes);
      if (!constantTimeEqual(current, expectedValue)) {
        throw new SecureStoreError(
          SecureStoreErrorCode.AtomicReplaceConflict,
          'Secure state changed before atomic replacement');
      }
      await this.writeInternal(key, keyBytes, replacement);
    });
  }

  resetState(key: string): Promise<void> {
    return this.serialize(async (): Promise<void> => {
      validateKey(key);
      await this.storage.remove(key);
    });
  }

  set(key: string, value: Uint8Array): Promise<void> {
    return this.writeState(key, value);
  }

  get(key: string): Promise<Uint8Array> {
    return this.readState(key);
  }

  remove(key: string): Promise<void> {
    return this.deleteState(key);
  }

  private async readInternal(key: string,
    keyBytes: Uint8Array): Promise<Uint8Array> {
    const raw: Uint8Array | undefined = await this.storage.read(key);
    if (raw === undefined) {
      throw new SecureStoreError(
        SecureStoreErrorCode.Missing,
        'Secure state is missing');
    }
    return this.decryptEnvelope(raw, keyBytes);
  }

  private async decryptEnvelope(raw: Uint8Array,
    keyBytes: Uint8Array): Promise<Uint8Array> {
    const envelope: SecureStateEnvelope = decodeEnvelope(raw);
    const associatedData: Uint8Array =
      buildAssociatedData(envelope.header, keyBytes);
    const plaintext: Uint8Array = await this.aead.open(
      envelope.ciphertext,
      envelope.tag,
      envelope.nonce,
      associatedData);
    if (plaintext.length !== envelope.ciphertext.length) {
      throw new SecureStoreError(
        SecureStoreErrorCode.Corrupt,
        'Secure state authentication failed',
        false,
        true);
    }
    return copyBytes(plaintext);
  }

  private async writeInternal(key: string, keyBytes: Uint8Array,
    value: Uint8Array): Promise<void> {
    const nonce: Uint8Array = await this.random.randomBytes(NONCE_BYTES);
    if (nonce.length !== NONCE_BYTES) {
      throw new SecureStoreError(
        SecureStoreErrorCode.HuksUnavailable,
        'Secure random source returned an invalid nonce');
    }
    const header: Uint8Array = buildHeader(value.length);
    const associatedData: Uint8Array = buildAssociatedData(header, keyBytes);
    const sealed: SecureStateSealResult =
      await this.aead.seal(copyBytes(value), copyBytes(nonce), associatedData);
    if (sealed.ciphertext.length !== value.length ||
      sealed.tag.length !== AUTH_TAG_BYTES) {
      throw new SecureStoreError(
        SecureStoreErrorCode.HuksUnavailable,
        'Secure state encryption returned an invalid result');
    }
    const encoded: Uint8Array =
      encodeEnvelope(header, nonce, sealed.ciphertext, sealed.tag);
    await this.storage.writeAtomically(key, encoded);
  }

  private serialize<T>(operation: () => Promise<T>): Promise<T> {
    const result: Promise<T> =
      this.operationTail.then(operation, operation);
    this.operationTail = result.then(
      (): void => {
      },
      (): void => {
      });
    return result;
  }
}

export class UnavailableSecureStore implements SecureStore {
  isAvailable(): boolean {
    return false;
  }

  listKeys(): Promise<string[]> {
    return Promise.reject(this.unavailable('list'));
  }

  readState(key: string): Promise<Uint8Array> {
    return Promise.reject(this.unavailable('read'));
  }

  writeState(key: string, value: Uint8Array): Promise<void> {
    return Promise.reject(this.unavailable('write'));
  }

  deleteState(key: string): Promise<void> {
    return Promise.reject(this.unavailable('delete'));
  }

  atomicReplace(key: string, expectedValue: Uint8Array,
    replacement: Uint8Array): Promise<void> {
    return Promise.reject(this.unavailable('replace'));
  }

  resetState(key: string): Promise<void> {
    return Promise.reject(this.unavailable('reset'));
  }

  set(key: string, value: Uint8Array): Promise<void> {
    return this.writeState(key, value);
  }

  get(key: string): Promise<Uint8Array> {
    return this.readState(key);
  }

  remove(key: string): Promise<void> {
    return this.deleteState(key);
  }

  private unavailable(operation: string): SecureStoreError {
    return new SecureStoreError(
      SecureStoreErrorCode.HuksUnavailable,
      'Secure state ' + operation +
      ' is unavailable; refusing to continue without a HUKS-backed store');
  }
}

class CryptoFrameworkRandomSource implements SecureRandomSource {
  async randomBytes(length: number): Promise<Uint8Array> {
    try {
      const random: cryptoFramework.Random = cryptoFramework.createRandom();
      const result: cryptoFramework.DataBlob =
        await random.generateRandom(length);
      return copyBytes(result.data);
    } catch (error) {
      throw new SecureStoreError(
        SecureStoreErrorCode.HuksTransient,
        'Secure random generation failed',
        true);
    }
  }
}

class HuksAesGcm implements SecureStateAead {
  async prepareForWrite(hasExistingState: boolean): Promise<void> {
    if (await this.masterKeyExists()) {
      return;
    }
    if (hasExistingState) {
      throw new SecureStoreError(
        SecureStoreErrorCode.HuksKeyUnavailable,
        'Encrypted state exists but its HUKS key is unavailable',
        false,
        true);
    }

    try {
      await huks.generateKeyItem(MASTER_KEY_ALIAS, {
        properties: this.generationProperties()
      });
    } catch (error) {
      // Another store instance may have won the creation race.
      try {
        if (await this.masterKeyExists()) {
          return;
        }
      } catch (checkError) {
      }
      throw normalizeHuksError(error as BusinessError, false);
    }
  }

  async seal(plaintext: Uint8Array, nonce: Uint8Array,
    associatedData: Uint8Array): Promise<SecureStateSealResult> {
    if (!await this.masterKeyExists()) {
      throw new SecureStoreError(
        SecureStoreErrorCode.HuksKeyUnavailable,
        'The HUKS master key is unavailable',
        false,
        true);
    }
    const properties: huks.HuksParam[] =
      this.operationProperties(
        huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_ENCRYPT,
        nonce,
        associatedData);
    const output: Uint8Array =
      await this.runSession(plaintext, properties, false);
    if (output.length !== plaintext.length + AUTH_TAG_BYTES) {
      throw new SecureStoreError(
        SecureStoreErrorCode.HuksUnavailable,
        'HUKS encryption returned an invalid result');
    }
    return new SecureStateSealResult(
      sliceBytes(output, 0, plaintext.length),
      sliceBytes(output, plaintext.length, output.length));
  }

  async open(ciphertext: Uint8Array, tag: Uint8Array, nonce: Uint8Array,
    associatedData: Uint8Array): Promise<Uint8Array> {
    if (!await this.masterKeyExists()) {
      throw new SecureStoreError(
        SecureStoreErrorCode.HuksKeyUnavailable,
        'The HUKS master key is unavailable',
        false,
        true);
    }
    const properties: huks.HuksParam[] =
      this.operationProperties(
        huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_DECRYPT,
        nonce,
        associatedData);
    properties.push({
      tag: huks.HuksTag.HUKS_TAG_AE_TAG,
      value: copyBytes(tag)
    });
    return this.runSession(ciphertext, properties, true);
  }

  private async masterKeyExists(): Promise<boolean> {
    try {
      return await huks.hasKeyItem(MASTER_KEY_ALIAS, {
        properties: []
      });
    } catch (error) {
      throw normalizeHuksError(error as BusinessError, false);
    }
  }

  private generationProperties(): huks.HuksParam[] {
    return [
      {
        tag: huks.HuksTag.HUKS_TAG_ALGORITHM,
        value: huks.HuksCryptoAlg.HUKS_ALG_AES
      },
      {
        tag: huks.HuksTag.HUKS_TAG_PURPOSE,
        value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_ENCRYPT |
          huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_DECRYPT
      },
      {
        tag: huks.HuksTag.HUKS_TAG_KEY_SIZE,
        value: huks.HuksKeySize.HUKS_AES_KEY_SIZE_256
      },
      {
        tag: huks.HuksTag.HUKS_TAG_BLOCK_MODE,
        value: huks.HuksCipherMode.HUKS_MODE_GCM
      },
      {
        tag: huks.HuksTag.HUKS_TAG_PADDING,
        value: huks.HuksKeyPadding.HUKS_PADDING_NONE
      },
      {
        tag: huks.HuksTag.HUKS_TAG_DIGEST,
        value: huks.HuksKeyDigest.HUKS_DIGEST_NONE
      },
      {
        tag: huks.HuksTag.HUKS_TAG_AUTH_STORAGE_LEVEL,
        value: huks.HuksAuthStorageLevel.HUKS_AUTH_STORAGE_LEVEL_CE
      }
    ];
  }

  private operationProperties(purpose: huks.HuksKeyPurpose,
    nonce: Uint8Array, associatedData: Uint8Array): huks.HuksParam[] {
    return [
      {
        tag: huks.HuksTag.HUKS_TAG_ALGORITHM,
        value: huks.HuksCryptoAlg.HUKS_ALG_AES
      },
      {
        tag: huks.HuksTag.HUKS_TAG_PURPOSE,
        value: purpose
      },
      {
        tag: huks.HuksTag.HUKS_TAG_KEY_SIZE,
        value: huks.HuksKeySize.HUKS_AES_KEY_SIZE_256
      },
      {
        tag: huks.HuksTag.HUKS_TAG_BLOCK_MODE,
        value: huks.HuksCipherMode.HUKS_MODE_GCM
      },
      {
        tag: huks.HuksTag.HUKS_TAG_PADDING,
        value: huks.HuksKeyPadding.HUKS_PADDING_NONE
      },
      {
        tag: huks.HuksTag.HUKS_TAG_DIGEST,
        value: huks.HuksKeyDigest.HUKS_DIGEST_NONE
      },
      {
        tag: huks.HuksTag.HUKS_TAG_NONCE,
        value: copyBytes(nonce)
      },
      {
        tag: huks.HuksTag.HUKS_TAG_ASSOCIATED_DATA,
        value: copyBytes(associatedData)
      }
    ];
  }

  private async runSession(input: Uint8Array,
    properties: huks.HuksParam[], decrypting: boolean): Promise<Uint8Array> {
    let session: huks.HuksSessionHandle | undefined = undefined;
    let finished: boolean = false;
    try {
      session = await huks.initSession(MASTER_KEY_ALIAS, {
        properties: properties
      });
      const outputs: Uint8Array[] = [];
      let offset: number = 0;
      while (input.length - offset > HUKS_CHUNK_BYTES) {
        const chunk: Uint8Array =
          sliceBytes(input, offset, offset + HUKS_CHUNK_BYTES);
        const updated: huks.HuksReturnResult =
          await huks.updateSession(session.handle, {
            properties: [],
            inData: chunk
          });
        if (updated.outData !== undefined && updated.outData.length > 0) {
          outputs.push(copyBytes(updated.outData));
        }
        offset += chunk.length;
      }
      const finalChunk: Uint8Array =
        sliceBytes(input, offset, input.length);
      const completed: huks.HuksReturnResult =
        await huks.finishSession(session.handle, {
          properties: [],
          inData: finalChunk
        });
      finished = true;
      if (completed.outData !== undefined && completed.outData.length > 0) {
        outputs.push(copyBytes(completed.outData));
      }
      return concatenate(outputs);
    } catch (error) {
      if (session !== undefined && !finished) {
        try {
          await huks.abortSession(session.handle, {
            properties: []
          });
        } catch (abortError) {
        }
      }
      if (error instanceof SecureStoreError) {
        throw error;
      }
      throw normalizeHuksError(error as BusinessError, decrypting);
    }
  }
}

function normalizeHuksError(error: BusinessError,
  decrypting: boolean): SecureStoreError {
  const code: number = error.code;
  if (decrypting && code === 12000006) {
    return new SecureStoreError(
      SecureStoreErrorCode.Corrupt,
      'Secure state authentication failed',
      false,
      true);
  }
  if (code === 12000011 || code === 12000013 || code === 12000007) {
    return new SecureStoreError(
      SecureStoreErrorCode.HuksKeyUnavailable,
      'The HUKS master key is unavailable',
      false,
      true);
  }
  if (code === 12000004 || code === 12000005 || code === 12000008 ||
    code === 12000009 || code === 12000010 || code === 12000012 ||
    code === 12000014 || code === 12000015 || code === 12000024) {
    return new SecureStoreError(
      SecureStoreErrorCode.HuksTransient,
      'HUKS operation failed temporarily',
      true);
  }
  return new SecureStoreError(
    SecureStoreErrorCode.HuksUnavailable,
    'HUKS operation is unavailable');
}

class PrivateFileStorageBackend implements SecureStateStorageBackend {
  private readonly directory: string;

  constructor(filesDirectory: string) {
    this.directory = filesDirectory + '/' + STORE_DIRECTORY;
  }

  async listKeys(): Promise<string[]> {
    await this.ensureDirectory();
    try {
      const fileNames: string[] = await fs.listFile(this.directory);
      const keys: string[] = [];
      for (let index: number = 0; index < fileNames.length; index++) {
        const decoded: string | undefined =
          SecureStateFileNameCodec.decode(fileNames[index]);
        if (decoded !== undefined) {
          keys.push(decoded);
        }
      }
      keys.sort();
      return keys;
    } catch (error) {
      if (error instanceof SecureStoreError) {
        throw error;
      }
      throw storageFailure();
    }
  }

  async read(key: string): Promise<Uint8Array | undefined> {
    await this.ensureDirectory();
    const path: string =
      this.directory + '/' + SecureStateFileNameCodec.encode(key);
    let size: number = 0;
    try {
      const status: fs.Stat = await fs.stat(path);
      size = status.size;
    } catch (error) {
      if ((error as BusinessError).code === FILE_NOT_FOUND) {
        return undefined;
      }
      throw storageFailure();
    }
    if (size < 0 || size > MAX_ENVELOPE_BYTES) {
      throw new SecureStoreError(
        SecureStoreErrorCode.Corrupt,
        'Secure state envelope is corrupt',
        false,
        true);
    }

    let file: fs.File | undefined = undefined;
    try {
      file = await fs.open(path, fs.OpenMode.READ_ONLY);
      const result: Uint8Array = new Uint8Array(size);
      let offset: number = 0;
      while (offset < size) {
        const length: number = Math.min(IO_CHUNK_BYTES, size - offset);
        const buffer: ArrayBuffer = new ArrayBuffer(length);
        const count: number = await fs.read(file.fd, buffer);
        if (count <= 0) {
          throw new SecureStoreError(
            SecureStoreErrorCode.Corrupt,
            'Secure state envelope is truncated',
            false,
            true);
        }
        result.set(new Uint8Array(buffer, 0, count), offset);
        offset += count;
      }
      return result;
    } catch (error) {
      if (error instanceof SecureStoreError) {
        throw error;
      }
      if ((error as BusinessError).code === FILE_NOT_FOUND) {
        return undefined;
      }
      throw storageFailure();
    } finally {
      if (file !== undefined) {
        try {
          await fs.close(file);
        } catch (closeError) {
        }
      }
    }
  }

  async writeAtomically(key: string, value: Uint8Array): Promise<void> {
    await this.ensureDirectory();
    const targetPath: string =
      this.directory + '/' + SecureStateFileNameCodec.encode(key);
    const temporaryPath: string = targetPath + TEMP_FILE_SUFFIX;
    let file: fs.File | undefined = undefined;
    try {
      file = await fs.open(
        temporaryPath,
        fs.OpenMode.WRITE_ONLY | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      let offset: number = 0;
      while (offset < value.length) {
        const end: number =
          Math.min(value.length, offset + IO_CHUNK_BYTES);
        const chunk: Uint8Array = sliceBytes(value, offset, end);
        const count: number = await fs.write(file.fd, chunk.buffer);
        if (count <= 0) {
          throw storageFailure();
        }
        offset += count;
      }
      await fs.fsync(file.fd);
      await fs.close(file);
      file = undefined;
      // Same-directory rename is the commit point. Until it succeeds, the
      // previously authenticated target remains untouched.
      await fs.rename(temporaryPath, targetPath);
    } catch (error) {
      if (file !== undefined) {
        try {
          await fs.close(file);
        } catch (closeError) {
        }
      }
      try {
        await fs.unlink(temporaryPath);
      } catch (unlinkError) {
      }
      if (error instanceof SecureStoreError) {
        throw error;
      }
      throw storageFailure();
    }
  }

  async remove(key: string): Promise<void> {
    await this.ensureDirectory();
    const path: string =
      this.directory + '/' + SecureStateFileNameCodec.encode(key);
    try {
      await fs.unlink(path);
    } catch (error) {
      if ((error as BusinessError).code === FILE_NOT_FOUND) {
        return;
      }
      throw storageFailure();
    }
  }

  private async ensureDirectory(): Promise<void> {
    try {
      const status: fs.Stat = await fs.stat(this.directory);
      if (!status.isDirectory()) {
        throw storageFailure();
      }
      return;
    } catch (error) {
      if (error instanceof SecureStoreError) {
        throw error;
      }
      if ((error as BusinessError).code !== FILE_NOT_FOUND) {
        throw storageFailure();
      }
    }

    try {
      await fs.mkdir(this.directory, true);
    } catch (error) {
      if ((error as BusinessError).code !== FILE_ALREADY_EXISTS) {
        throw storageFailure();
      }
      try {
        const status: fs.Stat = await fs.stat(this.directory);
        if (!status.isDirectory()) {
          throw storageFailure();
        }
      } catch (verificationError) {
        if (verificationError instanceof SecureStoreError) {
          throw verificationError;
        }
        throw storageFailure();
      }
    }
  }
}

function storageFailure(): SecureStoreError {
  return new SecureStoreError(
    SecureStoreErrorCode.StorageTransient,
    'Private secure-state storage operation failed',
    true);
}

/**
 * Production secure store for app-private Tailscale state.
 *
 * The HUKS AES-256 master key is non-exportable. Each state value receives a
 * fresh 96-bit nonce and an authenticated, versioned envelope. File writes use
 * fsync plus same-directory rename so a failed replacement preserves the last
 * authenticated value.
 */
export class HuksSecureStore extends EncryptedSecureStore {
  constructor(context: common.Context) {
    super(
      new PrivateFileStorageBackend(context.filesDir),
      new HuksAesGcm(),
      new CryptoFrameworkRandomSource());
  }
}
