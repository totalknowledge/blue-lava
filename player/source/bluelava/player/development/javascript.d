// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

/// Adds breakpoint checks to a JavaScript program. Sulfur Embed has no debugger, so the development Player
/// puts a check before each statement and keeps every statement on its line. A program that this parser
/// does not understand keeps running as it is, without breakpoints.
module bluelava.player.development.javascript;

import std.algorithm.searching : canFind, startsWith;
import std.algorithm.sorting : sort;
import std.array : appender, join;
import std.conv : to;
import std.json : JSONType, JSONValue, parseJSON;

/// A program with its checks and the lines that have one.
struct CheckedScript
{
    string text;
    int[] lines;
}

/// Adds the checks to `source`, or explains in `reason` why it cannot.
bool addBreakpointChecks(string source, out CheckedScript result, out string reason)
{
    try
    {
        auto parser = Parser(source);
        result = parser.run();
        return true;
    }
    catch (ScriptSyntaxException failure)
    {
        reason = failure.msg;
        return false;
    }
}

/// Defines `__bl_on`, `__bl_hit` and `__bl_set`, which the checks use. `check` is the engine function's name.
///
/// `__bl_hit` first asks the engine whether to stop. Only then does it read the variables, without running
/// a getter. The answer to the second call holds the breakpoints to use from then on.
string breakpointPrelude(string check)
{
    return `var __bl_on=false,__bl_top=()=>[],__bl_set,__bl_hit;(()=>{const check=bluelava.` ~ check ~
        `,json=JSON.stringify,describe=Object.getOwnPropertyDescriptor,keys=Object.keys,isArray=Array.isArray,` ~
        `text=String;let step=false,lines=new Set();const show=(v,d)=>{switch(typeof v){case"string":` ~
        `return json(v.length>200?v.slice(0,200)+"…":v);case"bigint":return text(v)+"n";case"function":` ~
        `return"function "+(describe(v,"name")?.value||"(anonymous)");case"object":{if(v===null)return"null";` ~
        `if(isArray(v)){if(d<1)return"["+v.length+" items]";const out=[];for(let i=0;i<v.length&&i<20;++i){` ~
        `const p=describe(v,i);out.push(!p?"":"value"in p?show(p.value,d-1):"(getter)");}` ~
        `return"["+out.join(", ")+(v.length>20?", … "+v.length+" items":"")+"]";}` ~
        `const names=keys(v);if(d<1)return names.length?"{…}":"{}";const out=names.slice(0,20).map(k=>{` ~
        `const p=describe(v,k);return k+": "+(p&&"value"in p?show(p.value,d-1):"(getter)");});` ~
        `return"{"+out.join(", ")+(names.length>20?", …":"")+"}";}default:return text(v);}};` ~
        `const read=(list,out,seen)=>{for(const[name,get]of list){if(seen.has(name)||out.length>=100)continue;` ~
        `seen.add(name);let value;try{value=get();}catch{continue;}let shown;try{shown=show(value,2);}` ~
        `catch{shown="(cannot be shown)";}out.push([name,shown.length>2000?shown.slice(0,2000)+"…":shown]);}` ~
        `return out;};__bl_set=state=>{const part=state.split("|");step=part[0]==="1";` ~
        `lines=new Set(part[1]?part[1].split(",").map(Number):[]);__bl_on=step||lines.size>0;};` ~
        `__bl_hit=(line,locals)=>{const at=line>0&&lines.has(line);if(!at&&!step)return;const stack=new Error().stack;` ~
        `const where=at?line:-(line>0?line:-line);if(check(where,stack,"")==="")return;const seen=new Set();` ~
        `__bl_set(check(where,stack,json({locals:read(locals(),[],seen),script:read(__bl_top(),[],seen)})));};})();`;
}

private final class ScriptSyntaxException : Exception
{
    this(string message, int line)
    {
        super("line " ~ line.to!string ~ ": " ~ message);
    }
}

private enum TokenKind
{
    name,
    number,
    text,
    template_,
    pattern,
    mark,
    end,
}

private struct Token
{
    TokenKind kind;
    string text;
    size_t start, end;
    int line;
    bool afterNewline;

    bool isMark(string value) const { return kind == TokenKind.mark && text == value; }
    bool isName(string value) const { return kind == TokenKind.name && text == value; }
}

