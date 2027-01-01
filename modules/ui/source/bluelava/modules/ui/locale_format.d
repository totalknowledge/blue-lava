// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

/// Numbers, currencies, dates and plural categories as Unicode CLDR writes them for a locale.
module bluelava.modules.ui.locale_format;

import bluelava.modules.ui.locale_data;
import std.algorithm : all, canFind, endsWith, startsWith;
import std.array : split;
import std.ascii : isDigit;
import std.conv : ConvException, to;
import std.datetime : Date, DateTime, DateTimeException, SysTime;
import std.format : format;
import std.json : JSONType, JSONValue;
import std.math : abs, floor, isFinite;
import std.string : indexOf, lastIndexOf, replace, strip;
import std.uni : asCapitalized, isAlpha, toLower, toUpper;

/// `fr_ca.UTF-8` as `fr-CA`. Keeps `pseudo` and a tag that is already in this form.
string canonicalLocale(string tag)
{
    string modifier;
    auto at = tag.indexOf('@');
    if (at >= 0)
    {
        modifier = tag[at + 1 .. $];
        tag = tag[0 .. at];
    }
    auto dot = tag.indexOf('.');
    if (dot >= 0)
        tag = tag[0 .. dot];
    string result;
    foreach (i, part; tag.strip.replace("_", "-").split("-"))
    {
        if (i == 0)
            result = part.toLower;
        else if (part.length == 4 && part.all!isAlpha)
            result ~= "-" ~ part.asCapitalized.to!string;
        else
            result ~= "-" ~ (part.length <= 3 ? part.toUpper : part);
        if (i == 0 && (modifier == "latin" || modifier == "cyrillic"))
            result ~= modifier == "latin" ? "-Latn" : "-Cyrl";
    }
    return result;
}

/// `locale` and its parents, nearest first: `fr-CA`, `fr`. Chinese as written in Taiwan, Hong Kong
/// and Macao inherits traditional characters before it falls back to `zh`.
string[] localeParents(string locale)
{
    string[] result;
    string tag = canonicalLocale(locale);
    while (tag.length)
    {
        result ~= tag;
        if (tag == "zh-TW" || tag == "zh-HK" || tag == "zh-MO")
        {
            tag = "zh-Hant";
            continue;
        }
        auto dash = tag.lastIndexOf('-');
        tag = dash < 0 ? null : tag[0 .. dash];
    }
    return result;
}

string languageOf(string locale)
{
    auto parents = localeParents(locale);
    return parents.length ? parents[$ - 1] : "";
}

private struct Formats
{
    string digits, decimal, group, minus, percentSign, minimumGrouping;
    string number, percent, currency;
    string[3] dates; // short, medium, long
    string time;
    string[3] joins; // {1} is the date and {0} the time
    string months, shortMonths, dayPeriods, symbols;
}

private Formats formatsOf(string locale)
{
    static Formats[string] cache;
    if (auto found = locale in cache)
        return *found;
    string row;
    foreach (tag; localeParents(locale))
    {
        row = localeFormats(tag);
        if (row.length)
            break;
    }
    if (!row.length)
        row = localeFormats("en");
    auto f = row.split("\t");
    Formats result = {
        digits: f[0], decimal: f[1], group: f[2], minus: f[3], percentSign: f[4], minimumGrouping: f[5],
        number: f[6], percent: f[7], currency: f[8], dates: [f[9], f[10], f[11]], time: f[12],
        joins: [f[13], f[14], f[15]], months: f[16], shortMonths: f[17], dayPeriods: f[18], symbols: f[19],
    };
    return cache[locale] = result;
}

private string localDigits(string text, const ref Formats formats)
{
    if (!formats.digits.length)
        return text;
    auto digits = formats.digits.to!dstring;
    string result;
    foreach (c; text)
        if (isDigit(c)) result ~= digits[c - '0'];
        else result ~= c;
    return result;
}

bool isNumber(const JSONValue value)
{
    return value.type == JSONType.integer || value.type == JSONType.uinteger || value.type == JSONType.float_;
}

private double numberOf(const JSONValue value)
{
    return value.type == JSONType.integer ? value.integer : value.type == JSONType.uinteger ?
        value.uinteger : value.floating;
}

