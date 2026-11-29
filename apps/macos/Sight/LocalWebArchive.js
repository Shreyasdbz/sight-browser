// SPDX-License-Identifier: MPL-2.0
// Runs in Sight's isolated world in an empty, CSP-restricted view. The archived
// HTML is parsed in a detached document behind a native request block. Only rebuilt nodes enter the view.
globalThis.sightArchive = (() => {
  const allowedTags = new Set(("a abbr address article aside b bdi bdo blockquote br caption cite code col colgroup dd del details dfn div dl dt em figcaption figure footer h1 h2 h3 h4 h5 h6 header hgroup hr i img ins kbd li main mark nav ol p picture pre q rp rt ruby s samp section small source span strong sub summary sup table tbody td tfoot th thead time tr u ul var wbr").split(" "));
  const excluded = new Set(("script iframe frame frameset object embed applet portal template math canvas audio video track input textarea datalist meta title base").split(" "));
  const attributes = new Set(("id class lang dir title role alt width height colspan rowspan scope headers start value reversed open datetime cite label aria-label aria-labelledby aria-describedby aria-hidden aria-level aria-current").split(" "));
  const svgTags = new Set(("svg g defs symbol use view path rect circle ellipse line polyline polygon text tspan title desc clipPath mask pattern marker linearGradient radialGradient stop").split(" "));
  const svgAttributes = new Set(("id class viewBox preserveAspectRatio x y width height d points x1 x2 y1 y2 cx cy r rx ry fx fy fill fill-opacity fill-rule stroke stroke-width stroke-linecap stroke-linejoin stroke-dasharray stroke-dashoffset stroke-opacity opacity transform clip-path clip-rule mask marker-start marker-mid marker-end markerWidth markerHeight markerUnits orient refX refY gradientUnits gradientTransform offset stop-color stop-opacity patternUnits patternContentUnits patternTransform text-anchor dominant-baseline font-size font-family font-weight dx dy").split(" "));
  const schemes = new Set(["http:", "https:", "file:", "about:"]);
  let pending;

  function resolve(value, base) {
    try { return new URL(value, base); } catch { return null; }
  }

  function lookup(resources, value, base) {
    if (/^data:/i.test(value)) return resources.inlineImage(value);
    const url = resolve(value, base);
    if (!url || !schemes.has(url.protocol) || url.username || url.password) return null;
    const hash = url.hash;
    url.hash = "";
    const entry = resources.get(url.href);
    return entry ? {...entry, local: entry.local + hash} : null;
  }

  // HTML separates descriptors with whitespace: a comma inside the URL (including
  // a data URI's media-type separator) is part of that candidate.
  function imageCandidates(value, base, resources) {
    const candidates = [];
    let i = 0;
    while (i < value.length) {
      while (i < value.length && /[\t\n\f\r ,]/.test(value[i])) i++;
      const start = i;
      while (i < value.length && !/[\t\n\f\r ]/.test(value[i])) i++;
      let address = value.slice(start, i), descriptor = "";
      if (address.endsWith(",")) address = address.replace(/,+$/, "");
      else {
        const begin = i;
        while (i < value.length && value[i] !== ",") i++;
        descriptor = value.slice(begin, i).trim();
      }
      if (!address || (descriptor && !/^(?:[1-9]\d*w|(?:\d*\.)?\d+x)$/.test(descriptor))) continue;
      const item = lookup(resources, address, base);
      if (item?.type.startsWith("image/")) candidates.push(item.local + (descriptor ? " " + descriptor : ""));
    }
    return candidates;
  }

  function cssUnescape(s) {
    return s.replace(/\\(?:([0-9a-f]{1,6})[\t\n\f\r ]?|\r\n|[\n\r\f]|(.))/gi, (_, hex, simple) => {
      if (!hex) return simple || "";
      const value = parseInt(hex, 16);
      return value === 0 || value > 0x10ffff ? "\ufffd" : String.fromCodePoint(value);
    });
  }

  // Preserve comments and ordinary strings verbatim. Rewrite only url(...) tokens
  // and the quoted stylesheet name after @import, resolving against that sheet's original URL.
  function stylesheet(css, base, resources, missing) {
    let out = "", at = 0, since = 0, importString = false;
    const stringEnd = (start) => {
      let p = start + 1;
      while (p < css.length) {
        if (css[p] === "\\") p += 2;
        else if (css[p++] === css[start]) break;
      }
      return Math.min(p, css.length);
    };
    const urlFor = (value, importing = false) => {
      const target = cssUnescape(value.trim());
      if (target.startsWith("#")) return target;
      const match = lookup(resources, target, base);
      if (match && (!importing || match.type === "text/css")) {
        if (importing) resources.sheets.add(match.local);
        return match.local;
      }
      const path = resolve(target, base)?.pathname || "";
      const kind = importing ? "stylesheets" : /\.(woff2?|ttf|otf)$/i.test(path) ? "fonts" : "style resources";
      resources.absent[kind].add(target);
      return missing;
    };
    while (at < css.length) {
      const c = css[at];
      if (c === "/" && css[at + 1] === "*") {
        const end = css.indexOf("*/", at + 2);
        at = end < 0 ? css.length : end + 2;
        continue;
      }
      if (/\s/.test(c)) { at++; continue; }
      if (c === "'" || c === '"') {
        const end = stringEnd(at);
        if (importString) {
          out += css.slice(since, at) + 'url("' + urlFor(css.slice(at + 1, end - 1), true) + '")';
          since = end;
        }
        importString = false; at = end; continue;
      }
      if (c === "@" && /^@import\b/i.test(css.slice(at, at + 8))) {
        at += 7; importString = true; continue;
      }
      const importing = importString;
      importString = false;
      if ((c === "u" || c === "U") && !/[\w-]/.test(css[at - 1] || "") && css.slice(at, at + 4).toLowerCase() === "url(") {
        let p = at + 4;
        while (p < css.length && /\s/.test(css[p])) p++;
        let value;
        if (css[p] === '"' || css[p] === "'") {
          const end = stringEnd(p);
          value = css.slice(p + 1, end - 1); p = end;
          while (p < css.length && /\s/.test(css[p])) p++;
        } else {
          const start = p;
          while (p < css.length && css[p] !== ")") p += css[p] === "\\" ? 2 : 1;
          value = css.slice(start, p);
        }
        if (css[p] === ")") {
          out += css.slice(since, at) + 'url("' + urlFor(value, importing).replace(/["\\\n\r]/g, "") + '")';
          at = since = p + 1; continue;
        }
      }
      at++;
    }
    return out + css.slice(since);
  }

  // SVG reaches WebKit only as an image. Keep local drawing primitives and local
  // fragment paints; discard active elements, external references, and stylesheet code.
  function svgImage(text) {
    if (/<!DOCTYPE|<!ENTITY/i.test(text)) return null;
    const src = new DOMParser().parseFromString(text, "image/svg+xml").documentElement;
    const ns = "http://www.w3.org/2000/svg";
    if (src.localName !== "svg" || src.namespaceURI !== ns) return null;
    const clean = document.implementation.createDocument(ns, "svg", null);
    let budget = 20000;
    const copy = (from, to, depth) => {
      if (depth > 64 || --budget < 0) throw Error("Large drawing");
      for (const attr of from.attributes) {
        if (attr.localName === "href" && /^#[\w.:-]+$/.test(attr.value)) to.setAttribute("href", attr.value);
        else if (svgAttributes.has(attr.name) && !/[\\@]/.test(attr.value) &&
                 (!/url\s*\(/i.test(attr.value) || /^url\(#[\w.:-]+\)$/.test(attr.value))) {
          to.setAttribute(attr.name, attr.value);
        }
      }
      for (const child of from.childNodes) {
        if (child.nodeType === Node.TEXT_NODE) to.append(clean.createTextNode(child.data));
        else if (child.nodeType === Node.ELEMENT_NODE && child.namespaceURI === ns && svgTags.has(child.localName)) {
          const node = clean.createElementNS(ns, child.localName);
          copy(child, node, depth + 1); to.append(node);
        }
      }
    };
    try { copy(src, clean.documentElement, 0); } catch { return null; }
    return new XMLSerializer().serializeToString(clean.documentElement);
  }

  function prepare(html, mainURL, inputs, missing) {
    const resources = new Map(), converted = {}, inline = [], byLocal = new Map();
    resources.sheets = new Set();
    resources.absent = {stylesheets: new Set(), fonts: new Set(), "style resources": new Set(), images: new Set()};
    const prefix = missing.slice(0, missing.lastIndexOf("/") + 1);
    const inlineImages = new Map();
    let inlineBytes = 0;
    function addImage(type, payload, base64) {
      if (!payload || payload.length > 3000000 || inline.length >= 256 || inlineBytes + payload.length > 12000000) return null;
      inlineBytes += payload.length;
      const local = prefix + "inline/" + inline.length;
      inline.push({local, type, payload, base64});
      return {local, type};
    }
    resources.inlineImage = value => {
      if (inlineImages.has(value)) return inlineImages.get(value);
      if (value.length > 3000000) return null;
      const match = /^data:(image\/(?:png|jpeg|gif|webp|avif|bmp));base64,([a-z0-9+/=\t\n\r ]+)$/i.exec(value);
      if (!match) return null;
      const result = addImage(match[1].toLowerCase(), match[2].replace(/\s/g, ""), true);
      inlineImages.set(value, result);
      return result;
    };
    for (const input of inputs) {
      const url = resolve(input.original);
      if (url) { url.hash = ""; resources.set(url.href, input); byLocal.set(input.local, input); }
    }
    for (const input of inputs) {
      if (input.type === "image/svg+xml") {
        const image = svgImage(input.text);
        if (image) converted[input.local] = image;
        else resources.delete(resolve(input.original)?.href);
      }
    }
    // The detached document preserves the html and body containers. Its owner view already
    // has the native no-network rule installed. Build replacements in a template's inert owner.
    const original = new DOMParser().parseFromString(html, "text/html");
    const base = resolve(original.querySelector("base[href]")?.getAttribute("href") || mainURL, mainURL)?.href || mainURL;
    const inert = document.createElement("template").content.ownerDocument;
    const fragment = inert.createDocumentFragment();
    function copyAttributes(from, to) {
      for (const attr of from.attributes) {
        if (attributes.has(attr.name) || /^(?:aria|data)-[a-z0-9_.-]+$/.test(attr.name)) to.setAttribute(attr.name, attr.value);
      }
      if (from.hasAttribute("style")) to.setAttribute("style", stylesheet(from.getAttribute("style"), base, resources, missing));
    }
    const htmlAttributes = inert.createElement("div"), bodyAttributes = inert.createElement("div");
    copyAttributes(original.documentElement, htmlAttributes);
    copyAttributes(original.body, bodyAttributes);
    let budget = 90000;
    const mount = (from, parent, depth) => {
      if (depth > 100 || --budget < 0) throw Error("Large document");
      if (from.nodeType === Node.TEXT_NODE) { parent.append(inert.createTextNode(from.data)); return; }
      if (from.nodeType !== Node.ELEMENT_NODE) return;
      const tag = from.localName;
      if (tag === "svg" && from.namespaceURI === "http://www.w3.org/2000/svg") {
        const data = addImage("image/svg+xml", svgImage(new XMLSerializer().serializeToString(from)), false);
        if (data) {
          const img = inert.createElement("img");
          img.alt = from.getAttribute("aria-label") || from.querySelector("title")?.textContent || "Archived illustration";
          copyAttributes(from, img);
          img.src = data.local; parent.append(img);
        }
        return;
      }
      if (excluded.has(tag) || from.namespaceURI !== "http://www.w3.org/1999/xhtml") return;
      let node = parent;
      if (tag === "style") {
        const style = inert.createElement("style");
        style.textContent = stylesheet(from.textContent, base, resources, missing);
        if (from.media) style.media = from.media;
        parent.append(style); return;
      }
      if (tag === "link") {
        if (from.relList.contains("stylesheet")) {
          const match = lookup(resources, from.getAttribute("href") || "", base);
          if (match?.type === "text/css") {
            const link = inert.createElement("link");
            resources.sheets.add(match.local);
            link.rel = "stylesheet"; link.href = match.local; link.media = from.media;
            parent.append(link);
          } else resources.absent.stylesheets.add(from.getAttribute("href"));
        }
        return;
      }
      if (allowedTags.has(tag)) {
        node = inert.createElement(tag);
        copyAttributes(from, node);
        if (tag === "a" && from.hasAttribute("href")) {
          const url = resolve(from.getAttribute("href"), base);
          if (url) {
            const main = resolve(mainURL), dest = new URL(url.href);
            const fragment = dest.hash;
            dest.hash = "";
            if (main) main.hash = "";
            if (fragment && dest.href === main?.href) node.setAttribute("href", fragment);
            else if (["http:", "https:"].includes(url.protocol) && !url.username && !url.password) {
              node.setAttribute("href", url.href); node.rel = "noreferrer";
            }
          }
        }
        if (tag === "img" || tag === "source") {
          const src = from.getAttribute("src");
          const match = src ? lookup(resources, src, base) : null;
          if (tag === "img" && match?.type.startsWith("image/")) node.src = match.local;
          const candidates = imageCandidates(from.getAttribute("srcset") || "", base, resources);
          if (candidates.length) { node.srcset = candidates.join(", "); if (from.hasAttribute("sizes")) node.sizes = from.getAttribute("sizes"); }
          if (tag === "source" && from.hasAttribute("media")) node.media = from.getAttribute("media");
          if (tag === "img" && !node.hasAttribute("src") && !candidates.length) {
            resources.absent.images.add(src || from.getAttribute("srcset") || "");
            node.alt = from.alt ? "Image unavailable: " + from.alt : "Image unavailable";
          }
        }
        parent.append(node);
      }
      for (const child of from.childNodes) mount(child, node, depth + 1);
    };
    for (const child of original.head.childNodes) mount(child, fragment, 0);
    for (const child of original.body.childNodes) mount(child, fragment, 0);
    // Set iteration includes imports discovered while transforming a sheet and visits cycles only once.
    for (const local of resources.sheets) {
      const entry = byLocal.get(local);
      if (entry) converted[local] = stylesheet(entry.text, entry.original, resources, missing);
    }
    const labels = Object.entries(resources.absent).filter(([, urls]) => urls.size)
      .map(([kind, urls]) => urls.size + " " + (urls.size === 1 ? kind.slice(0, -1) : kind));
    if (labels.length) {
      const note = inert.createElement("aside");
      note.setAttribute("aria-label", "Missing archive content");
      note.textContent = "Unavailable in this archive: " + labels.join(", ") + ".";
      fragment.append(note);
    }
    pending = {fragment, htmlAttributes, bodyAttributes};
    return {converted, inline};
  }

  async function display() {
    if (!pending) return;
    for (const [from, to] of [[pending.htmlAttributes, document.documentElement], [pending.bodyAttributes, document.body]]) {
      for (const attr of from.attributes) to.setAttribute(attr.name, attr.value);
    }
    document.body.replaceChildren(pending.fragment);
    pending = null;
    const decode = [...document.images].filter(img => img.hasAttribute("src") || img.hasAttribute("srcset")).map(img => img.decode().catch(() => {}));
    const styles = [...document.querySelectorAll('link[rel=stylesheet]')].map(link => link.sheet ? Promise.resolve() : new Promise(done => {
      link.addEventListener("load", done, {once:true}); link.addEventListener("error", done, {once:true});
    }));
    await Promise.race([Promise.all([...decode, ...styles]), new Promise(done => setTimeout(done, 2000))]);
  }
  return {prepare, display};
})();
