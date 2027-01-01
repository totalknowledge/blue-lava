// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

/// A tolerant parser for the JavaScript, TypeScript and D that gameplay scripts are written in. The Flow
/// Editor reads the tree to find where a script sends the player. Code the parser does not know becomes
/// an `unknown` node, and reading goes on after it. Nothing is ever run.
module bluelava.designer.script_tree;

import bluelava.designer.script_languages;
import std.algorithm.searching : canFind, endsWith, startsWith;
import std.array : replace;
import std.conv : ConvException, parse, to;
import std.string : indexOf;

enum NodeKind
{
    // Expressions
    unknown,
    nothing,
    number,
    text,
    name,
    list,
    record,
    function_,
    unary,
    binary,
    choose,
    assign,
    step,
    call,
    member,
    index,
    slice,
    // Statements
    block,
    variables,
    if_,
    for_,
    each,
    while_,
    doWhile,
    switch_,
    case_,
    return_,
    break_,
    continue_,
}

/// One expression or statement. What `children` holds depends on `kind`; an absent part is null.
final class Node
{
    NodeKind kind;
    /// A name, an operator, a text value, or the type of a declared variable.
    string text;
    double number = 0;
    Node[] children;
    /// The names a `variables`, `each` or `record` node declares, or the parameters of a function.
    string[] names;
    /// The declared types of `names`, null where the source gives none.
    string[] types;
    /// Set for a D character literal, and for a postfix `step`.
    bool flag;
    size_t file;
    size_t line;
    /// Where the node starts among its file's words, which tells two nodes on one line apart.
    size_t place;
    /// Set on a function.
    ScriptFunction target;
}

final class ScriptFunction
{
    string name;
    string[] parameters;
    string[] types;
    Node[] defaults;
    Node body_;
    /// The struct, class or object it belongs to.
    string owner;
    size_t file;
    size_t line;
}

final class ScriptType
{
    string name;
    string base;
    size_t file;
    /// `variables` nodes, in the order of the source.
    Node[] fields;
    ScriptFunction[] functions;
}

/// What one script file declares at its top level.
final class ScriptTree
{
    ScriptSource source;
    ScriptFunction[] functions;
    ScriptType[] types;
    /// Constants, variables and, in JavaScript, every other statement that runs when the file loads.
    Node[] statements;
    /// The members of each enum, in order. A member without a value has a null node.
    Node[][string] enumValues;
    string[][string] enumNames;
    /// The modules a D file imports, or the paths a JavaScript file imports.
    string[] imports;
}

ScriptTree parseScript(ScriptSource source, size_t file, const string[] versions = null)
{
    auto parser = new Parser(source, file, versions);
    parser.readFile();
    return parser.tree;
}

private struct Word
{
    ScriptToken.Kind kind;
    string text;
    size_t line;
    size_t offset;
}

/// Longer operators come first, so the first match is the right one.
private immutable string[] operators = [
    ">>>=", "===", "!==", "**=", "<<=", ">>=", ">>>", "...", "&&=", "||=", "??=", "^^=",
    "=>", "==", "!=", "<=", ">=", "&&", "||", "??", "?.", "++", "--", "+=", "-=", "*=", "/=", "%=", "~=",
    "|=", "&=", "^=", "<<", ">>", "..", "**", "^^",
];

private immutable string[] assignments = [
    "=", "+=", "-=", "*=", "/=", "%=", "~=", "|=", "&=", "^=", "<<=", ">>=", ">>>=", "**=", "^^=", "&&=", "||=", "??=",
];

/// Words that may come before a D or TypeScript declaration and do not change where it leads.
private immutable string[] attributes = [
    "private", "public", "protected", "package", "export", "static", "final", "override", "abstract", "nothrow",
    "pure", "scope", "ref", "out", "in", "lazy", "inout", "const", "immutable", "shared", "__gshared", "auto",
    "extern", "align", "deprecated", "synchronized", "return", "readonly", "declare", "async", "enum",
];

private final class SyntaxFailure : Exception
{
    this()
    {
        super("This code is not understood.");
    }
}

private final class Parser
{
    ScriptTree tree;
    private Word[] words;
    private size_t at;
    private size_t file;
    private bool dlang;
    private const string[] versions;
    private size_t depth;

    this(ScriptSource source, size_t file, const string[] versions)
    {
        tree = new ScriptTree();
        tree.source = source;
        this.file = file;
        this.versions = versions;
        dlang = source.language.id == "d";
        split(source);
    }

    private void split(ScriptSource source)
    {
        ScriptToken[] tokens = tokenize(source.language, source.text);
        size_t line = 1;
        size_t offset;
        for (size_t index; index < tokens.length;)
        {
            ScriptToken token = tokens[index];
            bool space = token.text == " " || token.text == "\t" || token.text == "\r" || token.text == "\n";
            size_t taken = 1;
            if (token.kind == ScriptToken.Kind.other && !space && token.text.length == 1)
            {
                foreach (operator; operators)
                {
                    if (source.text[offset .. $].startsWith(operator))
                    {
                        taken = operator.length;
                        token.text = operator;
                        break;
                    }
                }
            }
            if (!space && token.kind != ScriptToken.Kind.comment)
            {
                words ~= Word(token.kind, token.text, line, offset);
            }
            foreach (character; token.text)
            {
                line += character == '\n';
            }
            offset += token.text.length;
            index += taken;
        }
    }

    // --- Words ---

    private string peek(size_t ahead = 0) const
    {
        return at + ahead < words.length ? words[at + ahead].text : null;
    }

    private bool isText(size_t ahead = 0) const
    {
        return at + ahead < words.length && words[at + ahead].kind == ScriptToken.Kind.stringLiteral;
    }

    private bool isName(size_t ahead = 0) const
    {
        string word = peek(ahead);
        if (word.length == 0 || isText(ahead))
        {
            return false;
        }
        char first = word[0];
        return (first >= 'a' && first <= 'z') || (first >= 'A' && first <= 'Z') || first == '_' || first == '$' ||
            first >= 0x80;
    }

