// RavensightBytes: JSON, UTF-8 bytes, SHA-256, HMAC-SHA256, FNV-1a 64,
// CRC-32 and the gzip wrapper, in plain GML with no engine state.
//
// GameMaker has no SHA-256 and no gzip, so they are written here over its
// int64 bitwise operators. Every 32-bit value is masked with 0xFFFFFFFF
// after any operation that could carry past 32 bits.
//
// Part of ravensight-gamemaker. MIT licensed.

// ------------------------------------------------------------------ JSON

/// JSON text for a value: structs, arrays, strings, numbers, booleans and
/// undefined (null). Struct members that are undefined are left out.
function __rs_json_encode(_v) {
	if (is_undefined(_v)) return "null";
	if (is_bool(_v)) return _v ? "true" : "false";
	if (is_string(_v)) return __rs_json_string(_v);
	if (is_array(_v)) {
		var _out = "[";
		for (var _i = 0; _i < array_length(_v); _i++) {
			if (_i > 0) _out += ",";
			_out += __rs_json_encode(_v[_i]);
		}
		return _out + "]";
	}
	if (is_struct(_v)) {
		var _names = variable_struct_get_names(_v);
		var _out = "{";
		var _first = true;
		for (var _i = 0; _i < array_length(_names); _i++) {
			var _value = variable_struct_get(_v, _names[_i]);
			if (is_undefined(_value) || is_method(_value)) continue;
			if (!_first) _out += ",";
			_first = false;
			_out += __rs_json_string(_names[_i]) + ":" + __rs_json_encode(_value);
		}
		return _out + "}";
	}
	if (is_numeric(_v)) return __rs_json_number(_v);
	return "null";
}

/// A number as JSON: whole numbers without a fraction (so a millisecond
/// timestamp is never written in exponent form), others with up to ten
/// decimals and no trailing zeros. NaN and infinity are null.
function __rs_json_number(_n) {
	if (is_int64(_n) || is_int32(_n)) return string(_n);
	if (_n != _n || abs(_n) > 1e300) return "null";
	if (_n == floor(_n) && abs(_n) < 9007199254740992) return string(int64(_n));
	var _text = string_format(_n, 0, 10);
	while (string_char_at(_text, string_length(_text)) == "0") _text = string_copy(_text, 1, string_length(_text) - 1);
	if (string_char_at(_text, string_length(_text)) == ".") _text = string_copy(_text, 1, string_length(_text) - 1);
	return string_replace_all(_text, " ", "");
}

/// A JSON string literal: backslash, quote and control characters escaped,
/// everything else (UTF-8 included) passed through.
function __rs_json_string(_s) {
	_s = string_replace_all(_s, "\\", "\\\\");
	_s = string_replace_all(_s, "\"", "\\\"");
	_s = string_replace_all(_s, "\n", "\\n");
	_s = string_replace_all(_s, "\r", "\\r");
	_s = string_replace_all(_s, "\t", "\\t");
	for (var _c = 1; _c < 32; _c++) {
		if (_c == 9 || _c == 10 || _c == 13) continue;
		var _ch = chr(_c);
		if (string_pos(_ch, _s) > 0) _s = string_replace_all(_s, _ch, "\\u00" + __rs_hex_byte(_c));
	}
	if (string_pos(chr(127), _s) > 0) _s = string_replace_all(_s, chr(127), "\\u007f");
	return "\"" + _s + "\"";
}

/// Parsed JSON, or undefined for anything that does not parse.
function __rs_json_decode(_text) {
	if (!is_string(_text) || _text == "") return undefined;
	try {
		return json_parse(_text);
	} catch (_e) {
		return undefined;
	}
}

// ------------------------------------------------------------- bytes

/// Two lowercase hex digits for a byte.
function __rs_hex_byte(_b) {
	var _digits = "0123456789abcdef";
	return string_char_at(_digits, ((_b >> 4) & 15) + 1) + string_char_at(_digits, (_b & 15) + 1);
}