/// Longest first, so the first one that fits is right.
private immutable string[] marks = [">>>=", "...", "===", "!==", "**=", "<<=", ">>=", ">>>", "&&=", "||=", "??=",
    "=>", "==", "!=", "<=", ">=", "&&", "||", "??", "?.", "++", "--", "+=", "-=", "*=", "/=", "%=", "&=", "|=",
    "^=", "<<", ">>", "**"];

/// Names after which an expression goes on, so a slash starts a pattern and a line break does not end it.
private immutable string[] operatorNames = ["typeof", "instanceof", "in", "of", "new", "delete", "void", "await",
    "yield", "return", "throw", "case", "do", "else", "extends"];

private bool namePart(char c)
{
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '$' ||
        c == '#' || c == '\\' || c >= 0x80;
}

private Token[] tokenize(string source)
{
    Token[] tokens;
    size_t at;
    int line = 1;
    bool newline;

    // U+2028 and U+2029 end a line as well. Strings may hold them, which changes nothing here.
    bool separatorAt(size_t index)
    {
        return index + 2 < source.length && source[index] == 0xE2 && source[index + 1] == 0x80 &&
            (source[index + 2] == 0xA8 || source[index + 2] == 0xA9);
    }

    void skipText(char quote)
    {
        const int opened = line;
        for (++at; at < source.length && source[at] != quote; ++at)
        {
            if (source[at] == '\n')
                throw new ScriptSyntaxException("a string is not closed", opened);
            if (source[at] == '\\' && at + 1 < source.length)
            {
                ++at;
                if (source[at] == '\r' && at + 1 < source.length && source[at + 1] == '\n')
                    ++at;
                if (source[at] == '\n')
                    ++line;
            }
        }
        if (at >= source.length)
            throw new ScriptSyntaxException("a string is not closed", opened);
        ++at;
    }

    void skipTemplate()
    {
        const int opened = line;
        for (++at; at < source.length && source[at] != '`'; ++at)
        {
            if (source[at] == '\n')
                ++line;
            else if (source[at] == '\\' && at + 1 < source.length)
            {
                if (source[++at] == '\n')
                    ++line;
            }
            else if (source[at] == '$' && at + 1 < source.length && source[at + 1] == '{')
            {
                size_t depth;
                for (++at; at < source.length; ++at)
                {
                    const char c = source[at];
                    if (c == '{')
                        ++depth;
                    else if (c == '}' && --depth == 0)
                        break;
                    else if (c == '\n')
                        ++line;
                    else if (c == '"' || c == '\'' || c == '`')
                    {
                        if (c == '`')
                            skipTemplate();
                        else
                            skipText(c);
                        --at;
                    }
                    else if (c == '/' && at + 1 < source.length && (source[at + 1] == '/' || source[at + 1] == '*'))
                        throw new ScriptSyntaxException("a comment inside a template string", line);
                }
            }
        }
        if (at >= source.length)
            throw new ScriptSyntaxException("a template string is not closed", opened);
        ++at;
    }

    void skipPattern()
    {
        bool group;
        for (++at; at < source.length && source[at] != '\n'; ++at)
        {
            if (source[at] == '\\')
                ++at;
            else if (source[at] == '[')
                group = true;
            else if (source[at] == ']')
                group = false;
            else if (source[at] == '/' && !group)
            {
                for (++at; at < source.length && namePart(source[at]); ++at) {}
                return;
            }
        }
        throw new ScriptSyntaxException("a regular expression is not closed", line);
    }

    if (source.startsWith("#!"))
        while (at < source.length && source[at] != '\n')
            ++at;
    while (at < source.length)
    {
        const char c = source[at];
        if (c == '\n' || separatorAt(at))
        {
            newline = true;
            if (c == '\n')
                ++line;
            at += c == '\n' ? 1 : 3;
            continue;
        }
        if (c == ' ' || c == '\t' || c == '\r' || c == '\v' || c == '\f')
        {
            ++at;
            continue;
        }
        if (source[at .. $].startsWith("\uFEFF") || source[at .. $].startsWith("\u00A0"))
        {
            at += c == 0xEF ? 3 : 2;
            continue;
        }
        if (source[at .. $].startsWith("//"))
        {
            while (at < source.length && source[at] != '\n' && !separatorAt(at))
                ++at;
            continue;
        }
        if (source[at .. $].startsWith("/*"))
        {
            for (at += 2; at + 1 < source.length && source[at .. at + 2] != "*/"; ++at)
            {
                if (source[at] == '\n')
                {
                    ++line;
                    newline = true;
                }
            }
            if (at + 1 >= source.length)
                throw new ScriptSyntaxException("a comment is not closed", line);
            at += 2;
            continue;
        }

        Token token;
        token.start = at;
        token.line = line;
        token.afterNewline = newline;
        newline = false;
        const bool digit = c >= '0' && c <= '9';
        if (c == '"' || c == '\'')
        {
            token.kind = TokenKind.text;
            skipText(c);
        }
        else if (c == '`')
        {
            token.kind = TokenKind.template_;
            skipTemplate();
        }
        else if (digit || (c == '.' && at + 1 < source.length && source[at + 1] >= '0' && source[at + 1] <= '9'))
        {
            token.kind = TokenKind.number;
            const bool based = source[at .. $].startsWith("0x") || source[at .. $].startsWith("0X");
            for (++at; at < source.length; ++at)
            {
                const bool sign = (source[at] == '+' || source[at] == '-') && !based &&
                    (source[at - 1] == 'e' || source[at - 1] == 'E');
                if (!namePart(source[at]) && source[at] != '.' && !sign)
                    break;
            }
        }
        else if (namePart(c))
        {
            token.kind = TokenKind.name;
            while (at < source.length && namePart(source[at]) && !separatorAt(at))
                ++at;
        }
        else if (c == '/' && startsPattern(tokens))
        {
            token.kind = TokenKind.pattern;
            skipPattern();
        }
        else
        {
            token.kind = TokenKind.mark;
            size_t length = 1;
            foreach (mark; marks)
            {
                if (source[at .. $].startsWith(mark))
                {
                    length = mark.length;
                    break;
                }
            }
            // `a?.5:b` is a condition, not an optional chain.
            if (length == 2 && source[at .. at + 2] == "?." && at + 2 < source.length &&
                source[at + 2] >= '0' && source[at + 2] <= '9')
                length = 1;
            at += length;
        }
        token.end = at;
        token.text = source[token.start .. token.end];
        tokens ~= token;
    }
    Token last;
    last.kind = TokenKind.end;
    last.start = last.end = source.length;
    last.line = line;
    last.afterNewline = true;
    tokens ~= last;
    return tokens;
}