    private bool take(string word)
    {
        if (peek() != word || isText())
        {
            return false;
        }
        ++at;
        return true;
    }

    private void expect(string word)
    {
        if (!take(word))
        {
            throw new SyntaxFailure();
        }
    }

    private string takeName()
    {
        if (!isName())
        {
            throw new SyntaxFailure();
        }
        string name = words[at++].text;
        // `$` is its own word, because the highlighter does not count it as part of a name.
        while (name == "$" && isName() && words[at].offset == words[at - 1].offset + 1)
        {
            name ~= words[at++].text;
        }
        return name;
    }

    private bool startsLine() const
    {
        return at == 0 || at >= words.length || words[at].line != words[at - 1].line;
    }

    private Node node(NodeKind kind, string text = null, Node[] children = null) const
    {
        auto made = new Node();
        made.kind = kind;
        made.text = text;
        made.children = children;
        made.file = file;
        size_t place = at < words.length ? at : words.length - 1;
        made.line = words.length == 0 ? 1 : words[place].line;
        made.place = place;
        return made;
    }

    /// Goes past the bracket at `at` and everything up to the one that closes it.
    private void skipBrackets()
    {
        size_t open;
        do
        {
            if (!isText())
            {
                string word = peek();
                open += word == "(" || word == "[" || word == "{";
                open -= (word == ")" || word == "]" || word == "}") && open != 0;
            }
            ++at;
        }
        while (open != 0 && at < words.length);
    }

    /// Goes past a statement that was not understood: up to its `;`, or its block.
    private void skipStatement(size_t from)
    {
        at = from;
        while (at < words.length)
        {
            string word = isText() ? "" : peek();
            if (word == ";")
            {
                ++at;
                return;
            }
            if (word == "}")
            {
                return;
            }
            if (word == "(" || word == "[" || word == "{")
            {
                skipBrackets();
                if (word == "{" && peek() != ")" && peek() != "," && peek() != "." && peek() != ";")
                {
                    return;
                }
                continue;
            }
            ++at;
            if (!dlang && startsLine() && at > from + 1)
            {
                return;
            }
        }
    }

    private void endStatement()
    {
        if (!take(";") && (dlang || !(startsLine() || peek() == "}" || at >= words.length)))
        {
            throw new SyntaxFailure();
        }
    }

    // --- Declarations ---

    void readFile()
    {
        while (at < words.length)
        {
            size_t from = at;
            try
            {
                readDeclaration(null);
            }
            catch (SyntaxFailure)
            {
                skipStatement(from);
            }
            if (at == from)
            {
                ++at;
            }
        }
    }

    /// Goes past attributes such as `private`, `@nogc`, `extern (C)` and `@name("text")`.
    private void skipAttributes()
    {
        while (at < words.length && !isText())
        {
            string word = peek();
            if (word == "@")
            {
                at += 2;
                if (take("!"))
                {
                    if (peek() == "(")
                    {
                        skipBrackets();
                    }
                    else
                    {
                        ++at;
                    }
                }
                else if (peek() == "(")
                {
                    skipBrackets();
                }
                continue;
            }
            if (!attributes.canFind(word) || word == "return" || word == "enum" ||
                (!dlang && word != "export" && word != "private" && word != "public" && word != "protected" &&
                    word != "static" && word != "readonly" && word != "declare" && word != "async" && word != "abstract" &&
                    word != "override"))
            {
                return;
            }
            // A JavaScript variable may have one of these names, and `const(T)` starts a type.
            string next = peek(1);
            if (!dlang && (next == "=" || next == "." || next == "(" || next == ";" || next == ","))
            {
                return;
            }
            if ((word == "const" || word == "immutable" || word == "inout" || word == "shared") && next == "(")
            {
                return;
            }
            // `static if` and `static foreach` are statements.
            if (word == "static" && (next == "if" || next == "foreach" || next == "assert"))
            {
                return;
            }
            ++at;
            if (peek() == "(" && (word == "extern" || word == "align" || word == "package" || word == "deprecated"))
            {
                skipBrackets();
            }
        }
    }

    private void readDeclaration(ScriptType owner)
    {
        if (take(";"))
        {
            return;
        }
        if (!dlang && (peek() == "export" && peek(1) == "default"))
        {
            at += 2;
        }
        skipAttributes();
        if (take(":") || at >= words.length)
        {
            return;
        }
        if (take("{"))
        {
            // An attribute's block, such as `extern (C) { ... }`.
            readMembers(owner);
            return;
        }
        string word = peek();
        if (dlang && word == "module")
        {
            skipStatement(at);
            return;
        }
        if (word == "import" && peek(1) != "(")
        {
            readImport();
            return;
        }
        if (dlang && (word == "unittest" || word == "alias" || word == "debug" || word == "invariant" || word == "pragma"))
        {
            skipStatement(at);
            return;
        }
        if (dlang && word == "version")
        {
            readVersion(owner);
            return;
        }
        if (dlang && word == "static" && (peek(1) == "if" || peek(1) == "assert" || peek(1) == "foreach"))
        {
            if (peek(1) != "if")
            {
                skipStatement(at);
                return;
            }
            // Members under a compile-time condition count as declared.
            at += 2;
            skipBrackets();
            readBranch(owner);
            while (take("else"))
            {
                if (take("static"))
                {
                    expect("if");
                    skipBrackets();
                }
                readBranch(owner);
            }
            return;
        }
        if (dlang && word == "mixin")
        {
            if (peek(1) == "template")
            {
                at += 2;
                takeName();
                skipBrackets();
                expect("{");
                readMembers(owner);
                return;
            }
            skipStatement(at);
            return;
        }
        if (word == "enum" || (word == "const" && peek(1) == "enum"))
        {
            at += word == "const" ? 2 : 1;
            readEnum(owner);
            return;
        }
        if (word == "struct" || word == "class" || word == "interface" || word == "union" || word == "template")
        {
            readType();
            return;
        }
        if (!dlang && owner is null)
        {
            if (word == "function")
            {
                ++at;
                take("*");
                string name = takeName();
                tree.functions ~= readFunction(name, null);
                return;
            }
            Node statement = readStatement();
            tree.statements ~= statement;
            // `const open = () => ...` declares a function that other code calls by name.
            if (statement.kind == NodeKind.variables)
            {
                foreach (index, name; statement.names)
                {
                    Node value = statement.children[index];
                    if (value !is null && value.kind == NodeKind.function_)
                    {
                        value.target.name = name;
                        tree.functions ~= value.target;
                    }
                }
            }
            return;
        }
        if (!dlang)
        {
            readClassMember(owner);
            return;
        }
        if (word == "this" || word == "~")
        {
            take("~");
            ++at;
            ScriptFunction made = readFunction("this", owner);
            if (word == "this")
            {
                owner.functions ~= made;
            }
            return;
        }
        readTyped(owner);
    }

