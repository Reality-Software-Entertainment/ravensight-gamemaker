// RavensightScrub: the device scrub of automatically captured error text.
//
// The rules of the errors contract ("Scrub", contract version 8), in the
// server's order, each a small scanner over UTF-8 bytes because GML has no
// regular expressions:
//  1. a URL loses its query, fragment and any user:password@ (up to the
//     last @ before the path); its scheme starts with an ASCII letter
//  2. Bearer tokens, JWT-shaped strings and gt_ keys become [token]
//  3. an email address becomes [email]
//  4. C:\Users\<name>, C:\Documents and Settings\<name>, /Users/<name>
//     and /home/<name> become ~ (a name may hold spaces, or be empty)
//  5. IPv4 and full IPv6 become [ip]; so does compressed IPv6 with a digit
//  6. a run of 32 or more of [A-Za-z0-9+/=_-] becomes [token] unless it is
//     a name in a call or member place, or a path with evidence; then an
//     address glued to the end of an [email] becomes [email], and an
//     IPv4-mapped address (::ffff:1.2.3.4) is one [ip]
//  7. last, every "://" after a word of any kind (a word byte is an ASCII
//     letter or digit, _ + . - or any character outside ASCII that is not
//     white space; the word may be empty) loses its user:password@, then its query and fragment
// Every other boundary is ASCII, as on the server. Every rule is linear: a
// rule that starts with a repeated class is only tried where a run starts.
// The binding cases are test/scrub-vectors.json, copied from the server.
//
// Part of ravensight-gamemaker. MIT licensed.

function __rs_at(_s, _i) {
	if (_i < 0 || _i >= array_length(_s)) return -1;
	return _s[_i];
}
function __rs_is_digit(_b) { return _b >= 48 && _b <= 57; }
function __rs_is_upper(_b) { return _b >= 65 && _b <= 90; }
function __rs_is_lower(_b) { return _b >= 97 && _b <= 122; }
function __rs_is_alpha(_b) { return __rs_is_upper(_b) || __rs_is_lower(_b); }
function __rs_is_alnum(_b) { return __rs_is_alpha(_b) || __rs_is_digit(_b); }
function __rs_is_word(_b) { return __rs_is_alnum(_b) || _b == 95; }
function __rs_is_hex_byte(_b) { return __rs_is_digit(_b) || (_b >= 97 && _b <= 102) || (_b >= 65 && _b <= 70); }
function __rs_is_space(_b) { return _b == 32 || (_b >= 9 && _b <= 13); }
function __rs_lower(_b) { return __rs_is_upper(_b) ? _b + 32 : _b; }
function __rs_boundary_before(_s, _i) { return !__rs_is_word(__rs_at(_s, _i - 1)); }
function __rs_is_quote_angle(_b) { return _b == 39 || _b == 34 || _b == 60 || _b == 62; }
function __rs_is_slash(_b) { return _b == 47 || _b == 92; }

/// The code point of the UTF-8 character that starts at _i, or -1.
function __rs_code_point_at(_s, _i) {
	var _b = __rs_at(_s, _i);
	if (_b < 0) return -1;
	if (_b < 128) return _b;
	var _n = 0;
	var _c = 0;
	if (_b >= 240) { _n = 3; _c = _b & 7; }
	else if (_b >= 224) { _n = 2; _c = _b & 15; }
	else if (_b >= 192) { _n = 1; _c = _b & 31; }
	else return -1;
	for (var _k = 1; _k <= _n; _k++) {
		var _x = __rs_at(_s, _i + _k);
		if (_x < 128 || _x >= 192) return -1;
		_c = _c * 64 + (_x & 63);
	}
	return _c;
}

/// White space as the server reads it (JavaScript's \s) at byte _i.
function __rs_is_ws_at(_s, _i) {
	var _b = __rs_at(_s, _i);
	if (_b < 0) return false;
	if (_b < 128) return __rs_is_space(_b);
	var _c = __rs_code_point_at(_s, _i);
	return _c == 160 || _c == 5760 || (_c >= 8192 && _c <= 8202) || _c == 8232 || _c == 8233 || _c == 8239 || _c == 8287 || _c == 12288 || _c == 65279;
}

