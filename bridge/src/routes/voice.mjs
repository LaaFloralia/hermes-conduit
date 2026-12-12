// Voice requires opt-in scopes: `voice:polish` for polish, summarize and
// keyboard candidates, `voice:transcribe` for PCM. Only polish and summary
// accept a model choice, and only from the allowlist. Unknown fields are
// rejected so this cannot serve as a general model proxy.
//
// None of these requests is idempotent. The access log and idempotency ledger
// never see the request body or worker output; errors use fixed strings.

import { chmodSync, closeSync, existsSync, mkdirSync, openSync, readFileSync, renameSync, rmSync, statSync, writeSync, fsyncSync } from 'node:fs';
import { homedir, tmpdir } from 'node:os';
import { join } from 'node:path';
import {
  VOICE_POLISH_MAX_CHARS,
  VOICE_REQUEST_TIMEOUT_MS,
  VOICE_TRANSCRIBE_BODY_LIMIT_BYTES,
  VOICE_TRANSCRIBE_MAX_BYTES,
  VOICE_TRANSCRIBE_SAMPLE_RATE,
} from '../config.mjs';
import { BridgeError, badRequest } from '../errors.mjs';
import {
  CANDIDATES_TIMEOUT_MS, VoiceWorkerError, candidateStringWithinLimit, validCandidateItems,
} from '../voice/worker.mjs';

const DEFAULT_POLISH_MODEL = 'cf-gemma-4-26b-a4b';
const DEFAULT_SUMMARY_MODEL = 'cf-gemma-4-26b-a4b';
const TIDY_MODELS = new Set([DEFAULT_POLISH_MODEL]);
const SUMMARY_MAX_CHARS = 2000;
const TRANSCRIBE_MODEL = 'haas-ja-v1.0-q8_0';
const COLAB_SUMMARY_MODEL = 'colab-gemma-4-26b-a4b';
const RETIRED_POLISH_MODELS = new Set([
  'gemini-4-hydrogen',
  'cf-deepseek-v4.1-flash',
  'deepseek-v4.1-flash', 'mac-deepseek', 'mac-haas', 'gpt-6-luna', 'gpt-6.1-terra', 'qwen3-4b', 'mac-local', 'mac-qwen3',
]);
const REPLY_MODEL = /^[a-z0-9.\-]{1,40}$/;
const LANGUAGES = new Set(['ja', 'zh', 'en', 'auto']);
const TRANSLATE_LANGUAGES = new Set(['en', 'ja', 'zh', 'zh-Hant', 'ko', 'es', 'fr', 'de', 'ru', 'pt', 'it', 'ar']);
const TRANSLATE_PROVIDERS = new Set(['google-translate']);
const DEFAULT_TRANSLATE_PROVIDER = 'google-translate';
const DEFAULT_TRANSLATE_MODEL = 'google-translate-v3';
const TRANSLATE_FIELDS = new Set(['text', 'targetLanguage', 'sourceLanguage', 'provider', 'consentGranted']);
const DETECTED_LANG = /^[A-Za-z]{2,3}(?:-[A-Za-z0-9]{2,8})*$/;
// The recogniser is Japanese-only; accepting another language would silently
// transcribe with the wrong model.
const TRANSCRIBE_LANGUAGES = new Set(['ja']);
const POLISH_FIELDS = new Set(['text', 'language', 'model']);
const SUMMARY_FIELDS = new Set([...POLISH_FIELDS, 'publicSummary']);
const TRANSCRIBE_FIELDS = new Set(['pcm16', 'sampleRate', 'language', 'model', 'vocabulary']);
// Speech models the worker can run (Haas default + Gemini Transcribe 1 / Live 1; legacy Hydrogen IDs stay wire-accepted and map to local Haas in worker).
const TRANSCRIBE_MODELS = new Set([
  'haas-ja-v1.0-q8_0', 'gemini-4-hydrogen',
  'gemini-transcribe-1', 'gemini-transcribe-live-1',
  'mac-haas-local', 'mac-haas',
]);
const RETIRED_TRANSCRIBE_MODELS = new Set(['mac-lfm3', 'mac-whisper']);
const VOCABULARY_MAX_ITEMS = 40;
const VOCABULARY_MAX_UTF16 = 80;
const CANDIDATES_FIELDS = new Set(['reading', 'candidates']);
// Same allowed scalars as WorkerProtocol.swift: kana and ASCII/full-width romaji.
const INVALID_READING = /[^A-Za-z\u3041-\u3096\u3099-\u309f\u30a1-\u30fa\u30fc-\u30ff\uff21-\uff3a\uff41-\uff5a\uff66-\uff9f]/u;
const INVALID_CANDIDATE = /[\p{Cc}\p{Cf}\p{Cs}\p{Zl}\p{Zp}]/u;
const BASE64 = /^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$/;

