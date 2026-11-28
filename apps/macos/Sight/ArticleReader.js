// SPDX-License-Identifier: MPL-2.0
// Runs on demand in WebKit's isolated client world. Only newly constructed
// text, formatting elements and HTTP(S) anchors cross into the reading view.
(() => {
  if (!document.body || document.contentType !== "text/html") return null;
  const skip = "nav,aside,footer,form,button,input,textarea,select,script,style,noscript,template,iframe,object,embed,audio,video,canvas,[hidden],[inert],[aria-hidden=true],[role=navigation],[role=banner],[role=contentinfo],[role=complementary],[contenteditable]:not([contenteditable=false])";
  const visible = node => {
    const style = getComputedStyle(node);
    return style.display !== "none" && style.visibility !== "hidden" && style.contentVisibility !== "hidden";
  };
  const scores = new Map();
  let visited = 0;
  let characters = 0;
  // Count visible prose against a semantic article or its nearest containers.
  // Link directories and navigation lists supply little independent prose.
  function scan(node) {
    if (++visited > 40000) throw new Error("Reader size limit");
    if (node.nodeType === Node.TEXT_NODE) {
      characters += node.length;
      if (characters > 2000000) throw new Error("Reader text limit");
      return node.data.trim().replace(/\s+/g, " ").length;
    }
    if (node.nodeType !== Node.ELEMENT_NODE || node.namespaceURI !== document.body.namespaceURI
        || node.matches(skip) || !visible(node)) return 0;
    let length = 0;
    for (const child of readingChildren(node)) length += scan(child);
    if (node.localName === "a") return 0;
    if (node.localName === "p" && length >= 40) {
      const article = node.closest("article,[role=article]");
      const containers = article ? [article] : [
        node.parentElement, node.parentElement?.parentElement, node.closest("main,[role=main]")
      ];
      for (const container of new Set(containers)) {
        if (!container || container === document.documentElement) continue;
        const score = scores.get(container) ?? { length: 0, count: 0 };
        score.length += length;
        score.count++;
        scores.set(container, score);
      }
    }
    // Some publishers use divs and spans throughout a semantic article.
    if (node.matches("article,[role=article]") && !scores.has(node) && length >= 240) {
      scores.set(node, { length, count: 1 });
    }
    return length;
  }
  function readingChildren(node) {
    if (node.localName === "details" && !node.open) {
      const summary = node.querySelector(":scope > summary");
      return summary ? [summary] : [];
    }
    return node.childNodes;
  }
  scan(document.body);
  let root;
  let best = 0;
  for (const [node, score] of scores) {
    const semantic = node.matches("article,[role=article]");
    if (score.length < (semantic ? 100 : 240) || (!semantic && score.count < 2)) continue;
    const weight = score.length * (semantic ? 2 : 1);
    if (weight > best || (weight === best && node.matches("main,[role=main]"))) { best = weight; root = node; }
  }
  if (!root) return null;
  // A row of similarly sized article cards is an index. A single substantial
  // article may still contain links to other reports.
  const linkedTitle = node => node.querySelector(":is(h1,h2,h3) a[href],a[href] :is(h1,h2,h3)");
  if (root.matches("article,[role=article]") && linkedTitle(root)) {
    for (const [other, score] of scores) {
      if (other !== root && other.matches("article,[role=article]") && linkedTitle(other)
          && score.length >= scores.get(root).length / 2) return null;
    }
  }

  const output = document.implementation.createHTMLDocument("");
  const titleRegion = root.closest("article,[role=article],main,[role=main]") || root;
  const heading = [...titleRegion.querySelectorAll("h1")].find(node =>
    !node.closest(skip) && node.getClientRects().length && visible(node));
  const title = (heading?.innerText || document.title).trim();
  if (title.length > 16384) return null;
  const allowed = new Set("p div br h1 h2 h3 h4 h5 h6 ul ol li blockquote pre code strong em b i sub sup figure figcaption table thead tbody tr th td hr dl dt dd".split(" "));
  let outputSize = title.length;
  function account(size) {
    outputSize += size;
    if (outputSize > 3000000) throw new Error("Reader output limit");
  }
  function append(node, parent) {
    if (node.nodeType === Node.TEXT_NODE) {
      account(node.length);
      parent.appendChild(output.createTextNode(node.data));
      return;
    }
    if (node.nodeType !== Node.ELEMENT_NODE || node === heading || node.matches(skip)
        || node.namespaceURI !== document.body.namespaceURI || !visible(node)) return;
    if (node.localName === "img") {
      const description = node.getAttribute("alt");
      if (description) {
        account(description.length);
        parent.appendChild(output.createTextNode(description));
      }
      return;
    }
    let element;
    if (node.localName === "a" && node.hasAttribute("href")) {
      const href = node.getAttribute("href");
      const url = href.length <= 16384 ? URL.parse(href, document.baseURI) : null;
      if (url && ["http:", "https:"].includes(url.protocol) && !url.username && !url.password) {
        account(url.href.length);
        element = output.createElement("a");
        element.setAttribute("href", url.href);
      }
    } else if (allowed.has(node.localName)) {
      element = output.createElement(node.localName);
    }
    if (element) parent.appendChild(element);
    for (const child of readingChildren(node)) append(child, element || parent);
  }
  const header = output.createElement("h1");
  header.textContent = title;
  output.body.appendChild(header);
  for (const child of root.childNodes) append(child, output.body);
  const html = output.body.innerHTML;
  return html.length <= 3000000 ? html : null;
})()
