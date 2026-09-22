--[[--
GraphQL documents for Suwayomi-Server.

The HTTP entry is `POST /api/graphql`. Chapter page lists come from the
`fetchChapterPages` mutation (it resolves source pages, then returns URLs).
Progress is `updateChapters` with `lastPageRead` (0-based) and `isRead`.
]]

local Queries = {}

Queries.about = [[
query KosuAbout {
  aboutServer { name version revision }
}
]]

Queries.login = [[
mutation KosuLogin($username: String!, $password: String!) {
  login(input: { username: $username, password: $password }) {
    accessToken
    refreshToken
  }
}
]]

Queries.refresh = [[
mutation KosuRefresh($refreshToken: String!) {
  refreshToken(input: { refreshToken: $refreshToken }) {
    accessToken
  }
}
]]

Queries.library = [[
query KosuLibrary($first: Int!, $offset: Int!) {
  categories(order: [{ by: ORDER, byType: ASC }]) {
    nodes { id name order default }
  }
  mangas(
    condition: { inLibrary: true }
    order: [{ by: TITLE, byType: ASC }]
    first: $first
    offset: $offset
  ) {
    nodes {
      id
      title
      author
      status
      unreadCount
      categories { nodes { id } }
      lastReadChapter { id name chapterNumber lastPageRead lastReadAt isRead }
      firstUnreadChapter { id name chapterNumber }
    }
    pageInfo { hasNextPage }
    totalCount
  }
}
]]

Queries.chapters = [[
query KosuChapters($mangaId: Int!) {
  manga(id: $mangaId) {
    id
    title
    author
    status
  }
  chapters(
    condition: { mangaId: $mangaId }
    order: [{ by: SOURCE_ORDER, byType: ASC }]
  ) {
    nodes {
      id
      mangaId
      name
      chapterNumber
      sourceOrder
      pageCount
      lastPageRead
      lastReadAt
      isRead
      isDownloaded
      scanlator
    }
  }
}
]]

Queries.fetch_chapters = [[
mutation KosuFetchChapters($mangaId: Int!) {
  fetchChapters(input: { mangaId: $mangaId }) {
    chapters {
      id
      mangaId
      name
      chapterNumber
      sourceOrder
      pageCount
      lastPageRead
      lastReadAt
      isRead
      scanlator
    }
  }
}
]]

Queries.fetch_pages = [[
mutation KosuFetchPages($chapterId: Int!) {
  fetchChapterPages(input: { chapterId: $chapterId }) {
    pages
    chapter { id mangaId pageCount lastPageRead lastReadAt isRead }
  }
}
]]

Queries.chapter_page_count = [[
query KosuChapterCount($id: Int!) {
  chapter(id: $id) { id pageCount }
}
]]

Queries.update_progress = [[
mutation KosuUpdateProgress($ids: [Int!]!, $lastPageRead: Int, $isRead: Boolean) {
  updateChapters(input: { ids: $ids, patch: { lastPageRead: $lastPageRead, isRead: $isRead } }) {
    chapters { id lastPageRead lastReadAt isRead pageCount }
  }
}
]]

return Queries