/// Plain digits with `.` and at most `maximum` fraction digits. Drops zeros after the first `minimum`.
private string plainNumber(const JSONValue value, int minimum, int maximum, double scale = 1)
{
    if (scale == 1 && value.type != JSONType.float_)
    {
        string whole = value.type == JSONType.integer ? value.integer.to!string : value.uinteger.to!string;
        return minimum ? whole ~ "." ~ "000000000"[0 .. minimum] : whole;
    }
    string text = format("%.*f", maximum, numberOf(value) * scale);
    if (maximum)
    {
        size_t shortest = text.length - (maximum - minimum);
        while (text.length > shortest && text[$ - 1] == '0')
            text = text[0 .. $ - 1];
        if (text[$ - 1] == '.')
            text = text[0 .. $ - 1];
    }
    return text.startsWith("-") && text.all!(c => "-0.".canFind(c)) ? text[1 .. $] : text;
}

/// Fills a CLDR number pattern such as `¤#,##0.00`. Spaces a symbol that ends in a letter from the digits.
private string applyPattern(string pattern, string plain, string symbol, const ref Formats formats)
{
    const bool negative = plain.startsWith("-");
    if (negative)
        plain = plain[1 .. $];
    auto parts = pattern.split(";");
    string shape = negative && parts.length > 1 ? parts[1] : parts[0];
    size_t start, end;
    while (!"#0".canFind(shape[start])) ++start;
    end = start;
    while (end < shape.length && "#0,.".canFind(shape[end])) ++end;

    string integers = shape[start .. end];
    auto point = integers.indexOf('.');
    if (point >= 0) integers = integers[0 .. point];
    auto groups = integers.split(",");
    const size_t primary = groups.length > 1 ? groups[$ - 1].length : 0;
    const size_t secondary = groups.length > 2 ? groups[$ - 2].length : primary;

    auto dot = plain.indexOf('.');
    string whole = dot < 0 ? plain : plain[0 .. dot];
    string number;
    if (primary && whole.length >= primary + formats.minimumGrouping.to!size_t)
    {
        number = whole[$ - primary .. $];
        whole = whole[0 .. $ - primary];
        while (whole.length > secondary)
        {
            number = whole[$ - secondary .. $] ~ "," ~ number;
            whole = whole[0 .. $ - secondary];
        }
        number = whole ~ "," ~ number;
    }
    else
        number = whole;
    string digits;
    foreach (c; number)
        digits ~= c == ',' ? formats.group : [c];
    if (dot >= 0)
        digits ~= formats.decimal ~ plain[dot + 1 .. $];
    digits = localDigits(digits, formats);

    string before = shape[0 .. start].replace("%", formats.percentSign);
    string after = shape[end .. $].replace("%", formats.percentSign);
    if (symbol.length)
    {
        import std.range : back, front;
        if (before.endsWith("¤") && symbol.back.isAlpha) before ~= "\u00a0";
        if (after.startsWith("¤") && symbol.front.isAlpha) after = "\u00a0" ~ after;
        before = before.replace("¤", symbol);
        after = after.replace("¤", symbol);
    }
    if (negative)
    {
        if (parts.length > 1) before = before.replace("-", formats.minus);
        else before = formats.minus ~ before;
    }
    return before ~ digits ~ after;
}

/// A number with the locale's digits and separators. `decimals` fixes the fraction digits;
/// otherwise there are up to three.
string formatNumber(string locale, const JSONValue value, int decimals = -1)
{
    auto formats = formatsOf(locale);
    return applyPattern(formats.number, plainNumber(value, decimals < 0 ? 0 : decimals,
        decimals < 0 ? 3 : decimals), null, formats);
}

/// 0.25 as `25%`.
string formatPercent(string locale, const JSONValue value, int decimals = 0)
{
    auto formats = formatsOf(locale);
    return applyPattern(formats.percent, plainNumber(value, decimals, decimals, 100), null, formats);
}

/// An amount in the currency with the ISO 4217 `code`, which is never converted.
string formatCurrency(string locale, const JSONValue value, string code)
{
    auto formats = formatsOf(locale);
    string symbol = code;
    foreach (entry; formats.symbols.split("|"))
        if (entry.startsWith(code ~ "="))
            symbol = entry[code.length + 1 .. $];
    const int digits = currencyDigits(code);
    return applyPattern(formats.currency, plainNumber(value, digits, digits), symbol, formats);
}