    private void readBranch(ScriptType owner)
    {
        if (take("{"))
        {
            readMembers(owner);
        }
        else
        {
            take(":");
            readDeclaration(owner);
        }
    }

    private void readVersion(ScriptType owner)
    {
        ++at;
        if (take("="))
        {
            skipStatement(at);
            return;
        }
        expect("(");
        string name = takeName();
        expect(")");
        bool chosen = versions.canFind(name) || name == "WebAssembly" || name == "LDC";
        void branch(bool taken)
        {
            if (taken)
            {
                readBranch(owner);
            }
            else if (peek() == "{")
            {
                skipBrackets();
            }
            else
            {
                skipStatement(at);
            }
        }
        branch(chosen);
        if (take("else"))
        {
            branch(!chosen);
        }
    }

    private void readMembers(ScriptType owner)
    {
        while (at < words.length && !take("}"))
        {
            size_t from = at;
            try
            {
                readDeclaration(owner);
            }
            catch (SyntaxFailure)
            {
                skipStatement(from);
            }
            if (at == from)
            {
                ++at;
            }
        }
    }

    private void readImport()
    {
        size_t from = at;
        ++at;
        if (dlang)
        {
            string path = takeName();
            if (take("="))
            {
                path = takeName();
            }
            while (take("."))
            {
                path ~= "." ~ takeName();
            }
            tree.imports ~= path;
            skipStatement(at);
            return;
        }
        while (at < words.length && !isText() && !take(";"))
        {
            ++at;
        }
        if (isText())
        {
            tree.imports ~= unquote(words[at++].text);
        }
        take(";");
        assert(at > from);
    }

    private void readEnum(ScriptType owner)
    {
        // `enum limit = 4;` and `enum string name = "x";` are constants.
        if (dlang && peek() != "{" && peek() != ":" && peek(1) != "{" && peek(1) != ":")
        {
            readTyped(owner);
            return;
        }
        string name = isName() ? takeName() : null;
        if (take(":"))
        {
            readType_();
        }
        expect("{");
        string[] names;
        Node[] values;
        while (!take("}"))
        {
            skipAttributes();
            names ~= isText() ? unquote(words[at++].text) : takeName();
            values ~= take("=") ? readExpression() : null;
            if (!take(",") && peek() != "}")
            {
                throw new SyntaxFailure();
            }
        }
        if (name.length == 0)
        {
            foreach (index, member; names)
            {
                Node constant = node(NodeKind.variables, null, [values[index]]);
                constant.names = [member];
                constant.types = [null];
                tree.statements ~= constant;
            }
            return;
        }
        tree.enumNames[name] = names;
        tree.enumValues[name] = values;
    }

    private void readType()
    {
        ++at;
        auto type = new ScriptType();
        type.file = file;
        type.name = takeName();
        if (peek() == "(")
        {
            skipBrackets();
        }
        if (peek() == "if")
        {
            ++at;
            skipBrackets();
        }
        if (peek() == "<")
        {
            while (at < words.length && peek() != "{" && peek() != "extends")
            {
                ++at;
            }
        }
        if (take("extends") || take(":"))
        {
            type.base = takeName();
        }
        while (at < words.length && peek() != "{" && peek() != ";")
        {
            ++at;
        }
        tree.types ~= type;
        if (take("{"))
        {
            readMembers(type);
        }
        else
        {
            take(";");
        }
    }

    private void readClassMember(ScriptType owner)
    {
        if ((peek() == "get" || peek() == "set") && isName(1))
        {
            ++at;
        }
        take("*");
        take("#");
        string name = isText() ? unquote(words[at++].text) : takeName();
        if (peek() == "(")
        {
            ScriptFunction made = readFunction(name == "constructor" ? "this" : name, owner);
            owner.functions ~= made;
            return;
        }
        take("?");
        string type = take(":") ? readType_() : null;
        Node field = node(NodeKind.variables, null, [take("=") ? readExpression() : null]);
        field.names = [name];
        field.types = [type];
        owner.fields ~= field;
        if (field.children[0] !is null && field.children[0].kind == NodeKind.function_)
        {
            ScriptFunction made = field.children[0].target;
            made.name = name;
            made.owner = owner.name;
            owner.functions ~= made;
        }
        endStatement();
    }

    /// Reads a D declaration that starts with a type, or with only a name after `auto`, `enum` and such.
    private void readTyped(ScriptType owner)
    {
        string type;
        if (!(isName() && (peek(1) == "=" || peek(1) == "(" && at != 0 && words[at - 1].text == "auto")))
        {
            type = readType_();
        }
        if (peek(1) == "(" && isName())
        {
            string name = takeName();
            ScriptFunction made = readFunction(name, owner);
            if (made.body_ is null)
            {
                return;
            }
            if (owner is null)
            {
                tree.functions ~= made;
            }
            else
            {
                owner.functions ~= made;
            }
            return;
        }
        Node declared = readVariables(type);
        expect(";");
        if (owner is null)
        {
            tree.statements ~= declared;
        }
        else
        {
            owner.fields ~= declared;
        }
    }