/// The UTF-8 bytes of a string, as an array of numbers.
function __rs_utf8_bytes(_s) {
	var _size = string_byte_length(_s);
	var _out = array_create(_size, 0);
	if (_size == 0) return _out;
	var _buf = buffer_create(_size, buffer_fixed, 1);
	buffer_write(_buf, buffer_text, _s);
	for (var _i = 0; _i < _size; _i++) _out[_i] = buffer_peek(_buf, _i, buffer_u8);
	buffer_delete(_buf);
	return _out;
}

/// A string from UTF-8 bytes.
function __rs_bytes_string(_bytes) {
	var _n = array_length(_bytes);
	if (_n == 0) return "";
	var _buf = buffer_create(_n + 1, buffer_fixed, 1);
	for (var _i = 0; _i < _n; _i++) buffer_write(_buf, buffer_u8, _bytes[_i]);
	buffer_write(_buf, buffer_u8, 0);
	buffer_seek(_buf, buffer_seek_start, 0);
	var _s = buffer_read(_buf, buffer_string);
	buffer_delete(_buf);
	return _s;
}

/// At most `_max` bytes of a string, never ending inside a UTF-8 character.
/// Bytes are never fewer than the characters the server counts, so the
/// result is within a character limit of the same number.
function __rs_cut(_s, _max) {
	if (!is_string(_s)) return _s;
	if (string_byte_length(_s) <= _max) return _s;
	var _bytes = __rs_utf8_bytes(_s);
	var _stop = _max;
	while (_stop > 0 && _bytes[_stop] >= 128 && _bytes[_stop] < 192) _stop -= 1;
	array_resize(_bytes, _stop);
	return __rs_bytes_string(_bytes);
}

/// Characters as the server counts them: UTF-16 code units.
function __rs_utf16_length(_s) {
	var _bytes = __rs_utf8_bytes(_s);
	var _units = 0;
	for (var _i = 0; _i < array_length(_bytes); _i++) {
		var _b = _bytes[_i];
		if (_b < 128 || _b >= 192) _units += 1;
		if (_b >= 240) _units += 1;
	}
	return _units;
}

// ------------------------------------------------------------- SHA-256

function __rs_sha256_k() {
	if (variable_global_exists("__rs_sha256_k")) return global.__rs_sha256_k;
	global.__rs_sha256_k = [
		0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
		0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
		0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
		0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
		0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
		0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
		0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
		0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
	];
	return global.__rs_sha256_k;
}

/// Rotate a 32-bit value right.
function __rs_ror(_x, _n) {
	return ((_x >> _n) | (_x << (32 - _n))) & 0xFFFFFFFF;
}