function parseObject(rawBody, allowed) {
  if (rawBody === undefined || rawBody.length === 0) {
    throw badRequest('payload_invalid', 'request body must be a JSON object');
  }
  let payload;
  try {
    payload = JSON.parse(rawBody.toString('utf8'));
  } catch {
    throw badRequest('payload_invalid', 'request body is not valid JSON');
  }
  if (payload === null || typeof payload !== 'object' || Array.isArray(payload)) {
    throw badRequest('payload_invalid', 'request body must be a JSON object');
  }
  for (const key of Object.keys(payload)) {
    if (!allowed.has(key)) {
      // The key is not echoed either: a malformed client could put the
      // transcript itself in a field name, and errors must stay body-free.
      throw badRequest('payload_invalid', 'request body contains unsupported fields');
    }
  }
  return payload;
}

function validatePolish(payload, maxChars, summary = false) {
  const { text, publicSummary } = payload;
  const taskDefault = summary ? DEFAULT_SUMMARY_MODEL : DEFAULT_POLISH_MODEL;
  let model = RETIRED_POLISH_MODELS.has(payload.model) ? taskDefault : payload.model;
  if (publicSummary !== undefined && (publicSummary !== true || model !== COLAB_SUMMARY_MODEL || !summary)) {
    throw badRequest('payload_invalid', 'publicSummary requires an explicit Colab summary');
  }
  if (summary && model === COLAB_SUMMARY_MODEL && publicSummary !== true) model = taskDefault;
  if (model !== undefined && !TIDY_MODELS.has(model) && !(summary && model === COLAB_SUMMARY_MODEL)) {
    throw badRequest('payload_invalid', 'model is not supported');
  }
  if (typeof text !== 'string') {
    throw badRequest('payload_invalid', 'text must be a string');
  }
  if (text.trim().length === 0) {
    throw badRequest('payload_invalid', 'text must not be empty');
  }
  // Counted in UTF-16 code units (`String.length`) to match the iOS client and
  // the worker; spreading into code points would let the app and the Bridge
  // disagree on where 4,000 ends.
  if (text.length > maxChars) {
    throw badRequest('text_too_long', `text must be at most ${maxChars} characters`);
  }
  const language = payload.language ?? 'ja';
  if (typeof language !== 'string' || !LANGUAGES.has(language)) {
    throw badRequest('payload_invalid', 'language must be one of ja, zh, en, auto');
  }
  return { text, language, ...(model !== undefined ? { model } : {}), ...(publicSummary === true ? { publicSummary } : {}) };
}

function validateTranslate(payload, maxChars) {
  const { text, targetLanguage, sourceLanguage, provider, consentGranted } = payload;
  if (consentGranted !== true) {
    throw badRequest('consent_required', 'explicit Google Translate consent is required');
  }
  if (provider !== undefined && (typeof provider !== 'string' || !TRANSLATE_PROVIDERS.has(provider))) {
    throw badRequest('payload_invalid', 'provider is not supported');
  }
  if (typeof text !== 'string') {
    throw badRequest('payload_invalid', 'text must be a string');
  }
  if (text.trim().length === 0) {
    throw badRequest('payload_invalid', 'text must not be empty');
  }
  if (text.length > maxChars) {
    throw badRequest('text_too_long', `text must be at most ${maxChars} characters`);
  }
  if (typeof targetLanguage !== 'string' || !TRANSLATE_LANGUAGES.has(targetLanguage)) {
    throw badRequest('payload_invalid', 'targetLanguage is not supported');
  }
  const normalizedSource = sourceLanguage ?? 'auto';
  if (typeof normalizedSource !== 'string' || (normalizedSource !== 'auto' && !TRANSLATE_LANGUAGES.has(normalizedSource))) {
    throw badRequest('payload_invalid', 'sourceLanguage is not supported');
  }
  return {
    text,
    targetLanguage,
    sourceLanguage: normalizedSource,
    provider: provider ?? DEFAULT_TRANSLATE_PROVIDER,
    consentGranted: true,
  };
}

function validateCandidates({ reading, candidates = [] }) {
  if (!candidateStringWithinLimit(reading, 32) || reading === '' || INVALID_READING.test(reading)) {
    throw badRequest('payload_invalid', 'reading must be 1 to 32 kana or Latin characters');
  }
  if (!Array.isArray(candidates) || candidates.length > 10 || !candidates.every((item) =>
    candidateStringWithinLimit(item, 40) && item !== '' && !INVALID_CANDIDATE.test(item))) {
    throw badRequest('payload_invalid', 'candidates must be an array of at most 10 strings of 1 to 40 characters without control characters or line breaks');
  }
  return { reading, candidates };
}