private bool startsPattern(const Token[] before)
{
    return before.length == 0 || !endsExpression(before[$ - 1]);
}

/// Whether an expression can end with this token.
private bool endsExpression(const Token token)
{
    final switch (token.kind)
    {
    case TokenKind.name:
        return !operatorNames.canFind(token.text);
    case TokenKind.number:
    case TokenKind.text:
    case TokenKind.template_:
    case TokenKind.pattern:
        return true;
    case TokenKind.mark:
        return [")", "]", "}", "++", "--"].canFind(token.text);
    case TokenKind.end:
        return false;
    }
}

/// Whether this token, at the start of a line, goes on with a complete expression.
private bool continuesExpression(const Token token)
{
    if (token.kind == TokenKind.template_)
        return true;
    if (token.kind == TokenKind.name)
        return token.text == "in" || token.text == "instanceof";
    return token.kind == TokenKind.mark && !["++", "--", "{", "!", "~", "...", "@"].canFind(token.text);
}

/// The names one function or block declares.
private final class Scope
{
    Scope parent;
    bool isFunction;
    bool isArrow;
    bool usesThis;
    string[] names;

    this(Scope parent, bool isFunction = false, bool isArrow = false)
    {
        this.parent = parent;
        this.isFunction = isFunction;
        this.isArrow = isArrow;
    }

    void declare(string name)
    {
        if (!names.canFind(name))
            names ~= name;
    }

    void declareVariable(string name)
    {
        Scope owner = this;
        while (!owner.isFunction && owner.parent !is null)
            owner = owner.parent;
        owner.declare(name);
    }

    void markThis()
    {
        Scope owner = this;
        while ((!owner.isFunction || owner.isArrow) && owner.parent !is null)
            owner = owner.parent;
        owner.usesThis = true;
    }
}