/// The 32 byte SHA-256 digest of a byte array, as a byte array.
function __rs_sha256(_msg) {
	var _k = __rs_sha256_k();
	var _h = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19];
	var _len = array_length(_msg);
	var _padded = array_create(_len, 0);
	array_copy(_padded, 0, _msg, 0, _len);
	array_push(_padded, 128);
	while ((array_length(_padded) % 64) != 56) array_push(_padded, 0);
	var _bits = _len * 8;
	var _hi = floor(_bits / 4294967296);
	var _lo = _bits - _hi * 4294967296;
	array_push(_padded, (_hi >> 24) & 255, (_hi >> 16) & 255, (_hi >> 8) & 255, _hi & 255);
	array_push(_padded, (_lo >> 24) & 255, (_lo >> 16) & 255, (_lo >> 8) & 255, _lo & 255);
	var _w = array_create(64, 0);
	for (var _chunk = 0; _chunk < array_length(_padded); _chunk += 64) {
		for (var _i = 0; _i < 16; _i++) {
			var _j = _chunk + _i * 4;
			_w[_i] = ((_padded[_j] << 24) | (_padded[_j + 1] << 16) | (_padded[_j + 2] << 8) | _padded[_j + 3]) & 0xFFFFFFFF;
		}
		for (var _i = 16; _i < 64; _i++) {
			var _x = _w[_i - 15];
			var _y = _w[_i - 2];
			var _s0 = __rs_ror(_x, 7) ^ __rs_ror(_x, 18) ^ (_x >> 3);
			var _s1 = __rs_ror(_y, 17) ^ __rs_ror(_y, 19) ^ (_y >> 10);
			_w[_i] = (_w[_i - 16] + _s0 + _w[_i - 7] + _s1) & 0xFFFFFFFF;
		}
		var _a = _h[0], _b = _h[1], _c = _h[2], _d = _h[3], _e = _h[4], _f = _h[5], _g = _h[6], _hh = _h[7];
		for (var _i = 0; _i < 64; _i++) {
			var _S1 = __rs_ror(_e, 6) ^ __rs_ror(_e, 11) ^ __rs_ror(_e, 25);
			var _ch = (_e & _f) ^ ((~_e) & 0xFFFFFFFF & _g);
			var _t1 = (_hh + _S1 + _ch + _k[_i] + _w[_i]) & 0xFFFFFFFF;
			var _S0 = __rs_ror(_a, 2) ^ __rs_ror(_a, 13) ^ __rs_ror(_a, 22);
			var _maj = (_a & _b) ^ (_a & _c) ^ (_b & _c);
			var _t2 = (_S0 + _maj) & 0xFFFFFFFF;
			_hh = _g; _g = _f; _f = _e;
			_e = (_d + _t1) & 0xFFFFFFFF;
			_d = _c; _c = _b; _b = _a;
			_a = (_t1 + _t2) & 0xFFFFFFFF;
		}
		_h[0] = (_h[0] + _a) & 0xFFFFFFFF; _h[1] = (_h[1] + _b) & 0xFFFFFFFF;
		_h[2] = (_h[2] + _c) & 0xFFFFFFFF; _h[3] = (_h[3] + _d) & 0xFFFFFFFF;
		_h[4] = (_h[4] + _e) & 0xFFFFFFFF; _h[5] = (_h[5] + _f) & 0xFFFFFFFF;
		_h[6] = (_h[6] + _g) & 0xFFFFFFFF; _h[7] = (_h[7] + _hh) & 0xFFFFFFFF;
	}
	var _out = array_create(32, 0);
	for (var _i = 0; _i < 8; _i++) {
		_out[_i * 4] = (_h[_i] >> 24) & 255;
		_out[_i * 4 + 1] = (_h[_i] >> 16) & 255;
		_out[_i * 4 + 2] = (_h[_i] >> 8) & 255;
		_out[_i * 4 + 3] = _h[_i] & 255;
	}
	return _out;
}

/// Lowercase hex of a byte array.
function __rs_hex(_bytes) {
	var _out = "";
	for (var _i = 0; _i < array_length(_bytes); _i++) _out += __rs_hex_byte(_bytes[_i]);
	return _out;
}

/// HMAC-SHA256 of two strings (their UTF-8 bytes), as 64 lowercase hex.
function __rs_hmac_sha256_hex(_key, _message) {
	var _k = __rs_utf8_bytes(_key);
	if (array_length(_k) > 64) _k = __rs_sha256(_k);
	while (array_length(_k) < 64) array_push(_k, 0);
	var _m = __rs_utf8_bytes(_message);
	var _inner = array_create(64 + array_length(_m), 0);
	var _outer = array_create(64, 0);
	for (var _i = 0; _i < 64; _i++) {
		_inner[_i] = _k[_i] ^ 0x36;
		_outer[_i] = _k[_i] ^ 0x5c;
	}
	array_copy(_inner, 64, _m, 0, array_length(_m));
	var _innerDigest = __rs_sha256(_inner);
	array_copy(_outer, 64, _innerDigest, 0, 32);
	return __rs_hex(__rs_sha256(_outer));
}

