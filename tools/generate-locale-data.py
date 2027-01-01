#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Writes modules/ui/source/bluelava/modules/ui/locale_data.d from Unicode CLDR.

Download the cldr-core, cldr-numbers-full and cldr-dates-full packages of one CLDR version from npm,
extract each, and pass the three `package` folders:

    python3 tools/generate-locale-data.py cldr-core/package cldr-numbers-full/package cldr-dates-full/package
"""

import json
import pathlib
import re
import sys

OUTPUT = pathlib.Path(__file__).resolve().parent.parent / "modules/ui/source/bluelava/modules/ui/locale_data.d"
FIELDS = ("digits decimal group minus percentSign minimumGrouping number percent currency dateShort dateMedium "
          "dateLong timeShort joinShort joinMedium joinLong months shortMonths dayPeriods symbols").split()
CURRENCIES = ("AED ARS AUD BRL CAD CHF CLP CNY COP CZK DKK EGP EUR GBP HKD HUF IDR ILS INR JPY KRW MAD MXN "
              "MYR NGN NOK NZD PEN PHP PKR PLN RON RUB SAR SEK SGD THB TRY TWD UAH USD VND ZAR").split()


def load(path):
    return json.loads(path.read_text(encoding="utf-8"))


def literal(text):
    for old, new in (("\\", "\\\\"), ('"', '\\"')):
        text = text.replace(old, new)
    # Direction marks and special spaces would be invisible in the source.
    return '"' + re.sub(r"[\u00a0\u061c\u1680\u2000-\u200f\u2028-\u202f\u205f-\u2064\u2066-\u2069\ufeff]",
                        lambda m: "\\u%04x" % ord(m[0]), text) + '"'


def condition(rule):
    def relation(match):
        operand, modulus, operator, ranges = match.groups()
        operand = {"c": "e"}.get(operand, operand)
        value = "o." + operand + (" % " + modulus if modulus else "")
        tests = []
        for part in ranges.split(","):
            low, _, high = part.partition("..")
            tests.append("within(%s, %s, %s)" % (value, low, high) if high else "%s == %s" % (value, low))
        joined = " || ".join(tests)
        if operator == "!=":
            return "!(" + joined + ")"
        return "(" + joined + ")" if len(tests) > 1 else joined

    pattern = re.compile(r"([niftvwec])(?: % (\d+))? (!?=) ([\d.,]+)")
    groups = []
    for group in rule.split(" or "):
        parts = [pattern.fullmatch(part.strip()) for part in group.split(" and ")]
        if None in parts:
            raise SystemExit("Unsupported plural rule: " + rule)
        groups.append(" && ".join(relation(part) for part in parts))
    return " || ".join("(%s)" % g if len(groups) > 1 and " && " in g else g for g in groups)


def plural_source(core):
    languages = {}
    for language, rules in load(core / "supplemental/plurals.json")["supplemental"]["plurals-type-cardinal"].items():
        key = tuple((name.rsplit("-", 1)[1], rule.split("@")[0].strip()) for name, rule in rules.items())
        languages.setdefault(key, []).append(language)
    lines = []
    for rules, names in languages.items():
        tests = [(form, rule) for form, rule in rules if rule]
        if not tests:
            continue
        lines.append("        case " + ", ".join('"%s"' % n for n in sorted(names)) + ":")
        lines += ["            if (%s) return \"%s\";" % (condition(rule), form) for form, rule in tests]
        lines.append("            return \"other\";")
    return lines


def row(tag, core, numbers, dates, numbering):
    n = load(numbers / "main" / tag / "numbers.json")["main"][tag]["numbers"]
    system = n["defaultNumberingSystem"]
    symbols = n["symbols-numberSystem-" + system]
    calendar = load(dates / "main" / tag / "ca-gregorian.json")["main"][tag]["dates"]["calendars"]["gregorian"]
    currencies = load(numbers / "main" / tag / "currencies.json")["main"][tag]["numbers"]["currencies"]
    months = calendar["months"]["format"]
    periods = calendar["dayPeriods"]["format"]["abbreviated"]
    joins = calendar["dateTimeFormats"]

    def pattern(value):
        value = value["_value"] if isinstance(value, dict) else value
        # The formatter knows neither eras nor periods of the day such as "in the evening".
        return value.replace("G", "'" + calendar["eras"]["eraAbbr"]["1"] + "'").replace("B", "a")

    def names(table):
        return "|".join(table[str(i)] for i in range(1, 13))

    values = [
        "" if system == "latn" else numbering[system]["_digits"],
        symbols["decimal"], symbols["group"], symbols["minusSign"], symbols["percentSign"],
        n["minimumGroupingDigits"],
        n["decimalFormats-numberSystem-" + system]["standard"],
        n["percentFormats-numberSystem-" + system]["standard"],
        n["currencyFormats-numberSystem-" + system]["standard"],
        *(pattern(calendar["dateFormats"][s]) for s in ("short", "medium", "long")),
        pattern(calendar["timeFormats"]["short"]),
        *(joins[s] for s in ("short", "medium", "long")),
        names(months["wide"]), names(months["abbreviated"]),
        periods["am"] + "|" + periods["pm"],
        "|".join(c + "=" + currencies[c]["symbol"] for c in CURRENCIES
                 if c in currencies and currencies[c].get("symbol", c) != c),
    ]
    if any("\t" in v or "\n" in v for v in values):
        raise SystemExit("Unexpected separator in " + tag)
    return "\t".join(values)


def main():
    if len(sys.argv) != 4:
        raise SystemExit(__doc__)
    core, numbers, dates = map(pathlib.Path, sys.argv[1:])
    version = load(core / "package.json")["version"]
    numbering = load(core / "supplemental/numberingSystems.json")["supplemental"]["numberingSystems"]
    coverage = load(core / "coverageLevels.json")["effectiveCoverageLevels"]
    rows = {}
    for tag in sorted(t for t, level in coverage.items() if level == "modern"):
        if (numbers / "main" / tag).is_dir() and (dates / "main" / tag).is_dir():
            rows[tag] = row(tag, core, numbers, dates, numbering)

    def inherited(tag):
        while "-" in tag:
            tag = tag.rsplit("-", 1)[0]
            if tag in rows:
                return rows[tag]
        return None

    kept = {tag: value for tag, value in rows.items() if inherited(tag) != value}
    fractions = load(core / "supplemental/currencyData.json")["supplemental"]["currencyData"]["fractions"]
    digits = {c: int(f["_digits"]) for c, f in fractions.items() if c != "DEFAULT" and f["_digits"] != "2"}

    out = [
        "// SPDX-License-Identifier: Unicode-3.0",
        "// Generated by tools/generate-locale-data.py from Unicode CLDR %s. Do not edit." % version,
        "// Copyright © 1991-2026 Unicode, Inc. See LICENSES/Unicode-3.0.txt.",
        "",
        "module bluelava.modules.ui.locale_data;",
        "",
        "/// The operands that CLDR plural rules read from a number as it is written.",
        "package struct PluralOperands",
        "{",
        "    double n, i, v, w, f, t, e = 0;",
        "}",
        "",
        "private bool within(double value, double low, double high)",
        "{",
        "    return value >= low && value <= high && value == cast(long) value;",
        "}",
        "",
        "/// The cardinal plural category of a number in `language`.",
        "package string pluralCategory(string language, const PluralOperands o)",
        "{",
        "    switch (language)",
        "    {",
        *plural_source(core),
        "        default:",
        "            return \"other\";",
        "    }",
        "}",
        "",
        "/// Fraction digits of the currencies that do not use two.",
        "package int currencyDigits(string code)",
        "{",
        "    switch (code)",
        "    {",
    ]
    for count in sorted(set(digits.values())):
        out.append("        case " + ", ".join('"%s"' % c for c in sorted(digits) if digits[c] == count) + ":")
        out.append("            return %d;" % count)
    out += [
        "        default:",
        "            return 2;",
        "    }",
        "}",
        "",
        "/// Tab-separated " + ", ".join(FIELDS) + ".",
        "/// A locale that is not listed uses its parent's formats.",
        "package string localeFormats(string tag)",
        "{",
        "    switch (tag)",
        "    {",
    ]
    for tag, value in kept.items():
        out.append("        case \"%s\": return %s;" % (tag, literal(value).replace("\t", "\\t")))
    out += ["        default: return null;", "    }", "}", ""]
    OUTPUT.write_text("\n".join(out), encoding="utf-8", newline="\n")
    print("%s: %d locales, %d bytes" % (OUTPUT, len(kept), OUTPUT.stat().st_size))


main()
