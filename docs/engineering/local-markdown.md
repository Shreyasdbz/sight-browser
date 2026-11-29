# Local Markdown documents on macOS

Choose **File → Open Markdown…** (Cmd+O), or use Finder’s **Open With → Sight**, to read a UTF-8 `.md` or `.markdown` file. The tab shows the filename and a local-file label. A document opened from a private tab stays private. Regular and private document tabs last for the current session. Closing the tab or switching profiles releases the document. Quitting, reopening a closed tab or restoring a workspace does not reopen a local file.

**Browser → Next Document Heading** and **Previous Document Heading** move keyboard focus to a heading. The document also supports native scrolling, text selection, copy, Find and zoom. An activated web link opens a separate browsing tab in the same profile and privacy mode. Same-document links move to the heading in place.

## File and renderer boundaries

The File menu and macOS open events are the file entry points. The address bar and ordinary WebKit navigation retain their HTTP(S) policy. The native shell reads the selected file through a regular-file descriptor with a 4 MiB limit. Dense tables, excessive nesting or token counts can fall back to the source view. Invalid UTF-8, a missing file or a read error produces a recoverable open error.

The viewer has a nonpersistent WebKit data store, page scripts disabled, a restrictive Content Security Policy and no filesystem base URL. Sight passes document text as an argument to a bundled lexer running in a named content world. The renderer constructs semantic elements and text nodes from the tokens. Inline HTML displays as text. Local file paths, source, approved images and diagram outputs stay out of history, workspace export, session restore and extension tab listings.

Relative raster images and Markdown links in the document’s directory or its subdirectories require approval of the exact file. Sight displays the target path before reading. A descriptor walk refuses symlinks and traversal for referenced files. An approved image is decoded and re-encoded as a bounded PNG. Remote images remain text. Document text cannot grant access to a folder.

Mermaid runs on demand in a separate nonpersistent view. Sight converts a supported drawing to a static image, displays author-supplied accessibility text when present, and keeps the diagram source in a disclosure. Flowcharts and sequence diagrams are supported. Unsupported syntax, configuration directives or a rendering error leave the source readable. Rendering is bounded to eight diagrams per file, 100 lines and 5,000 characters per diagram. The rest of the document remains usable.

## Updating the offline libraries

The build copies [ThirdParty](../../apps/macos/Sight/ThirdParty) into the application. Both packages are distributed under MIT terms. Keep the included licenses, Mermaid’s third-party notices and the notices embedded in the upstream bundles. The bundled DEPENDENCY_LICENSES collects additional license texts for the exact packages identified in the corresponding full Mermaid browser source map. Refresh those texts against the new release when updating. The app has no runtime package manager or CDN dependency.

| Package | Distributed file | SHA-256 |
| --- | --- | --- |
| Marked 18.3.0 | `lib/marked.umd.js` → `ThirdParty/Marked/marked.umd.js` | `f8c7f128939415995e2219e8a84bec42fab27f5980d22e361339e6901da5eadf` |
| @mermaid-js/tiny 12.4.0 | `dist/mermaid.tiny.js` → `ThirdParty/Mermaid/mermaid.tiny.js` | `a8dfc9308a24d5615530800936a4837391746c9c0d9271a4f6e9fc6e45f7eb6f` |

For an update, review the upstream changelogs, compatibility and security advisories, then fetch the pinned npm packages in a scratch directory with `npm pack --ignore-scripts marked@18.3.0` and `npm pack --ignore-scripts @mermaid-js/tiny@12.4.0` (substitute the reviewed versions). Compare the tarball’s SHA-512 with the registry’s `dist.integrity`, copy the listed files and notices, and update these pins. Run the renderer and browser tests on macOS and reopen a local document offline with a flowchart, sequence diagram, malformed fence, linked note and relative image. [Marked](https://github.com/markedjs/marked) · [Mermaid](https://github.com/mermaid-js/mermaid) · [Board gate](https://github.com/Shreyasdbz/sight-browser/issues/77)