// The audio is validated here, not in the worker: the Bridge must refuse an
// oversized or malformed recording before a model process sees it, and the
// base64 must be canonical so two encodings of the same bytes cannot look like
// two different recordings.
function validateTranscribe(payload) {
  const { pcm16 } = payload;
  if (typeof pcm16 !== 'string' || pcm16 === '') {
    throw badRequest('audio_invalid', 'pcm16 must be a non-empty base64 string');
  }
  if (pcm16.length % 4 !== 0 || !BASE64.test(pcm16)) {
    throw badRequest('audio_invalid', 'pcm16 must be canonical base64');
  }
  const bytes = Buffer.from(pcm16, 'base64');
  // Node skips characters it does not understand, so the round trip is the
  // check that the string really is the canonical encoding of its bytes.
  if (bytes.length === 0 || bytes.toString('base64') !== pcm16) {
    throw badRequest('audio_invalid', 'pcm16 must be canonical base64');
  }
  if (bytes.length % 2 !== 0) {
    throw badRequest('audio_invalid', 'pcm16 must be a whole number of 16-bit samples');
  }
  if (bytes.length > VOICE_TRANSCRIBE_MAX_BYTES) {
    throw new BridgeError(400, 'audio_too_large', `pcm16 must be at most ${VOICE_TRANSCRIBE_MAX_BYTES} bytes (25 s at 16 kHz mono)`);
  }
  if (payload.sampleRate !== VOICE_TRANSCRIBE_SAMPLE_RATE) {
    throw badRequest('payload_invalid', `sampleRate must be ${VOICE_TRANSCRIBE_SAMPLE_RATE}`);
  }
  const language = payload.language ?? 'ja';
  if (typeof language !== 'string' || !TRANSCRIBE_LANGUAGES.has(language)) {
    throw badRequest('payload_invalid', 'language must be ja');
  }
  const { vocabulary } = payload;
  const model = RETIRED_TRANSCRIBE_MODELS.has(payload.model) ? 'haas-ja-v1.0-q8_0' : payload.model;
  if (model !== undefined && (typeof model !== 'string' || !TRANSCRIBE_MODELS.has(model))) {
    throw badRequest('payload_invalid', 'model is not supported');
  }
  // Recognition hints from the user dictionary. Counted in UTF-16 code units to
  // match the Swift client; control characters and line breaks are refused so a
  // hint cannot smuggle prompt structure into the worker.
  if (vocabulary !== undefined && (!Array.isArray(vocabulary) || vocabulary.length > VOCABULARY_MAX_ITEMS
    || !vocabulary.every((item) => typeof item === 'string' && item !== '' && item.length <= VOCABULARY_MAX_UTF16
      && !INVALID_CANDIDATE.test(item)))) {
    throw badRequest('payload_invalid', `vocabulary must be an array of at most ${VOCABULARY_MAX_ITEMS} strings of 1 to ${VOCABULARY_MAX_UTF16} characters without control characters or line breaks`);
  }
  const out = { pcm16, sampleRate: payload.sampleRate, language };
  if (model !== undefined) out.model = model;
  if (vocabulary !== undefined && vocabulary.length > 0) out.vocabulary = vocabulary;
  return out;
}


// --- PC-synced dictionaries -------------------------------------------------

const DICTIONARY_SYNC_FIELDS = new Set(['entries', 'tombstones', 'keyboardEntries', 'keyboardTombstones']);
const VOICE_ENTRY_FIELDS = new Set(['id', 'text', 'misheard', 'origin', 'added', 'updatedAt']);
const KEYBOARD_ENTRY_FIELDS = new Set(['id', 'reading', 'surface', 'kind', 'updatedAt', 'createdAt', 'english', 'note', 'deletedAt']);
const TOMBSTONE_FIELDS = new Set(['id', 'deletedAt']);
const VOICE_SYNC_LIMIT = 5_000;
const KEYBOARD_SYNC_LIMIT = 2_000;
const DICTIONARY_BODY_LIMIT_BYTES = 1_200_000;
const SAFE_ID = /^[A-Za-z0-9][A-Za-z0-9_.:-]{0,127}$/;

function defaultVoiceDataDir() {
  // The node test runner must never open the paired Mac's real dictionary.
  if (process.env.NODE_TEST_CONTEXT) return join(tmpdir(), `laa-bridge-voice-test-${process.pid}`);
  return join(homedir(), 'Library', 'Application Support', 'LAA Voice');
}

function dateMs(value) {
  if (typeof value === 'number' && Number.isFinite(value)) return value > 10_000_000_000 ? value : value * 1000;
  if (typeof value === 'string') {
    const parsed = Date.parse(value);
    if (Number.isFinite(parsed)) return parsed;
  }
  return null;
}

function isoDate(ms) {
  return new Date(ms).toISOString();
}