    /// Reads `name = value, other = value` after the type.
    private Node readVariables(string type)
    {
        Node declared = node(NodeKind.variables);
        do
        {
            Node pattern;
            if (!dlang && (peek() == "{" || peek() == "["))
            {
                // `const { action } = event`: each name is a member of the value.
                readPattern(declared);
                continue;
            }
            declared.names ~= takeName();
            string own = type;
            if (!dlang && take(":"))
            {
                own = readType_();
            }
            declared.types ~= own;
            declared.children ~= take("=") ? readAssigned() : null;
        }
        while (take(","));
        return declared;
    }

    private void readPattern(Node declared)
    {
        bool record = take("{");
        if (!record)
        {
            expect("[");
        }
        string[] members;
        string[] locals;
        while (!take(record ? "}" : "]"))
        {
            if (take(","))
            {
                if (!record)
                {
                    members ~= null;
                    locals ~= null;
                }
                continue;
            }
            take("...");
            string member = takeName();
            string local = record && take(":") ? takeName() : member;
            if (take("="))
            {
                readAssigned();
            }
            members ~= member;
            locals ~= local;
            if (peek() != "}" && peek() != "]")
            {
                expect(",");
            }
        }
        Node value = take("=") ? readAssigned() : node(NodeKind.unknown);
        foreach (index, local; locals)
        {
            if (local.length == 0)
            {
                continue;
            }
            declared.names ~= local;
            declared.types ~= null;
            if (record)
            {
                declared.children ~= node(NodeKind.member, members[index], [value]);
            }
            else
            {
                Node position = node(NodeKind.number);
                position.number = index;
                declared.children ~= node(NodeKind.index, null, [value, position]);
            }
        }
    }

    /// Reads a type and returns its text, such as `string[3]` or `Queue!(int,8)`.
    private string readType_()
    {
        size_t from = at;
        if (dlang)
        {
            while (peek() == "const" || peek() == "immutable" || peek() == "inout" || peek() == "shared" ||
                peek() == "scope" || peek() == "ref" || peek() == "return" || peek() == "in" || peek() == "out" || peek() == "lazy" ||
                peek() == "auto" || peek() == "static" || peek() == "__gshared" || peek() == "enum")
            {
                ++at;
                if (peek() == "(")
                {
                    skipBrackets();
                    return finishType(from);
                }
            }
            take(".");
            takeName();
            return finishType(from);
        }
        // TypeScript: up to what can follow a type.
        size_t open;
        while (at < words.length)
        {
            string word = peek();
            if (open == 0 && (word == "=" || word == ";" || word == "," || word == ")" || word == "{" && at != from ||
                word == "=>" && words[at - 1].text != ")" || at != from && startsLine() && word != "|" && word != "&"))
            {
                break;
            }
            open += word == "(" || word == "[" || word == "<" || word == "{";
            open -= (word == ")" || word == "]" || word == ">" || word == "}") && open != 0;
            ++at;
        }
        return typeText(from);
    }

    private string finishType(size_t from)
    {
        while (true)
        {
            if (peek() == "." && isName(1))
            {
                at += 2;
            }
            else if (peek() == "!" && peek(1) != "=" && peek(1) != "is" && peek(1) != "in")
            {
                ++at;
                if (peek() == "(")
                {
                    skipBrackets();
                }
                else
                {
                    ++at;
                }
            }
            else if (peek() == "[")
            {
                skipBrackets();
            }
            else if (peek() == "*")
            {
                ++at;
            }
            else
            {
                return typeText(from);
            }
        }
    }

    private string typeText(size_t from) const
    {
        string text;
        foreach (word; words[from .. at])
        {
            text ~= (text.length != 0 && (word.text[0] >= 'A') && text[$ - 1] >= 'A' ? " " : "") ~ word.text;
        }
        return text;
    }

    /// Reads the parameters and the body of a function whose name was just read.
    private ScriptFunction readFunction(string name, ScriptType owner)
    {
        auto made = new ScriptFunction();
        made.name = name;
        made.owner = owner is null ? null : owner.name;
        made.file = file;
        made.line = at != 0 ? words[at - 1].line : 1;
        size_t open = at;
        skipBrackets();
        if (dlang && peek() == "(")
        {
            // The first list held template parameters.
            open = at;
            skipBrackets();
        }
        size_t after = at;
        at = open;
        readParameters(made);
        at = after;
        // Attributes, a template condition and a TypeScript result type.
        while (at < words.length && peek() != "{" && peek() != ";" && peek() != "=>")
        {
            if (peek() == "(")
            {
                skipBrackets();
            }
            else if (peek() == "}")
            {
                throw new SyntaxFailure();
            }
            else
            {
                ++at;
            }
        }
        if (take(";"))
        {
            return made;
        }
        if (take("=>"))
        {
            made.body_ = node(NodeKind.return_, null, [readAssigned()]);
            take(";");
            return made;
        }
        made.body_ = readBlock();
        return made;
    }

    private void readParameters(ScriptFunction made)
    {
        expect("(");
        while (!take(")"))
        {
            string type;
            string name;
            Node value;
            if (dlang)
            {
                skipAttributes();
                while (peek() == "return")
                {
                    ++at;
                    skipAttributes();
                }
                type = readType_();
                name = isName() ? takeName() : null;
            }
            else
            {
                take("...");
                if (peek() == "{" || peek() == "[")
                {
                    // A pattern: its names are read as members in `bindPattern`.
                    size_t from = at;
                    skipBrackets();
                    name = "{";
                    foreach (word; words[from + 1 .. at - 1])
                    {
                        name ~= word.text;
                    }
                }
                else
                {
                    name = takeName();
                }
                take("?");
                type = take(":") ? readType_() : null;
            }
            if (take("="))
            {
                value = readAssigned();
            }
            take("...");
            made.parameters ~= name;
            made.types ~= type;
            made.defaults ~= value;
            if (peek() != ")")
            {
                expect(",");
            }
        }
    }

    // --- Statements ---

    private Node readBlock()
    {
        Node block = node(NodeKind.block);
        expect("{");
        while (at < words.length && !take("}"))
        {
            block.children ~= readSafely();
        }
        return block;
    }

