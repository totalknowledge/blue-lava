/* SPDX-License-Identifier: MIT */
const searchForm = document.querySelector("#api-search");
const query = document.querySelector("#symbol-query");
const status = document.querySelector("#symbol-status");
const topics = document.querySelector("#api-topics");
const symbols = document.querySelector("#api-symbols");
const entries = Array.from(symbols.querySelectorAll("li"), (item) => {
  const name = item.querySelector("code").textContent.toLowerCase();
  return { item, name, shortName: name.split(".").at(-1) };
});

function filterSymbols() {
  const terms = query.value.toLowerCase().trim().split(/\s+/).filter(Boolean);
  const matches = terms.length
    ? entries.filter(({ name }) => terms.every((term) => name.includes(term)))
    : entries;
  const ordered = terms.length === 1
    ? [...matches].sort((a, b) => Number(b.shortName === terms[0]) - Number(a.shortName === terms[0]))
    : matches;
  const shown = terms.length ? ordered.slice(0, 100) : ordered;
  for (const { item } of entries) item.hidden = terms.length > 0;
  if (terms.length) {
    const results = symbols.querySelector("ul");
    for (const { item } of shown) {
      item.hidden = false;
      results.append(item);
    }
  } else {
    symbols.querySelector("ul").append(...entries.map(({ item }) => item));
  }
  topics.hidden = terms.length > 0;
  symbols.open = terms.length > 0;
  status.textContent = terms.length
    ? `${matches.length} ${matches.length === 1 ? "result" : "results"}${matches.length > shown.length ? " · first 100 shown" : ""}`
    : "";
}

searchForm.hidden = false;
searchForm.addEventListener("submit", (event) => event.preventDefault());
query.addEventListener("input", filterSymbols);
filterSymbols();