function validText(value, max, { required = true, singleLine = true } = {}) {
  if (typeof value !== 'string' || value.length > max) return false;
  if (required && value.trim() === '') return false;
  if (singleLine && /[\p{Cc}\p{Cf}\p{Cs}\p{Zl}\p{Zp}]/u.test(value)) return false;
  return true;
}

function validId(value) {
  return typeof value === 'string' && SAFE_ID.test(value);
}

function ownFields(value, allowed) {
  return value !== null && typeof value === 'object' && !Array.isArray(value)
    && Object.keys(value).every((key) => allowed.has(key));
}

function cleanTombstone(value) {
  if (!ownFields(value, TOMBSTONE_FIELDS) || !validId(value.id)) return null;
  const deletedAt = dateMs(value.deletedAt);
  return deletedAt === null ? null : { id: value.id, deletedAt };
}

function cleanVoiceEntry(value) {
  if (!ownFields(value, VOICE_ENTRY_FIELDS) || !validId(value.id) || !validText(value.text, 160)) return null;
  const added = dateMs(value.added) ?? dateMs(value.updatedAt);
  const updatedAt = dateMs(value.updatedAt) ?? added;
  if (added === null || updatedAt === null) return null;
  if (value.misheard !== undefined && (!Array.isArray(value.misheard) || value.misheard.length > 12
    || !value.misheard.every((item) => validText(item, 160)))) return null;
  if (![undefined, 'manual', 'learned'].includes(value.origin)) return null;
  return {
    id: value.id,
    text: value.text,
    misheard: value.misheard ?? [],
    origin: value.origin ?? 'manual',
    added: isoDate(added),
    updatedAt: isoDate(updatedAt),
  };
}

function cleanKeyboardEntry(value) {
  if (!ownFields(value, KEYBOARD_ENTRY_FIELDS) || !validId(value.id)
    || !validText(value.reading, 40) || !validText(value.surface, 120)) return null;
  const updatedAt = dateMs(value.updatedAt);
  if (updatedAt === null) return null;
  if (value.kind !== undefined && !validText(value.kind, 32)) return null;
  if (value.english !== undefined && !validText(value.english, 120, { required: false })) return null;
  if (value.note !== undefined && !validText(value.note, 240, { required: false })) return null;
  const createdAt = dateMs(value.createdAt);
  const deletedAt = dateMs(value.deletedAt);
  // Active rows may carry an explicit null deletedAt from older writers; a real
  // deletion belongs in the tombstone list and is not an active row.
  if (deletedAt !== null) return null;
  const out = {
    id: value.id,
    reading: value.reading,
    surface: value.surface,
    kind: value.kind ?? 'word',
    updatedAt: isoDate(updatedAt),
    deletedAt: null,
  };
  if (createdAt !== null) out.createdAt = isoDate(createdAt);
  if (typeof value.english === 'string' && value.english !== '') out.english = value.english;
  if (typeof value.note === 'string' && value.note !== '') out.note = value.note;
  return out;
}

function cleanList(value, limit, clean, name) {
  if (value === undefined) return [];
  if (!Array.isArray(value) || value.length > limit) {
    throw badRequest('payload_invalid', `${name} must be a bounded array`);
  }
  const out = value.map(clean);
  if (out.some((item) => item === null)) throw badRequest('payload_invalid', `${name} contains an invalid row`);
  return out;
}

function parseDictionarySync(rawBody) {
  const payload = parseObject(rawBody, DICTIONARY_SYNC_FIELDS);
  return {
    entries: cleanList(payload.entries, VOICE_SYNC_LIMIT, cleanVoiceEntry, 'entries'),
    tombstones: cleanList(payload.tombstones, VOICE_SYNC_LIMIT, cleanTombstone, 'tombstones'),
    keyboardEntries: cleanList(payload.keyboardEntries, KEYBOARD_SYNC_LIMIT, cleanKeyboardEntry, 'keyboardEntries'),
    keyboardTombstones: cleanList(payload.keyboardTombstones, KEYBOARD_SYNC_LIMIT, cleanTombstone, 'keyboardTombstones'),
  };
}

function mergeLww(storedEntries, storedTombstones, incomingEntries, incomingTombstones) {
  const entries = new Map();
  const tombs = new Map();
  const addEntry = (entry) => {
    const updatedAt = dateMs(entry.updatedAt);
    const current = entries.get(entry.id);
    if (!current || updatedAt > dateMs(current.updatedAt)) entries.set(entry.id, entry);
  };
  const addTomb = (tomb) => {
    const current = tombs.get(tomb.id);
    if (!current || tomb.deletedAt > current.deletedAt) tombs.set(tomb.id, tomb);
  };
  for (const entry of storedEntries) addEntry(entry);
  for (const entry of incomingEntries) addEntry(entry);
  for (const tomb of storedTombstones) addTomb(tomb);
  for (const tomb of incomingTombstones) addTomb(tomb);

  const active = [];
  for (const [id, entry] of entries) {
    const deletedAt = tombs.get(id)?.deletedAt;
    // Equal time goes to the deletion; a re-added word must use a strictly
    // newer updatedAt, which is the LWW rule the clients also apply.
    if (deletedAt === undefined || dateMs(entry.updatedAt) > deletedAt) active.push(entry);
  }
  return { entries: active, tombstones: [...tombs.values()] };
}