    /// Reads one statement, or an `unknown` node in its place.
    private Node readSafely()
    {
        size_t from = at;
        try
        {
            return readStatement();
        }
        catch (SyntaxFailure)
        {
            at = from;
            Node missed = node(NodeKind.unknown);
            skipStatement(from);
            if (at == from)
            {
                ++at;
            }
            return missed;
        }
    }

    private Node readStatement()
    {
        if (++depth > 200)
        {
            --depth;
            throw new SyntaxFailure();
        }
        scope (exit) --depth;
        Node start = node(NodeKind.block);
        if (take(";"))
        {
            return start;
        }
        if (peek() == "{")
        {
            return readBlock();
        }
        if (isText())
        {
            return readSimple();
        }
        string word = peek();
        if (dlang && word == "static" && (peek(1) == "if" || peek(1) == "foreach" || peek(1) == "assert"))
        {
            ++at;
            word = peek();
        }
        if (dlang && word == "final" && peek(1) == "switch")
        {
            ++at;
            word = peek();
        }
        switch (word)
        {
            case "if":
            {
                ++at;
                expect("(");
                if (dlang && (peek() == "auto" || peek() == "const" || peek() == "immutable") && isName(1) && peek(2) == "=")
                {
                    ++at;
                    Node declared = readVariables(null);
                    expect(")");
                    Node name = node(NodeKind.name, declared.names[0]);
                    return finishIf(start, [declared], name);
                }
                Node condition = readExpression();
                expect(")");
                return finishIf(start, null, condition);
            }
            case "for":
                return readFor(start);
            case "foreach", "foreach_reverse":
            {
                if (!dlang)
                {
                    break;
                }
                ++at;
                expect("(");
                start.kind = NodeKind.each;
                do
                {
                    skipAttributes();
                    string type = isName() && (peek(1) == "," || peek(1) == ";") ? null : readType_();
                    start.names ~= takeName();
                    start.types ~= type;
                }
                while (take(","));
                expect(";");
                Node first = readExpression();
                Node last = take("..") ? readExpression() : null;
                expect(")");
                start.children = [first, last, readStatement()];
                // The last name holds the value and the first one the position.
                start.text = "of";
                return start;
            }
            case "while":
                ++at;
                expect("(");
                start.kind = NodeKind.while_;
                start.children = [readExpression()];
                expect(")");
                start.children ~= readStatement();
                return start;
            case "do":
                ++at;
                start.kind = NodeKind.doWhile;
                start.children = [readStatement()];
                expect("while");
                expect("(");
                start.children = [readExpression()] ~ start.children;
                expect(")");
                take(";");
                return start;
            case "switch":
                return readSwitch(start);
            case "return":
                ++at;
                start.kind = NodeKind.return_;
                start.children = [peek() == ";" || peek() == "}" || (!dlang && startsLine()) ? null : readExpression()];
                endStatement();
                return start;
            case "break", "continue":
                ++at;
                start.kind = word == "break" ? NodeKind.break_ : NodeKind.continue_;
                if (isName() && !startsLine())
                {
                    ++at;
                }
                endStatement();
                return start;
            case "throw":
                ++at;
                start.kind = NodeKind.return_;
                start.children = [null];
                start.flag = true;
                cast(void) readExpression();
                endStatement();
                return start;
            case "try":
                ++at;
                start.children = [readStatement()];
                while (peek() == "catch" || peek() == "finally")
                {
                    bool always = take("finally");
                    if (!always)
                    {
                        ++at;
                        if (peek() == "(")
                        {
                            skipBrackets();
                        }
                    }
                    Node handler = readStatement();
                    if (always)
                    {
                        start.children ~= handler;
                    }
                }
                return start;
            case "function":
                if (isName(1))
                {
                    ++at;
                    string name = takeName();
                    return localFunction(start, name);
                }
                break;
            case "assert", "import", "alias", "unittest", "pragma", "mixin", "goto", "asm", "struct", "class", "enum", "debug",
                "version":
                if (dlang && word == "enum" && peek(1) != "{" && peek(2) != "{")
                {
                    ++at;
                    return readLocal(start);
                }
                if (word == "class" || dlang)
                {
                    skipStatement(at);
                    return start;
                }
                break;
            case "with":
            {
                ++at;
                expect("(");
                start.children = [readExpression()];
                expect(")");
                start.children ~= readStatement();
                return start;
            }
            case "scope":
                if (dlang && peek(1) == "(")
                {
                    ++at;
                    skipBrackets();
                    return readStatement();
                }
                break;
            case "const", "let", "var":
                if (!dlang)
                {
                    ++at;
                    Node declared = readVariables(null);
                    endStatement();
                    return declared;
                }
                break;
            case "async":
                if (!dlang && peek(1) == "function")
                {
                    ++at;
                    return readStatement();
                }
                break;
            default:
                break;
        }
        if (isName() && peek(1) == ":" && peek(2) != ":" && !dlang)
        {
            // A loop's label.
            at += 2;
            return readStatement();
        }
        if (dlang && isLocal())
        {
            return readLocal(start);
        }
        return readSimple();
    }

    private Node readSimple()
    {
        Node expression = readExpression();
        endStatement();
        return expression;
    }

    private Node finishIf(Node start, Node[] before, Node condition)
    {
        Node chosen = new Node();
        chosen.kind = NodeKind.if_;
        chosen.file = file;
        chosen.line = start.line;
        chosen.place = start.place;
        chosen.children = [condition, readStatement(), null];
        if (peek() == "else" && !isText())
        {
            ++at;
            chosen.children[2] = readStatement();
        }
        if (before.length == 0)
        {
            return chosen;
        }
        start.children = before ~ chosen;
        return start;
    }

    private Node localFunction(Node start, string name)
    {
        ScriptFunction made = readFunction(name, null);
        Node value = node(NodeKind.function_);
        value.target = made;
        start.kind = NodeKind.variables;
        start.names = [name];
        start.types = [null];
        start.children = [value];
        return start;
    }

