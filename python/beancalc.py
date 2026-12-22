#!/usr/bin/env python3
"""Inline calculator for beancount ledgers (used by :BeanCalc).

A port of `calculate()` and `src/calculator.jison` from the
vscode-aaronsbeancountutils extension. Reads one line on stdin and prints
`{"line": <rewritten line>, "result": <result>}` as JSON on stdout. Exits
non-zero with a message on stderr when the line can't be evaluated.

- A trailing `= <number>` from an earlier run is replaced.
- A posting with a cost (`Assets:X  10.673 VFIFXG {127.64 USD}`) evaluates to
  amount x cost and gets ` ;` appended before the result.
- Anything else is an expression (`+ - * / ^ ( )`), optionally behind a `;`
  comment marker. Precedence follows the jison grammar: unary minus binds
  tightest, then `^` (left-associative), then `* /`, then `+ -`.
- Arithmetic uses decimal.Decimal configured like decimal.js's defaults
  (20 significant digits, ROUND_HALF_UP), and results print like decimal.js's
  `toString()`. Where the final result would be Infinity or NaN (division by
  zero, a negative base with a fractional exponent), this exits with an error
  instead of writing that into the ledger.

Only the standard library is used.
"""

import decimal
import json
import re
import sys
from decimal import Decimal

# Division by zero is not trapped: like decimal.js it yields a signed Infinity,
# which can still lead to a finite result (1 / (1 / 0) = 0). Only a non-finite
# final result is refused. decimal.js's exponent range is effectively unlimited.
CONTEXT = decimal.Context(
    prec=20,
    rounding=decimal.ROUND_HALF_UP,
    Emax=decimal.MAX_EMAX,
    Emin=decimal.MIN_EMIN,
    traps=[decimal.InvalidOperation, decimal.Overflow],
)
# Only used to strip trailing zeros; decimal.js doesn't round literals.
EXACT = decimal.Context(prec=decimal.MAX_PREC)

# JavaScript's \w and \d are ASCII-only, so spell them out.
TRAILING_RESULT = re.compile(r"\s*;?\s*=\s*[-0-9.]+\Z")
POSTING = re.compile(r"^\s+[A-Za-z0-9_:]+\s+([0-9.-]+)\s+[A-Za-z0-9_]+\s+\{([0-9.-]+)")
LEADING_COMMENT = re.compile(r"^\s*;")

# Lexer: the jison rules, tried in order at each position.
NUMBER = re.compile(r"[0-9]+(?:\.[0-9]+)?\b", re.ASCII)
SPACE = re.compile(r"\s+")
LEXEMES = ("*", "/", "-", "+", "^", "(", ")")


class CalcError(Exception):
    pass


def tokenize(text):
    tokens = []
    pos = 0
    while pos < len(text):
        space = SPACE.match(text, pos)
        if space:
            pos = space.end()
            continue
        number = NUMBER.match(text, pos)
        if number:
            tokens.append(("NUMBER", number.group()))
            pos = number.end()
            continue
        for lexeme in LEXEMES:
            if text.startswith(lexeme, pos):
                tokens.append((lexeme, lexeme))
                pos += len(lexeme)
                break
        else:
            tokens.append(("INVALID", text[pos]))
            pos += 1
    tokens.append(("EOF", ""))
    return tokens


class Parser:
    """Precedence climbing over the jison grammar's operator table."""

    BINARY = {"+": (1, "left"), "-": (1, "left"), "*": (2, "left"), "/": (2, "left"), "^": (3, "left")}

    def __init__(self, text):
        self.tokens = tokenize(text)
        self.pos = 0

    def peek(self):
        return self.tokens[self.pos][0]

    def take(self):
        token = self.tokens[self.pos]
        self.pos += 1
        return token

    def fail(self, expected):
        kind, value = self.tokens[self.pos]
        got = "end of input" if kind == "EOF" else repr(value)
        raise CalcError(f"parse error: expected {expected}, got {got}")

    def parse(self):
        value = self.expression(1)
        if self.peek() != "EOF":
            self.fail("an operator")
        return value

    def expression(self, min_precedence):
        left = self.unary()
        while self.peek() in self.BINARY:
            precedence, assoc = self.BINARY[self.peek()]
            if precedence < min_precedence:
                break
            op = self.take()[0]
            right = self.expression(precedence + 1 if assoc == "left" else precedence)
            left = apply(op, left, right)
        return left

    def unary(self):
        # '-' e %prec UMINUS: binds tighter than every binary operator.
        if self.peek() == "-":
            self.take()
            return self.unary().copy_negate()
        if self.peek() == "(":
            self.take()
            value = self.expression(1)
            if self.peek() != ")":
                self.fail("')'")
            self.take()
            return value
        if self.peek() == "NUMBER":
            return Decimal(self.take()[1])
        self.fail("a number")


def apply(op, left, right):
    if op == "+":
        return CONTEXT.add(left, right)
    if op == "-":
        return CONTEXT.subtract(left, right)
    if op == "*":
        return CONTEXT.multiply(left, right)
    if op == "/":
        return CONTEXT.divide(left, right)
    if left.is_zero() and right.is_zero():
        return Decimal(1)  # decimal.js (like Math.pow) says 0^0 = 1
    return CONTEXT.power(left, right)


def to_js_string(value):
    """Format like decimal.js's Decimal#toString() with default settings."""
    if value.is_zero():
        return "0"
    value = value.normalize(EXACT)
    sign, digits, exponent = value.as_tuple()
    adjusted = len(digits) + exponent - 1
    if adjusted <= -7 or adjusted >= 21:
        mantissa = "".join(map(str, digits))
        if len(mantissa) > 1:
            mantissa = mantissa[0] + "." + mantissa[1:]
        text = f"{mantissa}e{'+' if adjusted >= 0 else '-'}{abs(adjusted)}"
    else:
        text = format(abs(value), "f")
    return ("-" if sign else "") + text


def calculate(line):
    """Return (result, new_line) for a ledger line, like the extension did."""
    line = TRAILING_RESULT.sub("", line)
    match = POSTING.match(line)
    try:
        if match:
            amount, cost = match.groups()
            result = CONTEXT.multiply(Decimal(amount), Decimal(cost))
            line += " ;"
        else:
            result = Parser(LEADING_COMMENT.sub("", line, count=1)).parse()
    except decimal.DecimalException as e:
        raise CalcError(f"invalid arithmetic ({type(e).__name__})") from None
    if not result.is_finite():
        raise CalcError(f"the result is {result} (division by zero?)")
    text = to_js_string(result)
    return text, f"{line} = {text}"


def main():
    line = sys.stdin.read()
    if line.endswith("\n"):
        line = line[:-1]
    try:
        result, new_line = calculate(line)
    except CalcError as e:
        print(f"beancalc: {e}", file=sys.stderr)
        return 1
    json.dump({"line": new_line, "result": result}, sys.stdout)
    sys.stdout.write("\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