/// Text to add at an offset of the source: a check in a scope, or plain text.
private struct Addition
{
    size_t offset;
    string text;
    Scope where;
    int line;
}

private enum Stop
{
    /// At the end of the statement, which a line break can be.
    statement,
    /// As `statement`, and at a comma.
    declaration,
    /// As `declaration`, and at `in` or `of`.
    loopHeader,
    /// At a comma or the closing brace of an object.
    member,
    closing,
    /// At the opening brace of a class body.
    classBody,
}

private struct Parser
{
    private string source;
    private Token[] tokens;
    private size_t at;
    private Addition[] additions;
    private Scope program;
    private size_t programStart;
    private int depth;

    this(string source)
    {
        this.source = source;
        tokens = tokenize(source);
    }

    CheckedScript run()
    {
        program = new Scope(null, true);
        directives();
        programStart = current.start;
        while (current.kind != TokenKind.end)
            statement(program, true);
        return render();
    }

    private ref const(Token) current() { return tokens[at]; }

    private ref const(Token) next(size_t distance = 1)
    {
        return at + distance < tokens.length ? tokens[at + distance] : tokens[$ - 1];
    }

    private ScriptSyntaxException unexpected()
    {
        return new ScriptSyntaxException(current.kind == TokenKind.end ? "the script ends too early"
            : "unexpected '" ~ current.text ~ "'", current.line);
    }

    private void advance()
    {
        if (current.kind == TokenKind.end)
            throw unexpected();
        ++at;
    }

    private void expect(string mark)
    {
        if (!current.isMark(mark))
            throw unexpected();
        ++at;
    }

    /// The index of the bracket that closes the one at `open`.
    private size_t closing(size_t open)
    {
        size_t nested;
        foreach (index; open .. tokens.length)
        {
            if (tokens[index].kind != TokenKind.mark)
                continue;
            if (["(", "[", "{"].canFind(tokens[index].text))
                ++nested;
            else if ([")", "]", "}"].canFind(tokens[index].text) && --nested == 0)
                return index;
        }
        throw new ScriptSyntaxException("'" ~ tokens[open].text ~ "' is not closed", tokens[open].line);
    }

    private void check(Scope where)
    {
        additions ~= Addition(current.start, null, where, current.line);
    }

    private void add(size_t offset, string text)
    {
        additions ~= Addition(offset, text);
    }

    private void directives()
    {
        while (current.kind == TokenKind.text &&
            (next().isMark(";") || next().isMark("}") || (next().afterNewline && !continuesExpression(next()))))
        {
            ++at;
            if (current.isMark(";"))
                ++at;
        }
    }

    private void endStatement()
    {
        if (current.isMark(";"))
        {
            ++at;
            return;
        }
        if (!current.isMark("}") && !current.afterNewline && current.kind != TokenKind.end)
            throw unexpected();
    }

    private void block(Scope where)
    {
        expect("{");
        while (!current.isMark("}"))
            statement(where, true);
        ++at;
    }

    /// The statement after `if`, `else` or a loop. Without braces it gets a pair, to hold its check.
    private void body_(Scope where)
    {
        if (current.isMark("{") || current.isMark(";"))
        {
            statement(where, false);
            return;
        }
        add(current.start, "{");
        statement(new Scope(where), true);
        add(tokens[at - 1].end, "}");
    }

    private void group(Scope where)
    {
        expect("(");
        expression(where, Stop.closing);
        expect(")");
    }

