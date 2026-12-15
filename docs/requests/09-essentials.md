# Requests from Phase 9 (Essentials)

## Print to PDF

- Module: EngineKit
- Needed by: 09-essentials. "Export as PDF…" should write a PDF directly. CEF has `CefBrowserHost::PrintToPDF`.
- Proposed API:

  ```swift
  // EngineTab
  /// Writes the page as a PDF. Returns false on failure.
  func printToPDF(to file: URL, options: PDFOptions) async -> Bool
  public struct PDFOptions: Sendable { var landscape = false; var printBackground = true }
  ```

- Workaround in place: `page.exportPDF` opens the print panel (`print()`) and shows a hint to use its PDF › Save as PDF menu.
- Status: open

## Start a download from a URL

- Module: EngineKit
- Needed by: 09-essentials.
  - "Retry" in the downloads list.
  - "Save Image As…" and "Copy Image" with the page's cookies and referrer.
- Proposed API:

  ```swift
  // EngineTab
  /// Downloads `url` in this tab's profile (cookies, referrer = current page) without navigating.
  /// The download goes through the delegate's destination/update callbacks like any other.
  func download(_ url: URL)
  ```

- Workaround in place:
  - Retry loads the URL in the active tab. Chromium turns an attachment response into a download without leaving the page.
  - Image save/copy fetches through an ephemeral `URLSession` (no cookies), so images that need a login fail.
- Status: open

## Inspect element at a point

- Module: EngineKit
- Needed by: 09-essentials. The "Inspect Element" context menu item should select the clicked element.
- Proposed API:

  ```swift
  // EngineTab
  func showDevTools(inspectingAt point: CGPoint?)   // CefBrowserHost::ShowDevTools(..., inspect_element_at)
  ```

- Workaround in place: opens DevTools without selecting the element.
- Status: open

## Register as a viewer for HTML files

- Module: App (`App/Info.plist`, owned by the maintainer)
- Needed by: 09-essentials. Lets Keystone appear in Finder's "Open With" for .html/.htm/.xhtml, .pdf and .svg files, and lets it be chosen as the default browser.
  - `AppDelegate.application(_:open:)` already opens the files once they arrive.
- Proposed change: add `CFBundleDocumentTypes` (role Viewer, rank Alternate) for `public.html`, `public.xhtml`, `com.adobe.pdf` and `public.svg-image`. Add `CFBundleURLTypes` for `http` and `https`.
- Workaround in place: File › Open File… (⌘O) opens local files; dragging a file onto the Dock icon also works.
- Status: open
