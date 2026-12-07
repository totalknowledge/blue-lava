# SPDX-License-Identifier: MIT
"""Extract documented public D declarations without compiling the native SDKs."""

from collections import defaultdict
from dataclasses import dataclass
from html import escape
import re
import textwrap

from pygments import highlight
from pygments.formatters import HtmlFormatter
from pygments.lexers import DLexer
from tree_sitter_language_pack import get_parser


PROTECTION = {"public", "export", "protected", "package", "private", "private_attribute"}
VISIBLE = {"public", "export", "protected"}
AGGREGATES = {"class_declaration", "interface_declaration", "struct_declaration", "union_declaration"}
NAMED = AGGREGATES | {
    "enum_declaration", "enum_member", "function_declaration", "template_declaration",
    "constructor", "destructor", "postblit",
}
DECLARATORS = {
    "alias_declaration": "alias_initializer",
    "manifest_constant": "manifest_declarator",
    "variable_declaration": "declarator",
}
KINDS = {
    "alias_declaration": "alias", "manifest_constant": "constant", "variable_declaration": "field",
    "enum_member": "enum value", "import_declaration": "re-export",
}


def text(node):
    return node.text.decode("utf-8")


def child(node, *kinds):
    return next((item for item in node.named_children if item.type in kinds), None)


def protection(node, default):
    direct = child(node, *PROTECTION)
    return direct.type if direct is not None else default


def doc_comment(node):
    value = text(node)
    if value.startswith("///"):
        return value[3:].strip()
    if value.startswith(("/**", "/++")):
        return textwrap.dedent("\n".join(
            re.sub(r"^\s*[*+] ?", "", line) for line in value[3:-2].splitlines()
        )).strip()
    return None


@dataclass
class Declaration:
    names: list
    kind: str
    signature: str
    line: int
    documentation: str
    conditions: tuple
    scope: tuple

    @property
    def anchor(self):
        return f"line-{self.line}-{self.names[0]}"


def names_of(node):
    if node.type in {"constructor", "destructor", "postblit"}:
        return [{"constructor": "this", "destructor": "~this", "postblit": "this(this)"}[node.type]]
    if node.type in DECLARATORS:
        parts = [child(item, "identifier") for item in node.named_children if item.type == DECLARATORS[node.type]]
        if parts:
            return [text(part) for part in parts if part is not None]
    identifier = child(node, "identifier")
    return [text(identifier)] if identifier is not None else []


def declarations(nodes, *, scope=(), conditions=(), access=None, attributes=()):
    stack = []
    pending = None
    docs = []
    for node in nodes:
        kind = node.type
        if kind == "comment":
            comment = doc_comment(node)
            docs = docs + [comment] if comment is not None else []
            continue
        if kind in PROTECTION or kind in {"linkage_attribute", "at_attribute", "storage_class"}:
            pending = (kind, text(node))
            continue
        if kind == "{":
            stack.append((access, attributes))
            if pending is not None:
                modifier, value = pending
                if modifier in PROTECTION:
                    access = modifier
                else:
                    attributes = (*attributes, value)
            pending = None
            continue
        if kind == "}":
            if stack:
                access, attributes = stack.pop()
            docs = []
            continue
        if kind == "attribute_declaration":
            access = protection(node, access)
            if child(node, *PROTECTION) is None:
                attributes = (*attributes, text(node).rstrip(":").strip())
            docs = []
            continue

        documentation = "\n".join(docs)
        docs = []
        visibility = protection(node, access)
        pending = None
        if kind == "conditional_declaration":
            condition = child(node, "condition")
            if condition is not None:
                following = node.children[node.children.index(condition) + 1:]
                alternate = next((i for i, item in enumerate(following) if item.type == "else"), len(following))
                for branch, label in ((following[:alternate], text(condition)),
                                      (following[alternate + 1:], "else " + text(condition))):
                    yield from declarations(branch, scope=scope, conditions=(*conditions, label),
                                            access=visibility, attributes=attributes)
            continue
        if visibility is not None and visibility not in VISIBLE:
            continue
        if kind == "anonymous_enum_declaration":
            yield from declarations([item for item in node.children if item.type == "enum_member"],
                                    scope=scope, conditions=conditions, access=visibility, attributes=attributes)
            continue

        if kind == "import_declaration":
            if visibility != "public":
                continue
            names = [text(module) for item in node.named_children if item.type == "imported"
                     and (module := child(item, "module_fqn")) is not None]
        elif kind in NAMED or kind in DECLARATORS:
            names = names_of(node)
        else:
            continue
        if not names:
            continue

        body = child(node, "aggregate_body", "function_body")
        if kind in {"enum_declaration", "template_declaration"}:
            body = next((item for item in node.children if item.type == "{"), None)
        signature = text(node)
        if body is not None:
            signature = node.text[:body.start_byte - node.start_byte].decode("utf-8").rstrip()
            if body.type == "function_body":
                signature += ";"
        signature = " ".join((*attributes, signature)).strip()
        yield Declaration(names, KINDS.get(kind, kind.removesuffix("_declaration")), signature,
                          node.start_point.row + 1, documentation, conditions, scope)

        if kind in AGGREGATES and body is not None:
            members = body.children
        elif kind in {"enum_declaration", "template_declaration"} and body is not None:
            members = node.children[node.children.index(body) + 1:-1]
        else:
            continue
        yield from declarations(members, scope=(*scope, names[0]), conditions=conditions)