/// A combining mark (contract: a mark right after the "(" means no call).
function __rs_is_combining_at(_s, _i) {
	var _c = __rs_code_point_at(_s, _i);
	return (_c >= 768 && _c <= 879) || (_c >= 6832 && _c <= 6911) || (_c >= 7616 && _c <= 7679) || (_c >= 8400 && _c <= 8447) || (_c >= 65056 && _c <= 65071);
}

/// True when the bytes from _i are the ASCII bytes _lit, optionally ignoring case.
function __rs_has(_s, _i, _lit, _ignoreCase) {
	var _n = array_length(_lit);
	if (_i < 0 || _i + _n > array_length(_s)) return false;
	for (var _k = 0; _k < _n; _k++) {
		var _got = _s[_i + _k];
		var _want = _lit[_k];
		if (_ignoreCase) { _want = __rs_lower(_want); _got = __rs_lower(_got); }
		if (_want != _got) return false;
	}
	return true;
}

function __rs_slice(_s, _from, _to) {
	var _out = array_create(max(0, _to - _from), 0);
	if (_to > _from) array_copy(_out, 0, _s, _from, _to - _from);
	return _out;
}

function __rs_has_digit(_s, _from, _to) {
	for (var _k = _from; _k < _to; _k++) {
		if (__rs_is_digit(_s[_k])) return true;
	}
	return false;
}

// "[token]", "[email]" and "[ip]" as bytes.
function __rs_token_bytes() { return [91, 116, 111, 107, 101, 110, 93]; }
function __rs_email_bytes() { return [91, 101, 109, 97, 105, 108, 93]; }
function __rs_ip_bytes() { return [91, 105, 112, 93]; }

// Each rule returns -1 for no match at _i, or a struct {stop, out}: the end
// of the match (exclusive) and the bytes that replace it.

/// A scheme byte of rule 1: ASCII letters and digits, "+", "." and "-".
function __rs_is_scheme(_b) { return __rs_is_alnum(_b) || _b == 43 || _b == 46 || _b == 45; }

/// An ASCII word byte of the last URL passes: letters, digits, "_", "+",
/// "." and "-".
function __rs_is_url_word(_b) { return __rs_is_word(_b) || _b == 43 || _b == 46 || _b == 45; }

/// The byte length of the word character of the last URL passes that
/// starts at _i, or 0 (contract version 8): an ASCII word byte, or any
/// character outside ASCII that is not white space.
function __rs_url_word_at(_s, _i) {
	var _b = __rs_at(_s, _i);
	if (_b < 0) return 0;
	if (_b < 128) return __rs_is_url_word(_b) ? 1 : 0;
	if (_b < 192) return 1;
	return __rs_is_ws_at(_s, _i) ? 0 : __rs_char_bytes(_s, _i);
}

/// True when the character before byte _i is a word character of the last
/// URL passes.
function __rs_url_word_before(_s, _i) {
	if (_i <= 0) return false;
	var _k = _i - 1;
	while (_k > 0 && _i - _k < 4 && _s[_k] >= 128 && _s[_k] < 192) _k -= 1;
	return __rs_url_word_at(_s, _k) > 0;
}

/// The end of "<word>://" when a word that starts at _i (at a boundary,
/// possibly empty) is followed by "://", or -1.
function __rs_url_word_end(_s, _i) {
	if (__rs_url_word_before(_s, _i)) return -1;
	var _j = _i;
	var _w = __rs_url_word_at(_s, _j);
	while (_w > 0) {
		_j += _w;
		_w = __rs_url_word_at(_s, _j);
	}
	if (!__rs_has(_s, _j, [58, 47, 47], false)) return -1;
	return _j + 3;
}

/// The end of the userinfo after _k: the last "@" before a "/", "?", "#", a
/// quote, < or > or white space, plus one; or -1 when there is none.
function __rs_userinfo_end(_s, _k) {
	var _u = _k;
	var _lastAt = -1;
	while (!__rs_url_stop(_s, _u) && __rs_at(_s, _u) != 47) {
		if (_s[_u] == 64) _lastAt = _u;
		_u += 1;
	}
	return _lastAt < 0 ? -1 : _lastAt + 1;
}