function writeAtomic(file, value) {
  const temporary = `${file}.${process.pid}.${Math.random().toString(16).slice(2)}.tmp`;
  const fd = openSync(temporary, 'wx', 0o600);
  try {
    const data = `${JSON.stringify(value, null, 2)}\n`;
    writeSync(fd, data, 0, 'utf8');
    fsyncSync(fd);
  } finally {
    closeSync(fd);
  }
  renameSync(temporary, file);
  try { chmodSync(file, 0o600); } catch {}
}

function readJson(file) {
  if (!existsSync(file)) return null;
  try {
    return JSON.parse(readFileSync(file, 'utf8'));
  } catch {
    throw new BridgeError(503, 'voice_dictionary_unavailable', 'the voice dictionary could not be read', { retryable: true });
  }
}

function escapeRegex(value) {
  return value.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

function isAsciiWordChar(ch) {
  return ch !== undefined && /^[A-Za-z0-9_]$/.test(ch);
}

function boundedPattern(literal) {
  const lead = isAsciiWordChar(literal[0]) ? '(?<![A-Za-z0-9_])' : '';
  const trail = isAsciiWordChar(literal[literal.length - 1]) ? '(?![A-Za-z0-9_])' : '';
  return lead + escapeRegex(literal) + trail;
}

const voiceCorrectionCache = new Map();

/**
 * Deterministic single-pass mishearing correction matching SaidDoneCore's
 * Lexicon.correct(): manual terms' `misheard` entries are replaced longest-first
 * with ASCII word boundaries (CJK matches anywhere). Never throws if the
 * dictionary file is missing or unreadable.
 */
export function correctWithVoiceDictionary(text, dataDir) {
  if (typeof text !== 'string' || text === '' || !dataDir) return text;
  const file = join(dataDir, 'dictionary.json');
  let stat;
  try { stat = statSync(file); } catch { return text; }
  const cached = voiceCorrectionCache.get(file);
  let compiled = cached && cached.mtimeMs === stat.mtimeMs && cached.size === stat.size ? cached.compiled : null;
  if (!compiled) {
    let raw;
    try { raw = JSON.parse(readFileSync(file, 'utf8')); } catch { return text; }
    const rows = Array.isArray(raw?.terms) ? raw.terms : (Array.isArray(raw?.entries) ? raw.entries : []);
    const seen = new Set();
    const rules = [];
    for (const row of rows) {
      const clean = cleanVoiceEntry(row);
      if (!clean || clean.origin !== 'manual' || !clean.misheard.length) continue;
      for (const variant of clean.misheard) {
        const key = variant.toLowerCase();
        if (seen.has(key)) continue;
        seen.add(key);
        rules.push({ from: variant, to: clean.text });
      }
    }
    rules.sort((a, b) => b.from.length - a.from.length);
    let regex = null;
    if (rules.length > 0) {
      try {
        regex = new RegExp(rules.map((r) => `(${boundedPattern(r.from)})`).join('|'), 'gi');
      } catch { regex = null; }
    }
    compiled = { rules, regex };
    voiceCorrectionCache.set(file, { mtimeMs: stat.mtimeMs, size: stat.size, compiled });
  }
  if (!compiled.regex) return text;
  return text.replace(compiled.regex, (...args) => {
    for (let i = 0; i < compiled.rules.length; i += 1) {
      if (args[i + 1] !== undefined) return compiled.rules[i].to;
    }
    return args[0];
  });
}

function voiceData(dataDir) {
  const raw = readJson(join(dataDir, 'dictionary.json'));
  if (raw === null) return { entries: [], tombstones: [], version: 0 };
  const rows = raw.terms ?? raw.entries ?? [];
  const rawTombstones = raw.tombstones ?? [];
  if (!Array.isArray(rows) || !Array.isArray(rawTombstones)) {
    throw new BridgeError(503, 'voice_dictionary_unavailable', 'the voice dictionary could not be read', { retryable: true });
  }
  const entries = rows.map(cleanVoiceEntry);
  const tombstones = rawTombstones.map(cleanTombstone);
  if (entries.some((row) => row === null) || tombstones.some((row) => row === null)) {
    throw new BridgeError(503, 'voice_dictionary_unavailable', 'the voice dictionary could not be read', { retryable: true });
  }
  return { entries, tombstones, version: Number.isSafeInteger(raw.syncVersion) ? raw.syncVersion : 0 };
}

function keyboardData(dataDir) {
  const raw = readJson(join(dataDir, 'keyboard-dictionary.json'));
  if (raw === null) return { entries: [], tombstones: [], version: 0 };
  const rows = raw.entries ?? [];
  const rawTombstones = raw.tombstones ?? [];
  if (!Array.isArray(rows) || !Array.isArray(rawTombstones)) {
    throw new BridgeError(503, 'voice_dictionary_unavailable', 'the keyboard dictionary could not be read', { retryable: true });
  }
  const entries = rows.map(cleanKeyboardEntry);
  const tombstones = rawTombstones.map(cleanTombstone);
  if (entries.some((row) => row === null) || tombstones.some((row) => row === null)) {
    throw new BridgeError(503, 'voice_dictionary_unavailable', 'the keyboard dictionary could not be read', { retryable: true });
  }
  return { entries, tombstones, version: Number.isSafeInteger(raw.syncVersion) ? raw.syncVersion : 0 };
}

function withDictionaryLock(dataDir, body) {
  mkdirSync(dataDir, { recursive: true, mode: 0o700 });
  const lockFile = join(dataDir, '.dictionary-sync.lock');
  const deadline = Date.now() + 2000;
  for (;;) {
    try {
      const fd = openSync(lockFile, 'wx', 0o600);
      try { return body(); } finally {
        closeSync(fd);
        rmSync(lockFile, { force: true });
      }
    } catch (error) {
      if (error.code !== 'EEXIST') throw error;
      try {
        if (Date.now() - statSync(lockFile).mtimeMs > 10_000) {
          rmSync(lockFile, { force: true });
          continue;
        }
      } catch { continue; }
      if (Date.now() > deadline) {
        throw new BridgeError(503, 'voice_dictionary_unavailable', 'the voice dictionary is busy', { retryable: true });
      }
      Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 5);
    }
  }
}

