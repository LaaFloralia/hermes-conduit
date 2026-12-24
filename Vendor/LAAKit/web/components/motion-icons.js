// LAA motion icons — the Web twin of Hortensia's `LAAMotionTabArtwork` (Conduit/LAA/TabBar/LAAMotionTabIcon.swift).
// One glyph = still ink, a soft wash, and ONE working part in the second colour. The part does what it would really
// do, once, when its control is selected, pressed or pointed at; then everything is still. Dependency-free ES module.
// 24 x 24 grid, 1.5 stroke, round caps. Link tokens.css and motion-icons.css first.

/** ink: still outline · part: the working part · wash: filled area shown when active · dot: part drawn filled
 *  move: draw | swing | hop | rise | slide | blink | turn | look | settle · at: transform origin [x, y] */
export const MOTION_ICONS = {
  // Chart and analysis
  chart: { ink: 'M4 4v13.5A2.5 2.5 0 0 0 6.5 20H20', part: 'M7.5 15.5l3.6-4.2 3 2.4L19.5 7M15.8 7h3.7v3.7', move: 'draw' },
  candles: { ink: 'M7 4v3M7 14v4M4.8 7h4.4v7H4.8z', part: 'M16.5 6v3.5M16.5 16v4M14.3 9.5h4.4V16h-4.4z', wash: 'M14.3 9.5h4.4V16h-4.4z', move: 'rise', at: [16.5, 20] },
  frames: { ink: 'M4 4.5h7v6.5H4zM4 14h7v5.5H4zM14 4.5h6v6.5h-6z', part: 'M14 14h6v5.5h-6z', wash: 'M14 14h6v5.5h-6z', move: 'settle', at: [17, 16.75] },
  thesis: { ink: 'M2.8 12S6.2 5.8 12 5.8 21.2 12 21.2 12 17.8 18.2 12 18.2 2.8 12 2.8 12z', part: 'M12 8.9a3.1 3.1 0 1 0 0 6.2 3.1 3.1 0 0 0 0-6.2z', dot: 'M12 11a1 1 0 1 0 0 2 1 1 0 0 0 0-2z', wash: 'M12 8.9a3.1 3.1 0 1 0 0 6.2 3.1 3.1 0 0 0 0-6.2z', move: 'look' },
  cockpit: { ink: 'M4.2 17a8.5 8.5 0 1 1 15.6 0M6.8 17h10.4', part: 'M12 14l3.6-4.6', dot: 'M12 12.8a1.2 1.2 0 1 0 0 2.4 1.2 1.2 0 0 0 0-2.4z', move: 'swing', at: [12, 14] },
  argus: { ink: 'M6 4.5h12A2.5 2.5 0 0 1 20.5 7v7.500A2.5 2.5 0 0 1 18 17h-8l-4.5 3 1-3H6a2.5 2.5 0 0 1-2.5-2.500V7A2.5 2.5 0 0 1 6 4.500z', part: 'M8 9.500h8M8 12.700h5', move: 'draw' },
  crowd: { ink: 'M9 5.200a3.2 3.2 0 1 0 0 6.4 3.2 3.2 0 0 0 0-6.400zM3.2 19c.5-3 2.8-4.7 5.8-4.700s5.3 1.7 5.8 4.7', part: 'M15.6 5.500a3 3 0 0 1 0 5.800M17.3 14.600c1.9.6 3.2 2.1 3.5 4.4', move: 'slide' },
  alerts: { ink: 'M6 16.500V11a6 6 0 0 1 12 0v5.500l1.3 1.500H4.700z', part: 'M10 20.300a2.2 2.2 0 0 0 4 0M12 5V3.3', move: 'swing', at: [12, 4] },
  today: { ink: 'M6.5 5.500h11A2.5 2.5 0 0 1 20 8v9.500a2.5 2.5 0 0 1-2.5 2.500h-11A2.5 2.5 0 0 1 4 17.500V8a2.5 2.5 0 0 1 2.5-2.500zM8.5 3.500V7M15.5 3.500V7M4 10h16', part: 'M13 13h3.800v3.800H13z', wash: 'M13 13h3.800v3.800H13z', move: 'hop' },
  chains: { ink: 'M10.2 13.800a3.6 3.6 0 0 1 0-5.100l2.9-2.900a3.6 3.6 0 0 1 5.1 5.100l-1.5 1.5', part: 'M13.8 10.200a3.6 3.6 0 0 1 0 5.100l-2.9 2.900a3.6 3.6 0 0 1-5.1-5.100l1.5-1.5', move: 'settle', at: [9, 15] },
  compare: { ink: 'M4.5 5h6v14h-6zM6.7 8.500h1.6', part: 'M13.5 5h6v14h-6zM15.7 11h1.600M15.7 14h1.6', wash: 'M13.5 5h6v14h-6z', move: 'rise', at: [16.5, 19] },
  evidence: { ink: 'M4 12.200l8 4.3 8-4.300M4 16l8 4.3 8-4.3', part: 'M12 3.700l8 4.3-8 4.300L4 8z', wash: 'M12 3.700l8 4.3-8 4.300L4 8z', move: 'rise', at: [12, 12] },
  ledger: { ink: 'M7 4h11.500v16H7a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2zM5 17.800A1.8 1.8 0 0 1 6.8 16h11.7', part: 'M9 8h6M9 11.500h4', move: 'draw' },
  health: { ink: 'M12 3.500l7.5 2.800v5.200c0 4.6-3.1 7.7-7.5 9.2-4.4-1.5-7.5-4.6-7.5-9.200V6.300z', part: 'M7.8 12.200h2l1.4-2.9 1.9 5 1.3-2.100h1.8', move: 'draw' },
  // Controls
  clock: { ink: 'M12 3.800a8.2 8.2 0 1 0 0 16.4 8.2 8.2 0 0 0 0-16.400z', part: 'M12 7.500V12l3 2', move: 'turn', at: [12, 12] },
  sliders: { ink: 'M4 7.500h4.500M13 7.500h7M4 16.500h7M15.5 16.500H20', part: 'M10.750 5.250a2.250 2.250 0 1 0 0 4.5 2.250 2.250 0 0 0 0-4.500zM13.250 14.250a2.250 2.250 0 1 0 0 4.5 2.250 2.250 0 0 0 0-4.500z', wash: 'M10.750 5.250a2.250 2.250 0 1 0 0 4.5 2.250 2.250 0 0 0 0-4.500zM13.250 14.250a2.250 2.250 0 1 0 0 4.5 2.250 2.250 0 0 0 0-4.500z', move: 'slide' },
  pen: { ink: 'M4.5 15.800L15.2 5.100a1.8 1.8 0 0 1 2.6 0l1.1 1.100a1.8 1.8 0 0 1 0 2.600L8.2 19.500l-4.5.8z', part: 'M12.5 20.300c2-1.6 3.3 1 5 0 1-.6 1.8-1 3-.6', move: 'draw' },
  share: { ink: 'M8 9.500H6.500A1.5 1.5 0 0 0 5 11v7.500A1.5 1.5 0 0 0 6.5 20h11a1.5 1.5 0 0 0 1.5-1.500V11a1.5 1.5 0 0 0-1.5-1.500H16', part: 'M12 14.500V3.800M8.5 7L12 3.5 15.5 7', move: 'rise' },
  list: { ink: 'M9 6.500h11M9 12h11M9 17.500h11', part: 'M4.5 6.500h.01M4.5 12h.01M4.5 17.500h.01', move: 'slide', bold: true },
  more: { ink: '', part: 'M5.5 12h.01M12 12h.01M18.5 12h.01', move: 'settle', at: [12, 12], bold: true },
  sort: { ink: 'M4 7h9M4 12h7M4 17h5', part: 'M17 6.500v11M13.8 14.500l3.2 3.2 3.2-3.2', move: 'rise' },
  // Journal
  bots: { ink: 'M7 8.500h10a2.5 2.5 0 0 1 2.5 2.500v5.500A2.5 2.5 0 0 1 17 19H7a2.5 2.5 0 0 1-2.5-2.500V11A2.5 2.5 0 0 1 7 8.500zM12 8.500V5.200M2.5 12.500v3M21.5 12.500v3M10 16.200h4', part: 'M9 11.700v1.600M15 11.700v1.6', dot: 'M12 3a1.3 1.3 0 1 0 0 2.600A1.3 1.3 0 0 0 12 3z', move: 'blink', at: [12, 12.5] },
  records: { ink: 'M6.5 5.500h11A2.5 2.5 0 0 1 20 8v9.500a2.5 2.5 0 0 1-2.5 2.500h-11A2.5 2.5 0 0 1 4 17.500V8a2.5 2.5 0 0 1 2.5-2.500zM8.5 3.500V7M15.5 3.500V7M4 10h16', part: 'M7.5 16.800v-1.300M10.5 16.800v-3.300M13.5 16.800v-2M16.5 16.800v-3.8', move: 'settle', at: [12, 17] },
  playbook: { ink: 'M12 6.500C10 5 7.2 4.5 4 4.800v13c3.2-.3 6 .2 8 1.7 2-1.5 4.8-2 8-1.700v-13c-3.2-.3-6 .2-8 1.700z', part: 'M12 6.500v13', move: 'draw' },
  automated: { ink: 'M9.5 4h5M10.5 4v5.500L5.3 17.800A1.8 1.8 0 0 0 6.8 20.500h10.400a1.8 1.8 0 0 0 1.5-2.700L13.5 9.500V4', part: 'M8 15.500h8', dot: 'M12.8 17.300a.9.9 0 1 0 0 1.8.9.9 0 0 0 0-1.800z', wash: 'M8 15.500h8l2 3.200c.2.6-.2 1.3-.8 1.300H6.800c-.6 0-1-.7-.8-1.300z', move: 'settle', at: [12, 19] },
  finance: { ink: 'M5.5 7.500h13A1.5 1.5 0 0 1 20 9v9a1.5 1.5 0 0 1-1.5 1.500h-13A1.5 1.5 0 0 1 4 18V9a1.5 1.5 0 0 1 1.5-1.500zM9 7.500V6a1.5 1.5 0 0 1 1.5-1.500h3A1.5 1.5 0 0 1 15 6v1.5', part: 'M4 12.500c5 2 11 2 16 0M12 13v2', move: 'draw' },
};