/// The end of a query or fragment at _e, or _e when there is none. It runs
/// to white space, a quote, < or >; a "(" or ")" does not end it.
function __rs_query_end(_s, _e) {
	var _b = __rs_at(_s, _e);
	if (_b != 63 && _b != 35) return _e;
	_e += 1;
	while (true) {
		_b = __rs_at(_s, _e);
		if (_b < 0 || __rs_is_quote_angle(_b) || __rs_is_ws_at(_s, _e)) break;
		_e += 1;
	}
	return _e;
}

/// A byte that ends a URL's host and path: white space, ?, #, a quote, < or >.
function __rs_url_stop(_s, _i) {
	var _b = __rs_at(_s, _i);
	return _b < 0 || _b == 63 || _b == 35 || __rs_is_quote_angle(_b) || __rs_is_ws_at(_s, _i);
}

function __rs_rule_url(_s, _i) {
	if (!__rs_is_alpha(__rs_at(_s, _i)) || __rs_is_scheme(__rs_at(_s, _i - 1))) return -1;
	var _j = _i;
	while (__rs_is_scheme(__rs_at(_s, _j))) _j += 1;
	if (!__rs_has(_s, _j, [58, 47, 47], false)) return -1;
	var _k = __rs_userinfo_end(_s, _j + 3);
	if (_k < 0) _k = _j + 3;
	var _h = _k;
	while (!__rs_url_stop(_s, _h)) _h += 1;
	var _out = __rs_slice(_s, _i, _j + 3);
	__rs_append(_out, _s, _k, _h);
	return { stop: __rs_query_end(_s, _h), out: _out };
}

// Last pass A: <word>://user:password@ becomes <word>://.
function __rs_rule_url_userinfo(_s, _i) {
	var _w = __rs_url_word_end(_s, _i);
	if (_w < 0) return -1;
	var _k = __rs_userinfo_end(_s, _w);
	if (_k < 0) return -1;
	return { stop: _k, out: __rs_slice(_s, _i, _w) };
}

// Last pass B: <word>://<host and path> keeps those and loses its query
// and fragment.
function __rs_rule_url_query(_s, _i) {
	var _w = __rs_url_word_end(_s, _i);
	if (_w < 0) return -1;
	var _h = _w;
	while (!__rs_url_stop(_s, _h)) _h += 1;
	return { stop: __rs_query_end(_s, _h), out: __rs_slice(_s, _i, _h) };
}

/// The byte length of the UTF-8 character at _i (1 for a stray byte).
function __rs_char_bytes(_s, _i) {
	var _b = __rs_at(_s, _i);
	if (_b >= 240) return 4;
	if (_b >= 224) return 3;
	if (_b >= 192) return 2;
	return 1;
}

function __rs_rule_bearer(_s, _i) {
	if (__rs_lower(__rs_at(_s, _i)) != 98 || !__rs_boundary_before(_s, _i)) return -1;
	if (!__rs_has(_s, _i, [98, 101, 97, 114, 101, 114], true)) return -1;
	var _j = _i + 6;
	if (!__rs_is_ws_at(_s, _j)) return -1;
	while (__rs_is_ws_at(_s, _j)) _j += __rs_char_bytes(_s, _j);
	if (!__rs_is_bearer_char(__rs_at(_s, _j))) return -1;
	while (__rs_is_bearer_char(__rs_at(_s, _j))) _j += 1;
	while (__rs_at(_s, _j) == 61) _j += 1;
	return { stop: _j, out: __rs_token_bytes() };
}
function __rs_is_bearer_char(_b) { return __rs_is_alnum(_b) || _b == 45 || _b == 46 || _b == 95 || _b == 126 || _b == 43 || _b == 47; }