    private void statement(Scope where, bool checked)
    {
        if (++depth > 500)
            throw new ScriptSyntaxException("statements are nested too deeply", current.line);
        scope (exit) --depth;
        if (current.kind == TokenKind.end || current.isMark(")") || current.isMark("]") || current.isMark("}"))
            throw unexpected();
        if (current.isMark(";"))
        {
            ++at;
            return;
        }
        if (current.isMark("{"))
        {
            block(new Scope(where));
            return;
        }
        if (current.isName("function") || (current.isName("async") && next().isName("function") && !next().afterNewline))
        {
            function_(where, true);
            return;
        }
        if ((current.isName("import") && !next().isMark("(") && !next().isMark(".")) || current.isName("export"))
            throw new ScriptSyntaxException("'" ~ current.text ~ "' is for modules", current.line);
        if (checked)
            check(where);

        if (current.kind != TokenKind.name)
        {
            expression(where, Stop.statement);
            endStatement();
            return;
        }
        if (next().isMark(":"))
        {
            at += 2;
            statement(where, false);
            return;
        }
        switch (current.text)
        {
        case "let":
            if (next().kind != TokenKind.name && !next().isMark("[") && !next().isMark("{"))
                goto default;
            goto case "const";
        case "var":
        case "const":
            declarations(where, Stop.declaration);
            endStatement();
            return;
        case "class":
            class_(where, true);
            return;
        case "if":
            ++at;
            group(where);
            body_(where);
            if (current.isName("else"))
            {
                ++at;
                body_(where);
            }
            return;
        case "for":
        {
            ++at;
            if (current.isName("await"))
                ++at;
            expect("(");
            auto header = new Scope(where);
            if (current.isName("var") || current.isName("const") ||
                (current.isName("let") && !next().isName("of") && !next().isName("in")))
                declarations(header, Stop.loopHeader);
            expression(header, Stop.closing);
            expect(")");
            body_(header);
            return;
        }
        case "while":
        case "with":
            ++at;
            group(where);
            body_(where);
            return;
        case "do":
            ++at;
            body_(where);
            if (!current.isName("while"))
                throw unexpected();
            ++at;
            group(where);
            if (current.isMark(";"))
                ++at;
            return;
        case "switch":
        {
            ++at;
            group(where);
            auto cases = new Scope(where);
            expect("{");
            while (!current.isMark("}"))
            {
                if (current.isName("case"))
                {
                    ++at;
                    expression(cases, Stop.member);
                    expect(":");
                }
                else if (current.isName("default") && next().isMark(":"))
                    at += 2;
                else
                    statement(cases, true);
            }
            ++at;
            return;
        }
        case "try":
            ++at;
            block(new Scope(where));
            if (current.isName("catch"))
            {
                ++at;
                auto caught = new Scope(where);
                if (current.isMark("("))
                {
                    const size_t close = closing(at);
                    ++at;
                    binding(close, &caught.declare);
                    at = close + 1;
                }
                block(caught);
            }
            if (current.isName("finally"))
            {
                ++at;
                block(new Scope(where));
            }
            return;
        case "return":
        case "break":
        case "continue":
        case "debugger":
            ++at;
            if (!current.afterNewline && !current.isMark(";") && !current.isMark("}"))
                expression(where, Stop.statement);
            endStatement();
            return;
        default:
            expression(where, Stop.statement);
            endStatement();
        }
    }

    private void declarations(Scope where, Stop stop)
    {
        const bool hoisted = current.isName("var");
        do
        {
            ++at;
            binding(tokens.length - 1, hoisted ? &where.declareVariable : &where.declare);
            if (current.isMark("="))
            {
                ++at;
                expression(where, stop);
            }
        }
        while (current.isMark(","));
    }

    /// One name or destructuring pattern, without its default value.
    private void binding(size_t end, scope void delegate(string) declare)
    {
        if (current.kind == TokenKind.name)
        {
            declare(current.text);
            ++at;
            return;
        }
        if (!current.isMark("[") && !current.isMark("{"))
            throw unexpected();
        const bool object = current.isMark("{");
        const size_t close = closing(at);
        ++at;
        while (at < close)
        {
            if (current.isMark(",") || current.isMark("..."))
            {
                ++at;
                continue;
            }
            if (object && current.isMark("["))
            {
                at = closing(at) + 1;
                expect(":");
            }
            else if (object && next().isMark(":"))
                at += 2;
            binding(close, declare);
            skipDefault(close);
        }
        at = close + 1;
    }

    private void skipDefault(size_t end)
    {
        while (at < end && !current.isMark(","))
        {
            if (current.isMark("(") || current.isMark("[") || current.isMark("{"))
                at = closing(at);
            ++at;
        }
    }

    private void parameters(Scope where)
    {
        const size_t close = closing(at);
        ++at;
        while (at < close)
        {
            if (current.isMark(",") || current.isMark("..."))
            {
                ++at;
                continue;
            }
            binding(close, &where.declare);
            skipDefault(close);
        }
        at = close + 1;
    }

    private void functionBody(Scope where)
    {
        expect("{");
        directives();
        while (!current.isMark("}"))
            statement(where, true);
        ++at;
    }

