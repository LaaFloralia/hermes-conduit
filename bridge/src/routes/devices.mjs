// Device-scoped operations that are safe for the device itself.
//
// `POST /v1/devices/self/revoke` exists so a voice-only device can retire the
// token it is replacing. Re-pairing to pick up a new voice scope otherwise
// leaves the old bearer token valid forever, which is exactly the kind of stale
// credential a narrow grant must not create. The route takes no target: it
// revokes the caller and nothing else, so a device cannot reach another
// device's token with it. Operator-wide revocation stays in the CLI
// (`laa-bridge revoke`), and `devices:admin` remains ungranted.
//
// Only a device with at least one voice scope and no other scopes may use it.
// The main LAA app remains under operator control even if transcription is
// explicitly granted for Watch audio.
//
// The response carries only the device's own id and revocation time. No scope,
// name or token material is echoed.

import { BridgeError, badRequest } from '../errors.mjs';
import { parseObjectBody } from './state-file.mjs';

const VOICE_SCOPES = ['voice:polish', 'voice:transcribe'];
const isVoiceOnly = (device) => Array.isArray(device?.scopes) && device.scopes.length > 0
  && device.scopes.every((scope) => VOICE_SCOPES.includes(scope));

const BUILD_RE = /^[0-9A-Za-z._-]{1,32}$/;
const VERSION_RE = /^[0-9A-Za-z._-]{1,32}$/;
const BUNDLE_ID_RE = /^[A-Za-z0-9._-]{1,128}$/;
const OS_VERSION_RE = /^[0-9A-Za-z .()_-]{1,48}$/;
const ALLOWED_PLATFORMS = new Set(['ios', 'macos', 'ipados', 'watchos']);
const ALLOWED_TRIGGERS = new Set(['launch', 'foreground', 'background', 'manual']);

function parseBuildPayload(rawBody) {
  const body = parseObjectBody(rawBody);
  const build = typeof body.build === 'string' ? body.build.trim() : '';
  if (!BUILD_RE.test(build)) {
    throw badRequest('build_invalid', 'build must be 1-32 characters of A-Z a-z 0-9 . _ -');
  }
  let version = null;
  if (body.version !== undefined && body.version !== null) {
    if (typeof body.version !== 'string' || !VERSION_RE.test(body.version.trim())) {
      throw badRequest('version_invalid', 'version must be 1-32 characters of A-Z a-z 0-9 . _ -');
    }
    version = body.version.trim();
  }
  let bundleId = null;
  if (body.bundleId !== undefined && body.bundleId !== null) {
    if (typeof body.bundleId !== 'string' || !BUNDLE_ID_RE.test(body.bundleId.trim())) {
      throw badRequest('bundle_id_invalid', 'bundleId must be 1-128 characters of A-Z a-z 0-9 . _ -');
    }
    bundleId = body.bundleId.trim();
  }
  let platform = null;
  if (body.platform !== undefined && body.platform !== null) {
    if (typeof body.platform !== 'string' || !ALLOWED_PLATFORMS.has(body.platform.trim().toLowerCase())) {
      throw badRequest('platform_invalid', 'platform must be ios, macos, ipados, or watchos');
    }
    platform = body.platform.trim().toLowerCase();
  }
  let osVersion = null;
  if (body.osVersion !== undefined && body.osVersion !== null) {
    if (typeof body.osVersion !== 'string' || !OS_VERSION_RE.test(body.osVersion.trim())) {
      throw badRequest('os_version_invalid', 'osVersion must be 1-48 printable version characters');
    }
    osVersion = body.osVersion.trim();
  }
  let trigger = 'launch';
  if (body.trigger !== undefined && body.trigger !== null) {
    if (typeof body.trigger !== 'string' || !ALLOWED_TRIGGERS.has(body.trigger.trim().toLowerCase())) {
      throw badRequest('trigger_invalid', 'trigger must be launch, foreground, background, or manual');
    }
    trigger = body.trigger.trim().toLowerCase();
  }
  return { build, version, bundleId, platform, osVersion, trigger };
}

export function deviceRoutes({ store, now = () => Date.now() } = {}) {
  return [
    {
      method: 'POST',
      path: '/v1/devices/build',
      auth: true,
      idempotent: false,
      handler({ device, rawBody }) {
        const parsed = parseBuildPayload(rawBody);
        const reportedAt = new Date(now()).toISOString();
        const outcome = store.mutate((state) => {
          const current = state.devices[device.id];
          if (!current) return { missing: true };
          const previous = current.installedBuild;
          const firstSeenAt = previous && previous.build === parsed.build && typeof previous.firstSeenAt === 'string'
            ? previous.firstSeenAt
            : reportedAt;
          const installedBuild = {
            build: parsed.build,
            version: parsed.version,
            bundleId: parsed.bundleId,
            platform: parsed.platform ?? current.platform ?? null,
            osVersion: parsed.osVersion,
            trigger: parsed.trigger,
            firstSeenAt,
            reportedAt,
          };
          current.installedBuild = installedBuild;
          return { installedBuild };
        });
        if (outcome.missing) {
          throw new BridgeError(401, 'invalid_token', 'token is not recognised');
        }
        return {
          status: 200,
          data: {
            deviceId: device.id,
            installedBuild: outcome.installedBuild,
          },
        };
      },
    },
    {
      method: 'GET',
      path: '/v1/devices/build',
      auth: true,
      handler({ device }) {
        const current = store.read().devices?.[device.id];
        if (!current) {
          throw new BridgeError(401, 'invalid_token', 'token is not recognised');
        }
        return {
          status: 200,
          data: {
            deviceId: device.id,
            installedBuild: current.installedBuild ?? null,
          },
        };
      },
    },
    {
      method: 'POST',
      path: '/v1/devices/self/revoke',
      auth: true,
      idempotent: false,
      handler({ device, rawBody }) {
        if (!isVoiceOnly(device)) {
          throw new BridgeError(403, 'insufficient_scope', 'self-revoke requires a voice-only device');
        }
        if (rawBody !== undefined && rawBody.length > 0) {
          let payload;
          try {
            payload = JSON.parse(rawBody.toString('utf8'));
          } catch {
            throw badRequest('payload_invalid', 'request body is not valid JSON');
          }
          if (payload !== null && typeof payload === 'object' && Object.keys(payload).length > 0) {
            throw badRequest('payload_invalid', 'a device can only revoke itself; no target is accepted');
          }
        }

        const outcome = store.mutate((state) => {
          const current = state.devices[device.id];
          if (!current) return { missing: true };
          if (!isVoiceOnly(current)) return { forbidden: true };
          // Same shape as `laa-bridge revoke` (pairing.mjs): an ISO-8601
          // string, not the millisecond number the store's clock returns.
          // The CLI and any reader of state.json rely on that type.
          if (!current.revokedAt) current.revokedAt = new Date(now()).toISOString();
          return { revokedAt: current.revokedAt };
        });
        if (outcome.missing) {
          throw new BridgeError(401, 'invalid_token', 'token is not recognised');
        }
        if (outcome.forbidden) {
          throw new BridgeError(403, 'insufficient_scope', 'self-revoke requires a voice-only device');
        }
        return {
          status: 200,
          data: {
            deviceId: device.id,
            revokedAt: outcome.revokedAt,
          },
        };
      },
    },
  ];
}