function __rs_is_b64url(_b) { return __rs_is_word(_b) || _b == 45; }
/// Version 7's JWT rule in linear time: at an "eyJ" after an ASCII word
/// boundary the whole pattern is tried; when it fails, every later start in
/// the same [A-Za-z0-9_-] segment would fail the same way, so the segment
/// is passed over unchanged (contract version 8).
function __rs_rule_jwt(_s, _i) {
	if (__rs_at(_s, _i) != 101 || !__rs_has(_s, _i, [101, 121, 74], false) || !__rs_boundary_before(_s, _i)) return -1;
	var _seg = _i;
	while (__rs_is_b64url(__rs_at(_s, _seg))) _seg += 1;
	var _j = _i + 3;
	var _ok = __rs_is_b64url(__rs_at(_s, _j));
	if (_ok) {
		_j = _seg;
		_ok = __rs_at(_s, _j) == 46 && __rs_is_b64url(__rs_at(_s, _j + 1));
	}
	if (_ok) {
		_j += 1;
		while (__rs_is_b64url(__rs_at(_s, _j))) _j += 1;
		_ok = __rs_at(_s, _j) == 46;
	}
	if (!_ok) return { stop: _seg, out: __rs_slice(_s, _i, _seg) };
	_j += 1;
	while (__rs_is_b64url(__rs_at(_s, _j))) _j += 1;
	return { stop: _j, out: __rs_token_bytes() };
}

function __rs_rule_gt_key(_s, _i) {
	if (__rs_at(_s, _i) != 103 || !__rs_has(_s, _i, [103, 116, 95], false) || !__rs_boundary_before(_s, _i) || !__rs_is_word(__rs_at(_s, _i + 3))) return -1;
	var _j = _i + 3;
	while (__rs_is_word(__rs_at(_s, _j))) _j += 1;
	return { stop: _j, out: __rs_token_bytes() };
}

function __rs_is_local_char(_b) { return __rs_is_alnum(_b) || _b == 46 || _b == 95 || _b == 37 || _b == 43 || _b == 45; }
function __rs_is_domain_char(_b) { return __rs_is_alnum(_b) || _b == 46 || _b == 45; }
/// The end of an email address that starts exactly at _i (no lookbehind),
/// or -1.
function __rs_email_end(_s, _i) {
	var _at = _i;
	while (__rs_is_local_char(__rs_at(_s, _at))) _at += 1;
	if (_at == _i || __rs_at(_s, _at) != 64) return -1;
	var _d = _at + 1;
	while (__rs_is_domain_char(__rs_at(_s, _d))) _d += 1;
	for (var _dot = _d - 1; _dot >= _at + 2; _dot--) {
		if (_s[_dot] == 46 && __rs_is_alpha(__rs_at(_s, _dot + 1)) && __rs_is_alpha(__rs_at(_s, _dot + 2))) {
			var _e = _dot + 1;
			while (_e < _d && __rs_is_alpha(_s[_e])) _e += 1;
			return _e;
		}
	}
	return -1;
}

/// An email address becomes [email] (version 7's rule).
function __rs_rule_email(_s, _i) {
	if (!__rs_is_local_char(__rs_at(_s, _i)) || __rs_is_local_char(__rs_at(_s, _i - 1))) return -1;
	var _e = __rs_email_end(_s, _i);
	if (_e < 0) return -1;
	return { stop: _e, out: __rs_email_bytes() };
}

/// After the long runs: at the end of an [email], another address may start
/// exactly there (user@mail.com_admin@mail.com); each one glued on becomes
/// [email] too (contract version 8). Only ever removes more than version 7.
function __rs_rule_glued_email(_s, _i) {
	if (!__rs_has(_s, _i, __rs_email_bytes(), false)) return -1;
	var _e = _i + 7;
	var _out = __rs_email_bytes();
	var _next = __rs_email_end(_s, _e);
	if (_next < 0) return -1;
	while (_next >= 0) {
		__rs_append(_out, __rs_email_bytes(), 0, 7);
		_e = _next;
		_next = __rs_email_end(_s, _e);
	}
	return { stop: _e, out: _out };
}

/// A home folder name may hold spaces, or be empty; it stops at a
/// separator, a quote, <, >, : or a line break. Returns its end.
function __rs_home_name_end(_s, _j) {
	while (true) {
		var _b = __rs_at(_s, _j);
		if (_b < 0 || __rs_is_slash(_b) || _b == 39 || _b == 34 || _b == 60 || _b == 62 || _b == 58 || _b == 13 || _b == 10) break;
		_j += 1;
	}
	return _j;
}