function dictionaryPayload(voice, keyboard) {
  return {
    entries: voice.entries,
    tombstones: voice.tombstones,
    keyboardEntries: keyboard.entries,
    keyboardTombstones: keyboard.tombstones,
    versions: { voice: voice.version, keyboard: keyboard.version },
  };
}

function loadDictionaries(dataDir) {
  return withDictionaryLock(dataDir, () => ({ voice: voiceData(dataDir), keyboard: keyboardData(dataDir) }));
}

function syncDictionaries(dataDir, incoming) {
  return withDictionaryLock(dataDir, () => {
    const voice = voiceData(dataDir);
    const keyboard = keyboardData(dataDir);
    const nextVoice = mergeLww(voice.entries, voice.tombstones, incoming.entries, incoming.tombstones);
    const nextKeyboard = mergeLww(keyboard.entries, keyboard.tombstones, incoming.keyboardEntries, incoming.keyboardTombstones);
    const voiceChanged = JSON.stringify(nextVoice) !== JSON.stringify({ entries: voice.entries, tombstones: voice.tombstones });
    const keyboardChanged = JSON.stringify(nextKeyboard) !== JSON.stringify({ entries: keyboard.entries, tombstones: keyboard.tombstones });
    const mergedVoice = { ...nextVoice, version: voice.version + (voiceChanged ? 1 : 0) };
    const mergedKeyboard = { ...nextKeyboard, version: keyboard.version + (keyboardChanged ? 1 : 0) };
    if (voiceChanged) {
      writeAtomic(join(dataDir, 'dictionary.json'), {
        terms: mergedVoice.entries,
        tombstones: mergedVoice.tombstones,
        syncVersion: mergedVoice.version,
      });
    }
    if (keyboardChanged) {
      writeAtomic(join(dataDir, 'keyboard-dictionary.json'), {
        entries: mergedKeyboard.entries,
        tombstones: mergedKeyboard.tombstones,
        syncVersion: mergedKeyboard.version,
      });
    }
    return { voice: mergedVoice, keyboard: mergedKeyboard };
  });
}