    private void function_(Scope where, bool declaration)
    {
        if (current.isName("async"))
            ++at;
        ++at;
        if (current.isMark("*"))
            ++at;
        auto inner = new Scope(where, true);
        if (current.kind == TokenKind.name)
        {
            if (!declaration)
                inner.declare(current.text);
            ++at;
        }
        if (!current.isMark("("))
            throw unexpected();
        parameters(inner);
        functionBody(inner);
    }

    /// The body of an arrow function whose parameters are in `inner`, at the arrow. A body without braces
    /// ends where the expression around it does.
    private void arrow(Scope inner, Stop stop)
    {
        expect("=>");
        if (current.isMark("{"))
            functionBody(inner);
        else
            expression(inner, stop);
    }

    /// The name of an object or class member. Returns false when there is none to read.
    private void memberName(Scope where)
    {
        if (current.isMark("["))
        {
            ++at;
            expression(where, Stop.closing);
            expect("]");
            return;
        }
        if (current.kind != TokenKind.name && current.kind != TokenKind.text && current.kind != TokenKind.number)
            throw unexpected();
        ++at;
    }

    private void memberModifiers(bool isClass)
    {
        while ((["get", "set", "async"].canFind(current.text) || (isClass && ["static", "accessor"].canFind(current.text))) &&
            current.kind == TokenKind.name && !["(", ":", ",", "}", "=", ";"].canFind(next().text))
            ++at;
        if (current.isMark("*"))
            ++at;
    }

    private void method(Scope where)
    {
        auto inner = new Scope(where, true);
        parameters(inner);
        functionBody(inner);
    }

    private void object(Scope where)
    {
        expect("{");
        while (!current.isMark("}"))
        {
            if (current.isMark(","))
            {
                ++at;
                continue;
            }
            if (current.isMark("..."))
            {
                ++at;
                expression(where, Stop.member);
                continue;
            }
            memberModifiers(false);
            memberName(where);
            if (current.isMark("("))
                method(where);
            else if (current.isMark(":") || current.isMark("="))
            {
                ++at;
                expression(where, Stop.member);
            }
        }
        ++at;
    }

    private void class_(Scope where, bool declaration)
    {
        ++at;
        auto inner = new Scope(where);
        if (current.kind == TokenKind.name && !current.isName("extends"))
        {
            (declaration ? where : inner).declare(current.text);
            ++at;
        }
        if (current.isName("extends"))
        {
            ++at;
            expression(where, Stop.classBody);
        }
        expect("{");
        while (!current.isMark("}"))
        {
            if (current.isMark(";"))
            {
                ++at;
                continue;
            }
            if (current.isName("static") && next().isMark("{"))
            {
                ++at;
                block(new Scope(inner, true));
                continue;
            }
            memberModifiers(true);
            memberName(inner);
            if (current.isMark("("))
                method(inner);
            else
            {
                if (current.isMark("="))
                {
                    ++at;
                    expression(new Scope(inner, true), Stop.statement);
                }
                endStatement();
            }
        }
        ++at;
    }

    private bool stops(Stop stop, bool started)
    {
        if (current.kind == TokenKind.end || current.isMark(")") || current.isMark("]") || current.isMark("}"))
            return true;
        final switch (stop)
        {
        case Stop.loopHeader:
            if (current.isName("of") || current.isName("in") || current.isMark(",") || current.isMark(";"))
                return true;
            return false;
        case Stop.declaration:
            if (current.isMark(","))
                return true;
            goto case Stop.statement;
        case Stop.statement:
            return current.isMark(";") || (started && current.afterNewline && endsExpression(tokens[at - 1]) &&
                !continuesExpression(current));
        case Stop.member:
            return current.isMark(",") || current.isMark(":");
        case Stop.classBody:
            return current.isMark("{");
        case Stop.closing:
            return false;
        }
    }