    /// Whether a D declaration starts here: a type, then a name, then `=`, `;`, `,` or a parameter list.
    private bool isLocal()
    {
        size_t from = at;
        scope (exit) at = from;
        if (!isName())
        {
            return false;
        }
        skipAttributes();
        if (at != from && isName() && (peek(1) == "=" || peek(1) == "("))
        {
            return peek(1) == "=" || words[at - 1].text == "auto";
        }
        try
        {
            readType_();
        }
        catch (SyntaxFailure)
        {
            return false;
        }
        return isName() && (peek(1) == "=" || peek(1) == ";" || peek(1) == "," || peek(1) == "(") && peek() != "in" &&
            peek() != "is";
    }

    private Node readLocal(Node start)
    {
        skipAttributes();
        string type;
        if (!(isName() && (peek(1) == "=" || peek(1) == "(")))
        {
            type = readType_();
        }
        if (isName() && peek(1) == "(")
        {
            string name = takeName();
            return localFunction(start, name);
        }
        Node declared = readVariables(type);
        expect(";");
        return declared;
    }

    private Node readFor(Node start)
    {
        ++at;
        take("await");
        expect("(");
        if (!dlang && (peek() == "const" || peek() == "let" || peek() == "var"))
        {
            size_t from = at;
            ++at;
            string[] names;
            if (take("["))
            {
                while (!take("]"))
                {
                    names ~= takeName();
                    take(",");
                }
                start.flag = true;
            }
            else if (isName())
            {
                names = [takeName()];
            }
            if (names.length != 0 && (peek() == "of" || peek() == "in"))
            {
                start.kind = NodeKind.each;
                start.text = words[at++].text;
                start.names = names;
                Node over = readExpression();
                expect(")");
                start.children = [over, null, readStatement()];
                return start;
            }
            start.flag = false;
            at = from;
        }
        start.kind = NodeKind.for_;
        Node first = take(";") ? null : readStatement();
        Node condition = peek() == ";" ? null : readExpression();
        expect(";");
        Node next = peek() == ")" ? null : readExpression();
        expect(")");
        start.children = [first, condition, next, readStatement()];
        return start;
    }

    private Node readSwitch(Node start)
    {
        ++at;
        expect("(");
        start.kind = NodeKind.switch_;
        start.children = [readExpression()];
        expect(")");
        expect("{");
        while (at < words.length && !take("}"))
        {
            Node label = node(NodeKind.case_);
            if (take("default"))
            {
                label.flag = true;
            }
            else if (take("case"))
            {
                do
                {
                    label.children ~= readExpression();
                }
                while (take(","));
            }
            else
            {
                start.children ~= readSafely();
                continue;
            }
            expect(":");
            if (take(".."))
            {
                // `case 1: .. case 9:` covers values that are not listed here.
                label.children ~= node(NodeKind.unknown);
            }
            start.children ~= label;
        }
        return start;
    }

    // --- Expressions ---

    private Node readExpression()
    {
        Node first = readAssigned();
        while (peek() == "," && !isText() && !dlang && commaAllowed)
        {
            ++at;
            Node both = node(NodeKind.block, null, [first, readAssigned()]);
            first = both;
        }
        return first;
    }

    /// No construct the reader follows needs the comma operator, and lists use `readAssigned`.
    private enum commaAllowed = false;

    private Node readAssigned()
    {
        if (++depth > 200)
        {
            --depth;
            throw new SyntaxFailure();
        }
        scope (exit) --depth;
        if (Node arrow = readArrow())
        {
            return arrow;
        }
        Node left = readChoice();
        if (!isText() && assignments.canFind(peek()))
        {
            Node assigned = node(NodeKind.assign, words[at++].text);
            assigned.children = [left, readAssigned()];
            return assigned;
        }
        return left;
    }

    /// Reads `x => ...`, `(x, y) => ...`, `function (x) {...}`, or returns null.
    private Node readArrow()
    {
        size_t from = at;
        if (isText())
        {
            return null;
        }
        if (!dlang && peek() == "async" && (peek(1) == "(" || isName(1)))
        {
            ++at;
        }
        if (peek() == "function" || (dlang && peek() == "delegate"))
        {
            Node made = node(NodeKind.function_);
            ++at;
            take("*");
            if (isName())
            {
                takeName();
            }
            made.target = readFunction(null, null);
            return made;
        }
        auto arrow = new ScriptFunction();
        arrow.file = file;
        arrow.line = at < words.length ? words[at].line : 1;
        if (isName() && peek(1) == "=>")
        {
            arrow.parameters = [takeName()];
            arrow.types = [null];
            arrow.defaults = [null];
        }
        else if (peek() == "(")
        {
            skipBrackets();
            size_t after = at;
            if (!dlang && peek() == ":")
            {
                // A TypeScript result type, unless this is `a ? (b) : c`.
                size_t end = at + 1;
                while (end < words.length && end < at + 8 && words[end].text != "=>" && words[end].text != ";" &&
                    words[end].text != ",")
                {
                    ++end;
                }
                after = end;
            }
            if (after >= words.length || words[after].text != "=>")
            {
                at = from;
                return null;
            }
            at = from;
            take("async");
            if (dlang)
            {
                // The types of a D lambda's parameters are optional.
                expect("(");
                while (!take(")"))
                {
                    skipAttributes();
                    string type = isName() && (peek(1) == "," || peek(1) == ")") ? null : readType_();
                    arrow.parameters ~= takeName();
                    arrow.types ~= type;
                    arrow.defaults ~= null;
                    take(",");
                }
            }
            else
            {
                readParameters(arrow);
            }
            at = after;
        }
        else
        {
            at = from;
            return null;
        }
        Node made = node(NodeKind.function_);
        expect("=>");
        arrow.body_ = peek() == "{" ? readBlock() : node(NodeKind.return_, null, [readAssigned()]);
        made.target = arrow;
        return made;
    }

    private Node readChoice()
    {
        Node condition = readBinary(0);
        if (peek() != "?" || isText())
        {
            return condition;
        }
        Node chosen = node(NodeKind.choose);
        ++at;
        Node yes = readAssigned();
        expect(":");
        chosen.children = [condition, yes, readAssigned()];
        return chosen;
    }

