// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.ui.localization_test;

import bluelava.modules.ui.localization;
import std.json : JSONValue, parseJSON;

private void same(string actual, string expected, size_t line = __LINE__)
{
    if (actual != expected)
    {
        import core.exception : AssertError;
        throw new AssertError("got \"" ~ actual ~ "\", expected \"" ~ expected ~ "\"", __FILE__, line);
    }
}

// Locale names from every source end in one form.
unittest
{
    same(canonicalLocale("fr_ca.UTF-8"), "fr-CA");
    same(canonicalLocale("ZH-hant-tw"), "zh-Hant-TW");
    same(canonicalLocale("sr_RS@latin"), "sr-Latn-RS");
    same(canonicalLocale("de_DE.UTF-8@euro"), "de-DE");
    same(canonicalLocale("es-419"), "es-419");
    same(canonicalLocale("pseudo"), "pseudo");
    assert(localeParents("fr-CA") == ["fr-CA", "fr"]);
    assert(localeParents("zh-TW") == ["zh-TW", "zh-Hant", "zh"]);
    assert(localeParents("") == []);

    assert(posixLocales("fr_CA.UTF-8", "de_DE", "en_US.UTF-8", "") == ["fr-CA"]);
    assert(posixLocales("", "de_DE", "en_US.UTF-8", "") == ["de-DE"]);
    assert(posixLocales("", "", "en_US.UTF-8", "pt_BR:es") == ["pt-BR", "es", "en-US"]);
    assert(posixLocales("C.UTF-8", "", "fr_FR", "fr") == []);
    assert(posixLocales("", "", "", "fr") == []);
}

// The examples that CLDR publishes with each rule.
unittest
{
    string forms(string locale, double[] numbers...)
    {
        import std.array : join;
        string[] result;
        foreach (number; numbers) result ~= pluralForm(locale, JSONValue(number));
        return result.join(" ");
    }
    same(forms("en", 0, 1, 2, 1.5), "other one other other");
    same(forms("fr-CA", 0, 1, 1.5, 2, 1_000_000), "one one one other many");
    same(forms("pl", 1, 2, 5, 12, 22, 25, 1.5), "one few many many few many other");
    same(forms("ru", 1, 3, 5, 11, 21, 111), "one few many many one many");
    same(forms("ar", 0, 1, 2, 3, 11, 100, 103), "zero one two few many other few");
    same(forms("cs", 1, 2, 5, 1.5), "one few other many");
    same(forms("ja", 0, 1, 2), "other other other");
    same(forms("pt", 0, 1, 2), "one one other");
    same(forms("pt-PT", 0, 1, 2), "other one other");
    same(forms("cy", 0, 1, 2, 3, 6, 7), "zero one two few many other");
    same(forms("lv", 0, 1, 21, 11), "zero one one zero");
    same(forms("da", 0.5, 1, 1.5, 2), "one one one other");
    same(forms("xx", 1), "other");
    same(pluralForm("en", JSONValue(1)), "one");
    same(pluralForm("pl", JSONValue(-3)), "few");
}

unittest
{
    auto big = JSONValue(1_234_567.891);
    same(formatNumber("en-US", big), "1,234,567.891");
    same(formatNumber("de", big), "1.234.567,891");
    same(formatNumber("de-CH", big, 2), "1'234'567.89");
    same(formatNumber("fr-CA", big, 1), "1\u00a0234\u00a0567,9");
    same(formatNumber("fr", big, 0), "1\u202f234\u202f568");
    same(formatNumber("hi", big, 0), "12,34,568");
    same(formatNumber("ar-EG", JSONValue(-1234.5)), "\u061c-١٬٢٣٤٫٥");
    // Spanish and Polish leave four digits together.
    same(formatNumber("es", JSONValue(1234)), "1234");
    same(formatNumber("es", JSONValue(12_345)), "12.345");
    same(formatNumber("en", JSONValue(long.min)), "-9,223,372,036,854,775,808");
    same(formatNumber("en", JSONValue(ulong.max)), "18,446,744,073,709,551,615");
    same(formatNumber("en", JSONValue(-0.0001)), "0");
    same(formatNumber("xx", JSONValue(1234.5)), "1,234.5");
    same(formatPercent("en", JSONValue(0.256)), "26%");
    same(formatPercent("de", JSONValue(0.256), 1), "25,6\u00a0%");

    auto price = JSONValue(1234.5);
    same(formatCurrency("en-US", price, "USD"), "$1,234.50");
    same(formatCurrency("en-CA", price, "USD"), "US$1,234.50");
    same(formatCurrency("de", price, "EUR"), "1.234,50\u00a0€");
    same(formatCurrency("ja", price, "JPY"), "￥1,234");
    same(formatCurrency("en", price, "CHF"), "CHF\u00a01,234.50");
    same(formatCurrency("en", JSONValue(-5), "USD"), "-$5.00");
    same(formatCurrency("nl", JSONValue(-5), "EUR"), "€\u00a0-5,00");
    same(formatCurrency("en", JSONValue(1), "KWD"), "KWD\u00a01.000");
}