// [A-Za-z]:[\\/](?:Users|Documents and Settings)[\\/][^/\\'"<>:\r\n]*
// (case-insensitive, no boundary before the drive letter)
function __rs_rule_home_windows(_s, _i) {
	if (!__rs_is_alpha(__rs_at(_s, _i)) || __rs_at(_s, _i + 1) != 58 || !__rs_is_slash(__rs_at(_s, _i + 2))) return -1;
	var _after = -1;
	if (__rs_has(_s, _i + 3, [117, 115, 101, 114, 115], true) && __rs_is_slash(__rs_at(_s, _i + 8))) _after = _i + 8;
	else if (__rs_has(_s, _i + 3, [100, 111, 99, 117, 109, 101, 110, 116, 115, 32, 97, 110, 100, 32, 115, 101, 116, 116, 105, 110, 103, 115], true) && __rs_is_slash(__rs_at(_s, _i + 25))) _after = _i + 25;
	if (_after < 0) return -1;
	return { stop: __rs_home_name_end(_s, _after + 1), out: [126] };
}

// \/(?:Users|home)\/[^/\\'"<>:\r\n]*
function __rs_rule_home_unix(_s, _i) {
	if (__rs_at(_s, _i) != 47) return -1;
	var _j;
	if (__rs_has(_s, _i + 1, [85, 115, 101, 114, 115, 47], false)) _j = _i + 7;
	else if (__rs_has(_s, _i + 1, [104, 111, 109, 101, 47], false)) _j = _i + 6;
	else return -1;
	return { stop: __rs_home_name_end(_s, _j), out: [126] };
}

function __rs_rule_ipv4(_s, _i) {
	if (!__rs_is_digit(__rs_at(_s, _i)) || !__rs_boundary_before(_s, _i)) return -1;
	var _j = _i;
	for (var _group = 1; _group <= 4; _group++) {
		var _start = _j;
		while (__rs_is_digit(__rs_at(_s, _j)) && _j - _start < 4) _j += 1;
		var _len = _j - _start;
		if (_len < 1 || _len > 3) return -1;
		if (_group < 4) {
			if (__rs_at(_s, _j) != 46) return -1;
			_j += 1;
		}
	}
	if (__rs_is_word(__rs_at(_s, _j))) return -1;
	return { stop: _j, out: __rs_ip_bytes() };
}

function __rs_rule_ipv6_full(_s, _i) {
	if (!__rs_is_hex_byte(__rs_at(_s, _i)) || !__rs_boundary_before(_s, _i)) return -1;
	var _j = _i;
	for (var _group = 1; _group <= 8; _group++) {
		var _start = _j;
		while (__rs_is_hex_byte(__rs_at(_s, _j)) && _j - _start < 4) _j += 1;
		if (_j == _start) return -1;
		if (_group < 8) {
			if (__rs_at(_s, _j) != 58) return -1;
			_j += 1;
		}
	}
	if (__rs_is_word(__rs_at(_s, _j))) return -1;
	return { stop: _j, out: __rs_ip_bytes() };
}

/// The ends of [0-9a-f]{1,4}(:[0-9a-f]{1,4}){0,_groupsLeft} from _i, in the
/// order a backtracking engine tries them, appended to _out.
function __rs_hex_chain_ends(_s, _i, _groupsLeft, _out) {
	for (var _length = 4; _length >= 1; _length--) {
		var _ok = true;
		for (var _k = 0; _k < _length; _k++) {
			if (!__rs_is_hex_byte(__rs_at(_s, _i + _k))) { _ok = false; break; }
		}
		if (_ok) {
			var _e = _i + _length;
			if (_groupsLeft > 0 && __rs_at(_s, _e) == 58) __rs_hex_chain_ends(_s, _e + 1, _groupsLeft - 1, _out);
			array_push(_out, _e);
		}
	}
	return _out;
}

/// The end of "::" at _c and the hex groups after it that end at a
/// boundary, if any.
function __rs_ipv6_short_after(_s, _c) {
	var _ends = __rs_hex_chain_ends(_s, _c + 2, 6, []);
	for (var _k = 0; _k < array_length(_ends); _k++) {
		if (!__rs_is_word(__rs_at(_s, _ends[_k]))) return _ends[_k];
	}
	return _c + 2;
}

