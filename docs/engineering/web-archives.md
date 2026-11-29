# Save and read a web archive on macOS

On a loaded web page, **File → Save Page As…** (Cmd+S) saves the focused tab or split pane. The native save panel suggests the page title in regular browsing and “Private Page” in private browsing. A web archive can contain the page text, images and personal information visible to that tab. Choose where to store it. The file remains there after the tab closes.

Use **File → Open File…** (Cmd+O) to read a saved `.webarchive`. The tab shows the local filename and an **Offline archive** label. Scrolling, selection, Find, zoom and printing use the document view. A link to another web page opens in a separate tab in the same browsing mode. Sight can also receive a web archive that macOS delivers through Finder’s Open With menu. macOS may decline to deliver a downloaded web archive. Sight’s file picker can open the selected file with its quarantine metadata intact.

## What the archive keeps

Sight uses WebKit to capture the page. Static text, tables, packaged stylesheets and images can remain readable after the source goes offline. A page can depend on interactive controls or resources WebKit did not capture. A missing image retains its alternative text, and the viewer reports missing references. Page scripts, live frames and submitted forms are inactive. The original file stays byte-for-byte unchanged.

Both browsing modes use session-only tabs for local documents. Sight drops their names, paths and contents from workspace snapshots, browsing history and extension tab listings. The archive is read from the chosen file descriptor. Resource URLs inside the archive identify bundled bytes and never grant permission to read another local file.

## Reader boundary

The native reader accepts XML or binary web archives up to 64 MiB with up to 4,096 subresources. It decodes the main document and indexes passive resources by their recorded URLs. It accepts HTML, plain text and common standalone image types. It ignores archived response objects and frame archives. A malformed file, unsupported main document or exceeded limit produces an open error.

A fresh, nonpersistent WebKit view renders each file. A shared content rule blocks external requests. The document’s Content Security Policy permits local display resources, and the page cannot run its own JavaScript. Sight’s bundled code reads the archived markup in an isolated content world and reconstructs the reading view. An in-memory scheme handler serves packaged resources at document-specific addresses. Missing styles, images or fonts do not trigger live fetches.

[Native verification](quality.md#reading-web-archives) · [Save Page As](https://github.com/Shreyasdbz/sight-browser/issues/91) · [Reader qualification](https://github.com/Shreyasdbz/sight-browser/issues/92)