/// The CLDR cardinal category (`zero`, `one`, `two`, `few`, `many` or `other`) of a number.
string pluralForm(string locale, const JSONValue value)
{
    const double number = numberOf(value);
    if (!isFinite(number))
        return "other";
    string plain = plainNumber(value, 0, 3);
    if (plain.startsWith("-")) plain = plain[1 .. $];
    auto dot = plain.indexOf('.');
    string fraction = dot < 0 ? "" : plain[dot + 1 .. $];
    PluralOperands operands;
    operands.n = plain.to!double;
    operands.i = floor(operands.n);
    // Zeros at the end are already gone, so the operands with and without them are equal.
    operands.v = operands.w = fraction.length;
    operands.f = operands.t = fraction.length ? fraction.to!double : 0;
    // European Portuguese is the one region whose rules differ from its language's.
    return pluralCategory(canonicalLocale(locale) == "pt-PT" ? "pt-PT" : languageOf(locale), operands);
}

/// Reads `2026-12-31`, `2026-12-31T18:05:00`, the same with `Z` or an offset, which becomes local
/// time, or a number of seconds since 1970. Returns false for anything else.
private bool readDate(const JSONValue value, out DateTime result)
{
    try
    {
        if (isNumber(value))
        {
            const double seconds = numberOf(value);
            if (!(abs(seconds) < 1e11)) return false;
            result = cast(DateTime) SysTime.fromUnixTime(cast(long) floor(seconds));
            return true;
        }
        if (value.type != JSONType.string) return false;
        string text = value.str.strip;
        if (text.length == 10) result = DateTime(Date.fromISOExtString(text));
        else result = cast(DateTime) SysTime.fromISOExtString(text).toLocalTime();
        return true;
    }
    catch (DateTimeException) { return false; }
}

private string applyDatePattern(string pattern, const DateTime when, const ref Formats formats)
{
    string result;
    for (size_t i = 0; i < pattern.length;)
    {
        const char c = pattern[i];
        if (c == '\'')
        {
            auto close = pattern.indexOf('\'', i + 1);
            if (close < 0) close = pattern.length;
            result ~= close == i + 1 ? "'" : pattern[i + 1 .. close];
            i = close + 1;
            continue;
        }
        size_t run = i;
        while (run < pattern.length && pattern[run] == c) ++run;
        const size_t width = run - i;
        string number(int value)
        {
            return localDigits(format("%0*d", width, value), formats);
        }
        switch (c)
        {
            case 'y': result ~= localDigits(width == 2 ? format("%02d", when.year % 100) :
                when.year.to!string, formats); break;
            case 'M': result ~= width > 2 ? (width == 3 ? formats.shortMonths : formats.months)
                .split("|")[when.month - 1] : number(when.month); break;
            case 'd': result ~= number(when.day); break;
            case 'H': result ~= number(when.hour); break;
            case 'h': result ~= number((when.hour + 11) % 12 + 1); break;
            case 'm': result ~= number(when.minute); break;
            case 'a': result ~= formats.dayPeriods.split("|")[when.hour < 12 ? 0 : 1]; break;
            default: result ~= pattern[i .. run]; break;
        }
        i = run;
    }
    return result;
}

/// Formats a Gregorian date, a time or both. `kind` is `date`, `time` or `datetime`, and `style` is
/// `short`, `medium` or `long`. Returns null when `value` is not a date.
string formatDate(string locale, const JSONValue value, string kind, string style = "medium")
{
    DateTime when;
    if (!readDate(value, when))
        return null;
    auto formats = formatsOf(locale);
    const size_t size = style == "short" ? 0 : style == "long" ? 2 : 1;
    string date = kind == "time" ? null : applyDatePattern(formats.dates[size], when, formats);
    if (kind == "date")
        return date;
    string time = applyDatePattern(formats.time, when, formats);
    return kind == "time" ? time :
        applyDatePattern(formats.joins[size], when, formats).replace("{1}", date).replace("{0}", time);
}

/// What `{name, kind, option}` in a message asks for.
struct Placeholder
{
    string name, kind, option;

    this(string text)
    {
        auto parts = text.split(",");
        name = parts[0].strip;
        if (parts.length > 1) kind = parts[1].strip;
        if (parts.length > 2) option = parts[2].strip;
        if (parts.length > 3) kind = "?";
    }

