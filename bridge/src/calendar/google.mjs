import { BridgeError } from '../errors.mjs';
import { createGoogleConnection, googleConnection } from '../google/connection.mjs';
export { DEFAULT_CREDENTIAL_HELPER, readCredentialViaHelper } from '../google/connection.mjs';

const failure = (code = 'calendar_invalid_response') => new BridgeError(503, code, 'Google Calendar returned an invalid response');
const text = value => typeof value === 'string' ? value : null;
const eventFields = 'id,etag,status,summary,start,end,location,description,htmlLink,hangoutLink,conferenceData,attendees,attachments,recurrence,recurringEventId,originalStartTime,reminders,organizer';
export function calendarEvent(event, calendarId) {
  if (!event || typeof event !== 'object') throw failure();
  const allDay = typeof event.start?.date === 'string';
  const start = allDay ? event.start.date : event.start?.dateTime;
  const end = allDay ? event.end?.date : event.end?.dateTime;
  if (typeof event.id !== 'string' || !event.id || typeof start !== 'string' || typeof end !== 'string'
    || !Number.isFinite(Date.parse(start)) || !Number.isFinite(Date.parse(end)) || Date.parse(end) <= Date.parse(start)
    || (allDay && (!/^\d{4}-\d{2}-\d{2}$/.test(start) || !/^\d{4}-\d{2}-\d{2}$/.test(end) || new Date(start).toISOString().slice(0,10) !== start || new Date(end).toISOString().slice(0,10) !== end))) throw failure();
  return { id: event.id, calendarId, title: (typeof event.summary === 'string' ? event.summary.trim() : '') || '（タイトルなし）', start, end, allDay,
    location: text(event.location), description: text(event.description), etag: text(event.etag),
    meetingLink: text(event.hangoutLink) ?? text(event.conferenceData?.entryPoints?.find?.(x => x?.entryPointType === 'video')?.uri),
    attendees: (Array.isArray(event.attendees) ? event.attendees : []).filter(x => typeof x?.email === 'string').map(x => ({ email: x.email, name: text(x.displayName), response: text(x.responseStatus) })),
    attachments: (Array.isArray(event.attachments) ? event.attachments : []).filter(x => typeof x?.fileUrl === 'string').map(x => ({ title: text(x.title) ?? '添付', url: x.fileUrl })),
    recurrence: Array.isArray(event.recurrence) ? event.recurrence.filter(x => typeof x === 'string') : [], recurringEventId: text(event.recurringEventId),
    timeZone: text(event.start.timeZone), reminders: event.reminders ?? { useDefault: true } };
}
export function createGoogleCalendar(options = {}) {
  const { calendarsCacheMs = 0, eventsCacheMs = 0, ...connOptions } = options;
  const clock = typeof options.now === 'function' ? options.now : () => Date.now();
  const connection = options.connection ?? (Object.keys(connOptions).length ? createGoogleConnection(connOptions) : googleConnection);
  const { request, json } = connection;
  let calendarsCache = null;
  let calendarsInFlight = null;
  const eventsCache = new Map();
  const eventsInFlight = new Map();
  const invalidateCaches = () => {
    calendarsCache = null;
    eventsCache.clear();
  };
  async function pages(path, parameters) {
    const items = []; let pageToken;
    for (let page = 0; page < 40; page++) {
      const url = new URL(`https://www.googleapis.com/calendar/v3/${path}`);
      for (const [key, value] of Object.entries(parameters)) url.searchParams.set(key, value);
      if (pageToken) url.searchParams.set('pageToken', pageToken);
      const data = await json(await request(url));
      if (!Array.isArray(data?.items)) throw failure();
      items.push(...data.items);
      pageToken = data.nextPageToken;
      if (!pageToken) return items;
      if (typeof pageToken !== 'string') throw failure();
    }
    throw failure('calendar_too_many_events');
  }
  return {
    async calendars() {
      const t = clock();
      if (calendarsCacheMs > 0 && calendarsCache && calendarsCache.expiresAt > t) return calendarsCache.value;
      if (calendarsInFlight) return calendarsInFlight;
      const task = (async () => {
        const items = await pages('users/me/calendarList', { maxResults: '250', showHidden: 'false' });
        const result = { items: items.map(c => ({ id: c.id, title: c.summaryOverride ?? c.summary ?? c.id,
          color: c.backgroundColor ?? '#176B66', timeZone: c.timeZone, selected: c.selected !== false,
          writable: ['owner', 'writer'].includes(c.accessRole), defaultReminders: c.defaultReminders ?? [] })) };
        if (calendarsCacheMs > 0) calendarsCache = { value: result, expiresAt: clock() + calendarsCacheMs };
        return result;
      })().finally(() => { if (calendarsInFlight === task) calendarsInFlight = null; });
      calendarsInFlight = task;
      return task;
    },
    async list({ start, end, calendarIds }) {
      const normalizedIds = Array.isArray(calendarIds) && calendarIds.length
        ? [...new Set(calendarIds)].sort()
        : [];
      const cacheKey = `${start}\0${end}\0${normalizedIds.join(',')}`;
      const t = clock();
      if (eventsCacheMs > 0) {
        const hit = eventsCache.get(cacheKey);
        if (hit && hit.expiresAt > t) return hit.value;
        const pending = eventsInFlight.get(cacheKey);
        if (pending) return pending;
      }
      const task = (async () => {
        const token = await connection.accessToken();
        const ids = normalizedIds.length ? normalizedIds : [token.calendarId];
        const groups = await Promise.all(ids.map(async id => {
          const items = await pages(`calendars/${encodeURIComponent(id)}/events`, { timeMin: start, timeMax: end,
            singleEvents: 'true', orderBy: 'startTime', showDeleted: 'false', maxResults: '250', fields: `items(${eventFields}),nextPageToken` });
          const values = []; let skippedCount = 0;
          for (const event of items) {
            if (event?.status === 'cancelled') continue;
            try { values.push(calendarEvent(event, id)); } catch { skippedCount++; }
          }
          return { items: values, skippedCount };
        }));
        const result = { items: groups.flatMap(g => g.items).sort((a,b) => a.start.localeCompare(b.start)), skippedCount: groups.reduce((sum,g) => sum + g.skippedCount, 0), source: 'google', start, end };
        if (eventsCacheMs > 0) {
          if (eventsCache.has(cacheKey)) eventsCache.delete(cacheKey);
          while (eventsCache.size >= 32) {
            const oldestKey = eventsCache.keys().next().value;
            if (oldestKey === undefined) break;
            eventsCache.delete(oldestKey);
          }
          eventsCache.set(cacheKey, { value: result, expiresAt: clock() + eventsCacheMs });
        }
        return result;
      })().finally(() => { if (eventsInFlight.get(cacheKey) === task) eventsInFlight.delete(cacheKey); });
      if (eventsCacheMs > 0) eventsInFlight.set(cacheKey, task);
      return task;
    },
    async get({ calendarId, id }) {
      return calendarEvent(await json(await request(`https://www.googleapis.com/calendar/v3/calendars/${encodeURIComponent(calendarId)}/events/${encodeURIComponent(id)}`)), calendarId);
    },
    async save({ calendarId, id, event, etag, key }) {
      const url = new URL(`https://www.googleapis.com/calendar/v3/calendars/${encodeURIComponent(calendarId)}/events${id ? `/${encodeURIComponent(id)}` : ''}`);
      // Attendee notifications are part of the user's explicit save in the editor.
      url.searchParams.set('sendUpdates', 'all'); url.searchParams.set('supportsAttachments', 'true');
      const response = await request(url, { method: id ? 'PATCH' : 'POST',
        headers: { 'content-type': 'application/json', ...(etag ? { 'if-match': etag } : {}) },
        body: JSON.stringify({ ...event, ...(!id && key ? { id: key } : {}) }) });
      const saved = calendarEvent(await json(response), calendarId);
      invalidateCaches();
      return saved;
    },
    async remove({ calendarId, id, etag }) {
      const url = new URL(`https://www.googleapis.com/calendar/v3/calendars/${encodeURIComponent(calendarId)}/events/${encodeURIComponent(id)}`);
      url.searchParams.set('sendUpdates', 'all');
      await request(url, { method: 'DELETE', headers: etag ? { 'if-match': etag } : {} });
      invalidateCaches();
      return { deleted: true, id };
    },
  };
}