def read_module(source, parser):
    parsed = parser.parse(source.read_bytes())
    module = child(parsed.root_node, "module_def")
    if module is None or parsed.root_node.has_error:
        raise ValueError(f"D reference could not parse {source}")
    statement = child(module, "module_declaration")
    name = text(child(statement, "module_fqn"))
    return name, list(declarations(module.children))


def group_of(name):
    parts = name.split(".")
    if parts[1] == "modules":
        return parts[2], {"ui": "UI", "audio": "Audio"}.get(parts[2], parts[2].title())
    return {
        "core": ("core", "Core"),
        "player": ("player", "Player"),
        "sulfur": ("sulfur", "Sulfur integration"),
        "wardrobe": ("wardrobe", "Wardrobe integration"),
    }[parts[1]]


def generate_reference(root, output, repository, shell):
    parser = get_parser("d")
    target = output / "api"
    target.mkdir(exist_ok=True)
    modules = defaultdict(list)
    topics = {}
    search = []

    for area in ("core", "integrations", "modules", "player"):
        for source in sorted((root / area).glob("**/source/**/*.d")):
            if source.stem.endswith("_test") or source.parts[-2] == "native" or source.stem.endswith("_main"):
                continue
            name, entries = read_module(source, parser)
            if not entries:
                continue
            group, title = group_of(name)
            topics[group] = title
            url = f"{name}.html"
            modules[group].append((name, url))
            search.append((name, "module", url))
            source_url = f"{repository}/blob/main/{source.relative_to(root).as_posix()}"
            contents = []
            summaries = []
            for entry in entries:
                qualified = ".".join((*entry.scope, entry.names[0]))
                anchor = escape(entry.anchor, quote=True)
                for symbol in entry.names:
                    scoped = ".".join((*entry.scope, symbol))
                    search.append((f"{name}.{scoped}", entry.kind, f"{url}#{anchor}"))
                summaries.append(f'<li><a href="#{anchor}"><code>{escape(qualified)}</code></a></li>')
                signature = highlight(entry.signature, DLexer(), HtmlFormatter(cssclass="codehilite"))
                doc = "".join(f'<p>{escape(block)}</p>' for block in entry.documentation.split("\n\n") if block)
                condition = (f'<p class="condition">Available under <code>{escape(" / ".join(entry.conditions))}</code></p>'
                             if entry.conditions else "")
                contents.append(
                    f'<section class="declaration" id="{anchor}"><div class="declaration-title">'
                    f'<h2><code>{escape(qualified)}</code></h2>'
                    f'<a href="{source_url}#L{entry.line}">Source ↗</a></div>'
                    f'{condition}{signature}<div class="ddoc">{doc}</div></section>'
                )
            body = (f'<p class="breadcrumbs"><a href="index.html">API</a> / <a href="{group}.html">{escape(title)}</a></p>'
                    f'<h1 class="module-name">{escape(name)}</h1><p><a href="{source_url}">Module source ↗</a></p>'
                    f'<details class="symbol-list"><summary>Declarations ({len(entries)})</summary>'
                    f'<ul>{"".join(summaries)}</ul></details>{"".join(contents)}')
            (target / url).write_text(shell("api", name, body, root="../"), encoding="utf-8")

    topic_links = []
    for group, title in sorted(topics.items(), key=lambda item: (item[0] != "core", item[1].casefold())):
        names = "".join(f'<li><a href="{url}"><code>{escape(name)}</code></a></li>' for name, url in modules[group])
        topic_links.append(f'<a href="{group}.html"><strong>{escape(title)}</strong><span>{len(modules[group])} modules</span></a>')
        body = (f'<p class="breadcrumbs"><a href="index.html">API reference</a></p>'
                f'<h1>{escape(title)}</h1><ul class="module-list">{names}</ul>')
        (target / f"{group}.html").write_text(shell("api", title, body, root="../"), encoding="utf-8")

    entries = []
    for name, kind, url in sorted(search, key=lambda item: item[0].casefold()):
        entries.append(f'<li><a href="{escape(url, quote=True)}"><code>{escape(name)}</code><small>{escape(kind)}</small></a></li>')
    browser = f"""
<h1>D API reference</h1>
<p>Browse the public declarations in the source by subsystem, or search for a module, type, method, or callback. Declarations include their source signatures and documentation when provided.</p>
<p><a href="../getting-started.html#embed-a-headless-domain">Embedding example</a> ·
<a href="../scripting.html">Scripting guide</a> ·
<a href="../foundations.html">Sulfur and Wardrobe APIs</a></p>
<form id="api-search" role="search" hidden>
  <label for="symbol-query">Search API symbols</label>
  <input id="symbol-query" type="search" placeholder="EngineContext, Domain.start, PhysicsCapability…" autocomplete="off">
  <p id="symbol-status" role="status"></p>
</form>
<div id="api-topics"><h2>Browse by subsystem</h2><div class="api-topics">{''.join(topic_links)}</div></div>
<details id="api-symbols"><summary>Alphabetical symbol index ({len(search):,})</summary>
<ul class="search-results">{''.join(entries)}</ul></details>
<script src="../assets/search.js" defer></script>
"""
    (target / "index.html").write_text(shell("api", "D API reference", browser, root="../"), encoding="utf-8")
    print(f"Generated the D API for {sum(map(len, modules.values()))} modules and {len(search):,} index entries.")
