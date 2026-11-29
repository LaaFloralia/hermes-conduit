// Shared Japanese folding for Bridge search. Keep this byte-for-byte aligned
// with LAASearchNormalizer.swift: NFKC, lower case, hiragana as katakana,
// optional prolonged-vowel removal, whitespace folded to one ASCII space.

export function normalizeJa(text, { stripProlonged = false } = {}) {
  const input = String(text ?? '').normalize('NFKC').toLowerCase();
  let out = '';
  let pendingSpace = false;
  for (const ch of input) {
    if (/\s/u.test(ch)) {
      pendingSpace = out.length > 0;
      continue;
    }
    const code = ch.codePointAt(0);
    if (stripProlonged && code === 0x30fc) continue;
    if (pendingSpace) {
      out += ' ';
      pendingSpace = false;
    }
    out += code >= 0x3041 && code <= 0x3096 ? String.fromCodePoint(code + 0x60) : ch;
  }
  return out;
}

export function tokenizeQuery(query) {
  const input = String(query ?? '');
  const tokens = [];
  let current = '';
  let quoted = false;
  const push = () => {
    const token = current.trim();
    if (token !== '') tokens.push(token);
    current = '';
  };
  for (const ch of input) {
    if (ch === '"') {
      if (quoted) { push(); quoted = false; }
      else {
        push();
        quoted = true;
      }
      continue;
    }
    if (!quoted && (/\s/u.test(ch) || ch === '\u3000')) push();
    else current += ch;
  }
  push();
  return tokens;
}

export function parseShortRef(query) {
  const folded = String(query ?? '')
    .normalize('NFKC')
    .toUpperCase()
    .replace(/[\s\-_　]+/gu, '');
  const match = /^([TSPRKJF])0*([1-9][0-9]{0,4})$/.exec(folded);
  return match ? `${match[1]}${Number(match[2])}` : null;
}

function clipped(text, start, maxLen) {
  const chars = [...String(text ?? '')];
  if (chars.length <= maxLen) return chars.join('');
  const head = Math.max(0, Math.min(start, chars.length - maxLen));
  const part = chars.slice(head, head + maxLen).join('');
  return `${head > 0 ? '…' : ''}${part}${head + maxLen < chars.length ? '…' : ''}`;
}

// A display-safe excerpt. Lines recognized as internal machine turns are
// removed before matching, so neither the hit nor surrounding context can
// disclose them. The caller passes isInternalText to keep this module free
// of policy decisions.
export function makeSnippet(text, query, maxLen = 180, isInternalText = () => false) {
  const raw = String(text ?? '');
  const hasSlip = isInternalText(raw) && raw.includes('RESULT:');
  const visible = raw
    .split(/\r?\n/u)
    .filter((line) => !isInternalText(line) && !(hasSlip && /^\s*(RESULT|REQUEST|CHANGED|VERIFIED|RESIDUAL|NEEDS_OWNER|MEMORY):/i.test(line)))
    .join('\n');
  const oneLine = visible.split(/\s+/u).filter(Boolean).join(' ');
  if (oneLine === '') return '';
  const foldedLine = normalizeJa(oneLine, { stripProlonged: true });
  const tokens = tokenizeQuery(normalizeJa(query, { stripProlonged: true }));
  let position = -1;
  for (const token of tokens) {
    position = foldedLine.indexOf(token);
    if (position >= 0) break;
  }
  if (position < 0) {
    const strict = normalizeJa(oneLine);
    for (const token of tokenizeQuery(normalizeJa(query))) {
      position = strict.indexOf(token);
      if (position >= 0) break;
    }
  }
  const chars = [...oneLine];
  if (position < 0) return clipped(oneLine, 0, maxLen);
  // NFKC can change string length. The normalized position is close enough to
  // centre the excerpt; the exact highlighted range is recalculated client-side.
  const ratio = foldedLine.length === 0 ? 0 : position / foldedLine.length;
  const centre = Math.floor(ratio * chars.length);
  return clipped(oneLine, Math.max(0, centre - Math.floor(maxLen / 3)), maxLen);
}