    /// Reads an expression up to where `stop` ends it, and the functions inside it.
    private void expression(Scope where, Stop stop)
    {
        if (++depth > 500)
            throw new ScriptSyntaxException("an expression is nested too deeply", current.line);
        scope (exit) --depth;
        size_t conditions;
        for (bool started = false; ; started = true)
        {
            // A condition inside a `case` or an object's value has a colon of its own.
            if (stop == Stop.member && conditions != 0 && current.isMark(":"))
            {
                --conditions;
                ++at;
                continue;
            }
            if (stops(stop, started))
                return;
            if (current.isMark("?"))
                ++conditions;
            if (current.isMark("("))
            {
                const size_t close = closing(at);
                if (tokens[close + 1].isMark("=>"))
                {
                    auto inner = new Scope(where, true, true);
                    parameters(inner);
                    arrow(inner, stop);
                }
                else
                    group(where);
            }
            else if (current.isMark("["))
            {
                ++at;
                expression(where, Stop.closing);
                expect("]");
            }
            else if (current.isMark("{"))
                object(where);
            else if (current.kind == TokenKind.name && !(at > 0 && (tokens[at - 1].isMark(".") || tokens[at - 1].isMark("?."))))
            {
                if (next().isMark("=>"))
                {
                    auto inner = new Scope(where, true, true);
                    inner.declare(current.text);
                    ++at;
                    arrow(inner, stop);
                }
                else if (current.isName("function") ||
                    (current.isName("async") && next().isName("function") && !next().afterNewline))
                    function_(where, false);
                else if (current.isName("class"))
                    class_(where, false);
                else
                {
                    if (current.isName("this"))
                        where.markThis();
                    ++at;
                }
            }
            else
                ++at;
        }
    }

    private CheckedScript render()
    {
        CheckedScript result;
        bool[int] lines;
        auto text = appender!string;
        size_t copied;
        string[Scope] variables;
        string header = program.names.length == 0 ? "" : "__bl_top=()=>[" ~ readers(program.names) ~ "];";
        bool headerAdded;
        void addHeader()
        {
            if (headerAdded)
                return;
            headerAdded = true;
            text ~= source[copied .. programStart];
            copied = programStart;
            text ~= header;
        }

        foreach (addition; additions)
        {
            addHeader();
            text ~= source[copied .. addition.offset];
            copied = addition.offset;
            if (addition.where is null)
            {
                text ~= addition.text;
                continue;
            }
            string* known = addition.where in variables;
            if (known is null)
            {
                string[] names;
                bool usesThis;
                for (Scope level = addition.where; level !is program; level = level.parent)
                {
                    foreach (name; level.names)
                        if (!names.canFind(name))
                            names ~= name;
                    usesThis = usesThis || level.usesThis;
                }
                if (usesThis)
                    names ~= "this";
                variables[addition.where] = readers(names);
                known = addition.where in variables;
            }
            const bool first = addition.line !in lines;
            lines[addition.line] = true;
            text ~= "__bl_on&&__bl_hit(" ~ (first ? "" : "-") ~ addition.line.to!string ~ ",()=>[" ~ *known ~ "]);";
        }
        addHeader();
        text ~= source[copied .. $];
        result.text = text[];
        result.lines = lines.keys;
        result.lines.sort();
        return result;
    }

    private static string readers(const string[] names)
    {
        auto text = appender!string;
        foreach (index, name; names)
        {
            if (index != 0)
                text ~= ",";
            text ~= `["` ~ name ~ `",()=>` ~ name ~ "]";
        }
        return text[];
    }
}

version (unittest)
{
    private CheckedScript checked(string source)
    {
        CheckedScript result;
        string reason;
        assert(addBreakpointChecks(source, result, reason), reason);
        // Every statement stays on its line.
        import std.algorithm.searching : count;
        assert(result.text.count('\n') == source.count('\n'));
        return result;
    }
}

