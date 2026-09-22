# Kosu

Kosu is a [KOReader](https://github.com/koreader/koreader) plugin that reads manga from a [Suwayomi](https://github.com/Suwayomi/Suwayomi-Server) server. It logs in, browses the library, streams chapter pages, keeps those images on the device, and writes reading progress back to the server.

This repository is the plugin scaffold: the KOReader package layout, the Suwayomi client, the on-disk cache, and the menu and reader flow. It is meant to be copied into KOReader and extended there.

## Install

KOReader only loads a directory whose name ends in `.koplugin` and that contains `main.lua`. The directory name is the plugin id (`kosu.koplugin` becomes `kosu`).

Copy or symlink the plugin into KOReader's user plugin directory, `DataStorage:getDataDir() .. "/plugins/"`:

```sh
ln -s /path/to/kosu/kosu.koplugin "${KOREADER_DATA_DIR:-$HOME/.config/koreader}/plugins/kosu.koplugin"
```

On a Kindle, `DataStorage:getDataDir()` is often `/mnt/us/koreader`, so that directory is `/mnt/us/koreader/plugins/`. Restart KOReader. Kosu shows up under the search menu, next to other library sources. Leave `_meta.lua` without a `name` field; PluginLoader derives the name from the folder and warns if `name` is set.

`is_doc_only` is false, so the same plugin starts in the file manager and again inside a book. The library is available in both. A book opened from `cache/kosu/native/...` also reports page turns back into Kosu's progress file. That path is reserved for a later handoff into KOReader's own reader.

## Layout

```
kosu.koplugin/
  _meta.lua              Plugin Manager title and description
  main.lua               WidgetContainer lifecycle and menu registration
  kosu/
    version.lua
    json.lua             JSON codec used by the GraphQL client
    url.lua              Base URL, page URLs, form bodies
    auth.lua             none, basic_auth, ui_login, simple_login
    queries.lua          GraphQL documents
    client.lua           Suwayomi API, with an injected HTTP transport
    http.lua             LuaSocket transport (device only)
    settings.lua         Server list and reader preferences
    storage.lua          KOReader settings dir + cache dir (device only)
    persist.lua          Lua table dump for progress, library, manifests
    paths.lua            Cache paths; ids cannot escape the cache root
    progress.lua         0-based progress, conflict handling, KOReader pages
    library.lua          Chapter order, shelf sort, unread filter, continue page
    precache.lua         Which chapters and pages to store for offline
    session.lua          One open chapter
    images.lua           Cover URL, file type, credential scoping
    ui/
      app.lua            Menus, library, chapters, sync
      reader.lua         Streaming pager
      dialogs.lua        Info messages and blocking status
tests/run.lua            Lua 5.1 checks for the modules above the UI
```

PluginLoader prepends `kosu.koplugin/?.lua` to `package.path`. Modules are required as `kosu.client`, which loads `kosu/client.lua`. The `kosu.` prefix is deliberate: a file named `util.lua` would shadow KOReader's own `util` while the plugin is loading, because the plugin path is searched first.

`main.lua` stays a lifecycle shell, the same split KOReader uses in plugins such as kosync and the one Rakuyomi uses for its file-manager versus reader startup. Protocol code does not require KOReader, so it can be tested with stock Lua 5.1.

## Suwayomi

The client speaks GraphQL at `POST <base>/api/graphql`. `base` is the scheme, host, port, and any subpath, without a trailing slash (`http://192.168.1.20:4567` or `https://example.com/suwayomi`).

| Action | Call |
| --- | --- |
| Probe | `aboutServer` |
| UI login | mutation `login` → `accessToken` + `refreshToken`; later `refreshToken` |
| Library | `mangas(condition: { inLibrary: true })` and `categories` |
| Chapter list | `chapters(condition: { mangaId })`; `fetchChapters` when the list is empty |
| Page list | mutation `fetchChapterPages` |
| Progress | mutation `updateChapters` with `lastPageRead` and `isRead` |
| Covers | `GET /api/v1/manga/<id>/thumbnail` |

`lastPageRead` is the 0-based index of the page last opened. The chapter is read on the last page (`lastPageRead + 1 == pageCount`). KOReader document pages are 1-based; that conversion happens only in `Progress.from_koreader_page`.

Auth modes match `server.authMode`:

- **none** — no credential header.
- **basic_auth** — `Authorization: Basic` on every request to the server.
- **ui_login** — JWT from `login` / `refreshToken`. Access tokens are short (the server default is about five minutes). Kosu refreshes them a minute early and once more after a 401. The refresh call is sent without the expired bearer, because the login mutation refuses a request that is already authenticated.
- **simple_login** — `POST /login.html` with form fields `user` and `pass`, and `redirect` disabled so the `303` can be read. The session cookie (Jetty's `JSESSIONID`) is kept and sent back. The server stores that session in memory for about 30 minutes, and drops it on restart, so Kosu logs in again on each connection.

Page URLs from `fetchChapterPages` are either server-relative (`/api/v1/manga/.../page/0`) or an upstream CDN URL. Relative URLs are joined to `base`. The `updateProgress` query flag is stripped before a download: Suwayomi treats it as "mark this page read", which would advance progress while prefetching. Credentials are attached only when the image host is the Suwayomi origin, so a bearer token is not sent to a CDN.

## Reading and cache

KOReader fixes a document's page count when the file opens. A chapter that is still downloading cannot grow inside `ReaderUI`. Rakuyomi works around that by downloading the whole chapter, then calling `ReaderUI:showReader`. That is a good offline reader and a poor stream.

Kosu's pager owns the page list. It downloads the current image (and prefetches the next ones), stores the file, and draws it with `ImageWidget`, the widget KOReader already uses for pictures. Manga defaults to right-to-left: the left side of the screen moves forward. Left-to-right flips that, and matches a west-swipe to turn forward. The center of the screen opens chapter navigation. A full screen refresh runs on the first page and then every six pages, because e-ink ghosting shows up on pictures.

Files:

```
<koreader>/settings/kosu.lua            servers, tokens, reader settings
<koreader>/settings/kosu_progress.lua   per-server chapter progress
<koreader>/settings/kosu_library.lua    last library payload
<koreader>/cache/kosu/covers/<server>/<manga>.<ext>
<koreader>/cache/kosu/pages/<server>/<chapter>/manifest.lua
<koreader>/cache/kosu/pages/<server>/<chapter>/0000.jpg
<koreader>/cache/kosu/native/<server>/<chapter>/...
```

Page filenames are 0-based, same as `lastPageRead`. The manifest remembers each page URL and the local filename. If the file is already there, the pager does not touch the network, including when wifi is off. Opening a chapter downloads the page on screen, then prefetches the next few. The rest of the chapter stays on the server until those pages are shown. A saved chapter opens from its manifest with no page-list request; only missing pages are streamed. The library is a cover grid grouped by category (server order). A title in more than one category appears in each section, and titles with no category sit under Uncategorized. Sort, the unread-only filter, and the category filter still apply. A letter tile stands in until the cover file is downloaded. The shelf can save a manga, its unread chapters, or a chosen set into this same page cache. "Delete downloaded pages and covers" removes `cache/kosu` and leaves progress in the settings directory.

Progress conflicts use timestamps. The newer side wins. A local page that has not been pushed is kept when the server clock is not strictly later, and that page is uploaded the next time the server is reachable (opening the library or Continue, closing a chapter, or Sync progress). Once either side has marked a chapter read, paging backward does not clear that flag. The page on screen is recorded as soon as it is shown, including while offline, so Continue opens that page rather than the start of the chapter.

Passwords and tokens are stored in `kosu.lua` in the KOReader settings directory, the same way KOSync stores its password.

## Checks

The protocol, cache, and progress modules run under Lua 5.1 (KOReader uses LuaJIT, which is 5.1-compatible):

```sh
lua5.1 tests/run.lua
```

The menu and pager need a device or a KOReader checkout. They are not exercised by `tests/run.lua`.

## Not in this scaffold

- Browsing Suwayomi sources and extensions (the library is the shelf).
- Packing a finished chapter and opening it with `ReaderUI`. The `cache/kosu/native/<server>/<chapter>/` path and the `onPageUpdate` hook are the seam. ReaderUI still cannot show a chapter whose files are arriving mid-read, so the streaming pager stays the reader.
- WebSocket subscriptions for library updates.
