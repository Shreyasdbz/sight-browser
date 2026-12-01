// SPDX-License-Identifier: MPL-2.0
// Marked supplies tokens only. Build document nodes and attributes explicitly.
globalThis.sightMarkdown = (() => {
  const element = (name, text) => {
    const node = document.createElement(name);
    if (text != null) node.textContent = text;
    return node;
  };
  let headingIndex = -1;

  const entity = document.createElement("textarea");
  function decodeReferences(text) {
    if (!text.includes("&")) return text;
    return text.replace(/&(?:[a-zA-Z][a-zA-Z0-9]{1,31}|#[0-9]{1,7}|#[xX][a-fA-F0-9]{1,6});/g, reference => {
      // Only a single character reference can reach the HTML parser.
      entity.innerHTML = reference;
      return entity.value;
    });
  }

  // Keep the path relative throughout. A later native activation validates the same decoded value.
  function localPath(raw) {
    if (!raw || /%(2f|5c)/i.test(raw)) return null;
    let path;
    try { path = decodeURIComponent(raw); } catch { return null; }
    const parts = path.split("/");
    if (path.length > 1024 || /[\\:#?%\x00-\x1f\x7f]/.test(path) || parts.includes("") || parts.includes(".."))
      return null;
    return path;
  }

  // GFM pads short rows to the header width while lexing. Bound that expansion before
  // constructing the token tree; the native viewer can always display the original text.
  function validateTableBudget(source) {
    let width = 0, cells = 0, previous = "";
    for (const line of source.split("\n")) {
      if (line.includes("-") && line.includes("|") && /^[\s|:-]+$/.test(line)) {
        width = previous.split("|").length;
      } else if (!line.trim()) width = 0;
      cells += width;
      if (cells > 50000) throw new Error("Large table");
      previous = line;
    }
  }

  // A single line of prose followed by a blank line cannot start a multiline block.
  // Give Marked that line so its block rules do not repeatedly scan the remaining article.
  function plainParagraph(source, tokens) {
    if (!this.lexer.state.top || (tokens.length && tokens[tokens.length - 1].type !== "space")) return;
    if (!/^[A-Za-z]$/.test(source.charAt(0))) return;
    const end = source.indexOf("\n");
    if (end < 0 || source[end + 1] !== "\n") return;
    return this.lexer.tokenizer.paragraph(source.slice(0, end));
  }

  function render(source) {
    validateTableBudget(source);
    const root = document.querySelector("main");
    const images = [];
    const diagrams = [];
    const documents = [];
    const headings = new Set();
    const nextSlug = new Map();
    let remaining = 50000;
    function append(parent, tokens, depth = 0) {
      if (depth > 48) throw new Error("Deep nesting");
      for (const token of tokens ?? []) {
        if (--remaining < 0) throw new Error("Many elements");
        const child = (name, nested = token.tokens) => {
          const node = element(name);
          parent.append(node);
          append(node, nested, depth + 1);
          return node;
        };
        switch (token.type) {
        case "space": break;
        case "text": case "escape":
          if (token.tokens) append(parent, token.tokens, depth + 1);
          else parent.append(document.createTextNode(token.type === "text" ? decodeReferences(token.text) : token.text));
          break;
        case "paragraph": child("p"); break;
        case "blockquote": child("blockquote"); break;
        case "strong": case "em": case "del": child(token.type); break;
        case "br": case "hr": parent.append(element(token.type)); break;
        case "codespan": parent.append(element("code", token.text)); break;
        case "html": parent.append(document.createTextNode(token.raw)); break;
        case "heading": {
          const h = child("h" + token.depth);
          h.tabIndex = -1;
          const slug = h.textContent.toLowerCase().trim().replace(/[^\p{L}\p{N}_\s-]/gu, "").replace(/\s+/g, "-") || "section";
          let i = nextSlug.get(slug) || 0;
          let id = i ? slug + "-" + i : slug;
          while (headings.has(id)) id = slug + "-" + (++i);
          nextSlug.set(slug, i + 1);
          h.id = id;
          headings.add(id);
          break;
        }
        case "list": {
          const list = element(token.ordered ? "ol" : "ul");
          if (token.ordered && Number.isSafeInteger(token.start)) list.start = token.start;
          for (const item of token.items) {
            const li = element("li");
            if (item.task) li.append(document.createTextNode(item.checked ? "☑ " : "☐ "));
            append(li, item.tokens, depth + 1);
            list.append(li);
          }
          parent.append(list);
          break;
        }
        case "table": {
          const table = element("table");
          const row = (section, data, type) => {
            const tr = element("tr");
            for (const cell of data) {
              const node = element(type);
              if (type === "th") node.scope = "col";
              append(node, cell.tokens, depth + 1);
              tr.append(node);
            }
            section.append(tr);
          };
          const head = element("thead"), body = element("tbody");
          row(head, token.header, "th");
          for (const cells of token.rows) row(body, cells, "td");
          table.append(head, body);
          parent.append(table);
          break;
        }
        case "link": {
          const href = decodeReferences(token.href);
          let url;
          try { url = new URL(href); } catch {}
          if (href.startsWith("#") || (url && ["https:", "http:"].includes(url.protocol) && !url.username && !url.password)) {
            const link = child("a");
            link.setAttribute("href", href);
            link.rel = "noreferrer";
          } else {
            const firstHash = href.indexOf("#");
            const path = localPath(firstHash < 0 ? href : href.slice(0, firstHash));
            if (path && /\.(md|markdown)$/i.test(path) && documents.length < 1024) {
              let fragment = "";
              if (firstHash >= 0) {
                try { fragment = decodeURIComponent(href.slice(firstHash + 1)); } catch {}
              }
              const index = documents.push([path, fragment.slice(0, 512)]) - 1;
              const link = child("a");
              link.href = "sight-document://file/" + index;
            } else append(parent, token.tokens, depth + 1);
          }
          break;
        }
        case "image": {
          const alt = decodeReferences(token.text || "Image");
          const path = localPath(decodeReferences(token.href));
          if (images.length < 64 && path && /\.(png|jpe?g|gif|webp)$/i.test(path)) {
            const index = images.push(path) - 1;
            const link = element("a", "Load image: " + alt);
            link.href = "sight-image://asset/" + index;
            link.dataset.imageIndex = index;
            link.dataset.alt = alt;
            parent.append(link);
          } else parent.append(element("span", alt));
          break;
        }
        case "code": {
          const pre = element("pre");
          pre.append(element("code", token.text));
          if ((token.lang || "").trim().toLowerCase() !== "mermaid") { parent.append(pre); break; }
          const figure = element("figure");
          const summary = element("summary", "Mermaid diagram source");
          const details = element("details");
          details.open = true;
          details.append(summary, pre);
          figure.append(details);
          parent.append(figure);
          const type = /^(?:\s*%%[^\n]*\n)*\s*(flowchart|graph|sequenceDiagram)\b/.exec(token.text)?.[1];
          if (type && token.text.length <= 5000 && token.text.split("\n").length <= 100 && diagrams.length < 8 &&
              !/%%\{|^\s*---|(^|[;\n])\s*(click|style|classDef|linkStyle|links?|href)\s|@\{|<\/?[a-z!]/im.test(token.text)) {
            figure.dataset.diagramIndex = diagrams.length;
            diagrams.push(token.text);
          }
          break;
        }
        default: parent.append(document.createTextNode(token.raw ?? ""));
        }
      }
    }
    const fragment = document.createDocumentFragment();
    append(fragment, marked.lexer(source, {gfm: true, extensions: {block: [plainParagraph]}}));
    root.replaceChildren(fragment);
    return {images, diagrams, documents};
  }

  function heading(forward) {
    const headings = [...document.querySelectorAll("h1,h2,h3,h4,h5,h6")];
    if (!headings.length) return;
    const focused = headings.indexOf(document.activeElement);
    if (focused >= 0) headingIndex = focused;
    headingIndex = headingIndex < 0 ? (forward ? 0 : headings.length - 1) :
      Math.min(headings.length - 1, Math.max(0, headingIndex + (forward ? 1 : -1)));
    headings[headingIndex].focus({preventScroll: true});
    headings[headingIndex].scrollIntoView({block: "start"});
  }

  async function diagram(source, index) {
    const dark = matchMedia("(prefers-color-scheme: dark)").matches;
    mermaid.initialize({startOnLoad:false, securityLevel:"strict", htmlLabels:false, maxTextSize:5000,
      maxEdges:100, suppressErrorRendering:true, flowchart:{htmlLabels:false}, theme:dark ? "dark" : "default"});
    const result = await mermaid.render("sightDiagram" + index, source);
    const parsed = new DOMParser().parseFromString(result.svg, "image/svg+xml");
    const svg = parsed.documentElement;
    if (svg.localName !== "svg" || svg.querySelector("script,foreignObject,image,a,animate,set,animateTransform"))
      throw new Error("Unsupported drawing");
    const box = svg.getAttribute("viewBox").trim().split(/[\s,]+/).map(Number);
    if (box.length !== 4 || !box.every(Number.isFinite) || box[2] <= 0 || box[3] <= 0)
      throw new Error("Invalid drawing size");
    const scale = Math.min(2, 1800 / box[2], 1600 / box[3]);
    const canvas = element("canvas");
    canvas.width = Math.max(1, Math.ceil(box[2] * scale));
    canvas.height = Math.max(1, Math.ceil(box[3] * scale));
    svg.setAttribute("width", canvas.width);
    svg.setAttribute("height", canvas.height);
    svg.style.removeProperty("max-width");
    const encoded = new XMLSerializer().serializeToString(svg);
    const img = new Image();
    img.src = "data:image/svg+xml;charset=utf-8," + encodeURIComponent(encoded);
    await img.decode();
    const ctx = canvas.getContext("2d");
    ctx.fillStyle = dark ? "#202124" : "white";
    ctx.fillRect(0, 0, canvas.width, canvas.height);
    ctx.drawImage(img, 0, 0, canvas.width, canvas.height);
    const png = canvas.toDataURL("image/png");
    if (!png.startsWith("data:image/png;base64,") || png.length > 3000000) throw new Error("Large drawing");
    const labels = [...new Set([...svg.querySelectorAll("text")].map(node => node.textContent.trim()).filter(Boolean))];
    const type = source.includes("sequenceDiagram") ? "Sequence diagram" : "Flowchart";
    return {png, width: String(Math.ceil(Math.min(box[2], canvas.width))), description: labels.length ? type + ": " + labels.join(", ").slice(0, 450) : type + "; source follows."};
  }

  function showDiagram(index, png, description, width) {
    const figure = document.querySelector('[data-diagram-index="' + index + '"]');
    if (!figure) return;
    const source = figure.querySelector("code").textContent;
    const caption = /^\s*accDescr:\s*(.+)$/im.exec(source)?.[1] || /^\s*accTitle:\s*(.+)$/im.exec(source)?.[1];
    const img = element("img");
    img.alt = caption || description;
    img.width = width;
    img.src = png;
    figure.prepend(img);
    figure.querySelector("details").open = false;
  }

  function showImage(index, png) {
    const link = document.querySelector('[data-image-index="' + index + '"]');
    if (!link) return;
    const img = element("img");
    img.alt = link.dataset.alt;
    img.src = png;
    link.replaceWith(img);
  }
  return {render, heading, diagram, showImage, showDiagram};
})();
