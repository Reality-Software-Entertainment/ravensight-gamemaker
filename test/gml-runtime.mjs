// Runs the SDK's GML under Node, for the tests.
//
// GameMaker has no headless command line runner, so the tests load the
// real .gml files, apply three mechanical rewrites, and run them against
// stand-ins for the GML built-ins they call:
//   * `#macro NAME value` becomes a const;
//   * `>>` becomes `>>>`: the SDK only shifts values it keeps in 0..2^32-1,
//     where GML's int64 shift and JavaScript's unsigned shift agree;
//   * `s[$ key]` and `m[? key]` become plain indexing.
// Everything else in the SDK's GML is also valid JavaScript by design (no
// `with`, no constructors, no closures over locals). This proves the logic,
// not the engine: the built-ins below follow the GameMaker manual, and a
// difference between them and the real runner is not caught here.
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import zlib from 'node:zlib';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
export const SCRIPTS = ['RavensightBytes', 'RavensightScrub', 'RavensightTyped', 'RavensightCore', 'Ravensight', 'RavensightPlaytest'];

export function translate(source) {
  return source
    .replace(/^#macro\s+(\w+)\s+(.+)$/gm, 'var $1 = $2;')
    .replace(/>>(?![>=])/g, '>>>')
    .replace(/\[\$\s*/g, '[')
    .replace(/\[\?\s*([^\]]+)\]/g, '.get($1)');
}

const toCodePoints = s => Array.from(s);
const utf8 = s => Buffer.from(s, 'utf8');

/** A fresh GML world: built-ins, an in-memory save folder and http_request. */
export function createWorld(options = {}) {
  const files = options.files || new Map();
  const requests = [];
  const logs = [];
  let nextRequestId = 1;
  let nextBuffer = 1;
  let nextMap = 1;
  const buffers = new Map();
  const maps = new Map();
  // Sockets for the playtest pause hook: every call is recorded; a test
  // answers through world.gml.__rs_pt_async_network.
  const net = { sockets: [], connects: [], sent: [], destroyed: [], nextSocket: 1, createResult: options.netCreate, connectResult: options.netConnect ?? 0 };
  const world = { net, files, requests, logs, clock: { timer: 0, unixMs: 1800000000000 }, epsilon: 0.00001 };

  const buffer = id => {
    const b = buffers.get(id);
    if (!b) throw new Error(`buffer ${id} does not exist`);
    return b;
  };
  const ensure = (b, size) => {
    if (b.data.length >= size) return;
    if (b.type === 0) throw new Error('fixed buffer overflow');
    const grown = new Uint8Array(Math.max(size, b.data.length * 2));
    grown.set(b.data);
    b.data = grown;
  };
  // A ds_map handle: an object with get() so that m[? k] works as m.get(k).
  const dsMap = entries => {
    const id = nextMap++;
    const m = new Map(entries || []);
    const handle = { id, map: m, get: k => m.get(k) };
    maps.set(id, handle);
    return handle;
  };

  const gml = {
    global: {},
    console,
    // types
    is_undefined: v => v === undefined,
    is_string: v => typeof v === 'string',
    is_real: v => typeof v === 'number',
    is_numeric: v => typeof v === 'number' || typeof v === 'boolean',
    is_bool: v => typeof v === 'boolean',
    is_struct: v => v !== null && typeof v === 'object' && !Array.isArray(v) && !(v instanceof Map) && !('map' in v && 'get' in v),
    is_array: v => Array.isArray(v),
    is_method: v => typeof v === 'function',
    is_int64: () => false,
    is_int32: () => false,
    int64: v => Math.trunc(Number(v)),
    real: v => {
      const n = Number(v);
      if (Number.isNaN(n)) throw new Error(`real(): not a number: ${v}`);
      return n;
    },
    string: v => {
      if (typeof v === 'string') return v;
      if (typeof v === 'boolean') return v ? 'true' : 'false';
      if (v === undefined) return 'undefined';
      if (typeof v === 'number') return Number.isInteger(v) ? String(v) : v.toFixed(2);
      return JSON.stringify(v);
    },
    // strings (1-based, by character)
    string_length: s => toCodePoints(s).length,
    string_byte_length: s => utf8(s).length,
    string_char_at: (s, i) => toCodePoints(s)[Math.max(1, i) - 1] ?? '',
    string_ord_at: (s, i) => (toCodePoints(s)[Math.max(1, i) - 1] ?? '').codePointAt(0) ?? -1,
    string_copy: (s, pos, len) => toCodePoints(s).slice(Math.max(1, pos) - 1, Math.max(1, pos) - 1 + Math.max(0, len)).join(''),
    string_pos: (sub, s) => {
      const i = s.indexOf(sub);
      return i < 0 ? 0 : toCodePoints(s.slice(0, i)).length + 1;
    },
    string_replace_all: (s, a, b) => s.split(a).join(b),
    string_lower: s => s.toLowerCase(),
    string_upper: s => s.toUpperCase(),
    string_format: (n, tot, dec) => n.toFixed(dec).padStart(tot, ' '),
    chr: n => String.fromCodePoint(n),
    ord: ch => ch.codePointAt(0),
    // arrays
    array_length: a => a.length,
    array_push: (a, ...v) => { a.push(...v); },
    array_create: (n, v = 0) => new Array(n).fill(v),
    array_copy: (dest, di, src, si, len) => { for (let k = 0; k < len; k++) dest[di + k] = src[si + k]; },
    array_resize: (a, n) => { const old = a.length; a.length = n; for (let k = old; k < n; k++) a[k] = 0; },
    array_delete: (a, i, n) => { a.splice(i, n); },
    array_insert: (a, i, ...v) => { a.splice(i, 0, ...v); },
    // structs and globals
    variable_struct_get_names: s => Object.keys(s),
    variable_struct_get: (s, k) => s[k],
    variable_struct_set: (s, k, v) => { s[k] = v; },
    variable_struct_exists: (s, k) => Object.prototype.hasOwnProperty.call(s, k),
    variable_struct_remove: (s, k) => { delete s[k]; },
    variable_global_exists: k => Object.prototype.hasOwnProperty.call(gml.global, k),
    // maths
    floor: Math.floor, ceil: Math.ceil, abs: Math.abs, min: Math.min, max: Math.max, round: Math.round,
    sqrt: Math.sqrt,
    // A pointer value: not undefined, a number, a string, an array or a struct,
    // so __rs_json_encode writes it as null (GameMaker's pointer_null).
    pointer_null: Symbol('pointer_null'),
    is_nan: v => typeof v === 'number' && Number.isNaN(v),
    is_infinity: v => v === Infinity || v === -Infinity,
    // GameMaker compares reals within this epsilon (0.00001 by default; 0
    // turns it off). JavaScript's == has none, so the tests cannot catch a
    // comparison that depends on it; they only check it is put back.
    math_get_epsilon: () => world.epsilon,
    math_set_epsilon: e => {
      if (!(typeof e === 'number' && e >= 0 && e < 1)) throw new Error(`math_set_epsilon: ${e} is outside 0 to 0.999999999`);
      world.epsilon = e;
    },
    random: n => (options.random ? options.random() : 0.5) * n,
    irandom: n => Math.floor(Math.random() * (n + 1)),
    randomise: () => Math.floor(Math.random() * 4294967296),
    random_get_seed: () => 1,
    // json
    json_parse: text => JSON.parse(text),
    // buffers
    buffer_fixed: 0, buffer_grow: 1, buffer_u8: 1, buffer_string: 11, buffer_text: 12, buffer_seek_start: 0,
    buffer_create: (size, type) => { const id = nextBuffer++; buffers.set(id, { data: new Uint8Array(size), pos: 0, used: 0, type }); return id; },
    buffer_delete: id => { buffer(id); buffers.delete(id); },
    buffer_exists: id => buffers.has(id),
    buffer_write: (id, type, v) => {
      const b = buffer(id);
      const bytes = type === gml.buffer_u8 ? [v & 255] : [...utf8(v), ...(type === gml.buffer_string ? [0] : [])];
      ensure(b, b.pos + bytes.length);
      b.data.set(bytes, b.pos);
      b.pos += bytes.length;
      b.used = Math.max(b.used, b.pos);
    },
    buffer_read: (id, type) => {
      const b = buffer(id);
      if (type !== gml.buffer_string) throw new Error('buffer_read: only buffer_string is used');
      let end = b.pos;
      const limit = b.type === 0 ? b.data.length : Math.max(b.used, b.data.length);
      while (end < limit && b.data[end] !== 0) end++;
      const s = Buffer.from(b.data.slice(b.pos, end)).toString('utf8');
      b.pos = Math.min(end + 1, limit);
      return s;
    },
    buffer_peek: (id, off) => buffer(id).data[off],
    buffer_copy: (src, srcOff, size, dest, destOff) => {
      const from = buffer(src).data.slice(srcOff, srcOff + size);
      const d = buffer(dest);
      ensure(d, destOff + size);
      d.data.set(from, destOff);
      d.used = Math.max(d.used, destOff + size);
    },
    buffer_seek: (id, base, off) => { buffer(id).pos = off; },
    buffer_tell: id => buffer(id).pos,
    buffer_get_size: id => buffer(id).data.length,
    buffer_set_used_size: (id, n) => { buffer(id).used = n; },
    buffer_compress: (id, off, size) => {
      const out = zlib.deflateSync(Buffer.from(buffer(id).data.slice(off, off + size)));
      const nid = nextBuffer++;
      buffers.set(nid, { data: new Uint8Array(out), pos: 0, used: out.length, type: 0 });
      return nid;
    },
    buffer_save_ext: (id, name, off, size) => { files.set(name, Buffer.from(buffer(id).data.slice(off, off + size))); },
    buffer_load: name => {
      if (!files.has(name)) return -1;
      const data = files.get(name);
      const nid = nextBuffer++;
      buffers.set(nid, { data: new Uint8Array(data), pos: 0, used: data.length, type: 0 });
      return nid;
    },
    // files
    file_exists: name => files.has(name),
    file_delete: name => files.delete(name),
    file_rename: (a, b) => {
      if (!files.has(a) || files.has(b)) return false;
      files.set(b, files.get(a));
      files.delete(a);
      return true;
    },
    // ds_map
    ds_type_map: 1,
    ds_map_create: () => dsMap(),
    ds_map_add: (m, k, v) => { m.map.set(k, v); },
    ds_map_destroy: m => { maps.delete(m.id); },
    ds_exists: (m, type) => type === 1 && Boolean(m) && typeof m === 'object' && maps.has(m.id),
    ds_map_find_first: m => m.map.keys().next().value,
    ds_map_find_next: (m, k) => { const keys = [...m.map.keys()]; return keys[keys.indexOf(k) + 1]; },
    // http
    http_request: (url, method, map, body) => {
      const id = nextRequestId++;
      const headers = Object.fromEntries(map.map);
      let bodyText = body;
      let bodyBytes;
      if (typeof body === 'number') {
        const b = buffer(body);
        bodyBytes = Buffer.from(b.data.slice(0, b.used));
        bodyText = undefined;
      }
      requests.push({ id, url, method, headers, body: bodyText, bodyBytes });
      return id;
    },
    // networking (raw TCP, the playtest pause hook only)
    network_socket_tcp: 0, network_type_connect: 1, network_type_disconnect: 2, network_type_data: 3, network_type_non_blocking_connect: 4,
    network_create_socket: type => {
      if (type !== 0) throw new Error('network_create_socket: only TCP is used');
      if (net.createResult !== undefined) return net.createResult;
      const id = net.nextSocket++;
      net.sockets.push(id);
      return id;
    },
    network_connect_raw_async: (socket, host, port) => { net.connects.push({ socket, host, port }); return net.connectResult; },
    network_send_raw: (socket, id, size) => {
      const b = buffer(id);
      net.sent.push({ socket, text: Buffer.from(b.data.slice(0, size)).toString('utf8') });
      return size;
    },
    network_destroy: socket => { net.destroyed.push(socket); },
    GM_runtime_version: '2024.11.0.0',
    // engine
    show_debug_message: m => { logs.push(String(m)); },
    get_timer: () => world.clock.timer,
    current_time: 0,
    delta_time: 0,
    fps_real: 60,
    game_save_id: '/save/',
    // A stand-in pointer; GameMaker returns the buffer's address in memory.
    buffer_get_address: id => { buffer(id); return `0x${(0x10000 + id).toString(16)}`; },
    date_get_timezone: () => 0,
    date_set_timezone: () => {},
    timezone_utc: 1,
    date_current_datetime: () => world.clock.unixMs / 86400000 + 25569,
    os_type: options.osType ?? 1, os_windows: 0, os_macosx: 1, os_linux: 6, os_ios: 4, os_tvos: 20, os_android: 5,
    // An HTML5 export: pass `browser` (any browser_* constant, not -1).
    os_browser: options.browser ?? -1, browser_not_a_browser: -1,
    os_version: 0x000F0001,
    os_is_paused: () => Boolean(world.paused),
    os_get_info: () => dsMap(Object.entries(options.osInfo || {})),
    environment_get_variable: k => (options.env || {})[k] || '',
    // The manual: index 0 is the executable (on HTML5, the page address
    // without its query), parameters run from 1 to parameter_count(), and
    // on HTML5 each one is a "name=value" of the page's query string.
    parameter_count: () => Math.max(0, (options.params || []).length - 1),
    parameter_string: i => (options.params || [])[i] ?? '',
    GM_version: '1.0.0.0',
    instance_exists: () => true,
    instance_create_depth: () => 0,
    obj_ravensight: 0,
    exception_unhandled_handler: fn => { const prev = world.exceptionHandler; world.exceptionHandler = fn; return prev; },
    game_end: () => { world.ended = (world.ended || 0) + 1; },
  };

  const context = vm.createContext(gml);
  for (const name of SCRIPTS) {
    const file = path.join(root, 'scripts', name, `${name}.gml`);
    vm.runInContext(translate(fs.readFileSync(file, 'utf8')), context, { filename: file });
  }
  world.gml = context;
  return world;
}

/** Answers the oldest request whose URL contains `fragment`. */
export function answer(world, fragment, status, body, headers = {}) {
  const index = world.requests.findIndex(r => r.url.includes(fragment));
  if (index < 0) throw new Error(`no request to ${fragment}; have ${world.requests.map(r => r.url).join(', ')}`);
  const [req] = world.requests.splice(index, 1);
  const load = {
    map: new Map([['id', req.id], ['status', status > 0 ? 0 : -1], ['http_status', status], ['result', body === undefined ? '' : JSON.stringify(body)]]),
    get(k) { return this.map.get(k); },
  };
  if (Object.keys(headers).length) {
    load.map.set('response_headers', world.gml.ds_map_create());
    for (const [k, v] of Object.entries(headers)) world.gml.ds_map_add(load.map.get('response_headers'), k, v);
  }
  world.gml.__rs_glue_async_http(load);
  return req;
}

/** The decoded request body: plain text or a gunzipped buffer. */
export function bodyOf(req) {
  if (req.bodyBytes) return zlib.gunzipSync(req.bodyBytes).toString('utf8');
  return req.body;
}
