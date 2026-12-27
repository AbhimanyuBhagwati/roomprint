// Lengths as a person types them. The lengths between a thing and what is around it, and
// where a dragged thing settles, come from roomprint-arrange.js, which the iPhone app uses too.

export const { boxOf, wallGaps, snapMove } = globalThis.Roomprint.arrange;

// A length as a person types it, in metres: 2.1, 2.1 m, 210 cm, 6'11", 6' 11 1/2", 6ft 11in,
// 83", 83 in. A bare number takes `unit`: 'm', 'cm', 'ft' or 'in'. Returns null for nothing
// typed and NaN for something that is not a length.
export function parseLength(text, unit) {
  let s = String(text == null ? '' : text).trim().toLowerCase().replace(/,/g, '.').replace(/[\u201c\u201d\u2033]/g, '"').replace(/[\u2018\u2019\u2032]/g, "'").replace(/\u2212/g, '-');
  if (!s) return null;
  let sign = 1;
  if (s.charAt(0) === '-') { sign = -1; s = s.slice(1).trim(); }
  s = s.replace(/\s*(\d+)\s*\/\s*(\d+)/g, (m, a, b) => (+b ? ' +' + (a / b) : m)).replace(/\u00bd/g, ' +0.5').replace(/\u00bc/g, ' +0.25').replace(/\u00be/g, ' +0.75').trim();
  if (s.charAt(0) === '+') s = '0' + s;                          // a fraction on its own: 1/2 in
  const num = '(\\d*\\.?\\d+)((?:\\s*\\+\\d*\\.?\\d+)*)', val = (a, b) => parseFloat(a) + (b ? b.split('+').slice(1).reduce((t, v) => t + parseFloat(v), 0) : 0);
  let m;
  if ((m = s.match(new RegExp('^' + num + "\\s*(?:'|ft|feet|foot)\\s*(?:" + num + '\\s*(?:"|in|inch|inches)?)?$')))) return sign * (val(m[1], m[2]) * 12 + (m[3] != null ? val(m[3], m[4]) : 0)) * 0.0254;
  if ((m = s.match(new RegExp('^' + num + '\\s*(?:"|in|inch|inches)$')))) return sign * val(m[1], m[2]) * 0.0254;
  if ((m = s.match(new RegExp('^' + num + '\\s*(mm|cm|m)?$')))) {
    const v = val(m[1], m[2]), u = m[3] || unit || 'm';
    return sign * (u === 'mm' ? v / 1000 : u === 'cm' ? v / 100 : u === 'in' ? v * 0.0254 : u === 'ft' ? v * 0.3048 : v);
  }
  return NaN;
}