    bool valid() const
    {
        switch (kind)
        {
            case "": return !option.length;
            case "number", "percent": return !option.length || (option.length == 1 && isDigit(option[0]));
            case "currency": return option.length == 3 && option.all!(c => c >= 'A' && c <= 'Z');
            case "date", "datetime": return ["", "short", "medium", "long"].canFind(option);
            case "time": return !option.length;
            default: return false;
        }
    }

    /// Writes the argument as text. Returns false when it does not suit the format.
    bool show(string locale, const JSONValue value, out string text) const
    {
        if (!valid) return false;
        if (!kind.length)
        {
            if (value.type == JSONType.string) text = value.str;
            else if (isNumber(value)) text = unformatted(value);
            else return false;
            return true;
        }
        if (kind == "date" || kind == "time" || kind == "datetime")
        {
            text = formatDate(locale, value, kind, option.length ? option : "medium");
            return text !is null;
        }
        if (!isNumber(value) || !isFinite(numberOf(value))) return false;
        const int decimals = option.length == 1 ? option[0] - '0' : -1;
        text = kind == "currency" ? formatCurrency(locale, value, option) :
            kind == "percent" ? formatPercent(locale, value, decimals < 0 ? 0 : decimals) :
            formatNumber(locale, value, decimals);
        return true;
    }

    private static string unformatted(const JSONValue value)
    {
        // JavaScript passes every number as a double, so a whole one is written as an integer.
        if (value.type == JSONType.float_)
            return abs(value.floating) < 1e15 && value.floating == floor(value.floating) ?
                (cast(long) value.floating).to!string : format("%.15g", value.floating);
        return value.type == JSONType.integer ? value.integer.to!string : value.uinteger.to!string;
    }
}

/// The `{...}` parts of a message, in order.
Placeholder[] messagePlaceholders(string text)
{
    import std.regex : ctRegex, matchAll;
    Placeholder[] result;
    foreach (m; matchAll(text, ctRegex!`\{([^{}]+)\}`))
        result ~= Placeholder(m[1]);
    return result;
}

/// Replaces each placeholder that has a suitable argument. Leaves the others visible.
string substitute(string text, string locale, const JSONValue[string] arguments)
{
    if (!arguments.length)
        return text;
    string result;
    size_t from;
    while (true)
    {
        auto open = text.indexOf('{', from);
        auto close = open < 0 ? -1 : text.indexOf('}', open);
        if (close < 0)
            return result ~ text[from .. $];
        // The innermost pair, so that a stray brace stays as it is.
        open = open + text[open .. close].lastIndexOf('{');
        string shown;
        bool known;
        auto placeholder = Placeholder(text[open + 1 .. close]);
        if (auto value = placeholder.name in arguments)
            known = placeholder.show(locale, *value, shown);
        result ~= text[from .. open] ~ (known ? shown : text[open .. close + 1]);
        from = close + 1;
    }
}

/// The languages that the operating system prefers, best first. Empty when it does not say.
string[] systemLocales()
{
    version (Windows)
    {
        import core.sys.windows.windef : BOOL, DWORD, ULONG;
        enum DWORD languageNames = 0x8;
        ULONG count, size;
        if (!GetUserPreferredUILanguages(languageNames, &count, null, &size) || size < 2)
            return null;
        auto buffer = new wchar[size];
        if (!GetUserPreferredUILanguages(languageNames, &count, buffer.ptr, &size))
            return null;
        string[] result;
        foreach (name; buffer.split('\0'))
            if (name.length) result ~= canonicalLocale(name.to!string);
        return result;
    }
    else
    {
        import std.process : environment;
        return posixLocales(environment.get("LC_ALL", ""), environment.get("LC_MESSAGES", ""),
            environment.get("LANG", ""), environment.get("LANGUAGE", ""));
    }
}

version (Windows)
{
    private extern (Windows) int GetUserPreferredUILanguages(uint flags, uint* count, wchar* buffer,
        uint* size) nothrow @nogc;
}

string[] posixLocales(string all, string messages, string lang, string language)
{
    string chosen = all.length ? all : messages.length ? messages : lang;
    static bool neutral(string name)
    {
        auto tag = canonicalLocale(name);
        return !tag.length || tag == "c" || tag == "posix";
    }
    if (neutral(chosen))
        return null;
    string[] result;
    foreach (name; language.split(":") ~ chosen)
        if (!neutral(name) && !result.canFind(canonicalLocale(name)))
            result ~= canonicalLocale(name);
    return result;
}