function failure(error) {
  if (error instanceof VoiceWorkerError) {
    if (error.kind === 'consent_required') {
      return badRequest('consent_required', 'explicit Google Translate consent is required');
    }
    if (error.kind === 'quota_exceeded') {
      return new BridgeError(429, 'translate_quota_exceeded', 'Google Translate monthly free-tier safety limit reached', {
        retryable: false,
      });
    }
    if (error.kind === 'busy') {
      return new BridgeError(429, 'voice_busy', 'the on-device model is still working on another request', {
        retryable: true,
      });
    }
    if (error.kind === 'timeout') {
      return new BridgeError(504, 'voice_timeout', 'the on-device model did not answer in time', {
        retryable: true,
      });
    }
    if (error.kind === 'empty') {
      // The app's `Pipeline` retries an empty reply once and then reports
      // `emptyReply`; this is a content failure, not a protocol fault. Keep it
      // distinct from `voice_bad_reply` so the client is not told to re-pair.
      return new BridgeError(503, 'voice_empty', 'the on-device model returned no text', {
        retryable: false,
      });
    }
    if (error.kind === 'cancelled') {
      // The client is gone; this status never reaches it.
      return new BridgeError(499, 'client_closed', 'the client closed the connection', { retryable: false });
    }
    if (error.kind === 'bad_reply') {
      return new BridgeError(503, 'voice_bad_reply', 'the on-device model returned an unusable answer', {
        retryable: false,
      });
    }
    if (error.kind === 'failed') {
      return new BridgeError(503, 'voice_failed', 'the on-device model failed to produce an answer', {
        retryable: true,
      });
    }
  }
  return new BridgeError(503, 'voice_unavailable', 'the on-device model is not available', {
    retryable: true,
  });
}

function badReply() {
  return new BridgeError(503, 'voice_bad_reply', 'the on-device model returned an unusable answer', {
    retryable: false,
  });
}

function replyModel(model, fallback) {
  if (typeof model === 'string' && REPLY_MODEL.test(model)) return model;
  if (fallback !== undefined) return fallback;
  throw badReply();
}

// Runs one request against the worker and cancels it only if this request's own
// client goes away. The controller is per request, so a caller that was refused
// as busy cannot stop the generation that was already running.
async function run(worker, payload, { res, timeoutMs }) {
  if (!worker) {
    throw new BridgeError(503, 'voice_not_configured', 'voice is not configured on this Mac');
  }
  // The socket can already be gone when the handler runs (the client closed
  // while the body was read or auth was checked). Starting a generation for a
  // response nobody can receive must not happen, and `close` would never fire
  // again to cancel it.
  if (res && (res.destroyed || res.writableEnded)) {
    throw new BridgeError(499, 'client_closed', 'the client closed the connection', { retryable: false });
  }

  const controller = new AbortController();
  const onClose = () => {
    if (!res.writableEnded) controller.abort();
  };
  if (res && typeof res.once === 'function') res.once('close', onClose);
  try {
    return await worker.request(payload, { timeoutMs, signal: controller.signal });
  } catch (error) {
    throw failure(error);
  } finally {
    if (res && typeof res.off === 'function') res.off('close', onClose);
  }
}