    private static int strength(string operator, bool dlang)
    {
        switch (operator)
        {
            case "||", "??": return 1;
            case "&&": return 2;
            case "|": return 3;
            case "^": return 4;
            case "&": return 5;
            case "==", "!=", "===", "!==", "is", "in", "instanceof": return 6;
            case "<", ">", "<=", ">=": return 7;
            case "<<", ">>", ">>>": return 8;
            case "+", "-": return 9;
            case "~": return dlang ? 9 : 0;
            case "*", "/", "%": return 10;
            case "**", "^^": return 11;
            default: return 0;
        }
    }

    private Node readBinary(int weakest)
    {
        Node left = readUnary();
        while (!isText())
        {
            string operator = peek();
            bool negated = operator == "!" && dlang && (peek(1) == "is" || peek(1) == "in");
            if (negated)
            {
                operator = peek(1);
            }
            int own = strength(operator, dlang);
            if (own == 0 || own <= weakest || (operator == "in" && !dlang && own <= weakest))
            {
                return left;
            }
            Node both = node(NodeKind.binary, operator == "is" ? "==" : operator);
            at += negated ? 2 : 1;
            both.children = [left, readBinary(own)];
            left = negated ? node(NodeKind.unary, "!", [both]) : both;
        }
        return left;
    }

    private Node readUnary()
    {
        if (isText())
        {
            return readSuffixes(readPrimary());
        }
        string word = peek();
        if (word == "!" || word == "-" || word == "+" || word == "~" || word == "&" || word == "*")
        {
            Node made = node(NodeKind.unary, word);
            ++at;
            made.children = [readUnary()];
            return made;
        }
        if (word == "++" || word == "--")
        {
            Node made = node(NodeKind.step, word);
            ++at;
            made.children = [readUnary()];
            return made;
        }
        if (!dlang && (word == "typeof" || word == "void" || word == "delete"))
        {
            ++at;
            cast(void) readUnary();
            return node(NodeKind.unknown);
        }
        if (!dlang && word == "await")
        {
            ++at;
            return readUnary();
        }
        if (dlang && word == "cast")
        {
            ++at;
            skipBrackets();
            return readUnary();
        }
        return readSuffixes(readPrimary());
    }

    private Node[] readList(string end)
    {
        Node[] items;
        while (!take(end))
        {
            if (take("..."))
            {
                Node spread = node(NodeKind.unary, "...");
                spread.children = [readAssigned()];
                items ~= spread;
            }
            else
            {
                Node item = readAssigned();
                // `[key: value]` and `name: value`. Only the value matters here.
                items ~= dlang && take(":") ? readAssigned() : item;
            }
            if (peek() != end)
            {
                expect(",");
            }
        }
        return items;
    }

    private Node readPrimary()
    {
        if (at >= words.length)
        {
            throw new SyntaxFailure();
        }
        Word word = words[at];
        if (word.kind == ScriptToken.Kind.stringLiteral)
        {
            return readText();
        }
        if (word.text[0] >= '0' && word.text[0] <= '9')
        {
            return readNumber();
        }
        Node made = node(NodeKind.unknown);
        switch (word.text)
        {
            case "(":
            {
                ++at;
                Node inner = readAssigned();
                while (take(","))
                {
                    inner = readAssigned();
                }
                // `(function () {...})()` and `() { ... }()` are calls of what is inside.
                expect(")");
                return inner;
            }
            case "[":
                ++at;
                made.kind = NodeKind.list;
                made.children = readList("]");
                return made;
            case "{":
                if (dlang)
                {
                    throw new SyntaxFailure();
                }
                return readRecord(made);
            case "true", "false":
                ++at;
                made.kind = NodeKind.number;
                made.number = word.text == "true";
                return made;
            case "null", "undefined":
                ++at;
                made.kind = NodeKind.nothing;
                return made;
            case "$":
                if (dlang)
                {
                    ++at;
                    made.kind = NodeKind.name;
                    made.text = "$";
                    return made;
                }
                break;
            case "new":
            {
                ++at;
                string type = dlang ? readType_() : takeName();
                while (!dlang && take("."))
                {
                    type = takeName();
                }
                made.kind = NodeKind.call;
                made.children = [node(NodeKind.name, type)];
                if (take("("))
                {
                    made.children ~= readList(")");
                }
                return made;
            }
            case "/", "/=":
            {
                // A regular expression: everything up to the next `/` on the line.
                size_t line = word.line;
                ++at;
                while (at < words.length && words[at].line == line && words[at].text != "/")
                {
                    at += words[at].text == "\\" ? 2 : 1;
                }
                if (dlang || !take("/"))
                {
                    throw new SyntaxFailure();
                }
                if (isName() && words[at].offset == words[at - 1].offset + 1)
                {
                    ++at;
                }
                return made;
            }
            case "typeof", "is", "__traits", "typeid", "mixin", "import":
                if (peek(1) == "(")
                {
                    ++at;
                    skipBrackets();
                    return made;
                }
                break;
            case ".":
                ++at;
                return readPrimary();
            default:
                break;
        }
        made.kind = NodeKind.name;
        made.text = takeName();
        // `name!(arguments)` is a template of that name.
        while (peek() == "!" && dlang && peek(1) != "is" && peek(1) != "in" && (peek(1) == "(" || isName(1) || isText(1) ||
            (peek(1).length != 0 && peek(1)[0] >= '0' && peek(1)[0] <= '9')))
        {
            ++at;
            if (peek() == "(")
            {
                skipBrackets();
            }
            else
            {
                ++at;
            }
        }
        return made;
    }

    private Node readRecord(Node made)
    {
        made.kind = NodeKind.record;
        ++at;
        while (!take("}"))
        {
            if (take("..."))
            {
                made.names ~= "...";
                made.children ~= readAssigned();
            }
            else
            {
                if ((peek() == "get" || peek() == "set" || peek() == "async") && isName(1))
                {
                    ++at;
                }
                string name;
                if (take("["))
                {
                    cast(void) readAssigned();
                    expect("]");
                }
                else
                {
                    name = isText() ? unquote(words[at++].text) : isName() ? takeName() : words[at++].text;
                }
                made.names ~= name;
                if (take(":"))
                {
                    made.children ~= readAssigned();
                }
                else if (peek() == "(")
                {
                    Node value = node(NodeKind.function_);
                    value.target = readFunction(name, null);
                    made.children ~= value;
                }
                else
                {
                    made.children ~= node(NodeKind.name, name);
                }
            }
            if (peek() != "}")
            {
                expect(",");
            }
        }
        return made;
    }