function __rs_rule_ipv6_short(_s, _i) {
	var _e = -1;
	if (__rs_is_hex_byte(__rs_at(_s, _i)) && __rs_boundary_before(_s, _i)) {
		var _ends = __rs_hex_chain_ends(_s, _i, 6, []);
		for (var _k = 0; _k < array_length(_ends); _k++) {
			if (__rs_at(_s, _ends[_k]) == 58 && __rs_at(_s, _ends[_k] + 1) == 58) { _e = __rs_ipv6_short_after(_s, _ends[_k]); break; }
		}
	}
	if (_e < 0 && __rs_at(_s, _i) == 58 && __rs_at(_s, _i + 1) == 58) _e = __rs_ipv6_short_after(_s, _i);
	if (_e < 0) return -1;
	// A match needs a digit, so Face::Add stays.
	if (__rs_has_digit(_s, _i, _e)) return { stop: _e, out: __rs_ip_bytes() };
	return { stop: _e, out: __rs_slice(_s, _i, _e) };
}

function __rs_is_hex_colon(_b) { return __rs_is_hex_byte(_b) || _b == 58; }

// An IPv4-mapped address, already ::ffff:[ip] here: a run of hex digits and
// colons that ends in ":" right before "[ip]" is one [ip] when it has "::".
function __rs_rule_ipv6_mapped(_s, _i) {
	if (!__rs_is_hex_colon(__rs_at(_s, _i)) || __rs_is_hex_colon(__rs_at(_s, _i - 1))) return -1;
	var _j = _i;
	var _double = false;
	while (__rs_is_hex_colon(__rs_at(_s, _j))) {
		if (_s[_j] == 58 && __rs_at(_s, _j + 1) == 58) _double = true;
		_j += 1;
	}
	if (_s[_j - 1] != 58 || !__rs_has(_s, _j, __rs_ip_bytes(), false)) return -1;
	if (_double) return { stop: _j + 4, out: __rs_ip_bytes() };
	return { stop: _j + 4, out: __rs_slice(_s, _i, _j + 4) };
}

function __rs_is_run_char(_b) { return __rs_is_alnum(_b) || _b == 43 || _b == 47 || _b == 61 || _b == 95 || _b == 45; }

/// A word part (contract version 7): lowercase [a-z0-9]+, CamelCase
/// [A-Z][a-z0-9]*([A-Z][a-z0-9]+)* or an acronym [A-Z0-9]{1,6}, under 32
/// bytes; its digits are one run of at most 4 at its end, and an acronym
/// with a capital and a digit is at most 3 bytes.
function __rs_is_word_part(_s, _from, _to) {
	var _n = _to - _from;
	if (_n <= 0 || _n >= 32) return false;
	var _allLower = true;
	var _allAcronym = _n <= 6;
	var _upper = false;
	var _digits = 0;
	var _digitsEnded = false;
	for (var _k = _from; _k < _to; _k++) {
		var _b = _s[_k];
		if (!(__rs_is_lower(_b) || __rs_is_digit(_b))) _allLower = false;
		if (!(__rs_is_upper(_b) || __rs_is_digit(_b))) _allAcronym = false;
		if (__rs_is_upper(_b)) _upper = true;
		if (__rs_is_digit(_b)) {
			if (_digitsEnded) return false;
			_digits += 1;
		} else if (_digits > 0) {
			_digitsEnded = true;
		}
	}
	if (_digitsEnded || _digits > 4) return false;
	if (_allAcronym) return !(_upper && _digits > 0 && _n > 3);
	if (_allLower) return true;
	if (!__rs_is_upper(_s[_from])) return false;
	var _k = _from + 1;
	while (_k < _to && (__rs_is_lower(_s[_k]) || __rs_is_digit(_s[_k]))) _k += 1;
	while (_k < _to) {
		if (!__rs_is_upper(_s[_k])) return false;
		_k += 1;
		if (!(_k < _to && (__rs_is_lower(_s[_k]) || __rs_is_digit(_s[_k])))) return false;
		while (_k < _to && (__rs_is_lower(_s[_k]) || __rs_is_digit(_s[_k]))) _k += 1;
	}
	return true;
}