unittest
{
    auto date = JSONValue("2026-12-05");
    same(formatDate("en-US", date, "date", "short"), "12/5/26");
    same(formatDate("en-GB", date, "date", "short"), "05/12/2026");
    same(formatDate("en", date, "date"), "Dec 5, 2026");
    same(formatDate("de", date, "date", "long"), "5. Dezember 2026");
    same(formatDate("es", date, "date", "long"), "5 de diciembre de 2026");
    same(formatDate("ja", date, "date", "long"), "2026年12月5日");
    same(formatDate("pl", date, "date", "long"), "5 grudnia 2026");
    same(formatDate("fa", date, "date", "short"), "۲۰۲۶/۱۲/۵");
    auto evening = JSONValue("2026-12-05T18:05:00");
    same(formatDate("en", evening, "time"), "6:05\u202fPM");
    same(formatDate("de", evening, "time"), "18:05");
    same(formatDate("en", JSONValue("2026-12-05T00:30:00"), "time"), "12:30\u202fAM");
    same(formatDate("en", evening, "datetime", "short"), "12/5/26, 6:05\u202fPM");
    same(formatDate("de", evening, "datetime"), "05.12.2026, 18:05");
    assert(formatDate("en", JSONValue("soon"), "date") is null);
    assert(formatDate("en", JSONValue("2026-13-05"), "date") is null);
    assert(formatDate("en", JSONValue(double.nan), "date") is null);
    // Both name the same moment, whatever the time zone of this computer.
    same(formatDate("en", JSONValue(1_796_493_900), "datetime"),
        formatDate("en", JSONValue("2026-12-05T18:05:00Z"), "datetime"));
}

// Every locale in the table formats without an error.
unittest
{
    import std.algorithm : canFind;
    import std.file : exists, readText;
    foreach (locale; ["af", "am", "ar", "bn", "bg", "ca", "cs", "da", "el", "et", "fi", "gu", "he", "hr", "hu",
        "id", "it", "ko", "mr", "my", "ne", "nb", "pa", "ro", "sk", "sr-Latn", "sv", "ta", "th", "tr", "uk", "ur",
        "vi", "zh", "zh-TW", "zh-Hant-HK", "es-MX", "pt-PT"])
    {
        assert(formatNumber(locale, JSONValue(1_234_567.5)).length > 8, locale);
        foreach (style; ["short", "medium", "long"])
        {
            string text = formatDate(locale, JSONValue("2026-12-31T23:59:00"), "datetime", style);
            assert(text.length > 8 && !text.canFind("{") && !text.canFind("'"), locale ~ " " ~ text);
        }
    }
}

private UiCatalog catalog()
{
    return UiCatalog(`{"default":"en","bindings":{
        "menu.new":{"key":"menu.new_game"},
        "hud.lives":{"key":"hud.lives","arguments":{"count":3}}},
      "locales":{
        "en":{"messages":{"menu.new_game":"New game","menu.quit":"Quit","hello":"Hello {name}",
            "hud.lives":{"one":"{count} life","other":"{count} lives"},
            "total":"Total {amount, currency, USD} on {when, date, long}"},
            "widgets":{"Cancel":"Cancel","Go":"Go"},
            "assets":{"game://@asset:title.png":"game://@asset:title-en.png"}},
        "fr":{"messages":{"menu.new_game":"Nouvelle partie","hello":"Bonjour {name}",
            "total":"Total {amount, currency, EUR} le {when, date, long}"},
            "fonts":["game://@asset:a.ttf","game://@asset:b.ttf"],
            "widgets":{"Cancel":"Annuler"},"assets":{"game://@asset:title.png":"game://@asset:title-fr.png"}},
        "fr-CA":{"messages":{"hello":"Allo {name}"},
            "assets":{"game://@asset:title.png":"game://@asset:title-ca.png"}},
        "zh-Hant":{"messages":{"menu.quit":"離開"}},"zh":{"messages":{"menu.quit":"离开","menu.new_game":"新游戏"}},
        "pl":{"messages":{"hud.lives":{"one":"{count} życie","few":"{count} życia","many":"{count} żyć","other":"{count} życia"}}}
      }}`);
}

