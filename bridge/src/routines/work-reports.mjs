// The engine's completed schedule runs survive auto-archiving. Project those
// records through the same delivery entry as Hermes/Dots/Muse, without a model.
import { spawn } from 'node:child_process';
import { existsSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { pythonPath } from '../notify/index.mjs';

const MAX_STDOUT_BYTES = 256 * 1024;

export function startWorkReports({ stateDir, intervalMs = 30_000, python = pythonPath, log = () => {} }) {
  let active = null;
  const resolvePython = () => (typeof python === 'function' ? python() : python);
  const tick = () => {
    if (active) return;
    const py = resolvePython();
    if (!py || (typeof python === 'function' && !existsSync(py))) return;
    const child = spawn(py, ['-I', fileURLToPath(new URL('./delivery.py', import.meta.url)),
      'scan-work', join(homedir(), '.local/state/laa-work/jobs.json'),
      join(stateDir, 'routine-work-start.json')], { stdio: ['ignore', 'pipe', 'ignore'] });
    active = child;
    const chunks = [];
    let totalBytes = 0;
    const timeout = setTimeout(() => child.kill(), 120_000);
    child.stdout.on('data', (chunk) => {
      if (totalBytes < MAX_STDOUT_BYTES) {
        chunks.push(Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk));
        totalBytes += chunk.length;
      }
    });
    child.on('error', () => log('routine_work_unavailable'));
    child.on('close', (code) => {
      clearTimeout(timeout); active = null;
      const output = Buffer.concat(chunks).toString('utf8');
      try {
        if (code !== 0 || JSON.parse(output).errors?.length) log('routine_work_delivery_pending');
      } catch { log('routine_work_delivery_pending'); }
    });
  };
  tick();
  const timer = setInterval(tick, intervalMs);
  timer.unref?.();
  return () => { clearInterval(timer); };
}