/// Split on "_" or "-": every part is a word part. An empty part is allowed
/// only when _allowEmpty (a name), never in a path piece.
function __rs_is_words(_s, _from, _to, _allowEmpty) {
	var _start = _from;
	for (var _k = _from; _k <= _to; _k++) {
		if (_k == _to || _s[_k] == 95 || _s[_k] == 45) {
			if (_k == _start) {
				if (!_allowEmpty) return false;
			} else if (!__rs_is_word_part(_s, _start, _k)) {
				return false;
			}
			_start = _k + 1;
		}
	}
	return true;
}

/// A "(" at _i that no combining mark follows.
function __rs_call_at(_s, _i) {
	return __rs_at(_s, _i) == 40 && !__rs_is_combining_at(_s, _i + 1);
}

/// A real extension at _i: "." and 1 to 6 letters or digits, then the end or
/// a byte that cannot continue a run.
function __rs_extension_at(_s, _i) {
	if (__rs_at(_s, _i) != 46) return false;
	var _j = _i + 1;
	while (__rs_is_alnum(__rs_at(_s, _j)) && _j - _i <= 6) _j += 1;
	var _n = _j - _i - 1;
	return _n >= 1 && _n <= 6 && !__rs_is_run_char(__rs_at(_s, _j));
}

/// A name: no digit and no "/", made of words, and in a code place: a call
/// after it ("(" or " ("), or right after "." or "::".
function __rs_is_name(_s, _from, _to) {
	for (var _k = _from; _k < _to; _k++) if (__rs_is_digit(_s[_k]) || _s[_k] == 47) return false;
	if (!__rs_is_words(_s, _from, _to, true)) return false;
	if (__rs_call_at(_s, _to)) return true;
	if (__rs_at(_s, _to) == 32 && __rs_call_at(_s, _to + 1)) return true;
	if (__rs_at(_s, _from - 1) == 46) return true;
	return _from >= 2 && _s[_from - 1] == 58 && _s[_from - 2] == 58;
}

/// A path: has "/", every "/" piece empty or under 32 bytes and made of
/// words with no empty part, and starts with "/" or is followed by a real
/// extension.
function __rs_is_path(_s, _from, _to) {
	var _slash = false;
	for (var _k = _from; _k < _to; _k++) if (_s[_k] == 47) _slash = true;
	if (!_slash) return false;
	if (_s[_from] != 47 && !__rs_extension_at(_s, _to)) return false;
	var _start = _from;
	for (var _k = _from; _k <= _to; _k++) {
		if (_k == _to || _s[_k] == 47) {
			if (_k > _start && (_k - _start >= 32 || !__rs_is_words(_s, _start, _k, false))) return false;
			_start = _k + 1;
		}
	}
	return true;
}

function __rs_rule_long_run(_s, _i) {
	if (!__rs_is_run_char(__rs_at(_s, _i)) || __rs_is_run_char(__rs_at(_s, _i - 1))) return -1;
	var _j = _i;
	while (__rs_is_run_char(__rs_at(_s, _j))) _j += 1;
	if (_j - _i < 32) return -1;
	if (__rs_is_name(_s, _i, _j) || __rs_is_path(_s, _i, _j)) return { stop: _j, out: __rs_slice(_s, _i, _j) };
	return { stop: _j, out: __rs_token_bytes() };
}

function __rs_scrub_rule(_rule, _s, _i) {
	switch (_rule) {
		case 0: return __rs_rule_url(_s, _i);
		case 1: return __rs_rule_bearer(_s, _i);
		case 2: return __rs_rule_jwt(_s, _i);
		case 3: return __rs_rule_gt_key(_s, _i);
		case 4: return __rs_rule_email(_s, _i);
		case 5: return __rs_rule_home_windows(_s, _i);
		case 6: return __rs_rule_home_unix(_s, _i);
		case 7: return __rs_rule_ipv4(_s, _i);
		case 8: return __rs_rule_ipv6_full(_s, _i);
		case 9: return __rs_rule_ipv6_short(_s, _i);
		case 10: return __rs_rule_long_run(_s, _i);
		case 11: return __rs_rule_glued_email(_s, _i);
		case 12: return __rs_rule_ipv6_mapped(_s, _i);
		case 13: return __rs_rule_url_userinfo(_s, _i);
		case 14: return __rs_rule_url_query(_s, _i);
	}
	return -1;
}

