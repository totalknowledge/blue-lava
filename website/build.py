#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build the static Blue Lava documentation and validate its navigation."""

import argparse
from html import escape
from html.parser import HTMLParser
from pathlib import Path
import re
import shutil
from urllib.parse import unquote, urlsplit

import markdown
from pygments.formatters import HtmlFormatter

from d_reference import generate_reference


SITE = Path(__file__).resolve().parent
ROOT = SITE.parent
REPOSITORY = "https://github.com/totalknowledge/blue-lava"
PAGES = {
    "about": ("About and goals", "Project"),
    "capabilities": ("Capabilities", "Engine"),
    "architecture": ("Architecture", "Engine"),
    "getting-started": ("Getting started", "Documentation"),
    "scripting": ("Scripting", "Documentation"),
    "showcase": ("Projects and showcase", "Community"),
    "foundations": ("Foundations", "Engine"),
    "roadmap": ("Roadmap", "Project"),
    "contributing": ("Contributing and support", "Community"),
    "engine-internals": ("Engine internals", "Documentation"),
    "sulfur-integration": ("Native SDK integration", "Documentation"),
}
SHARED_DOCS = {
    "engine-internals": "architecture.md",
    "scripting": "scripting.md",
    "sulfur-integration": "sulfur-integration.md",
}
PRIMARY = [
    ("capabilities", "Capabilities"), ("getting-started", "Get started"),
    ("architecture", "Docs"), ("api", "API"), ("showcase", "Showcase"),
]


def page_url(key):
    return "api/index.html" if key == "api" else f"{key}.html"


def shell(key, title, body, *, root="", section="", toc="", description=""):
    def menu(items):
        return "".join(
            f'<a href="{root}{page_url(page)}"'
            f'{" aria-current=page" if key == page else ""}>{escape(label)}</a>'
            for page, label in items
        )

    if key == "home":
        main = body
    else:
        aside = f'<aside class="page-toc" aria-label="On this page">{toc}</aside>' if toc else ""
        label = f'<p class="section-label">{escape(section)}</p>' if section else ""
        main = (
            f'<div class="wrap document{" has-toc" if aside else ""}">'
            f'<article class="prose">{label}{body}</article>{aside}</div>'
        )
    description = description or "Blue Lava is a modular engine for games, simulation, and interactive applications."
    return f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="description" content="{escape(description, quote=True)}">
<meta name="color-scheme" content="dark">
<title>{escape(title)} | Blue Lava</title>
<link rel="icon" href="{root}assets/icon.png">
<link rel="stylesheet" href="{root}assets/site.css">
</head>
<body>
<a class="skip-link" href="#content">Skip to content</a>
<header class="masthead">
  <div class="wrap masthead-inner">
    <a class="brand" href="{root}index.html"><img src="{root}assets/icon.png" width="34" height="34" alt="">Blue Lava</a>
    <nav class="primary" aria-label="Main navigation">{menu(PRIMARY)}</nav>
    <a class="source" href="{REPOSITORY}">GitHub <span aria-hidden="true">↗</span></a>
  </div>
</header>
<main id="content">{main}</main>
<footer>
  <div class="wrap footer-grid">
    <div><a class="brand" href="{root}index.html">Blue Lava</a>
    <p>Open-source engine for games and simulation.</p>
    <p class="copyright">© 2026 Bryan Patrick Coleman</p></div>
    <nav aria-label="Site directory">{menu([(page, title) for page, (title, _) in PAGES.items()] + [("api", "D API reference")])}</nav>
  </div>
</footer>
</body>
</html>
"""


def markdown_page(source):
    def rewrite(match):
        destination = match.group(1)
        parts = urlsplit(destination)
        if parts.scheme or parts.netloc or not parts.path:
            return match.group(0)
        candidate = (source.parent / unquote(parts.path)).resolve()
        fragment = f"#{parts.fragment}" if parts.fragment else ""
        for page in PAGES:
            if candidate in (SITE / f"{page}.md", ROOT / "docs" / SHARED_DOCS.get(page, "")):
                return f"]({page_url(page)}{fragment})"
        if candidate.is_file() and candidate.is_relative_to(ROOT) and not candidate.is_relative_to(SITE):
            return f"]({REPOSITORY}/blob/main/{candidate.relative_to(ROOT).as_posix()}{fragment})"
        return match.group(0)

    text = re.sub(r"\]\(([^ )]+)\)", rewrite, source.read_text(encoding="utf-8"))
    converter = markdown.Markdown(extensions=["fenced_code", "tables", "toc", "codehilite"],
                                  extension_configs={"codehilite": {"guess_lang": False}})
    body = converter.convert(text)
    toc = converter.toc if text.count("\n## ") > 2 else ""
    return body, toc


class Links(HTMLParser):
    def __init__(self, content):
        super().__init__(convert_charrefs=True)
        self.ids = set()
        self.duplicate_ids = set()
        self.urls = set()
        self.feed(content)

    def handle_starttag(self, tag, attrs):
        for name, value in attrs:
            if name == "id" or (tag == "a" and name == "name"):
                if value in self.ids:
                    self.duplicate_ids.add(value)
                self.ids.add(value)
            elif name in ("href", "src") and value:
                self.urls.add(value)


def validate(output):
    pages = {path: Links(path.read_text(encoding="utf-8")) for path in output.rglob("*.html")}
    problems = []
    for path, parsed in pages.items():
        relative_path = path.relative_to(output)
        problems.extend(f"{relative_path}: duplicate id {name}" for name in parsed.duplicate_ids)
        for url in parsed.urls:
            parts = urlsplit(url)
            if parts.scheme or parts.netloc:
                continue
            url_path = unquote(parts.path)
            target = (path.parent / url_path).resolve() if url_path else path
            if target.is_dir():
                target /= "index.html"
            if (url_path.startswith("/") or not target.is_relative_to(output) or not target.is_file()
                    or parts.fragment and target in pages and unquote(parts.fragment) not in pages[target].ids):
                problems.append(f"{relative_path}: {url}")
    if problems:
        raise ValueError("Invalid site navigation:\n" + "\n".join(sorted(problems)))
    print(f"Validated internal links and anchors across {len(pages)} HTML pages.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=ROOT / "build-website")
    args = parser.parse_args()
    output = args.output.resolve()
    if output == ROOT or output == SITE or output.is_relative_to(SITE) or ROOT.is_relative_to(output):
        parser.error("choose a separate generated output directory")
    output.mkdir(parents=True, exist_ok=True)
    shutil.copytree(SITE / "assets", output / "assets", dirs_exist_ok=True)
    for asset in ("icon.png", "logo.png"):
        shutil.copyfile(ROOT / "resources" / "branding" / asset, output / "assets" / asset)
    with (output / "assets" / "site.css").open("a", encoding="utf-8") as styles:
        styles.write("\n" + HtmlFormatter(style="github-dark").get_style_defs(".codehilite") + "\n")
    (output / ".nojekyll").touch()
    home = (SITE / "home.html").read_text(encoding="utf-8")
    (output / "index.html").write_text(shell("home", "Build worlds in motion", home), encoding="utf-8")
    for key, (title, section) in PAGES.items():
        source = ROOT / "docs" / SHARED_DOCS[key] if key in SHARED_DOCS else SITE / f"{key}.md"
        body, toc = markdown_page(source)
        (output / page_url(key)).write_text(shell(key, title, body, section=section, toc=toc), encoding="utf-8")
    generate_reference(ROOT, output, REPOSITORY, shell)
    validate(output)


if __name__ == "__main__":
    main()
