# 0264: A scanned PDF is drawn by PDFium in a process of its own

- **Status**: Accepted
- **Date**: 2026-12-27

## Context

The maintainer asked for scanned PDFs to be shown as pictures on a server too, as the Mac does (FR-1040b). The Linux program is one
file without C libraries, for two architectures, and installs nothing on the server.

Measured on an M-series Mac with a 300 dpi A4 scan:

| How PDFium runs | Start | Drawing a page | Most memory |
|---|---|---|---|
| Compiled at each start | 1.9 s | 0.1 s | 437 MB |
| Interpreted | 0.2 s | 7.1 s | 260 MB |
| Compiled once, kept on disk | 0.06 s (first time 1.9 s) | 0.1 s | 137 to 161 MB (first time 402 MB) |

## Decision

PDFium, compiled to WebAssembly (`github.com/klippa-app/go-pdfium`, run by wazero), is part of the program. `files_read` starts the
program again as `latchkey pdf-page`, which draws one page and ends. The compiled form is kept in `~/.cache/latchkey/pdfium`.
Text still comes from the small reader the program had, in a process of its own too (`latchkey pdf-text`): a page
tree that goes in a circle made that reader overflow its stack, which ends a Go program whatever it catches, or never
end. Only a PDF without readable text is drawn.

## Alternatives

- **The server's own `pdftoppm`**: small, but not on most servers, and Latchkey installs nothing.
- **Taking the picture out of the PDF**: covers only scans kept as JPEG; CCITT, JBIG2 and JPEG 2000 are common in scans.
- **Drawing inside the service**: hundreds of megabytes would stay with it for a while, and running out of memory would end it.
- **Interpreted**: too slow for a small server within 30 seconds.

## Consequences

- The program grows from 11.5 to 21.5 MB.
- A PDF from anyone is parsed where it reaches no file or network, and a crash or a hang ends only that process.
- The first scan on a server takes about 2 seconds more, on a slow one several.
- Files doesn't change the kept form, which is code the program runs.