/// Appends _src[_from, _to) to _out.
function __rs_append(_out, _src, _from, _to) {
	if (_to <= _from) return;
	var _base = array_length(_out);
	array_resize(_out, _base + _to - _from);
	array_copy(_out, _base, _src, _from, _to - _from);
}

/// Per rule, two 256-entry tables: [0] the bytes a match can start with,
/// [1] the bytes that, right before a position, rule a match out there
/// (each rule's own start check stays; these only skip calls).
function __rs_scrub_tables() {
	if (variable_global_exists("__rs_scrub_tables")) return global.__rs_scrub_tables;
	var _tables = array_create(15, 0);
	for (var _rule = 0; _rule < 15; _rule++) {
		var _start = array_create(256, false);
		var _block = array_create(256, false);
		for (var _b = 0; _b < 256; _b++) {
			switch (_rule) {
				case 0: _start[_b] = __rs_is_alpha(_b); _block[_b] = __rs_is_scheme(_b); break;
				case 1: _start[_b] = _b == 66 || _b == 98; _block[_b] = __rs_is_word(_b); break;
				case 2: _start[_b] = _b == 101; _block[_b] = __rs_is_word(_b); break;
				case 3: _start[_b] = _b == 103; _block[_b] = __rs_is_word(_b); break;
				case 4: _start[_b] = __rs_is_local_char(_b); _block[_b] = __rs_is_local_char(_b); break;
				case 5: _start[_b] = __rs_is_alpha(_b); break;
				case 6: _start[_b] = _b == 47; break;
				case 7: _start[_b] = __rs_is_digit(_b); _block[_b] = __rs_is_word(_b); break;
				case 8: _start[_b] = __rs_is_hex_byte(_b); _block[_b] = __rs_is_word(_b); break;
				case 9: _start[_b] = __rs_is_hex_colon(_b); break;
				case 10: _start[_b] = __rs_is_run_char(_b); _block[_b] = __rs_is_run_char(_b); break;
				case 11: _start[_b] = _b == 91; break;
				case 12: _start[_b] = __rs_is_hex_colon(_b); _block[_b] = __rs_is_hex_colon(_b); break;
				default: _start[_b] = __rs_is_url_word(_b) || _b == 58 || _b >= 192; _block[_b] = __rs_is_url_word(_b); break;
			}
		}
		_tables[_rule] = [_start, _block];
	}
	global.__rs_scrub_tables = _tables;
	return _tables;
}

/// The scrubbed text. Anything that is not a non-empty string is returned
/// unchanged. Unmatched bytes are copied in spans, not one at a time, and
/// a rule is called only where its tables allow a match.
function __rs_scrub(_text) {
	if (!is_string(_text) || _text == "") return _text;
	var _s = __rs_utf8_bytes(_text);
	var _tables = __rs_scrub_tables();
	for (var _rule = 0; _rule <= 14; _rule++) {
		var _out = [];
		var _i = 0;
		var _copied = 0;
		var _n = array_length(_s);
		var _start = _tables[_rule][0];
		var _block = _tables[_rule][1];
		while (_i < _n) {
			if (!_start[_s[_i]] || (_i > 0 && _block[_s[_i - 1]])) {
				_i += 1;
				continue;
			}
			var _m = __rs_scrub_rule(_rule, _s, _i);
			if (is_struct(_m) && _m.stop > _i) {
				__rs_append(_out, _s, _copied, _i);
				__rs_append(_out, _m.out, 0, array_length(_m.out));
				_i = _m.stop;
				_copied = _i;
			} else {
				_i += 1;
			}
		}
		__rs_append(_out, _s, _copied, _n);
		_s = _out;
	}
	return __rs_bytes_string(_s);
}