    private Node readNumber()
    {
        Node made = node(NodeKind.number);
        string text = words[at++].text;
        // `1.5` is three words, unless the dots are a range.
        if (peek() == "." && at + 1 < words.length && words[at].offset == words[at - 1].offset + words[at - 1].text.length &&
            words[at + 1].text[0] >= '0' && words[at + 1].text[0] <= '9')
        {
            text ~= "." ~ words[at + 1].text;
            at += 2;
        }
        text = text.replace("_", "");
        try
        {
            if (text.startsWith("0x") || text.startsWith("0X"))
            {
                string digits = text[2 .. $];
                made.number = cast(double) parse!ulong(digits, 16);
            }
            else if (text.startsWith("0b") || text.startsWith("0B"))
            {
                string digits = text[2 .. $];
                made.number = cast(double) parse!ulong(digits, 2);
            }
            else
            {
                made.number = parse!double(text);
            }
        }
        catch (ConvException)
        {
            made.kind = NodeKind.unknown;
        }
        return made;
    }

    private Node readText()
    {
        Node made = node(NodeKind.text);
        string text = words[at++].text;
        if (text[0] == '`' && !dlang)
        {
            return readTemplate(made, text);
        }
        made.text = unquote(text);
        made.flag = dlang && text[0] == '\'';
        // `"text"c` and its like.
        if (dlang && isName() && words[at].offset == words[at - 1].offset + words[at - 1].text.length &&
            (peek() == "c" || peek() == "w" || peek() == "d"))
        {
            ++at;
        }
        return made;
    }

    /// Turns `a${b}c` into "a" + (b) + "c".
    private Node readTemplate(Node made, string text)
    {
        text = text.length > 1 && text[$ - 1] == '`' ? text[1 .. $ - 1] : text[1 .. $];
        Node joined;
        void add(Node part)
        {
            joined = joined is null ? part : node(NodeKind.binary, "+", [joined, part]);
        }
        made.text = "";
        add(made);
        while (text.length != 0)
        {
            ptrdiff_t start = text.indexOf("${");
            Node plain = node(NodeKind.text);
            plain.text = unescape(start < 0 ? text : text[0 .. start]);
            add(plain);
            if (start < 0)
            {
                break;
            }
            size_t end = start + 2;
            for (size_t open = 1; end < text.length; ++end)
            {
                open += text[end] == '{';
                open -= text[end] == '}';
                if (open == 0)
                {
                    break;
                }
            }
            ScriptSource inner = tree.source;
            inner.text = text[start + 2 .. end];
            auto parser = new Parser(inner, file, versions);
            Node value;
            try
            {
                value = parser.readAssigned();
            }
            catch (SyntaxFailure)
            {
                value = node(NodeKind.unknown);
            }
            add(value);
            text = end < text.length ? text[end + 1 .. $] : null;
        }
        return joined;
    }

    private Node readSuffixes(Node value)
    {
        while (at < words.length && !isText())
        {
            string word = peek();
            if (word == "." || word == "?.")
            {
                Node made = node(NodeKind.member);
                ++at;
                if (word == "?." && (peek() == "(" || peek() == "["))
                {
                    continue;
                }
                take("#");
                made.text = takeName();
                made.children = [value];
                value = made;
                if (dlang && peek() == "!" && (peek(1) == "(" || isName(1)) && peek(1) != "is" && peek(1) != "in")
                {
                    ++at;
                    if (peek() == "(")
                    {
                        skipBrackets();
                    }
                    else
                    {
                        ++at;
                    }
                }
            }
            else if (word == "(")
            {
                Node made = node(NodeKind.call);
                ++at;
                made.children = value ~ readList(")");
                value = made;
            }
            else if (word == "[" && (dlang || !startsLine()))
            {
                Node made = node(NodeKind.index);
                ++at;
                if (take("]"))
                {
                    made.kind = NodeKind.slice;
                    made.children = [value, null, null];
                    value = made;
                    continue;
                }
                Node first = readAssigned();
                if (take(".."))
                {
                    made.kind = NodeKind.slice;
                    made.children = [value, first, readAssigned()];
                }
                else
                {
                    made.children = [value, first];
                }
                expect("]");
                value = made;
            }
            else if ((word == "++" || word == "--") && (dlang || !startsLine()))
            {
                Node made = node(NodeKind.step, word, [value]);
                made.flag = true;
                ++at;
                value = made;
            }
            else if (word == "!" && !dlang && peek(1) != "=" && (peek(1) == "." || peek(1) == ")" || peek(1) == ";"))
            {
                // TypeScript's `value!`.
                ++at;
            }
            else if (word == "as" && tree.source.language.id == "typescript")
            {
                ++at;
                readType_();
            }
            else
            {
                break;
            }
        }
        return value;
    }
}

/// The text a string literal stands for.
private string unquote(string literal)
{
    if (literal.length < 2)
    {
        return literal;
    }
    bool raw = literal[0] == '`';
    string inner = literal[$ - 1] == literal[0] ? literal[1 .. $ - 1] : literal[1 .. $];
    return raw ? inner : unescape(inner);
}

private string unescape(string text)
{
    if (text.indexOf('\\') < 0)
    {
        return text;
    }
    string result;
    for (size_t index; index < text.length; ++index)
    {
        if (text[index] != '\\' || index + 1 == text.length)
        {
            result ~= text[index];
            continue;
        }
        ++index;
        switch (text[index])
        {
            case 'n': result ~= '\n'; break;
            case 't': result ~= '\t'; break;
            case 'r': result ~= '\r'; break;
            case '0': result ~= '\0'; break;
            default: result ~= text[index]; break;
        }
    }
    return result;
}
