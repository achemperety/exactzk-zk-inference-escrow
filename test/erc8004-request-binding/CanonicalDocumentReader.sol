// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {RequestDocument} from "./PayloadBindingCheck.sol";

/// WRITTEN FOR THIS TEST CORPUS ONLY (docs/test-vectors/erc8004-request-binding/combined-v1/). Not
/// audited, never deployed, and not a general JSON library.
///
/// Reads a request document as profile `erc8004.request-binding.combined-v1` admits it. It replaces
/// the Foundry cheatcodes and the raw substring count the harness used before (at 9bd81c0), which an
/// independent review of `combined-v0` showed to read the JSON string "1" as a number, to miss a
/// duplicate spelled with a `\u` escape, and to count same-named members of nested objects.
///
/// - The text must be one JSON value (RFC 8259 grammar), an object, with only whitespace around it.
///   Every nested value is checked for grammar, to a depth of `MAX_DEPTH`.
/// - Member names of the root object are decoded (all JSON escapes, `\u` included, surrogate pairs
///   combined, lone surrogates refused) before they are compared.
/// - `agentId` and `chainId` must be JSON numbers in unsigned-integer form (digits only: no sign,
///   fraction or exponent) that fit in 256 bits; `validator` must be a JSON string whose decoded value
///   is `0x` followed by 40 hex digits.
/// - Each of the three may occur at most once among the root object's decoded member names.
///   Same-named members of nested objects do not count. Duplicates of other root members, and
///   duplicates inside nested objects, are accepted: combined-v1 leaves them open.
///
/// `parsed` is false on any violation. An absent field leaves its `has...` flag false.
library CanonicalDocumentReader {
    uint256 internal constant MAX_DEPTH = 32;

    struct Cursor {
        bytes s;
        uint256 i;
        bool bad;
    }

    function read(bytes memory text) internal pure returns (bool parsed, RequestDocument memory d) {
        Cursor memory c = Cursor(text, 0, false);
        _ws(c);
        if (_peek(c) != "{") return (false, d);
        c.i++;
        _ws(c);
        uint256 nAgent;
        uint256 nChain;
        uint256 nValidator;
        if (_peek(c) == "}") {
            c.i++;
        } else {
            while (true) {
                _ws(c);
                if (_peek(c) != '"') return (false, d);
                bytes32 name = keccak256(_string(c));
                _ws(c);
                if (c.bad || _peek(c) != ":") return (false, d);
                c.i++;
                _ws(c);
                if (name == keccak256("agentId")) {
                    if (++nAgent > 1) return (false, d);
                    d.hasAgentId = true;
                    d.agentId = _unsignedInteger(c);
                } else if (name == keccak256("chainId")) {
                    if (++nChain > 1) return (false, d);
                    d.hasChainId = true;
                    d.chainId = _unsignedInteger(c);
                } else if (name == keccak256("validator")) {
                    if (++nValidator > 1) return (false, d);
                    d.hasValidator = true;
                    d.validator = _addressString(c);
                } else {
                    _value(c, 1);
                }
                if (c.bad) return (false, d);
                _ws(c);
                bytes1 ch = _peek(c);
                c.i++;
                if (ch == ",") continue;
                if (ch == "}") break;
                return (false, d);
            }
        }
        _ws(c);
        if (c.i != text.length) return (false, d);
        return (true, d);
    }

    // ── values ───────────────────────────────────────────────────────────────

    function _value(Cursor memory c, uint256 depth) private pure {
        if (depth > MAX_DEPTH) {
            c.bad = true;
            return;
        }
        bytes1 ch = _peek(c);
        if (ch == '"') {
            _string(c);
        } else if (ch == "{") {
            c.i++;
            _ws(c);
            if (_peek(c) == "}") {
                c.i++;
                return;
            }
            while (!c.bad) {
                _ws(c);
                if (_peek(c) != '"') {
                    c.bad = true;
                    return;
                }
                _string(c);
                _ws(c);
                if (_peek(c) != ":") {
                    c.bad = true;
                    return;
                }
                c.i++;
                _ws(c);
                _value(c, depth + 1);
                _ws(c);
                ch = _peek(c);
                c.i++;
                if (ch == "}") return;
                if (ch != ",") c.bad = true;
            }
        } else if (ch == "[") {
            c.i++;
            _ws(c);
            if (_peek(c) == "]") {
                c.i++;
                return;
            }
            while (!c.bad) {
                _ws(c);
                _value(c, depth + 1);
                _ws(c);
                ch = _peek(c);
                c.i++;
                if (ch == "]") return;
                if (ch != ",") c.bad = true;
            }
        } else if (ch == "t") {
            _literal(c, "true");
        } else if (ch == "f") {
            _literal(c, "false");
        } else if (ch == "n") {
            _literal(c, "null");
        } else if (ch == "-" || _isDigit(ch)) {
            _number(c);
        } else {
            c.bad = true;
        }
    }

    /// A JSON number: -?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?
    function _number(Cursor memory c) private pure {
        if (_peek(c) == "-") c.i++;
        if (_peek(c) == "0") {
            c.i++;
        } else if (_isDigit(_peek(c))) {
            while (_isDigit(_peek(c))) c.i++;
        } else {
            c.bad = true;
            return;
        }
        if (_peek(c) == ".") {
            c.i++;
            if (!_isDigit(_peek(c))) {
                c.bad = true;
                return;
            }
            while (_isDigit(_peek(c))) c.i++;
        }
        if (_peek(c) == "e" || _peek(c) == "E") {
            c.i++;
            if (_peek(c) == "+" || _peek(c) == "-") c.i++;
            if (!_isDigit(_peek(c))) {
                c.bad = true;
                return;
            }
            while (_isDigit(_peek(c))) c.i++;
        }
    }

    /// A JSON number in unsigned-integer form, 0 or [1-9][0-9]*, below 2^256. A string or a sign is
    /// refused here. A fraction, an exponent or a digit after a leading 0 is refused by the caller,
    /// which accepts only whitespace, `,` or `}` after a root member's value.
    function _unsignedInteger(Cursor memory c) private pure returns (uint256 v) {
        bytes1 ch = _peek(c);
        if (!_isDigit(ch)) {
            c.bad = true;
            return 0;
        }
        if (ch == "0") {
            c.i++;
        } else {
            while (_isDigit(_peek(c))) {
                uint256 digit = uint8(_peek(c)) - 48;
                if (v > (type(uint256).max - digit) / 10) {
                    c.bad = true;
                    return 0;
                }
                v = v * 10 + digit;
                c.i++;
            }
        }
    }

    /// A JSON string whose decoded value is "0x" and 40 hex digits (either case; no checksum check).
    function _addressString(Cursor memory c) private pure returns (address a) {
        if (_peek(c) != '"') {
            c.bad = true;
            return address(0);
        }
        bytes memory s = _string(c);
        if (c.bad || s.length != 42 || s[0] != "0" || s[1] != "x") {
            c.bad = true;
            return address(0);
        }
        uint160 v;
        for (uint256 k = 2; k < 42; k++) {
            uint8 h = _hex(s[k]);
            if (h == 16) {
                c.bad = true;
                return address(0);
            }
            v = v * 16 + h;
        }
        return address(v);
    }

    /// Reads a JSON string at the cursor and returns its decoded bytes (UTF-8).
    function _string(Cursor memory c) private pure returns (bytes memory out) {
        if (_peek(c) != '"') {
            c.bad = true;
            return out;
        }
        c.i++;
        bytes memory s = c.s;
        out = new bytes(s.length - c.i);
        uint256 n;
        while (true) {
            if (c.i >= s.length) {
                c.bad = true;
                return out;
            }
            bytes1 ch = s[c.i++];
            if (ch == '"') break;
            if (uint8(ch) < 0x20) {
                c.bad = true;
                return out;
            }
            if (ch != "\\") {
                out[n++] = ch;
                continue;
            }
            if (c.i >= s.length) {
                c.bad = true;
                return out;
            }
            bytes1 e = s[c.i++];
            if (e == '"' || e == "\\" || e == "/") out[n++] = e;
            else if (e == "b") out[n++] = 0x08;
            else if (e == "f") out[n++] = 0x0c;
            else if (e == "n") out[n++] = 0x0a;
            else if (e == "r") out[n++] = 0x0d;
            else if (e == "t") out[n++] = 0x09;
            else if (e == "u") n = _unicodeEscape(c, out, n);
            else c.bad = true;
            if (c.bad) return out;
        }
        assembly {
            mstore(out, n)
        }
    }

    /// After `\u`: four hex digits, a second `\uXXXX` for a surrogate pair. Writes UTF-8 at `n`.
    function _unicodeEscape(Cursor memory c, bytes memory out, uint256 n) private pure returns (uint256) {
        uint256 cp = _hex4(c);
        if (cp >= 0xDC00 && cp <= 0xDFFF) c.bad = true;
        if (cp >= 0xD800 && cp <= 0xDBFF) {
            if (c.i + 1 >= c.s.length || c.s[c.i] != "\\" || c.s[c.i + 1] != "u") {
                c.bad = true;
            } else {
                c.i += 2;
                uint256 lo = _hex4(c);
                if (lo < 0xDC00 || lo > 0xDFFF) c.bad = true;
                cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00);
            }
        }
        if (c.bad) return n;
        if (cp < 0x80) {
            out[n++] = bytes1(uint8(cp));
        } else if (cp < 0x800) {
            out[n++] = bytes1(uint8(0xC0 | (cp >> 6)));
            out[n++] = bytes1(uint8(0x80 | (cp & 0x3F)));
        } else if (cp < 0x10000) {
            out[n++] = bytes1(uint8(0xE0 | (cp >> 12)));
            out[n++] = bytes1(uint8(0x80 | ((cp >> 6) & 0x3F)));
            out[n++] = bytes1(uint8(0x80 | (cp & 0x3F)));
        } else {
            out[n++] = bytes1(uint8(0xF0 | (cp >> 18)));
            out[n++] = bytes1(uint8(0x80 | ((cp >> 12) & 0x3F)));
            out[n++] = bytes1(uint8(0x80 | ((cp >> 6) & 0x3F)));
            out[n++] = bytes1(uint8(0x80 | (cp & 0x3F)));
        }
        return n;
    }

    function _hex4(Cursor memory c) private pure returns (uint256 v) {
        if (c.i + 4 > c.s.length) {
            c.bad = true;
            return 0;
        }
        for (uint256 k; k < 4; k++) {
            uint8 h = _hex(c.s[c.i++]);
            if (h == 16) {
                c.bad = true;
                return 0;
            }
            v = v * 16 + h;
        }
    }

    function _literal(Cursor memory c, bytes memory word) private pure {
        if (c.i + word.length > c.s.length) {
            c.bad = true;
            return;
        }
        for (uint256 k; k < word.length; k++) {
            if (c.s[c.i + k] != word[k]) {
                c.bad = true;
                return;
            }
        }
        c.i += word.length;
    }

    // ── characters ───────────────────────────────────────────────────────────

    function _ws(Cursor memory c) private pure {
        while (c.i < c.s.length) {
            bytes1 ch = c.s[c.i];
            if (ch != " " && ch != "\t" && ch != "\n" && ch != "\r") return;
            c.i++;
        }
    }

    /// The byte at the cursor, or 0x00 past the end (a raw 0x00 is never valid where it is tested).
    function _peek(Cursor memory c) private pure returns (bytes1) {
        return c.i < c.s.length ? c.s[c.i] : bytes1(0);
    }

    function _isDigit(bytes1 ch) private pure returns (bool) {
        return ch >= "0" && ch <= "9";
    }

    /// 0–15 for a hex digit, 16 otherwise.
    function _hex(bytes1 ch) private pure returns (uint8) {
        if (ch >= "0" && ch <= "9") return uint8(ch) - 48;
        if (ch >= "a" && ch <= "f") return uint8(ch) - 87;
        if (ch >= "A" && ch <= "F") return uint8(ch) - 55;
        return 16;
    }
}