MOTION_ICONS.trade = MOTION_ICONS.chart;

const NS = 'http://www.w3.org/2000/svg';
/** Layers in paint order, for hosts that render their own markup (React): [className, d][] */
export function motionIconLayers(name) {
  const icon = MOTION_ICONS[name];
  if (!icon) return [];
  return [['mi-wash', icon.wash], ['mi-ink', icon.ink], ['mi-part', icon.part], ['mi-dot', icon.dot]].filter(([, d]) => d);
}
export const motionIconClass = (name) => `mi mi-${MOTION_ICONS[name]?.move ?? 'still'}${MOTION_ICONS[name]?.bold ? ' mi-bold' : ''}`;

/** Fill an <svg data-mi="name"> (or a new one) without inline style attributes, so a strict CSP keeps working. */
export function motionIcon(name, svg = document.createElementNS(NS, 'svg')) {
  const icon = MOTION_ICONS[name];
  if (!icon) return svg;
  svg.setAttribute('viewBox', '0 0 24 24');
  svg.setAttribute('aria-hidden', 'true');
  svg.setAttribute('focusable', 'false');
  svg.dataset.mi = name;
  svg.classList.add(...motionIconClass(name).split(' '));
  svg.replaceChildren(...motionIconLayers(name).map(([className, d]) => {
    const path = document.createElementNS(NS, 'path');
    path.setAttribute('class', className);
    path.setAttribute('d', d);
    if (className === 'mi-part' && icon.move === 'draw') path.setAttribute('pathLength', '1');
    if (icon.at) path.style.transformOrigin = `${icon.at[0]}px ${icon.at[1]}px`;
    return path;
  }));
  return svg;
}
/** Draw every empty `<svg data-mi>` under `root`. */
export function upgradeMotionIcons(root = document) {
  for (const svg of root.querySelectorAll('svg[data-mi]:empty')) motionIcon(svg.dataset.mi, svg);
}
