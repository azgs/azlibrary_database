## Why

8,936 of production's 20,639 documents (43%) hold an empty `text_search`
tsvector in `documents.documents`. Document search (`text`, and `q` with
`q_mode=deep` in `azlibrary_api`) cannot reach any of them, so collections
whose PDFs extracted cleanly are over-represented, and someone looking for a
report held as a scan may conclude it is not in the library. `deep-search-mode`
measured this and called it "the real ceiling on this feature", worth more to
search quality than any query change left. It was recorded there as follow-up
4.2 and moved here when that change was archived on 2026-12-03. This is a
parked record. Work on it has not started.

## What Changes

**How text is extracted today** (`azlibAdd/text_extractor.js`): `TXT` is read
directly, `DOCX` goes through `mammoth`, and `PDF`, `DOC`, `RTF` and `HTML` go
through `textract`. For PDFs that means `pdftotext`, which reads a PDF's text
layer and nothing else. (`pdf-parse` is commented out, but PDFs are not left
unextracted, despite what the original follow-up implied.) A scanned page has
no text layer, so it produces empty text. `documents.js` then stores
`to_tsvector('pg_catalog.english', '')`, which is an empty vector rather than
an error.

**1. Classify the empties before choosing a fix.** The 43% has been assumed
to be scans. Confirm it: for a sample, check whether the file has a text
layer (`pdffonts`, or page images with no fonts), whether `textract` errored
or hit its 1 MB `maxBuffer`, and how many are not PDFs at all. Record the
breakdown here. It decides how much of the gap OCR can actually close.

**2. Add OCR as a fallback in ingest.** When extraction yields empty or
near-empty text for a PDF, run OCR (for example `ocrmypdf` or
`tesseract` on rendered pages) and index that instead. Keep the stored
document file unchanged; only the indexed text differs. Bound the cost per
document (pages, time), because the upload route waits on `azlibAdd`.

**3. Backfill existing documents.** A one-off job over the rows with an empty
`text_search`: find each file under the archive directory, OCR it, and update
the row. Follow `migrations/README.md`'s preflight, migration, verify and
runbook pattern, batched and resumable. On 20k-document scale it will take
hours, so run it outside the request path and off-peak. It writes only
`documents.documents`, not `metadata.azgs`, so the six `metadata.azgs` row
triggers are not involved.

**Note for whoever does this:** `documents.js` builds its `INSERT` by string
concatenation, with the text wrapped in `$tsvector$` dollar quotes. Text that
itself contains `$tsvector$` would break the statement. Move it to bound
parameters when touching this code, as `parameterise-metadata-sql` in
`azlibrary_api` does for the read side.

## Capabilities

### New Capabilities
<!-- None expected. -->

### Modified Capabilities
<!-- Probably `document-text-index` when continuing: it should state what
happens when a document has no extractable text layer. -->

## Impact

- **Code:** `azlibAdd/text_extractor.js` and `azlibAdd/documents.js`, plus a
  new backfill script. A new system dependency (OCR engine and language data)
  on both hosts. `azlibAdd` runs under Node 16 (see `AZLIBADD_CMD` in the
  API's `env.template`), so any npm wrapper must load there.
- **Search:** document matches grow, possibly substantially, for `text` and
  `q_mode=deep`. OCR text is noisier than a text layer. Spot-check ranking
  afterwards, as `add-weighted-search-vector` did.
- **Rollout:** dev first, then prod.