/// The delivery contract's signature: HMAC-SHA256 over "v1:<t>:<body>".
function __rs_sign(_secret, _t, _body) {
	return __rs_hmac_sha256_hex(_secret, "v1:" + string(int64(_t)) + ":" + _body);
}

// --------------------------------------------------------------- hashes

/// 64-bit FNV-1a of a string's UTF-8 bytes as 16 lowercase hex characters,
/// worked in two 32-bit halves with plain arithmetic so no step loses
/// precision.
function __rs_fnv1a64(_text) {
	var _bytes = __rs_utf8_bytes(_text);
	var _hi = 0xcbf29ce4;
	var _lo = 0x84222325;
	for (var _i = 0; _i < array_length(_bytes); _i++) {
		var _low = _lo % 256;
		_lo = _lo - _low + (_low ^ _bytes[_i]);
		var _product = _lo * 0x1b3;
		_hi = (_hi * 0x1b3 + _lo * 0x100 + floor(_product / 4294967296)) % 4294967296;
		_lo = _product % 4294967296;
	}
	return __rs_hex32(_hi) + __rs_hex32(_lo);
}

/// Eight lowercase hex digits of a 32-bit value.
function __rs_hex32(_n) {
	return __rs_hex_byte((_n >> 24) & 255) + __rs_hex_byte((_n >> 16) & 255) + __rs_hex_byte((_n >> 8) & 255) + __rs_hex_byte(_n & 255);
}

function __rs_crc_table() {
	if (variable_global_exists("__rs_crc_table")) return global.__rs_crc_table;
	var _table = array_create(256, 0);
	{
		for (var _n = 0; _n < 256; _n++) {
			var _c = _n;
			for (var _k = 0; _k < 8; _k++) {
				if ((_c & 1) == 1) _c = (0xEDB88320 ^ (_c >> 1)) & 0xFFFFFFFF;
				else _c = (_c >> 1) & 0xFFFFFFFF;
			}
			_table[_n] = _c;
		}
	}
	global.__rs_crc_table = _table;
	return _table;
}

/// CRC-32 (IEEE) of a byte array range.
function __rs_crc32(_bytes, _from, _count) {
	var _table = __rs_crc_table();
	var _crc = 0xFFFFFFFF;
	for (var _i = _from; _i < _from + _count; _i++) {
		_crc = (_table[(_crc ^ _bytes[_i]) & 255] ^ (_crc >> 8)) & 0xFFFFFFFF;
	}
	return (~_crc) & 0xFFFFFFFF;
}

/// A gzip (RFC 1952) byte array from text and the zlib (RFC 1950) byte
/// array that buffer_compress made of it: the deflate data is kept, the
/// zlib header and Adler-32 trailer are swapped for gzip's. undefined when
/// the zlib stream is not one.
function __rs_gzip_from_zlib(_zlib, _textBytes) {
	var _n = array_length(_zlib);
	if (_n < 6) return undefined;
	var _cmf = _zlib[0];
	var _flg = _zlib[1];
	if ((_cmf & 15) != 8 || ((_cmf * 256 + _flg) % 31) != 0 || (_flg & 32) != 0) return undefined;
	var _out = [0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 0xff];
	var _deflateLength = _n - 6;
	array_resize(_out, 10 + _deflateLength);
	array_copy(_out, 10, _zlib, 2, _deflateLength);
	var _crc = __rs_crc32(_textBytes, 0, array_length(_textBytes));
	var _size = array_length(_textBytes) % 4294967296;
	array_push(_out, _crc & 255, (_crc >> 8) & 255, (_crc >> 16) & 255, (_crc >> 24) & 255);
	array_push(_out, _size & 255, (_size >> 8) & 255, (_size >> 16) & 255, (_size >> 24) & 255);
	return _out;
}