unittest
{
    auto simple = checked("let a = 1\nlet b = a\n  + 2;\nfunction f(x, {y, z: [w = 2]}, ...rest) {\n  'use strict';\n" ~
        "  return x\n}\n");
    assert(simple.lines == [1, 2, 6], simple.lines.to!string);
    assert(simple.text.canFind(`["x",()=>x],["y",()=>y],["w",()=>w],["rest",()=>rest]`), simple.text);
    assert(simple.text.startsWith(`__bl_top=()=>[["a",()=>a],["b",()=>b]];__bl_on&&__bl_hit(1,()=>[]);let a`));

    auto bodies = checked("if (a) b()\nelse if (c) d(); else e()\nfor (const i of list)\n  use(i)\n" ~
        "do x(); while (y)\nwhile (1) ;\nouter: for (;;) { break outer }");
    assert(bodies.lines == [1, 2, 3, 4, 5, 6, 7], bodies.lines.to!string);
    assert(bodies.text.canFind(`use(i)}`) && bodies.text.canFind(`["i",()=>i]`), bodies.text);

    auto functions = checked("const o = {\n a: 1,\n get v() {\n  return this.a;\n },\n async *m(k) {\n  yield k;\n },\n" ~
        " f: async (p, q) => {\n  await p;\n },\n g: z => {\n  z ? { t: 1 } : 2;\n },\n [n]: 1, s, ...r\n};\n" ~
        "class A extends B {\n #x = 1\n static y = () => {\n  go();\n }\n constructor() {\n  super();\n }\n static {\n" ~
        "  init();\n }\n}\n");
    assert(functions.lines == [1, 4, 7, 10, 13, 17, 20, 23, 26], functions.lines.to!string);
    assert(functions.text.canFind(`["this",()=>this]`));

    auto tricky = checked("const r = /[/']+/g, s = a / b / c, t = `x ${ {a: `}`}.a } '`\n" ~
        "switch (r) {\n case a ? 1 : 2: one(); break\n default:\n  two()\n}\n" ~
        "try { q() } catch ({ message }) { w(message) } finally { }\nx = a\n++b\nreturnValue = function () { return }\nlet\n c = 1");
    assert(tricky.lines == [1, 2, 3, 5, 7, 8, 9, 10, 11], tricky.lines.to!string);
}

unittest
{
    CheckedScript result;
    string reason;
    foreach (source; ["import a from 'b'", "export const a = 1", "let a = 'x", "if (a { }", "function () {", "`${"])
        assert(!addBreakpointChecks(source, result, reason) && reason.startsWith("line 1: "), source ~ ": " ~ reason);
}

/// One variable as the overlay shows it.
struct ScriptVariable
{
    string name;
    string value;
}

/// One call on the stack, the innermost first.
struct ScriptFrame
{
    string functionName;
    int line;
}

/// Reads the variables that `__bl_hit` reports.
void readVariables(string report, out ScriptVariable[] locals, out ScriptVariable[] script)
{
    try
    {
        auto parsed = parseJSON(report);
        foreach (part; ["locals", "script"])
        {
            ScriptVariable[] list;
            foreach (entry; parsed[part].array)
                list ~= ScriptVariable(entry[0].str, entry[1].str);
            (part == "locals" ? locals : script) = list;
        }
    }
    catch (Exception)
    {
    }
}

/// Reads a stack such as `    at update (@script:player:12:5)`, without the check's own frames.
ScriptFrame[] readStack(string stack, string file)
{
    import std.string : indexOf, isNumeric, lastIndexOf, lineSplitter, strip;

    ScriptFrame[] frames;
    foreach (raw; stack.lineSplitter)
    {
        string text = raw.strip;
        if (text.startsWith("at "))
            text = text[3 .. $];
        const ptrdiff_t found = text.indexOf(file ~ ":");
        if (found < 0)
            continue;
        ScriptFrame frame;
        string rest = text[found + file.length + 1 .. $];
        size_t digits;
        while (digits < rest.length && rest[digits] >= '0' && rest[digits] <= '9')
            ++digits;
        if (digits == 0)
            continue;
        frame.line = rest[0 .. digits].to!int;
        string name = text[0 .. found].strip;
        if (name.length != 0 && name[$ - 1] == '(')
            name = name[0 .. $ - 1].strip;
        frame.functionName = name.length == 0 || name == "<anonymous>" ? "(anonymous)" :
            (name == "<eval>" ? "(script)" : name);
        frames ~= frame;
    }
    return frames;
}

unittest
{
    auto frames = readStack("    at __bl_hit (bluelava:debugger:1)\n    at step (@script:player:12:5)\n" ~
        "    at <eval> (@script:player:40)\n", "@script:player");
    assert(frames == [ScriptFrame("step", 12), ScriptFrame("(script)", 40)]);
    ScriptVariable[] locals, script;
    readVariables(`{"locals":[["a","1"]],"script":[["b","\"x\""]]}`, locals, script);
    assert(locals == [ScriptVariable("a", "1")] && script == [ScriptVariable("b", `"x"`)]);
}