// fr-CA, then fr, then the default, then what is left.
unittest
{
    auto table = catalog();
    string[] reported;
    table.missing = (key, locale) { reported ~= locale ~ ":" ~ key; };
    string origin;
    same(table.resolve("fr-CA", "hello", "", origin, ["name": JSONValue("Zoé")]), "Allo Zoé");
    same(origin, "fr-CA");
    same(table.resolve("fr_CA", "menu.new_game", "", origin), "Nouvelle partie");
    same(origin, "fr");
    same(table.resolve("fr-CA", "menu.quit", "", origin), "Quit");
    same(origin, "en");
    same(table.resolve("zh-TW", "menu.quit", "", origin), "離開");
    same(table.resolve("zh-TW", "menu.new_game", "", origin), "新游戏");
    same(table.resolve("de", "menu.quit", "", origin), "Quit");
    assert(!reported.length);
    same(table.resolve("fr-CA", "menu.lost", "", origin), "[menu.lost]");
    same(table.resolve("fr-CA", "menu.lost", "Lost", origin), "Lost");
    assert(!origin.length && reported == ["fr-CA:menu.lost", "fr-CA:menu.lost"]);

    // Text without a binding stays as it was written.
    same(table.label("menu.credits", "fr", "Credits {name}", origin), "Credits {name}");
}

unittest
{
    auto table = catalog();
    string origin;
    JSONValue[string] count(JSONValue value) { return ["count": value]; }
    same(table.label("hud.lives", "en", "", origin), "3 lives");
    same(table.label("hud.lives", "pl", "", origin), "3 życia");
    same(table.label("hud.lives", "pl", "", origin, count(JSONValue(5.0))), "5 żyć");
    same(table.label("hud.lives", "pl", "", origin, count(JSONValue(1))), "1 życie");
    // French has no such message, so the English text follows the English rule for zero.
    same(table.label("hud.lives", "fr", "", origin, count(JSONValue(0))), "0 lives");

    auto sale = ["amount": JSONValue(1234.5), "when": JSONValue("2026-12-05")];
    same(table.resolve("en-GB", "total", "", origin, sale), "Total US$1,234.50 on 5 December 2026");
    same(table.resolve("fr-CA", "total", "", origin, sale), "Total 1\u00a0234,50\u00a0€ le 5 décembre 2026");
    same(table.resolve("ja", "total", "", origin, sale), "Total $1,234.50 on December 5, 2026");

    // A placeholder without a suitable argument stays visible.
    same(substitute("{a} {b, number} {c, volume} {b, currency, USD}", "en", ["b": JSONValue("x"), "c": JSONValue(1)]),
        "{a} {b, number} {c, volume} {b, currency, USD}");
    same(substitute("{{b}} } {", "en", ["b": JSONValue(1)]), "{1} } {");
    // A value is never read as a placeholder.
    same(substitute("{a}{b}", "en", ["a": JSONValue("{b}"), "b": JSONValue("")]), "{b}");
    assert(placeholders("{when, date, long} {a}") == ["{a}", "{when}"]);
    assert(table.uses("fr", "total", "amount") && !table.uses("fr", "total", "count"));
}

unittest
{
    auto table = catalog();
    enum title = "game://@asset:title.png";
    same(table.asset(title, "fr-CA"), "game://@asset:title-ca.png");
    same(table.asset(title, "ja"), "game://@asset:title-en.png");
    same(table.asset("game://@asset:logo.png", "fr"), "game://@asset:logo.png");
    table.available = (resource) => resource != "game://@asset:title-ca.png";
    same(table.asset(title, "fr-CA"), "game://@asset:title-fr.png");
    table.available = (resource) => false;
    same(table.asset(title, "fr-CA"), title);

    assert(table.widgets("fr-CA") == ["Cancel": "Annuler", "Go": "Go"]);
}

unittest
{
    import bluelava.modules.ui.api;
    auto table = UiCatalog(`{"default":"en","bindings":{"menu.ask#title":{"key":"ask"},"menu.ask#action.2":{"key":"no"},
        "menu.size#item.7":{"key":"big"},"menu.tabs#tab.1":{"key":"ask"}},
        "locales":{"en":{"messages":{}},"fr":{"messages":{"ask":"Quitter ?","no":"Non","big":"Grand"}}}}`);
    UiControlDescription root;
    auto dialog = UiControlDescription(UiControlKind.modal, "x/ask");
    dialog.modal.title = "Quit?";
    dialog.modalActions = [UiModalActionDescription(1, "Yes"), UiModalActionDescription(2, "No")];
    auto size = UiControlDescription(UiControlKind.dropdown, "x/size");
    size.dropdownItems = [UiDropdownItem(7, 0, 0, "Big")];
    auto tabs = UiControlDescription(UiControlKind.tabs, "x/tabs");
    tabs.tabItems = [UiTabItemConfig("Quit?")];
    root.children = [dialog, size, tabs];
    table.apply(root, "menu", "fr", false, "x/");
    same(root.children[0].modal.title, "Quitter ?");
    same(root.children[0].modalActions[0].label, "Yes");
    same(root.children[0].modalActions[1].label, "Non");
    same(root.children[1].dropdownItems[0].label, "Grand");
    same(root.children[2].tabItems[0].label, "Quitter ?");
}