export function voiceRoutes({
  worker = null,
  dataDir = defaultVoiceDataDir(),
  maxChars = VOICE_POLISH_MAX_CHARS,
  timeoutMs = VOICE_REQUEST_TIMEOUT_MS,
  maxOutputChars = 16_000,
} = {}) {
  return [
    {
      method: 'POST',
      path: '/v1/voice/polish',
      auth: true,
      scope: 'voice:polish',
      idempotent: false,
      async handler({ rawBody, res }) {
        const payload = validatePolish(parseObject(rawBody, POLISH_FIELDS), maxChars);
        if (!worker) {
          throw new BridgeError(503, 'voice_not_configured', 'voice polish is not configured on this Mac');
        }
        const correctedInput = correctWithVoiceDictionary(payload.text, dataDir);
        const result = await run(worker, { ...payload, text: correctedInput }, { res, timeoutMs });
        const model = replyModel(result?.model, DEFAULT_POLISH_MODEL);
        if (result?.nothing === true) {
          // A contradictory payload is a protocol fault, not a no-op.
          if (result.text !== undefined && result.text !== '') throw badReply();
          return { status: 200, data: { text: '', nothing: true, model } };
        }
        const rawText = typeof result?.text === 'string' ? result.text.trim() : '';
        const text = rawText ? correctWithVoiceDictionary(rawText, dataDir) : '';
        if (text === '' || text.length > maxOutputChars) throw badReply();
        // `degraded` marks text the worker returned untouched because no engine answered.
        return { status: 200, data: result.degraded === true ? { text, model, degraded: true } : { text, model } };
      },
    },
    {
      method: 'POST',
      path: '/v1/voice/summarize',
      auth: true,
      scope: 'voice:polish',
      idempotent: false,
      async handler({ rawBody, res }) {
        const payload = validatePolish(parseObject(rawBody, SUMMARY_FIELDS), Math.min(maxChars, SUMMARY_MAX_CHARS), true);
        if (payload.language !== 'ja') throw badRequest('payload_invalid', 'summary requires ja');
        const result = await run(worker, { kind: 'summarize', ...payload }, { res, timeoutMs });
        const text = typeof result?.text === 'string' ? result.text.trim() : '';
        if (result?.nothing === true || text === '' || text.length > maxOutputChars) throw badReply();
        return { status: 200, data: { text, model: replyModel(result.model, DEFAULT_SUMMARY_MODEL) } };
      },
    },
    {
      method: 'POST',
      path: '/v1/voice/translate',
      auth: true,
      scope: 'voice:polish',
      idempotent: false,
      async handler({ rawBody, res }) {
        const payload = validateTranslate(parseObject(rawBody, TRANSLATE_FIELDS), maxChars);
        if (!worker) {
          throw new BridgeError(503, 'translate_unavailable', 'voice translation is not configured on this Mac');
        }
        let result;
        try {
          result = await run(worker, { kind: 'translate', ...payload }, { res, timeoutMs });
        } catch (error) {
          if (error instanceof BridgeError && error.code === 'voice_unavailable') {
            throw new BridgeError(503, 'translate_unavailable', 'Google Translate is not available on this Mac', { retryable: true });
          }
          if (error instanceof BridgeError && error.code === 'voice_timeout') {
            throw new BridgeError(504, 'translate_timeout', 'Google Translate did not answer in time', { retryable: true });
          }
          throw error;
        }
        const text = typeof result?.text === 'string' ? result.text.trim() : '';
        if (result?.nothing === true || text === '' || text.length > maxOutputChars || text.includes('\u0000')) {
          throw badReply();
        }
        const provider = result?.provider === DEFAULT_TRANSLATE_PROVIDER ? result.provider : DEFAULT_TRANSLATE_PROVIDER;
        const model = replyModel(result?.model, DEFAULT_TRANSLATE_MODEL);
        const targetLanguage = typeof result?.targetLanguage === 'string' && TRANSLATE_LANGUAGES.has(result.targetLanguage)
          ? result.targetLanguage
          : payload.targetLanguage;
        const data = { text, provider, model, targetLanguage };
        if (typeof result?.detectedSourceLanguage === 'string' && DETECTED_LANG.test(result.detectedSourceLanguage)) {
          data.detectedSourceLanguage = result.detectedSourceLanguage;
        }
        return { status: 200, data };
      },
    },
    {
      method: 'POST',
      path: '/v1/voice/candidates',
      auth: true,
      scope: 'voice:polish',
      idempotent: false,
      async handler({ rawBody, res }) {
        const payload = validateCandidates(parseObject(rawBody, CANDIDATES_FIELDS));
        const result = await run(worker, { kind: 'candidates', ...payload }, { res, timeoutMs: CANDIDATES_TIMEOUT_MS });
        if (!validCandidateItems(result?.items)) throw badReply();
        return { status: 200, data: { items: result.items, model: replyModel(result.model) } };
      },
    },
    {
      method: 'POST',
      path: '/v1/voice/transcribe',
      auth: true,
      scope: 'voice:transcribe',
      idempotent: false,
      // 25 s of 16 kHz mono PCM16LE is 800,000 bytes, ~1.07 MB once base64
      // encoded, so this route raises the default 64 KiB body limit.
      bodyLimit: VOICE_TRANSCRIBE_BODY_LIMIT_BYTES,
      async handler({ rawBody, res }) {
        const payload = validateTranscribe(parseObject(rawBody, TRANSCRIBE_FIELDS));
        if (!worker) {
          throw new BridgeError(503, 'voice_not_configured', 'voice transcribe is not configured on this Mac');
        }
        const result = await run(worker, { kind: 'transcribe', ...payload }, { res, timeoutMs });
        // Silence is a successful result with no text, not a failure: the app
        // decides whether an empty transcript means "say that again".
        const rawText = typeof result?.text === 'string' ? result.text.trim() : null;
        const text = rawText === null ? null : (rawText === '' ? '' : correctWithVoiceDictionary(rawText, dataDir));
        if (text === null || text.length > maxOutputChars) throw badReply();
        return { status: 200, data: { text, model: replyModel(result.model, TRANSCRIBE_MODEL) } };
      },
    },
    {
      method: 'GET',
      path: '/v1/voice/dictionary',
      auth: true,
      scope: 'voice:polish',
      idempotent: false,
      handler() {
        const { voice, keyboard } = loadDictionaries(dataDir);
        return { status: 200, data: dictionaryPayload(voice, keyboard) };
      },
    },
    {
      method: 'POST',
      path: '/v1/voice/dictionary/sync',
      auth: true,
      scope: 'voice:polish',
      idempotent: false,
      bodyLimit: DICTIONARY_BODY_LIMIT_BYTES,
      handler({ rawBody }) {
        const incoming = parseDictionarySync(rawBody);
        const { voice, keyboard } = syncDictionaries(dataDir, incoming);
        return { status: 200, data: dictionaryPayload(voice, keyboard) };
      },
    },
  ];
}
